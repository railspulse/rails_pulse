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
      route: RailsPulse::Configuration::PREVIOUS_THRESHOLD_DEFAULTS[:route_thresholds],
      query: RailsPulse::Configuration::PREVIOUS_THRESHOLD_DEFAULTS[:query_thresholds],
      job:   RailsPulse::Configuration::PREVIOUS_THRESHOLD_DEFAULTS[:job_thresholds]
    }.freeze
    MIN_BASELINE_PERIODS = 3
    MIN_BASELINE_SAMPLES = 100
    BASELINE_COLUMNS = %w[baseline_p95_duration baseline_periods baseline_sample_count].freeze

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

        p95 = usual_p95(subject)
        p95 ? from_p95(kind, p95) : DEFAULTS.fetch(kind).transform_values(&:to_f)
      end

      # The auto lines for a baseline P95, ignoring the configuration.
      def from_p95(kind, p95)
        slow = [ p95.to_f, FLOORS.fetch(kind) ].max
        MULTIPLES.transform_values { |multiple| slow * multiple }
      end

      # The lines a route's individual requests are judged against: the
      # route's own. Under a route hash, a deprecated custom
      # request_thresholds still takes its place.
      def request_lines(route = nil)
        return lines(:route, route) if auto?(:route)

        fill(:route, RailsPulse.configuration.request_thresholds || setting(:route))
      end

      # The lines a P95 over a window is judged against by Needs Attention,
      # the health summary and insights: { warning:, critical:, usual: }.
      # Under auto a window's P95 is above the subject's baseline P95 about
      # half the time by chance, so a trusted subject warns from very slow
      # (twice its usual) and is critical at four times; usual is its slow
      # line, for the reason to quote. Otherwise warning is the slow line
      # and usual is nil.
      def attention_lines(kind, subject = nil)
        all = lines(kind, subject)
        if auto?(kind) && trusted?(subject)
          { warning: all[:very_slow], critical: all[:critical], usual: all[:slow] }
        else
          { warning: all[:slow], critical: all[:critical], usual: nil }
        end
      end

      # No subject's attention warning line is below this, so a caller can
      # drop healthy rows in SQL before judging the rest one by one.
      def lowest_attention_line(kind)
        return attention_lines(kind)[:warning] unless auto?(kind)

        [ FLOORS.fetch(kind) * MULTIPLES[:very_slow], DEFAULTS.fetch(kind)[:slow] ].min.to_f
      end

      # The subject columns lines are read from, qualified by `table`, for a
      # query that selects summary rows joined to their subject.
      def baseline_columns(table)
        BASELINE_COLUMNS.map { |column| "#{table}.#{column}" }
      end

      # Whether the subject has enough history for auto lines of its own.
      def trusted?(subject)
        !usual_p95(subject).nil?
      end

      # The subject's baseline P95 in milliseconds, whatever the
      # configuration, or nil until it rests on enough history to trust.
      def usual_p95(subject)
        return unless subject.respond_to?(:baseline_p95_duration)
        return if subject.baseline_p95_duration.nil?
        return if subject.baseline_periods.to_i < MIN_BASELINE_PERIODS
        return if subject.baseline_sample_count.to_i < MIN_BASELINE_SAMPLES

        subject.baseline_p95_duration.to_f
      end

      # How many times its usual P95 one duration took, or nil when the
      # subject has no trusted baseline. Also nil under the noise floor: 3ms
      # against a usual 1ms is not slow, and "3×" would suggest it is.
      def times_usual(kind, duration, subject)
        p95 = usual_p95(subject)
        return if duration.nil? || p95.nil? || p95.zero?
        return if duration.to_f < FLOORS.fetch(kind)

        duration.to_f / p95
      end

      # The worst line a duration has reached, :slow, :very_slow or
      # :critical, or nil when it is under all of them.
      def line_reached(duration, lines)
        LINES.reverse.find { |name| duration.to_f >= lines.fetch(name) }
      end

      # Where a subject's lines come from: "config" for a threshold hash,
      # "baseline" for its own usual P95, "defaults" until it has one.
      def source(kind, subject)
        return "config" unless auto?(kind)

        trusted?(subject) ? "baseline" : "defaults"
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
