module RailsPulse
  class SqlQueryNormalizer
    # MySQL adapters. MySQL's quoting differs from PostgreSQL's and SQLite's
    # in two ways the scanner must know about. Its drivers escape a quote
    # inside a string with a backslash ('O\'Brien', "O\"Brien") rather than
    # by doubling it, whereas on the other two a backslash in a plain string
    # is an ordinary character ('C:\' is a complete string). And double
    # quotes delimit a string, not an identifier (Rails quotes MySQL
    # identifiers with backticks), so every double-quoted span is a value to
    # redact, where on the other two it is an identifier when it looks like
    # one (issue #313).
    MYSQL_ADAPTERS = %w[mysql2 trilogy].freeze

    # Opening delimiter of a PostgreSQL dollar-quoted string: $$ or $tag$.
    # \G anchors the match at the scan position, so a failed attempt does
    # not search ahead through the rest of the string.
    DOLLAR_QUOTE_OPENER = /\G\$(?:[A-Za-z_][A-Za-z0-9_]*)?\$/

    # Keyword openers for the later passes, anchored at the scan position for
    # the same reason.
    IN_CLAUSE_OPENER = /\GIN\s*\(/i
    VALUES_OPENER = /\GVALUES\s*\(/i
    VALUES_ROW_PREFIX = /\G\s*,\s*\(/

    # Quick checks that let a statement without the construct skip its pass.
    # They may match more than the openers do (JOIN (...)), never less.
    ANY_IN_CLAUSE = /IN\s*\(/i
    ANY_VALUES = /VALUES\s*\(/i

    IDENTIFIER_PLACEHOLDER = /__IDENTIFIER_\d+__/

    # String-literal prefixes: PostgreSQL escape strings (E'...'), bit,
    # hex and national strings (B'...', X'...', N'...'), upper or lower case.
    STRING_PREFIX_CHARS = "EeBbXxNn"
    STRING_PREFIX_BYTES = STRING_PREFIX_CHARS.bytes.freeze

    # A double-quoted token kept as an identifier on PostgreSQL and SQLite:
    # a plain identifier or a dotted chain of them ("users.email").
    # Anything else between double quotes — an email, a sentence, a number —
    # can only be a value (SQLite accepts a double-quoted string in
    # hand-written SQL), so it must not survive normalization.
    QUOTED_IDENTIFIER = /\A[A-Za-z_][A-Za-z0-9_$]*(?:\.[A-Za-z_][A-Za-z0-9_$]*)*\z/

    # Longest double-quoted span that is checked against QUOTED_IDENTIFIER.
    # PostgreSQL caps an identifier at 63 bytes and MySQL at 64, so a dotted
    # chain of three is well within this; anything longer is a value, and
    # skipping the regex keeps a long literal from tripping a host's tight
    # Regexp.timeout (issue #286).
    MAX_QUOTED_IDENTIFIER_LENGTH = 256

    # Smart normalization: preserve table/column names, replace only literal values
    def self.normalize(query_string, adapter: host_adapter)
      new(query_string, adapter: adapter).normalize
    end

    # The host application's primary database adapter, which decides the
    # string-escaping rules. A host that also queries a second database on a
    # different adapter has those queries normalized with the primary's rules.
    def self.host_adapter
      @host_adapter ||= ActiveRecord::Base.connection_db_config.adapter.to_s
    end

    def initialize(query_string, adapter: self.class.host_adapter)
      @query_string = query_string
      @mysql = MYSQL_ADAPTERS.include?(adapter.to_s.downcase)
    end

    def normalize
      return nil if @query_string.nil?
      return "" if @query_string.empty?

      normalized = @query_string.dup

      # Step 0: Replace every string literal in one left-to-right pass, so a
      # quote form occurring inside another (an apostrophe in a dollar-quoted
      # string, $$ inside a plain string) cannot pair across two separate
      # literals. Double-quoted spans are kept only when they are identifiers.
      normalized = replace_string_literals(normalized)

      # Step 1: Temporarily protect quoted identifiers
      protected_identifiers = protect_identifiers(normalized)
      normalized = protected_identifiers[:normalized]

      # Step 2: Replace literal values
      normalized = replace_literal_values(normalized)

      # Step 3: Handle special SQL constructs
      normalized = handle_special_constructs(normalized)

      # Step 4: Restore protected identifiers
      normalized = restore_identifiers(normalized, protected_identifiers[:mapping])

      # Step 5: Clean up and normalize whitespace
      normalize_whitespace(normalized)
    end

    private

    # One linear scan over the query replacing every single-quoted string
    # ('...', with '' doubling and, on MySQL, \'), prefixed string (E'...'
    # and friends, with backslash escapes; U&'...') and dollar-quoted string
    # ($$...$$, $tag$...$tag$) with "?". A double-quoted span is copied
    # through when it is an identifier and replaced with "?" when it is a
    # value; backticked spans are always identifiers and are copied through.
    # Left to right with no backtracking, like the databases' own lexers,
    # and no regex runs across literal content, so a host's tight
    # Regexp.timeout cannot trip on a long literal (see issue #286).
    def replace_string_literals(query)
      encoding = query.encoding
      bytes = query.b
      result = String.new(encoding: Encoding::BINARY)
      i = 0
      len = bytes.bytesize

      while i < len
        byte = bytes.getbyte(i)

        case byte
        when 39 # "'"
          close = find_closing_quote(bytes, i + 1, 39, backslash_escapes: @mysql)
          if close
            result << "?"
            i = close + 1
          else
            result << bytes.byteslice(i, len - i)
            break
          end
        when 34 # '"'
          close = find_closing_quote(bytes, i + 1, 34, backslash_escapes: @mysql)
          if close
            content = bytes.byteslice(i + 1, close - i - 1).force_encoding(encoding)
            result << (keep_double_quoted?(content) ? bytes.byteslice(i, close - i + 1) : "?")
            i = close + 1
          else
            result << bytes.byteslice(i, len - i)
            break
          end
        when 96 # "`"
          close = find_closing_quote(bytes, i + 1, 96)
          if close
            result << bytes.byteslice(i, close - i + 1)
            i = close + 1
          else
            result << bytes.byteslice(i, len - i)
            break
          end
        when 36 # "$"
          if (m = DOLLAR_QUOTE_OPENER.match(bytes, i))
            delimiter = m[0]
            close = bytes.index(delimiter, i + delimiter.bytesize)
            if close
              result << "?"
              i = close + delimiter.bytesize
              next
            end
          end
          result << byte
          i += 1
        else
          if STRING_PREFIX_BYTES.include?(byte) && bytes.getbyte(i + 1) == 39 &&
              (i == 0 || !identifier_byte?(bytes.getbyte(i - 1)))
            # Only E'...' takes backslash escapes outside MySQL: N'C:\' is a
            # complete string on PostgreSQL and SQLite.
            close = find_closing_quote(bytes, i + 2, 39, backslash_escapes: @mysql || byte == 69 || byte == 101)
            if close
              result << "?"
              i = close + 1
              next
            end
          elsif (byte == 85 || byte == 117) && bytes.getbyte(i + 1) == 38 && bytes.getbyte(i + 2) == 39 &&
              (i == 0 || !identifier_byte?(bytes.getbyte(i - 1)))
            # PostgreSQL Unicode escape string (U&'...'). Its backslash
            # introduces a code point, not a quote, so only '' escapes a quote.
            close = find_closing_quote(bytes, i + 3, 39, backslash_escapes: @mysql)
            if close
              result << "?"
              i = close + 1
              next
            end
          end
          result << byte
          i += 1
        end
      end

      result.force_encoding(encoding)
    end

    # Bytes that can appear in an unquoted SQL identifier or bind marker;
    # used to tell a string prefix (E'...') from the tail of a word (MENU'...').
    def identifier_byte?(byte)
      return false if byte.nil?

      (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) ||
        (byte >= 97 && byte <= 122) || byte == 95 || byte == 36
    end

    # Swaps every quoted identifier for a placeholder so the value
    # replacement below cannot touch it: a column named "true" or `col2`
    # must come back intact. A double-quoted span that is not an identifier
    # can only remain after an unterminated literal was copied through
    # verbatim; it is a value and is redacted here.
    def protect_identifiers(query)
      protected_identifiers = {}
      identifier_counter = 0

      normalized = query.gsub(/`[^`]+`|"([^"]+)"/) do |match|
        next "?" if $1 && !keep_double_quoted?($1)

        placeholder = "__IDENTIFIER_#{identifier_counter}__"
        protected_identifiers[placeholder] = match
        identifier_counter += 1
        placeholder
      end

      { normalized: normalized, mapping: protected_identifiers }
    end

    def keep_double_quoted?(content)
      !@mysql && content.length <= MAX_QUOTED_IDENTIFIER_LENGTH && content.match?(QUOTED_IDENTIFIER)
    end

    def replace_literal_values(query)
      normalized = query.dup

      # Replace numbers in exponent form first (1e5, 2.5E-3, 1.0e-05 as Ruby
      # writes small floats), then decimals, then integers, so that no later
      # pattern can match the remains of an earlier one. The lookarounds keep
      # digits that are part of an identifier (users2, int4) in place.
      normalized = normalized.gsub(/(?<![a-zA-Z_])\b\d+(?:\.\d+)?[eE][+-]?\d+\b(?![a-zA-Z_])/, "?")
      normalized = normalized.gsub(/(?<![a-zA-Z_])\b\d+\.\d+\b(?![a-zA-Z_])/, "?")
      normalized = normalized.gsub(/(?<![a-zA-Z_])\b\d+\b(?![a-zA-Z_])/, "?")

      # Handle boolean literals
      normalized.gsub(/\b(true|false)\b/i, "?")
    end

    # Returns the byte index of the unescaped closing quote starting the
    # search at `start`, treating a doubled quote (e.g. '') as an escaped
    # literal quote rather than a terminator. With backslash_escapes, a
    # backslash also escapes the byte after it. `query` is the binary byte
    # copy, and quote_byte the ASCII byte of the closing quote. Returns nil
    # if the string is never closed.
    def find_closing_quote(query, start, quote_byte, backslash_escapes: false)
      j = start
      len = query.bytesize

      while j < len
        byte = query.getbyte(j)

        if backslash_escapes && byte == 92
          j += 2
        elsif byte == quote_byte
          return j unless query.getbyte(j + 1) == quote_byte
          j += 2
        else
          j += 1
        end
      end

      nil
    end

    def handle_special_constructs(query)
      normalized = normalize_in_clauses(query)
      normalized = normalize_values_rows(normalized)
      normalized.gsub(/\bBETWEEN\s+\?\s+AND\s+\?/i, "BETWEEN ? AND ?")
    end

    # The number of values in an IN list is a property of one execution, not
    # of the statement, so every literal list becomes IN (?): a preload that
    # runs with 3 ids and then with 12 is one Query. A subquery is kept, with
    # the IN clauses inside it normalized the same way, so `id IN (SELECT …)`
    # stays a different statement from `id IN (?)`. Paren depth is tracked so
    # a subquery containing nested parens (HAVING (COUNT(*) > ?)) ends where
    # it should.
    def normalize_in_clauses(query)
      return query unless query.match?(ANY_IN_CLAUSE)

      encoding = query.encoding
      bytes = query.b
      result = String.new(encoding: Encoding::BINARY)
      i = 0
      len = bytes.bytesize
      while i < len
        m = word_boundary?(bytes, i) && IN_CLAUSE_OPENER.match(bytes, i)

        if m
          open = i + m[0].bytesize - 1
          close = matching_paren(bytes, open)
          content = bytes.byteslice(open + 1, close - open - 1).force_encoding(encoding)
          if content.match?(/\bSELECT\b/i)
            result << "IN ("
            result << normalize_in_clauses(content).b
            result << ")"
          else
            result << "IN (?)"
          end
          i = close + 1
        else
          result << bytes.getbyte(i)
          i += 1
        end
      end
      result.force_encoding(encoding)
    end

    # A multi-row insert (insert_all) lists one parenthesised group per row,
    # and the row count is likewise a property of one execution: only the
    # first row is kept, so VALUES (?, ?), (?, ?) becomes VALUES (?, ?).
    def normalize_values_rows(query)
      return query unless query.match?(ANY_VALUES)

      encoding = query.encoding
      bytes = query.b
      result = String.new(encoding: Encoding::BINARY)
      i = 0
      len = bytes.bytesize
      while i < len
        m = word_boundary?(bytes, i) && VALUES_OPENER.match(bytes, i)

        if m
          close = matching_paren(bytes, i + m[0].bytesize - 1)
          result << bytes.byteslice(i, close - i + 1)
          i = close + 1

          while i < len && (row = VALUES_ROW_PREFIX.match(bytes, i))
            i = matching_paren(bytes, i + row[0].bytesize - 1) + 1
          end
        else
          result << bytes.getbyte(i)
          i += 1
        end
      end
      result.force_encoding(encoding)
    end

    def word_boundary?(query, i)
      return true if i == 0

      byte = query.getbyte(i - 1)
      !((byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) ||
        (byte >= 97 && byte <= 122) || byte == 95)
    end

    # Byte index of the ")" matching the "(" at `open`, or the query's byte
    # length when it is never closed. `query` is a binary byte copy.
    def matching_paren(query, open)
      depth = 0
      j = open
      len = query.bytesize
      while j < len
        case query.getbyte(j)
        when 40 then depth += 1
        when 41
          depth -= 1
          return j if depth == 0
        end
        j += 1
      end
      len
    end

    def restore_identifiers(query, identifier_mapping)
      return query if identifier_mapping.empty?

      query.gsub(IDENTIFIER_PLACEHOLDER) { |placeholder| identifier_mapping.fetch(placeholder, placeholder) }
    end

    def normalize_whitespace(query)
      query.gsub(/\s+/, " ").strip
    end
  end
end
