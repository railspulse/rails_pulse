module RailsPulse
  # Which requests keep full detail (their request row and operation timeline)
  # under `config.store_full_details = :auto`. Every request is still counted
  # in rollups and summaries; this only decides what can be opened.
  #
  # Each route keeps up to `full_details_per_hour` requests an hour, spread
  # over six ten-minute slots so a burst at :45 still finds room. Within a
  # slot, slow requests can use the whole slot's share and ordinary ones only
  # half of it, so slow examples always have room and a quiet route keeps
  # every request. A request is slow when it is at or over the route's slow
  # line, or when one of its queries is at or over the query slow line, so a
  # slow query can be opened in the request that ran it. Errors, and
  # requests over the critical line, are kept regardless of the slots, up to
  # the same number an hour so an outage cannot flood the writer.
  #
  # Under `route_thresholds = :auto` a route's lines come from its baseline
  # (Thresholds), reloaded from the routes table every REFRESH_INTERVAL; a
  # route without a trusted baseline, and every route under fixed
  # thresholds, uses Thresholds.request_lines. The budget is per process:
  # the counters live in memory and decide on the request thread, before
  # the payload is slimmed, so nothing here touches the database except the
  # reload.
  class DetailCapture
    SLOTS_PER_HOUR = 6
    SLOT_SECONDS = 3600 / SLOTS_PER_HOUR
    REFRESH_INTERVAL = 10.minutes
    # Counters are cleared wholesale past this many routes; a clear only
    # means the next few requests of each route are kept.
    MAX_ROUTES = 5_000

    Counter = Struct.new(:hour, :always_kept, :slot, :slot_kept)

    attr_reader :per_hour

    class << self
      def current
        @mutex.synchronize { @current ||= new(per_hour: RailsPulse.configuration.full_details_per_hour) }
      end

      # Discard the counters and loaded lines. For tests, and after the
      # configuration changes.
      def reset!
        @mutex.synchronize { @current = nil }
      end
    end
    @mutex = Mutex.new

    def initialize(per_hour:)
      @per_hour = per_hour
      @slot_budget = (per_hour.to_f / SLOTS_PER_HOUR).ceil
      @ordinary_budget = (@slot_budget / 2.0).ceil
      @mutex = Mutex.new
      @counters = {}
      @lines = {}.freeze
      @lines_loaded_at = nil
    end

    # route_key is [controller_action, path], the route's identity (decision
    # 0004); controller_action is nil for an unrecognised path. operations
    # are the request's tracked operations, of which only SQL durations are
    # read.
    def keep?(route_key, duration, status, operations: [], now: Time.current)
      slow, critical = slow_and_critical(route_key)
      hour = now.to_i / 3600
      slot = now.to_i / SLOT_SECONDS
      always = status.to_i >= 500 || duration >= critical
      slow_request = !always && (duration >= slow || slow_query?(operations))

      @mutex.synchronize do
        counter = counter_for(route_key)
        if counter.hour != hour
          counter.hour = hour
          counter.always_kept = 0
        end
        if counter.slot != slot
          counter.slot = slot
          counter.slot_kept = 0
        end

        if always
          next false if counter.always_kept >= @per_hour

          counter.always_kept += 1
        else
          next false if counter.slot_kept >= (slow_request ? @slot_budget : @ordinary_budget)

          counter.slot_kept += 1
        end
        true
      end
    end

    # The route's auto lines, or nil when it has no baseline loaded.
    def line_for(route_key)
      @lines[route_key]
    end

    def refresh_due?(now: Time.current)
      @lines_loaded_at.nil? || now - @lines_loaded_at >= REFRESH_INTERVAL
    end

    # Reloads every route's lines when REFRESH_INTERVAL has passed. Called by
    # the writer between batches, and by inline tracking, on a connection the
    # caller holds; raises what the query raises.
    def refresh_lines_if_due(now: Time.current)
      return unless refresh_due?(now: now)

      @lines_loaded_at = now
      @fallback = RailsPulse::Thresholds.request_lines.freeze
      @query_slow = query_slow_line
      unless RailsPulse::Thresholds.auto?(:route) && RailsPulse::BaselineBuilder.columns_available?
        @lines = {}.freeze
        return
      end

      rows = RailsPulse::Route
        .where.not(baseline_p95_duration: nil)
        .where(baseline_periods: RailsPulse::Thresholds::MIN_BASELINE_PERIODS..)
        .where(baseline_sample_count: RailsPulse::Thresholds::MIN_BASELINE_SAMPLES..)
        .pluck(:controller_action, :path, :baseline_p95_duration)
      @lines = rows.to_h do |controller_action, path, p95|
        [ [ controller_action, path ].freeze, RailsPulse::Thresholds.from_p95(:route, p95).freeze ]
      end.freeze
    end

    private

    def slow_and_critical(route_key)
      lines = @lines[route_key] || (@fallback ||= RailsPulse::Thresholds.request_lines.freeze)
      [ lines[:slow], lines[:critical] ]
    end

    def slow_query?(operations)
      line = (@query_slow ||= query_slow_line)
      operations.any? { |op| op[:operation_type] == "sql" && op[:duration].to_f >= line }
    end

    # A query is only fingerprinted into its Query row on the writer, so on
    # the request thread its own baseline is unknown: the slow line is the
    # configured one, or under :auto the fixed default.
    def query_slow_line
      RailsPulse::Thresholds.lines(:query)[:slow]
    end

    # Must be called holding @mutex.
    def counter_for(route_key)
      @counters.clear if @counters.size >= MAX_ROUTES && !@counters.key?(route_key)
      @counters[route_key] ||= Counter.new
    end
  end
end
