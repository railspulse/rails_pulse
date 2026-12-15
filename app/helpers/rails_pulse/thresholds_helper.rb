module RailsPulse
  # The words that say what "slow" means, so a list of requests marked slow
  # and a Needs Attention list that leaves their route out read as one rule
  # rather than two (decision 0025).
  module ThresholdsHelper
    SUBJECT_NAMES = { route: "route", query: "query", job: "job" }.freeze
    SAMPLE_NAMES = { route: "requests", query: "executions", job: "runs" }.freeze

    # One line for a route, query or job page: its lines in milliseconds and
    # where they come from.
    def threshold_lines_summary(kind, subject)
      lines = RailsPulse::Thresholds.lines(kind, subject)
      name = SUBJECT_NAMES.fetch(kind)
      values = "Slow ≥ #{lines[:slow].round}ms · very slow ≥ #{lines[:very_slow].round}ms · " \
               "critical ≥ #{lines[:critical].round}ms"

      source =
        if !RailsPulse::Thresholds.auto?(kind)
          "set in config.#{kind}_thresholds"
        elsif RailsPulse::Thresholds.trusted?(subject)
          "from this #{name}'s usual P95 over the last #{RailsPulse.configuration.baseline_window.inspect}. " \
            "Needs Attention lists it from twice its usual P95"
        else
          "fixed defaults until this #{name} has #{RailsPulse::Thresholds::MIN_BASELINE_PERIODS} days and " \
            "#{RailsPulse::Thresholds::MIN_BASELINE_SAMPLES} #{SAMPLE_NAMES.fetch(kind)} of history"
        end

      "#{values}, #{source}."
    end

    LINE_COLORS = { slow: "text-warning", very_slow: "text-warning", critical: "text-negative" }.freeze

    # "4.5× its usual P95", or nil when there is nothing sound to compare
    # with (Thresholds.times_usual).
    def times_usual_text(kind, duration, subject)
      times = RailsPulse::Thresholds.times_usual(kind, duration, subject)
      return if times.nil?

      "#{times < 0.1 ? "under 0.1" : number_with_delimiter(times.round(1))}× its usual P95"
    end

    # The same, beside a request's or job run's duration: coloured by the
    # line the duration has reached, with the usual P95 and the lines in the
    # tooltip. nil when there is no ratio to show.
    def times_usual_tag(kind, duration, subject)
      text = times_usual_text(kind, duration, subject)
      return if text.nil?

      lines = kind == :route ? RailsPulse::Thresholds.request_lines(subject) : RailsPulse::Thresholds.lines(kind, subject)
      reached = RailsPulse::Thresholds.line_reached(duration, lines)
      usual = RailsPulse::Thresholds.usual_p95(subject).round
      title = "This #{SUBJECT_NAMES.fetch(kind)}'s usual P95 is #{usual}ms. Slow ≥ #{lines[:slow].round}ms · " \
              "very slow ≥ #{lines[:very_slow].round}ms · critical ≥ #{lines[:critical].round}ms"

      content_tag(:span, text, class: LINE_COLORS.fetch(reached, "text-subtle"), title: title, data: { times_usual: reached || "normal" })
    end

    # The short form of attention_threshold_explanation, shown under the
    # Needs Attention title at all times.
    def attention_threshold_rule
      automatic = RailsPulse::Thresholds::KINDS.select { |kind| RailsPulse::Thresholds.auto?(kind) }
      return "Listed past the slow or critical thresholds set in config." if automatic.empty?

      rule = "are listed at 2× their usual P95, critical at 4×."
      fixed = RailsPulse::Thresholds::KINDS - automatic
      if fixed.empty?
        return "Routes, queries and jobs #{rule} A request can be slow without its route being listed."
      end

      names = ->(kinds) { kinds.map { |kind| SUBJECT_NAMES.fetch(kind).pluralize }.to_sentence.upcase_first }
      "#{names.call(automatic)} #{rule} #{names.call(fixed)} use fixed thresholds."
    end

    # Whether any kind is judged against its own normal, so a subject that is
    # always slow can be missing from Needs Attention.
    def any_automatic_thresholds?
      RailsPulse::Thresholds::KINDS.any? { |kind| RailsPulse::Thresholds.auto?(kind) }
    end

    # What Needs Attention counts as slow, for its help popover.
    def attention_threshold_explanation
      automatic = RailsPulse::Thresholds::KINDS.select { |kind| RailsPulse::Thresholds.auto?(kind) }
      return "Routes, queries and jobs are listed when their P95 passes the slow or critical threshold set in config." if automatic.empty?

      explanation = "Each route, query and job is judged against its own usual P95. A single request over it is " \
                    "marked slow, but one is listed here only once its P95 for the period reaches twice its usual " \
                    "(critical at four times), so a route that has always been slow is not listed. Sort the Routes, " \
                    "Queries and Jobs pages by Total time to find those."
      fixed = RailsPulse::Thresholds::KINDS - automatic
      return explanation if fixed.empty?

      "#{explanation} #{fixed.map { |kind| SUBJECT_NAMES.fetch(kind).pluralize.capitalize }.to_sentence} " \
        "use the fixed thresholds set in config."
    end
  end
end
