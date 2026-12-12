require "test_helper"

module RailsPulse
  class WindowDistributionTest < ActiveSupport::TestCase
    fixtures :rails_pulse_routes, :rails_pulse_queries, :rails_pulse_jobs

    HOUR = Time.utc(2026, 3, 2, 10)

    setup do
      RailsPulse::Operation.delete_all
      RailsPulse::Request.delete_all
      RailsPulse::JobRun.delete_all
      RailsPulse::Summary.delete_all
      RailsPulse::Rollup.delete_all
      @route = rails_pulse_routes(:api_users)
      @other_route = rails_pulse_routes(:api_posts)
      @sequence = 0
      travel_to HOUR + 2.hours + 30.minutes
    end

    teardown do
      travel_back
    end

    # Calculation Tests

    # The case that raised the issue: a page of the newest requests reports
    # 100ms while the window's own p95 is 3,000ms.
    test "older slow requests count as much as newer fast ones across summarized hours" do
      insert_requests(@route, [ 3000.0 ] * 100, at: HOUR + 5.minutes)
      insert_requests(@route, [ 100.0 ] * 500, at: HOUR + 1.hour + 5.minutes)
      summarize_hours(HOUR, HOUR + 1.hour)

      result = route_distribution(HOUR...(HOUR + 2.hours)).fetch(@route.id)

      assert_in_delta 3000.0, result.p95, 3000.0 * 0.05
      assert_in_delta 100.0, result.p50, 100.0 * 0.05
      assert_equal 600, result.count
      assert_equal "approximate", result.basis
    end

    # Summaries keep the distribution after cleanup has deleted the requests
    # it was built from, which is what lets a window reach back weeks.
    test "summarized hours are answered after their raw requests are gone" do
      insert_requests(@route, [ 100.0, 200.0, 300.0, 400.0, 500.0 ], at: HOUR + 5.minutes)
      summarize_hours(HOUR)
      RailsPulse::Request.delete_all

      result = route_distribution(HOUR...(HOUR + 1.hour)).fetch(@route.id)

      assert_in_delta 300.0, result.p50, 300.0 * 0.05
      assert_in_delta 480.0, result.p95, 480.0 * 0.05
      assert_equal 5, result.count
    end

    test "the mean, minimum and maximum are exact" do
      insert_requests(@route, [ 100.0, 200.0, 600.0 ], at: HOUR + 5.minutes)
      summarize_hours(HOUR)
      insert_requests(@route, [ 1100.0 ], at: HOUR + 2.hours + 5.minutes)

      result = route_distribution(HOUR..Time.current).fetch(@route.id)

      assert_in_delta 500.0, result.avg
      assert_in_delta 100.0, result.min
      assert_in_delta 1100.0, result.max
    end

    test "requests not summarized yet are read from raw rows, exactly" do
      insert_requests(@route, [ 100.0, 200.0, 300.0, 400.0, 500.0 ], at: HOUR + 2.hours + 5.minutes)

      result = route_distribution((HOUR + 2.hours)..Time.current).fetch(@route.id)

      assert_in_delta 300.0, result.p50
      assert_in_delta 480.0, result.p95
      assert_equal "exact", result.basis
    end

    test "summarized hours and raw rows after them are read together" do
      insert_requests(@route, [ 100.0 ] * 10, at: HOUR + 5.minutes)
      summarize_hours(HOUR, HOUR + 1.hour)
      insert_requests(@route, [ 900.0 ] * 10, at: HOUR + 2.hours + 5.minutes)

      result = route_distribution(HOUR..Time.current).fetch(@route.id)

      assert_equal 20, result.count
      assert_in_delta 900.0, result.p99, 900.0 * 0.05
    end

    # Detail capture folds requests into rollups instead of keeping them; a
    # summarized hour already holds them, but an hour not summarized yet only
    # has them in its rollups.
    test "folded requests not summarized yet are read from rollups" do
      insert_requests(@route, [ 2000.0 ] * 5, at: HOUR + 2.hours + 5.minutes)
      insert_rollup(@route, [ 50.0 ] * 95, hour: HOUR + 2.hours)

      result = route_distribution((HOUR + 2.hours)..Time.current).fetch(@route.id)

      assert_equal 100, result.count
      assert_equal "approximate", result.basis
      assert_in_delta 50.0, result.p50, 50.0 * 0.05
      assert_operator result.p99, :>=, 2000.0 * 0.95
    end

    test "summaries outside the window are left out" do
      insert_requests(@route, [ 100.0 ] * 5, at: HOUR + 5.minutes)
      insert_requests(@route, [ 9000.0 ] * 5, at: HOUR + 1.hour + 5.minutes)
      summarize_hours(HOUR, HOUR + 1.hour)

      result = route_distribution(HOUR...(HOUR + 1.hour)).fetch(@route.id)

      assert_in_delta 100.0, result.p99
      assert_equal 5, result.count
    end

    test "each route gets its own figures" do
      insert_requests(@route, [ 100.0 ] * 5, at: HOUR + 5.minutes)
      insert_requests(@other_route, [ 700.0 ] * 5, at: HOUR + 5.minutes)
      summarize_hours(HOUR)

      results = WindowDistribution.routes(HOUR...(HOUR + 1.hour)).call([ @route.id, @other_route.id ])

      assert_in_delta 100.0, results[@route.id].p95
      assert_in_delta 700.0, results[@other_route.id].p95
    end

    # Hourly summaries are pruned at hourly_summary_retention; past it the
    # window is read from daily rows.
    test "a window older than hourly retention is read from daily summaries" do
      day = HOUR.in_time_zone.beginning_of_day - 3.days
      travel_to(day + 1.day + 1.hour) do
        insert_requests(@route, [ 100.0 ] * 10, at: day + 2.hours)
        insert_requests(@route, [ 800.0 ] * 10, at: day + 9.hours)
        SummaryService.new("day", day).perform
      end
      RailsPulse::Summary.for_period_type("hour").where(period_start: ...(day + 1.day)).delete_all
      RailsPulse::Request.delete_all

      result = with_hourly_retention(1.day) { route_distribution((day + 3.hours)...(day + 1.day)).fetch(@route.id) }

      assert_equal 20, result.count
      assert_equal day, result.since
    end

    test "jobs read their summaries and unsummarized runs" do
      job = rails_pulse_jobs(:report_job)
      [ 100.0, 200.0, 300.0 ].each_with_index { |duration, i| insert_job_run(job, duration, at: HOUR + i.minutes) }
      summarize_hours(HOUR)
      insert_job_run(job, 400.0, at: HOUR + 2.hours + 1.minute)
      insert_job_run(job, 9000.0, at: HOUR + 2.hours + 2.minutes, status: "running")

      result = WindowDistribution.jobs(HOUR...Time.current).call([ job.id ]).fetch(job.id)

      assert_equal 4, result.count
      assert_in_delta 250.0, result.avg
      assert_in_delta 400.0, result.max
    end

    test "queries read their summaries" do
      query = rails_pulse_queries(:simple_query)
      request = insert_requests(@route, [ 100.0 ], at: HOUR + 5.minutes).first
      insert_operations(request, query, [ 10.0, 20.0, 30.0 ], at: HOUR + 5.minutes)
      summarize_hours(HOUR)

      result = WindowDistribution.queries(HOUR...(HOUR + 1.hour)).call([ query.id ]).fetch(query.id)

      assert_equal 3, result.count
      assert_in_delta 20.0, result.p50, 20.0 * 0.05
    end

    # Window Tests

    test "the start is widened to the summary period it falls in, and reported" do
      insert_requests(@route, [ 100.0 ] * 5, at: HOUR + 5.minutes)
      summarize_hours(HOUR)

      result = route_distribution((HOUR + 30.minutes)...(HOUR + 1.hour)).fetch(@route.id)

      assert_equal HOUR, result.since
      assert_equal 5, result.count
    end

    test "an unsummarized window keeps its exact start" do
      start = HOUR + 2.hours + 10.minutes
      insert_requests(@route, [ 100.0 ], at: HOUR + 2.hours + 5.minutes)

      result = route_distribution(start..Time.current).fetch(@route.id)

      assert_equal start, result.since
      assert_equal 0, result.count
    end

    # Edge Cases

    # Hours summarized before summaries stored histograms have none to merge.
    test "a window reaching a summary with no histogram is withheld with the first time that has one" do
      insert_requests(@route, [ 100.0 ] * 5, at: HOUR + 5.minutes)
      insert_requests(@route, [ 100.0 ] * 5, at: HOUR + 1.hour + 5.minutes)
      summarize_hours(HOUR, HOUR + 1.hour)
      RailsPulse::Summary.where(period_start: HOUR).update_all(histogram: nil)

      result = route_distribution(HOUR...(HOUR + 2.hours)).fetch(@route.id)

      assert_nil result.p95
      assert_includes result.note, "before summaries stored duration histograms"
      assert_includes result.note, (HOUR + 1.hour).iso8601
    end

    test "a window after the last summary without a histogram is answered" do
      insert_requests(@route, [ 100.0 ] * 5, at: HOUR + 5.minutes)
      insert_requests(@route, [ 100.0 ] * 5, at: HOUR + 1.hour + 5.minutes)
      summarize_hours(HOUR, HOUR + 1.hour)
      RailsPulse::Summary.where(period_start: HOUR).update_all(histogram: nil)

      result = route_distribution((HOUR + 1.hour)...(HOUR + 2.hours)).fetch(@route.id)

      assert_nil result.note
      assert_equal 5, result.count
    end

    test "subjects whose unsummarized rows would pass the budget are withheld, in the order given" do
      insert_requests(@route, [ 100.0 ] * 3, at: HOUR + 2.hours + 5.minutes)
      insert_requests(@other_route, [ 700.0 ] * 3, at: HOUR + 2.hours + 5.minutes)

      results = with_max_raw_rows(4) do
        WindowDistribution.routes((HOUR + 2.hours)..Time.current).call([ @route.id, @other_route.id ])
      end

      assert_in_delta 100.0, results[@route.id].p95
      assert_nil results[@other_route.id].p95
      assert_includes results[@other_route.id].note, "SummaryJob"
    end

    test "a single duration is every percentile, exactly" do
      insert_requests(@route, [ 250.0 ], at: HOUR + 5.minutes)
      summarize_hours(HOUR)

      result = route_distribution(HOUR...(HOUR + 1.hour)).fetch(@route.id)

      assert_in_delta 250.0, result.p50
      assert_in_delta 250.0, result.p99
    end

    test "a subject with nothing in the window gets nil figures and a count of zero" do
      result = route_distribution(HOUR...(HOUR + 1.hour)).fetch(@route.id)

      assert_nil result.p95
      assert_nil result.avg
      assert_equal 0, result.count
    end

    test "no subjects returns no results" do
      assert_empty WindowDistribution.routes(HOUR...(HOUR + 1.hour)).call([])
    end

    test "a window with no start reads every summary" do
      insert_requests(@route, [ 100.0 ] * 5, at: HOUR + 5.minutes)
      summarize_hours(HOUR)

      result = route_distribution(..Time.current).fetch(@route.id)

      assert_equal 5, result.count
    end

    private

    def route_distribution(range)
      WindowDistribution.routes(range).call([ @route.id ])
    end

    def summarize_hours(*hours)
      hours.each { |hour| SummaryService.new("hour", hour).perform }
    end

    def with_max_raw_rows(value)
      original = WindowDistribution::MAX_RAW_ROWS
      WindowDistribution.send(:remove_const, :MAX_RAW_ROWS)
      WindowDistribution.const_set(:MAX_RAW_ROWS, value)
      yield
    ensure
      WindowDistribution.send(:remove_const, :MAX_RAW_ROWS)
      WindowDistribution.const_set(:MAX_RAW_ROWS, original)
    end

    def with_hourly_retention(value)
      original = RailsPulse.configuration.hourly_summary_retention
      RailsPulse.configuration.hourly_summary_retention = value
      yield
    ensure
      RailsPulse.configuration.hourly_summary_retention = original
    end

    def insert_requests(route, durations, at:)
      durations.map do |duration|
        @sequence += 1
        RailsPulse::Request.create!(route: route, duration: duration, status: 200, is_error: false,
                                    request_uuid: "window-#{@sequence}", occurred_at: at)
      end
    end

    def insert_operations(request, query, durations, at:)
      RailsPulse::Operation.insert_all!(durations.map do |duration|
        { request_id: request.id, query_id: query.id, operation_type: "sql", label: query.normalized_sql,
          duration: duration, occurred_at: at, start_time: 0.0, created_at: at, updated_at: at }
      end)
    end

    def insert_job_run(job, duration, at:, status: "success")
      @sequence += 1
      RailsPulse::JobRun.create!(job: job, run_id: "window-run-#{@sequence}", status: status, duration: duration,
                                 attempts: 1, adapter: "active_job", occurred_at: at)
    end

    def insert_rollup(subject, durations, hour:)
      @sequence += 1
      RailsPulse::Rollup.create!(
        rollupable: subject, period_start: hour, writer_id: "host:1:#{@sequence}",
        count: durations.size, sum_duration: durations.sum, min_duration: durations.min, max_duration: durations.max,
        histogram: DurationHistogram.of(durations).dump
      )
    end
  end
end
