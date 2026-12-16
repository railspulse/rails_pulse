module RailsPulse
  # Where the figures for an arbitrary window come from: which summary rows,
  # raw rows and rollups together hold every route, query or job run in it
  # exactly once. WindowTotals and WindowDistribution both read through it,
  # so a subject's counts and its percentiles describe the same traffic.
  #
  # The window is read in up to three stretches: daily summaries when it
  # starts before the hourly ones held (hourly_summary_retention), then
  # hourly summaries, then raw rows from the end of the last summarized
  # hour, with the rollups of any of those that detail capture folded
  # (decision 0022). Summaries cover whole periods, so the start is widened
  # to the period boundary it falls in, and so is the end where summaries
  # reach it; #since and #until are the bounds actually read.
  class SummarizedWindow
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

    delegate :summarizable_type, :key, to: :@source

    def initialize(source, range)
      @source = source
      @since = range.begin&.in_time_zone
      @until = (range.end || Time.current).in_time_zone
    end

    # The start of the first period read; nil for a window with no start.
    def since
      first = stretches.first
      first ? first[1] : @since
    end

    def until
      [ stretches.last&.last, @until ].compact.max
    end

    # One relation per summarized stretch. `ids` is an array of subject ids
    # or a relation selecting them.
    def summaries(ids)
      stretches.map do |period_type, from, to|
        RailsPulse::Summary
          .where(summarizable_type: summarizable_type, summarizable_id: ids, period_type: period_type)
          .where(count: 1..)
          .where(period_start: from...to)
      end
    end

    # The raw rows not summarized yet; nil when summaries reach the end of
    # the window.
    def raw_rows(ids)
      return if raw_window.nil?

      from, to = raw_window
      @source.raw.where(key => ids).where.not(duration: nil).where(occurred_at: from..to)
    end

    # The traffic detail capture folded out of those raw rows; nil when there
    # can be none. Rollups are hourly, so the hour the raw stretch starts in
    # is read whole.
    def rollups(ids)
      return if raw_window.nil? || @source.rollup_type.nil? || !RailsPulse::Rollup.table_available?

      from, to = raw_window
      rollups = RailsPulse::Rollup.where(rollupable_type: @source.rollup_type, rollupable_id: ids, period_start: ...to)
      from ? rollups.where(period_start: period_start("hour", from)..) : rollups
    end

    private

    # [period_type, from, to] for each summarized stretch of the window; from
    # is nil for a window with no start.
    def stretches
      @stretches ||= begin
        list = []
        cursor = @since

        if !hourly_reaches_start? && (day_end = summarized_through("day"))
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

    # Hourly rows past their retention are still there until cleanup runs.
    # Using them while they last keeps "the last 7 days", which starts a
    # moment past the default retention, from being widened to a whole day.
    def hourly_reaches_start?
      return false if @since.nil?
      return true if @since >= RailsPulse.configuration.hourly_summary_retention.ago

      oldest = RailsPulse::Summary.overall_requests.for_period_type("hour").minimum(:period_start)
      oldest.present? && oldest <= period_start("hour", @since)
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

    # The end of the newest period SummaryJob has written. The overall
    # request row is written every period, traffic or not, so it marks how
    # far summaries reach; the subject kind's own newest row is taken too,
    # as the jobs endpoint does, in case it is the later of the two.
    def summarized_through(period_type)
      latest = [
        RailsPulse::Summary.overall_requests.for_period_type(period_type).maximum(:period_start),
        RailsPulse::Summary.where(summarizable_type: summarizable_type).for_period_type(period_type).maximum(:period_start)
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
  end
end
