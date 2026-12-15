require "digest"

module RailsPulse
  class Operation < RailsPulse::ApplicationRecord
    self.table_name = "rails_pulse_operations"

    OPERATION_TYPES = %w[
      sql
      controller
      template
      partial
      layout
      collection
      cache_read
      cache_write
      http
      job
      mailer
      storage
    ].freeze

    # Associations
    belongs_to :request, class_name: "RailsPulse::Request", optional: true
    belongs_to :job_run, class_name: "RailsPulse::JobRun", optional: true
    belongs_to :query, class_name: "RailsPulse::Query", optional: true

    # Validations
    validates :operation_type, presence: true, inclusion: { in: OPERATION_TYPES }
    validates :label, presence: true
    validates :occurred_at, presence: true
    validates :duration, presence: true, numericality: { greater_than_or_equal_to: 0 }
    validate :has_request_or_job_run

    # Scopes (optional, for convenience)
    scope :by_type, ->(type) { where(operation_type: type) }

    before_validation :associate_query
    before_validation :truncate_label

    # Bulk-insert a batch of operation hashes captured during a request or job run.
    # `context` is merged into every row to bind it to its parent — either
    # `{ request_id: id }` or `{ job_run_id: id, request_id: nil }`.
    #
    # SQL operations are handled in two phases to minimise DB round-trips:
    #   1. Normalise each unique SQL source once and collect hashed→normalised pairs.
    #   2. Resolve (or create) the corresponding Query records in bulk rather than
    #      one create_or_find_by per operation, which matters for N+1-heavy requests.
    #
    # insert_all! is used instead of individual creates to bypass ActiveRecord
    # callbacks and validations — normalisation and truncation are done inline above.
    # All rows must have the same key set, so keys are union-normalised before insert.
    #
    # The label column is NOT NULL and one failing row fails the whole
    # statement, so a row that still has no label after normalisation is
    # dropped and reported in a single log line; the rest of the batch is kept.
    #
    # `normalized` maps SQL the caller has already normalised to the result.
    # It is positional because callers pass `context` as a braceless hash,
    # which a keyword parameter would capture.
    def self.persist_bulk(ops, context, normalized = {})
      return if ops.empty?

      norm_cache, query_id_map = normalize_and_resolve(ops, normalized)

      now = Time.current
      unlabeled = []
      rows = ops.filter_map do |op|
        op = op.merge(context).merge(created_at: now, updated_at: now)
        if op[:operation_type] == "sql"
          sql_source = op[:actual_sql].presence || op[:label].presence
          if sql_source && (meta = norm_cache[sql_source])
            hashed, normalized = meta
            op = op.merge(label: normalized.truncate(255), query_id: query_id_map[hashed])
          end
        end
        op[:label] = op[:label]&.truncate(255)
        if op[:label].blank?
          unlabeled << op[:operation_type]
          next
        end
        # actual_sql is used for normalization above but should not be persisted
        # unless the user has opted in — it may contain unparameterized PII.
        op[:actual_sql] = nil unless RailsPulse.configuration.capture_actual_sql
        op
      end
      log_unlabeled(unlabeled)
      return if rows.empty?

      # insert_all! requires every row to have identical keys.
      # cache_hit defaults to false for non-cache operations so we don't send explicit nil
      # into a column that may carry a NOT NULL constraint from the add_diagnostic_fields migration.
      all_keys = rows.flat_map(&:keys).uniq
      rows = rows.map { |r| all_keys.each_with_object({}) { |k, h| h[k] = r.fetch(k) { k == :cache_hit ? false : nil } } }
      insert_all!(rows)
    end

    def self.log_unlabeled(operation_types)
      return if operation_types.empty?

      RailsPulse.logger.warn(
        "Skipped #{operation_types.size} #{"operation".pluralize(operation_types.size)} " \
        "with no label (#{operation_types.map(&:to_s).uniq.sort.join(", ")})"
      )
    end
    private_class_method :log_unlabeled

    # The (query_id, duration) pairs of a batch's SQL operations, resolving
    # (or creating) the Query records exactly as persist_bulk would, without
    # persisting the operations themselves. Detail capture folds these pairs
    # into per-query rollups so the Queries page keeps counting every request.
    def self.resolve_sql_durations(ops)
      resolve_sql_durations_many([ ops ]).first
    end

    # resolve_sql_durations for many requests' operation lists at once,
    # returning one pairs list per input list, in order. Every list shares a
    # single normalization pass and a single bulk Query resolution, so a
    # batch of folded requests costs one SELECT, not one per request.
    def self.resolve_sql_durations_many(ops_lists)
      sql_ops_lists = ops_lists.map { |ops| Array(ops).select { |op| op[:operation_type] == "sql" } }
      all_ops = sql_ops_lists.flatten(1)
      return sql_ops_lists if all_ops.empty?

      norm_cache, query_id_map = normalize_and_resolve(all_ops)
      sql_ops_lists.map do |ops|
        ops.filter_map do |op|
          sql_source = op[:actual_sql].presence || op[:label].presence
          next unless sql_source && (meta = norm_cache[sql_source])

          query_id = query_id_map[meta.first]
          next unless query_id

          [ query_id, op[:duration].to_f ]
        end
      end
    end

    # Phase 1: normalise each unique SQL source once, unless the caller's
    # `known` hash (sql_source => normalized) already has it.
    # norm_cache avoids re-normalising repeated SQL (e.g. N+1 queries) and maps
    # sql_source => [hashed, normalized]; norm_map feeds the bulk Query
    # resolver with { hashed_sql => normalized_sql }.
    # Phase 2: resolve Query IDs in bulk (1 SELECT in steady state).
    def self.normalize_and_resolve(ops, known = {})
      norm_cache = {}
      norm_map = {}
      ops.each do |op|
        next unless op[:operation_type] == "sql"
        sql_source = op[:actual_sql].presence || op[:label].presence
        next unless sql_source
        unless norm_cache.key?(sql_source)
          normalized = known[sql_source] || RailsPulse::SqlQueryNormalizer.normalize(sql_source)
          hashed = Digest::MD5.hexdigest(normalized)
          norm_cache[sql_source] = [ hashed, normalized ]
          norm_map[hashed] ||= normalized
        end
      end

      [ norm_cache, RailsPulse::Query.bulk_find_or_create(norm_map) ]
    end
    private_class_method :normalize_and_resolve

    def self.ransackable_attributes(auth_object = nil)
      %w[id occurred_at label duration start_time average_query_time_ms query_count operation_type query_id]
    end

    def self.ransackable_associations(auth_object = nil)
      %w[]
    end

    ransacker :average_query_time_ms do
      Arel.sql("COALESCE(AVG(rails_pulse_operations.duration), 0)")
    end

    ransacker :query_count do
      Arel.sql("COUNT(rails_pulse_operations.id)")
    end

    # Handle different time formats for database compatibility. An
    # unparseable value becomes nil, which Ransack treats as "no filter",
    # rather than a 500 from a hand-edited query string.
    OCCURRED_AT_FORMATTER = lambda do |val|
      case val
      when Time, DateTime, ActiveSupport::TimeWithZone
        val.utc.iso8601
      when String
        Time.zone.parse(val)&.utc&.iso8601
      when Integer
        Time.at(val).utc.iso8601
      else
        # Fallback: try to parse as integer timestamp
        Time.at(val.to_i).utc.iso8601
      end
    rescue ArgumentError, TypeError
      nil
    end

    ransacker :occurred_at, formatter: OCCURRED_AT_FORMATTER do |parent|
      parent.table[:occurred_at]
    end

    def to_breadcrumb
      label.to_s.truncate(60)
    end

    def to_s
      id
    end

    private

    def has_request_or_job_run
      return if request_id.present? || job_run_id.present?

      errors.add(:base, "Operation must belong to a request or a job run")
    end

    def truncate_label
      self.label = label&.truncate(255)
    end

    def associate_query
      return unless operation_type == "sql"

      # actual_sql is the canonical source; fall back to label for pre-migration records
      sql_source = actual_sql.presence || label.presence
      return unless sql_source

      normalized = RailsPulse::SqlQueryNormalizer.normalize(sql_source)
      hashed = Digest::MD5.hexdigest(normalized)

      unless self.query&.hashed_sql == hashed
        self.query = RailsPulse::Query.find_or_create_by(hashed_sql: hashed) do |q|
          q.normalized_sql = normalized
        end
      end
      self.label = normalized.truncate(255)
    end
  end
end
