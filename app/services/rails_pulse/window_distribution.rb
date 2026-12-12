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
  # The window is read in up to three stretches: daily summaries when it
  # starts before hourly ones are kept (hourly_summary_retention), then
  # hourly summaries, then raw rows from the end of the last summarized
  # hour. Summaries cover whole periods, so the start is widened to the
  # period boundary it falls in, and so is the end where summaries reach
  # it; Result#since and #until report the bounds actually read.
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

    Source = Struct.new(:summarizable_type, :raw, :key, :rollup_type, keyword_init: true)

    def self.routes(range)
      new(Source.new(summarizable_type: "RailsPulse::Route", raw: RailsPulse::Request.all,
                     key: :route_id, rollup_type: "RailsPulse::Route"), range)
    end

    def self.queries(range)
      new(Source.new(summarizable_type: "RailsPulse::Query", raw: RailsPulse::Operation.all,
                     key: :query_id, rollup_type: "RailsPulse::Query"), range)
    end

    def self.jobs(range)
      new(Source.new(summarizable_type: "RailsPulse::Job",
                     raw: RailsPulse::JobRun.where(status: RailsPulse::JobRun::FINAL_STATUSES),
                     key: :job_id, rollup_type: nil), range)
    end

    def initialize(source, range)
      @source = source
      @since = range.begin&.in_time_zone
      @until = (range.end || Time.current).in_time_zone
    end

    # { subject id => Result } for each id, in the order given.
    def call(ids)
      return {} if ids.empty?

      summaries = read_summaries(ids)
      raw_counts = raw_window ? raw_scope(ids).group(@source.key).count : {}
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

    # [period_type, from, to] for each summarized stretch of the window; from
    # is nil for a window with no start.
    def stretches
      @stretches ||= begin
        list = []
        cursor = @since

        if (@since.nil? || @since < RailsPulse.configuration.hourly_summary_retention.ago) && (day_end = summarized_through("day"))
          from = @since && period_start("day", @since)
          to = [ day_end, period_ceiling("day", @until) ].min
          if from.nil? || to > from
            list << [ "day", from, to ]
            cursor = to
          end
        end

        if (hour_end = summarized_through("hour"))
          from = cursor && period_start("hour", cursor)
          to = [ hour_end, period_ceiling("hour", @until) ].min
          if from.nil? || to > from
            list << [ "hour", from, to ]
            cursor = to
          end
        end

        list
      end
    end

    # [from, to] of the stretch not summarized yet, read from raw rows; nil
    # when summaries reach the end of the window. from is nil for a window
    # with no start and no summaries.
    def raw_window
      return @raw_window if defined?(@raw_window)

      @raw_window =
        if stretches.empty?
          [ @since, @until ]
        elsif stretches.last.last < @until
          [ stretches.last.last, @until ]
        end
    end

    def read_summaries(ids)
      stretches.each_with_object({}) do |(period_type, from, to), by_id|
        rows = RailsPulse::Summary
          .where(summarizable_type: @source.summarizable_type, summarizable_id: ids, period_type: period_type)
          .where(count: 1..)
          .where(period_start: from...to)

        rows.pluck(:summarizable_id, :histogram, :total_duration, :min_duration, :max_duration)
          .each { |id, json, total, min, max| add_part(by_id, id, json, total, min, max) }
      end
    end

    def raw_scope(ids)
      from, to = raw_window
      @source.raw.where(@source.key => ids).where.not(duration: nil).where(occurred_at: from..to)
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
      return {} if ids.empty? || raw_window.nil?

      raw_scope(ids)
        .order(@source.key, :duration)
        .pluck(@source.key, :duration)
        .each_with_object({}) { |(id, duration), by_id| (by_id[id] ||= []) << duration.to_f }
    end

    # Folded traffic in the raw stretch. Rollups are hourly, so the hour the
    # stretch starts in is read whole.
    def read_rollups(ids)
      return {} if ids.empty? || raw_window.nil? || @source.rollup_type.nil? || !RailsPulse::Rollup.table_available?

      from, to = raw_window
      rollups = RailsPulse::Rollup.where(rollupable_type: @source.rollup_type, rollupable_id: ids, period_start: ...to)
      rollups = rollups.where(period_start: period_start("hour", from)..) if from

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
        since: window_since,
        until: window_until,
        basis: histogram.empty? ? "exact" : "approximate"
      )
    end

    def window_since
      first = stretches.first
      first ? first[1] : @since
    end

    def window_until
      [ stretches.last&.last, @until ].compact.max
    end

    # The end of the newest period SummaryJob has written. The overall
    # request row is written every period, traffic or not, so it marks how
    # far summaries reach; the subject kind's own newest row is taken too,
    # as the jobs endpoint does, in case it is the later of the two.
    def summarized_through(period_type)
      latest = [
        RailsPulse::Summary.overall_requests.for_period_type(period_type).maximum(:period_start),
        RailsPulse::Summary.where(summarizable_type: @source.summarizable_type).for_period_type(period_type).maximum(:period_start)
      ].compact.max
      latest && next_period(period_type, latest.in_time_zone)
    end

    def period_start(period_type, time)
      RailsPulse::Summary.normalize_period_start(period_type, time.in_time_zone)
    end

    # The start of the period after the one `time` falls in, or `time`
    # itself when it is already on a boundary.
    def period_ceiling(period_type, time)
      start = period_start(period_type, time)
      start == time ? start : next_period(period_type, start)
    end

    # Calendar arithmetic in the application's zone, so a day is a day
    # across a DST change.
    def next_period(period_type, start)
      period_type == "hour" ? start + 1.hour : start + 1.day
    end

    def missing_histogram_note
      first = RailsPulse::Summary.where(summarizable_type: @source.summarizable_type).where.not(histogram: nil).minimum(:period_start)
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
