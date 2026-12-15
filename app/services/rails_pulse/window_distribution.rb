module RailsPulse
  # The distribution of durations over an arbitrary window (p50, p95, p99,
  # mean, minimum and maximum) for each route, query or job asked for.
  #
  # Percentiles of several periods cannot be combined, but their histograms
  # can: every summary row keeps one (DurationHistogram), so the window is
  # answered by adding up the histograms of the summary periods it covers
  # and walking them together with the exact durations of the raw rows not
  # summarized yet, plus the rollup histograms of any of those that detail
  # capture folded (decision 0022). It works as far back as summaries do,
  # and costs a few small rows per period rather than a scan of every
  # request.
  #
  # SummarizedWindow decides which periods and raw rows those are, and how
  # far the bounds are widened to whole periods; Result#since and #until
  # report the bounds actually read.
  #
  # A subject gets no figures, and a note saying why, when a summary in the
  # window was written before summaries stored histograms, or when the raw
  # stretch holds more than MAX_RAW_ROWS durations (SummaryJob far behind).
  class WindowDistribution
    # Raw durations read in one call, across every subject asked for. The raw
    # stretch normally spans an hour or two; this only binds when SummaryJob
    # has stopped. Subjects are taken in the order given.
    MAX_RAW_ROWS = 200_000

    QUANTILES = { p50: 0.50, p95: 0.95, p99: 0.99 }.freeze

    # basis:
    #   exact       - every duration was read from raw rows
    #   approximate - some came from histograms, so each percentile is within
    #                 about 5% (clamped to the exact minimum and maximum);
    #                 avg, min and max are exact either way
    # count is how many durations the figures describe.
    Result = Struct.new(:p50, :p95, :p99, :avg, :min, :max, :count, :since, :until, :basis, :note,
                        keyword_init: true) do
      def omitted?
        note.present?
      end
    end

    def self.routes(range)
      new(SummarizedWindow.routes(range))
    end

    def self.queries(range)
      new(SummarizedWindow.queries(range))
    end

    def self.jobs(range)
      new(SummarizedWindow.jobs(range))
    end

    def initialize(window)
      @window = window
    end

    # { subject id => Result } for each id, in the order given.
    def call(ids)
      return {} if ids.empty?

      summaries = read_summaries(ids)
      raw_counts = @window.raw_rows(ids)&.group(@window.key)&.count || {}
      chosen = within_budget(ids, raw_counts)
      durations = read_durations(chosen)
      rollups = read_rollups(chosen)

      ids.index_with do |id|
        summary = summaries[id]
        if summary&.dig(:missing)
          Result.new(note: missing_histogram_note)
        elsif !chosen.include?(id)
          Result.new(note: budget_note)
        else
          result_for(summary, durations.fetch(id, []), rollups[id])
        end
      end
    end

    private

    def read_summaries(ids)
      @window.summaries(ids).each_with_object({}) do |rows, by_id|
        rows.pluck(:summarizable_id, :histogram, :total_duration, :min_duration, :max_duration)
          .each { |id, json, total, min, max| add_part(by_id, id, json, total, min, max) }
      end
    end

    def within_budget(ids, raw_counts)
      remaining = MAX_RAW_ROWS
      ids.each_with_object([]) do |id, chosen|
        count = raw_counts.fetch(id, 0)
        next if count > remaining

        chosen << id
        remaining -= count
      end
    end

    # Ordered by subject then duration, so each subject's durations arrive
    # already sorted.
    def read_durations(ids)
      rows = @window.raw_rows(ids) if ids.any?
      return {} if rows.nil?

      rows
        .order(@window.key, :duration)
        .pluck(@window.key, :duration)
        .each_with_object({}) { |(id, duration), by_id| (by_id[id] ||= []) << duration.to_f }
    end

    def read_rollups(ids)
      rollups = @window.rollups(ids) if ids.any?
      return {} if rollups.nil?

      rollups.pluck(:rollupable_id, :histogram, :sum_duration, :min_duration, :max_duration)
        .each_with_object({}) { |(id, json, sum, min, max), by_id| add_part(by_id, id, json, sum, min, max, required: false) }
    end

    # Adds one summary or rollup row to its subject's running histogram,
    # total and extremes. Every row with traffic is written with a
    # histogram, so one without (summarized before summaries stored one)
    # marks the subject as missing part of its window.
    def add_part(by_id, id, json, total, min, max, required: true)
      entry = (by_id[id] ||= { histogram: DurationHistogram.new, total: 0.0, min: nil, max: nil })
      return entry[:missing] = true if json.nil? && required

      entry[:histogram].merge!(DurationHistogram.load(json).counts)
      entry[:total] += total.to_f
      entry[:min] = [ entry[:min], min&.to_f ].compact.min
      entry[:max] = [ entry[:max], max&.to_f ].compact.max
    end

    def result_for(summary, sorted, rollup)
      histogram = DurationHistogram.new
      histogram.merge!(summary[:histogram].counts) if summary
      histogram.merge!(rollup[:histogram].counts) if rollup
      min = [ summary&.dig(:min), rollup&.dig(:min), sorted.first ].compact.min
      max = [ summary&.dig(:max), rollup&.dig(:max), sorted.last ].compact.max

      figures = QUANTILES.transform_values do |quantile|
        value = DurationHistogram.percentile(counts: histogram.counts, exact_sorted: sorted, percentile: quantile)
        value && min && max ? value.clamp(min, max) : value
      end
      count = histogram.total + sorted.size
      total = summary.to_h.fetch(:total, 0.0) + rollup.to_h.fetch(:total, 0.0) + sorted.sum

      Result.new(
        **figures,
        avg: count.positive? ? total / count : nil,
        min: min,
        max: max,
        count: count,
        since: @window.since,
        until: @window.until,
        basis: histogram.empty? ? "exact" : "approximate"
      )
    end

    def missing_histogram_note
      first = RailsPulse::Summary.where(summarizable_type: @window.summarizable_type).where.not(histogram: nil).minimum(:period_start)
      from = first ? "pass a since at or after #{first.utc.iso8601}" : "they are stored from the next summary run"
      "Omitted: part of this window was summarized before summaries stored duration histograms, and percentiles " \
        "cannot be combined across periods without them; #{from}."
    end

    def budget_note
      "Omitted: more than #{MAX_RAW_ROWS} durations in this window have not been summarized yet. " \
        "Check that RailsPulse::SummaryJob is running."
    end
  end
end
