require "test_helper"

module RailsPulse
  class WindowTotalsTest < ActiveSupport::TestCase
    fixtures :rails_pulse_routes, :rails_pulse_queries

    HOUR = Time.utc(2026, 3, 2, 10)

    setup do
      RailsPulse::Operation.delete_all
      RailsPulse::Request.delete_all
      RailsPulse::Summary.delete_all
      RailsPulse::Rollup.delete_all
      @route = rails_pulse_routes(:api_users)
      @other_route = rails_pulse_routes(:api_posts)
      @query = rails_pulse_queries(:simple_query)
      @sequence = 0
      travel_to HOUR + 2.hours + 30.minutes
    end

    teardown do
      travel_back
    end

    # Calculation Tests

    test "summarized hours and the raw rows after them are added together" do
      insert_requests(@route, [ 100.0, 300.0 ], at: HOUR + 5.minutes)
      insert_requests(@route, [ 800.0 ], at: HOUR + 5.minutes, status: 500)
      summarize_hours(HOUR, HOUR + 1.hour)
      insert_requests(@route, [ 400.0 ], at: HOUR + 2.hours + 5.minutes, status: 500)

      total = route_total(HOUR..Time.current)

      assert_equal 4, total.count
      assert_in_delta 1600.0, total.duration
      assert_in_delta 400.0, total.avg
      assert_in_delta 800.0, total.max
      assert_equal 2, total.errors
    end

    test "summarized hours are counted after their raw requests are gone" do
      insert_requests(@route, [ 100.0, 300.0 ], at: HOUR + 5.minutes)
      summarize_hours(HOUR)
      RailsPulse::Request.delete_all

      assert_equal 2, route_total(HOUR...(HOUR + 1.hour)).count
    end

    # Detail capture stores a sample that favours slow requests, so counting
    # stored rows alone would report a busy fast route as a quiet slow one.
    test "folded requests are counted whether or not their hour is summarized" do
      insert_requests(@route, [ 2000.0 ], at: HOUR + 5.minutes)
      insert_rollup(@route, [ 10.0 ] * 99, hour: HOUR, error_count: 3)
      summarize_hours(HOUR, HOUR + 1.hour)
      insert_requests(@route, [ 2000.0 ], at: HOUR + 2.hours + 5.minutes)
      insert_rollup(@route, [ 10.0 ] * 99, hour: HOUR + 2.hours, error_count: 3)

      total = route_total(HOUR..Time.current)

      assert_equal 200, total.count
      assert_in_delta 5980.0, total.duration
      assert_in_delta 2000.0, total.max
      assert_equal 6, total.errors
    end

    test "queries count their operations and report no errors" do
      request = insert_requests(@route, [ 100.0 ], at: HOUR + 5.minutes).first
      insert_operations(request, @query, [ 10.0, 20.0 ], at: HOUR + 5.minutes)
      summarize_hours(HOUR, HOUR + 1.hour)
      insert_operations(request, @query, [ 60.0 ], at: HOUR + 2.hours + 5.minutes)

      total = WindowTotals.queries(HOUR..Time.current).call.sole

      assert_equal [ @query.id, 3, 0 ], [ total.id, total.count, total.errors ]
      assert_in_delta 90.0, total.duration
      assert_in_delta 60.0, total.max
    end

    test "the totals count the same traffic as the distribution" do
      insert_requests(@route, [ 100.0, 200.0 ], at: HOUR + 5.minutes)
      summarize_hours(HOUR, HOUR + 1.hour)
      insert_requests(@route, [ 300.0 ], at: HOUR + 2.hours + 5.minutes)
      insert_rollup(@route, [ 10.0 ] * 7, hour: HOUR + 2.hours)
      range = (HOUR + 30.minutes)..Time.current

      totals = WindowTotals.routes(range)
      distribution = WindowDistribution.routes(range).call([ @route.id ]).fetch(@route.id)

      assert_equal distribution.count, totals.call.sole.count
      assert_equal [ distribution.since, distribution.until ], [ totals.since, totals.until ]
    end

    test "a window past hourly retention reads daily summaries" do
      day = HOUR.in_time_zone.beginning_of_day - 3.days
      travel_to(day + 1.day + 1.hour) do
        insert_requests(@route, [ 100.0 ] * 10, at: day + 2.hours)
        SummaryService.new("day", day).perform
      end
      RailsPulse::Summary.for_period_type("hour").delete_all

      totals = with_configuration(hourly_summary_retention: 1.day) do
        window = WindowTotals.routes((day + 3.hours)...(day + 1.day))
        [ window.since, window.call.sole.count ]
      end

      assert_equal [ day, 10 ], totals
    end

    # "Last 7 days" starts a moment past the default hourly retention.
    test "a window past hourly retention reads hourly summaries while cleanup has left them" do
      day = HOUR.in_time_zone.beginning_of_day - 3.days
      travel_to(day + 1.day + 1.hour) do
        insert_requests(@route, [ 100.0 ] * 10, at: day + 2.hours)
        insert_requests(@route, [ 100.0 ] * 4, at: day + 9.hours)
        SummaryService.new("day", day).perform
      end

      totals = with_configuration(hourly_summary_retention: 1.day) do
        window = WindowTotals.routes((day + 9.hours + 5.minutes)...(day + 1.day))
        [ window.since, window.call.sole.count ]
      end

      assert_equal [ day + 9.hours, 4 ], totals
    end

    # Edge Cases

    test "only the subjects asked for are totalled" do
      insert_requests(@route, [ 100.0 ], at: HOUR + 5.minutes)
      insert_requests(@other_route, [ 100.0 ], at: HOUR + 5.minutes)
      summarize_hours(HOUR, HOUR + 1.hour)
      insert_requests(@other_route, [ 100.0 ], at: HOUR + 2.hours + 5.minutes)
      insert_rollup(@other_route, [ 10.0 ], hour: HOUR + 2.hours)

      totals = WindowTotals.routes(HOUR..Time.current, subjects: Route.where(id: @route.id)).call

      assert_equal [ @route.id ], totals.map(&:id)
    end

    test "with no summaries at all the window is read from raw rows" do
      insert_requests(@route, [ 100.0 ], at: HOUR + 5.minutes)

      totals = WindowTotals.routes((HOUR + 1.minute)..Time.current)

      assert_equal 1, totals.call.sole.count
      assert_equal HOUR + 1.minute, totals.since
    end

    test "a window with no start reads everything" do
      insert_requests(@route, [ 100.0 ], at: HOUR + 5.minutes)
      summarize_hours(HOUR)

      totals = WindowTotals.routes(..Time.current)

      assert_equal 1, totals.call.sole.count
      assert_nil totals.since
    end

    test "nothing in the window gives no totals" do
      assert_empty WindowTotals.routes(HOUR..Time.current).call
    end

    private

    def route_total(range)
      WindowTotals.routes(range).call.sole
    end

    def summarize_hours(*hours)
      hours.each { |hour| SummaryService.new("hour", hour).perform }
    end

    def insert_requests(route, durations, at:, status: 200)
      durations.map do |duration|
        @sequence += 1
        RailsPulse::Request.create!(route: route, duration: duration, status: status, is_error: status >= 500,
                                    request_uuid: "totals-#{@sequence}", occurred_at: at)
      end
    end

    def insert_operations(request, query, durations, at:)
      RailsPulse::Operation.insert_all!(durations.map do |duration|
        { request_id: request.id, query_id: query.id, operation_type: "sql", label: query.normalized_sql,
          duration: duration, occurred_at: at, start_time: 0.0, created_at: at, updated_at: at }
      end)
    end

    def insert_rollup(subject, durations, hour:, error_count: 0)
      @sequence += 1
      RailsPulse::Rollup.create!(
        rollupable: subject, period_start: hour, writer_id: "host:1:#{@sequence}", error_count: error_count,
        count: durations.size, sum_duration: durations.sum, min_duration: durations.min, max_duration: durations.max,
        histogram: DurationHistogram.of(durations).dump
      )
    end
  end
end
