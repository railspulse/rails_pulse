# frozen_string_literal: true

require_relative "base_methods"

module RailsPulse
  module Generators
    class SchemaParser
      attr_reader :schema_path

      def initialize(schema_path)
        @schema_path = schema_path
      end

      # Parse schema to extract expected columns for all tables
      # Returns hash of table_name => { column_name => { type:, comment: } }
      def extract_expected_schema
        return {} unless File.exist?(schema_path)

        schema_content = File.read(schema_path)
        expected_columns = {}

        # Find each create_table block and parse contents
        table_blocks = schema_content.scan(
          /connection\.create_table\s+:(\w+).*?do\s*\|t\|(.*?)(?:connection\.(?:add_index|create_table)|\z)/m
        )

        table_blocks.each do |table_name, table_block|
          columns = parse_table_columns(table_block)
          expected_columns[table_name] = columns if columns.any?
        end

        expected_columns
      end

      private

      # Column definitions look like: t.text :column_name, comment: "..."
      # The comment capture must tolerate escaped quotes — the http_methods
      # comment embeds a JSON example, [\"GET\",\"POST\"] — so it matches a
      # full Ruby string literal (quotes included) rather than stopping at the
      # first quote character.
      COLUMN_DEFINITION = /t\.(\w+)\s+:([a-zA-Z_][a-zA-Z0-9_]*)(?:.*?comment:\s*("(?:[^"\\]|\\.)*"))?/

      # Turn the matched Ruby string literal back into the string it denotes, so
      # callers hold the real comment text and re-escape it themselves (the
      # upgrade migration template uses String#inspect). Falls back to stripping
      # the quotes if the literal uses an escape String#undump rejects.
      def decode_comment(literal)
        return nil if literal.nil?

        literal.undump
      rescue RuntimeError
        literal.delete_prefix('"').delete_suffix('"')
      end

      # Parse column definitions from a table block
      # Returns hash of column_name => { type:, comment: }
      def parse_table_columns(table_block)
        columns = {}

        table_block.split("\n").each do |line|
          # Match column definitions: t.text :column_name, comment: "..."
          next unless match = line.match(COLUMN_DEFINITION)

          column_type, column_name, comment_literal = match.captures
          comment = decode_comment(comment_literal)

          # Skip timestamps and references (Rails handles these)
          next if %w[timestamps references].include?(column_type)

          columns[column_name] = {
            type: column_type.to_sym,
            comment: comment
          }.compact
        end

        columns
      end
    end
  end
end
