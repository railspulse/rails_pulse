module RailsPulse
  # The slow, very slow and critical lines for one route, query or job.
  #
  # With `config.<kind>_thresholds = :auto` each subject is judged against
  # its own normal: slow is its baseline P95, very slow twice that and
  # critical four times, so a report that usually takes 8 seconds and an API
  # call that usually takes 40ms each have lines that fit them. The P95 is
  # first raised to a noise floor (FLOORS), so a 2ms query is not flagged
  # for taking 5ms. A subject whose baseline rests on too little history
  # (MIN_BASELINE_PERIODS days, MIN_BASELINE_SAMPLES observations) uses
  # DEFAULTS until it has more.
  #
  # A threshold hash in the configuration is used for every subject of that
  # kind instead, filled from DEFAULTS where it leaves a key out.
  #
  # `status_sql` gives the same judgement as a SQL expression, for sorting
  # and filtering rows by how slow they are against their own subject.
  module Thresholds
    KINDS = %i[route query job].freeze
    LINES = %i[slow very_slow critical].freeze
    MULTIPLES = { slow: 1, very_slow: 2, critical: 4 }.freeze
    FLOORS = { route: 50.0, query: 5.0, job: 100.0 }.freeze
    DEFAULTS = {
      route: { slow: 500, very_slow: 1500, critical: 3000 },
      query: { slow: 100, very_slow: 500, critical: 1000 },
      job:   { slow: 5_000, very_slow: 30_000, critical: 60_000 }
    }.freeze
    MIN_BASELINE_PERIODS = 3
    MIN_BASELINE_SAMPLES = 100

    SUBJECT_TABLES = {
      route: "rails_pulse_routes",
      query: "rails_pulse_queries",
      job:   "rails_pulse_jobs"
    }.freeze

    class << self
      def auto?(kind)
        setting(kind) == :auto
      end

      # { slow:, very_slow:, critical: } in milliseconds for `subject`, a
      # Route, Query or Job, or nil for the lines a subject without a
      # trusted baseline gets.
      def lines(kind, subject = nil)
        return fixed(kind) unless auto?(kind)

        p95 = trusted_p95(subject)
        p95 ? from_p95(kind, p95) : DEFAULTS.fetch(kind).transform_values(&:to_f)
      end

      # The auto lines for a baseline P95, ignoring the configuration.
      def from_p95(kind, p95)
        slow = [ p95.to_f, FLOORS.fetch(kind) ].max
        MULTIPLES.transform_values { |multiple| slow * multiple }
      end

      # The lines a subject's individual requests are judged against. Under
      # auto these are the route's own; otherwise request_thresholds.
      def request_lines(route = nil)
        return lines(:route, route) if auto?(:route)

        fill(:route, RailsPulse.configuration.request_thresholds)
      end

      # Whether the subject has enough history for auto lines of its own.
      def trusted?(subject)
        !trusted_p95(subject).nil?
      end

      # The performance status of `duration_sql` against the lines of the
      # subject whose id is `subject_id_sql`, as a number: 0 healthy, 1 slow,
      # 2 very slow, 3 critical. Both arguments are SQL fragments the caller controls; the
      # numbers come from validated configuration and constants.
      def status_sql(kind, duration_sql, subject_id_sql)
        fallback = case_sql(duration_sql, auto?(kind) ? DEFAULTS.fetch(kind) : fixed(kind))
        return fallback unless auto?(kind)

        auto_status_sql(kind, duration_sql, subject_id_sql, fallback)
      end

      # status_sql for individual requests of the route `route_id_sql`.
      def request_status_sql(duration_sql, route_id_sql)
        return status_sql(:route, duration_sql, route_id_sql) if auto?(:route)

        case_sql(duration_sql, request_lines)
      end

      # A line name (:slow, "very_slow", ...) as the status number
      # status_sql gives at that line, or nil for anything else.
      def status_number(name)
        index = LINES.index(name.to_s.to_sym) if name.present?
        index && index + 1
      end

      private

      def setting(kind)
        raise KeyError, "unknown threshold kind: #{kind.inspect}" unless KINDS.include?(kind)

        RailsPulse.configuration.public_send(:"#{kind}_thresholds")
      end

      def fixed(kind)
        fill(kind, setting(kind))
      end

      def fill(kind, hash)
        DEFAULTS.fetch(kind).merge(hash.symbolize_keys.slice(*LINES)).transform_values(&:to_f)
      end

      def trusted_p95(subject)
        return unless subject.respond_to?(:baseline_p95_duration)
        return if subject.baseline_p95_duration.nil?
        return if subject.baseline_periods.to_i < MIN_BASELINE_PERIODS
        return if subject.baseline_sample_count.to_i < MIN_BASELINE_SAMPLES

        subject.baseline_p95_duration
      end

      def case_sql(duration_sql, lines)
        "(CASE WHEN #{duration_sql} < #{Float(lines[:slow])} THEN 0 " \
          "WHEN #{duration_sql} < #{Float(lines[:very_slow])} THEN 1 " \
          "WHEN #{duration_sql} < #{Float(lines[:critical])} THEN 2 ELSE 3 END)"
      end

      # A correlated subquery returns the status against the subject's own
      # baseline, or no row when the subject has no trusted baseline, in
      # which case the fixed defaults apply.
      def auto_status_sql(kind, duration_sql, subject_id_sql, fallback)
        floor = Float(FLOORS.fetch(kind))
        slow = "(CASE WHEN t.baseline_p95_duration > #{floor} THEN t.baseline_p95_duration ELSE #{floor} END)"
        statuses = MULTIPLES.values.each_with_index.map do |multiple, index|
          "WHEN #{duration_sql} < #{slow} * #{multiple} THEN #{index}"
        end

        "COALESCE((SELECT CASE #{statuses.join(' ')} ELSE 3 END " \
          "FROM #{SUBJECT_TABLES.fetch(kind)} t " \
          "WHERE t.id = #{subject_id_sql} " \
          "AND t.baseline_p95_duration IS NOT NULL " \
          "AND t.baseline_periods >= #{MIN_BASELINE_PERIODS} " \
          "AND t.baseline_sample_count >= #{MIN_BASELINE_SAMPLES}), #{fallback})"
      end
    end
  end
end
