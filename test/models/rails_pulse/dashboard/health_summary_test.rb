require "test_helper"

module RailsPulse
  module Dashboard
    class HealthSummaryTest < ActiveSupport::TestCase
      include HeartbeatFixtureHelpers

      fixtures :rails_pulse_routes, :rails_pulse_queries, :rails_pulse_jobs, :rails_pulse_events

      def setup
        RailsPulse::Summary.delete_all
        RailsPulse::Job.update_all(runs_count: 0, failures_count: 0, p95_duration: nil)
        @now = Time.current
        travel_to @now
      end

      def teardown
        travel_back
      end

      # Structure Tests

      # Automatic Thresholds

      test "under auto route counts use each route's own lines" do
        routes = %i[api_users api_posts api_test].map { |name| rails_pulse_routes(name) }
        routes.each { |route| route.update_columns(baseline_p95_duration: 100.0, baseline_periods: 5, baseline_sample_count: 500) }
        [ 150.0, 250.0, 410.0 ].zip(routes).each do |p95, route|
          period_start = 2.days.ago.beginning_of_day
          RailsPulse::Summary.create!(summarizable: route, period_type: "day", period_start: period_start,
                                      period_end: period_start.end_of_day, count: 100, error_count: 0, p95_duration: p95)
        end

        counts = with_configuration(route_thresholds: :auto) { RailsPulse::Dashboard::HealthSummary.new.to_health_data[:routes] }

        assert_equal({ healthy: 1, slow: 1, critical: 1 }, counts)
      end

      # Tracking Tests

      test "tracking counts writers as writing, backlogged or dropping" do
        travel_to_heartbeat_fixtures
        # web-1 is live with 12 of 1000 queued and no drops; web-2 dropped 7 in the hour.
        rails_pulse_events(:web_two_latest).update!(value: 7)

        assert_equal({ healthy: 1, slow: 0, critical: 1 }, RailsPulse::Dashboard::HealthSummary.new.to_health_data[:tracking])
      end

      test "tracking counts a writer whose queue is at least half full as backlogged" do
        travel_to_heartbeat_fixtures
        heartbeat = rails_pulse_events(:web_one_latest)
        heartbeat.update!(metadata: heartbeat.metadata_hash.merge("queue_depth" => 500).to_json)

        assert_equal({ healthy: 1, slow: 1, critical: 0 }, RailsPulse::Dashboard::HealthSummary.new.to_health_data[:tracking])
      end

      test "tracking still counts a writer that dropped and then went away" do
        travel_to_heartbeat_fixtures
        RailsPulse::Event.where(subject: "web-2:202").update_all(value: 7, occurred_at: 10.minutes.ago)

        assert_equal({ healthy: 1, slow: 0, critical: 1 }, RailsPulse::Dashboard::HealthSummary.new.to_health_data[:tracking])
      end

      test "tracking is nil until any writer has reported" do
        RailsPulse::Event.delete_all

        assert_nil RailsPulse::Dashboard::HealthSummary.new.to_health_data[:tracking]
      end

      test "returns hash with routes, queries, jobs, and storage keys" do
        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_kind_of Hash, result
        assert_includes result.keys, :routes
        assert_includes result.keys, :queries
        assert_includes result.keys, :jobs
        assert_includes result.keys, :storage
      end

      test "routes and queries values have healthy, slow, and critical keys" do
        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        [ :routes, :queries ].each do |category|
          assert_includes result[category].keys, :healthy
          assert_includes result[category].keys, :slow
          assert_includes result[category].keys, :critical
        end
      end

      test "jobs is nil when track_jobs is disabled" do
        saved = RailsPulse.configuration.track_jobs
        RailsPulse.configuration.track_jobs = false

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_nil result[:jobs]
      ensure
        RailsPulse.configuration.track_jobs = saved
      end

      test "jobs has healthy, slow, and critical keys when track_jobs is enabled" do
        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_includes result[:jobs].keys, :healthy
        assert_includes result[:jobs].keys, :slow
        assert_includes result[:jobs].keys, :critical
      end

      # Edge Cases — No Data

      test "returns all zeros when no summaries exist" do
        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 0, result[:routes][:healthy]
        assert_equal 0, result[:routes][:slow]
        assert_equal 0, result[:routes][:critical]
        assert_equal 0, result[:queries][:healthy]
        assert_equal 0, result[:queries][:slow]
        assert_equal 0, result[:queries][:critical]
      end

      test "returns all zeros for jobs when no jobs have runs" do
        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 0, result[:jobs][:healthy]
        assert_equal 0, result[:jobs][:slow]
        assert_equal 0, result[:jobs][:critical]
      end

      # Route Tier Assignment

      test "route with p95 below slow threshold and low error rate is healthy" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 2, p95: 300.0)

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 1, result[:routes][:healthy]
        assert_equal 0, result[:routes][:slow]
        assert_equal 0, result[:routes][:critical]
      end

      test "route with p95 >= slow threshold is slow" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 0, p95: 800.0)

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 0, result[:routes][:healthy]
        assert_equal 1, result[:routes][:slow]
        assert_equal 0, result[:routes][:critical]
      end

      test "route with p95 >= critical threshold is critical" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 0, p95: 3000.0)

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 0, result[:routes][:healthy]
        assert_equal 0, result[:routes][:slow]
        assert_equal 1, result[:routes][:critical]
      end

      test "route with error rate >= 10% is critical" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 10, p95: 200.0)

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 0, result[:routes][:healthy]
        assert_equal 0, result[:routes][:slow]
        assert_equal 1, result[:routes][:critical]
      end

      test "route with error rate >= 5% and < 10% is slow" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 7, p95: 200.0)

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 0, result[:routes][:healthy]
        assert_equal 1, result[:routes][:slow]
        assert_equal 0, result[:routes][:critical]
      end

      test "route with exactly 5% error rate is slow" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 5, p95: 200.0)

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 1, result[:routes][:slow]
        assert_equal 0, result[:routes][:critical]
      end

      test "route with exactly 10% error rate is critical" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 10, p95: 200.0)

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 1, result[:routes][:critical]
      end

      test "multiple routes are tallied independently" do
        create_route_summary(route: rails_pulse_routes(:api_users),  count: 100, errors: 0,  p95: 200.0)   # healthy
        create_route_summary(route: rails_pulse_routes(:api_posts),  count: 100, errors: 6,  p95: 200.0)   # slow
        create_route_summary(route: rails_pulse_routes(:api_test),   count: 100, errors: 12, p95: 200.0)   # critical
        create_route_summary(route: rails_pulse_routes(:api_other),  count: 100, errors: 0,  p95: 200.0)   # healthy
        create_route_summary(route: rails_pulse_routes(:api_cleanup), count: 100, errors: 0, p95: 3500.0)  # critical

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 2, result[:routes][:healthy]
        assert_equal 1, result[:routes][:slow]
        assert_equal 2, result[:routes][:critical]
      end

      # Edge Case — All Healthy Routes

      test "all healthy routes returns all in healthy bucket" do
        routes = [ :api_users, :api_posts, :api_test ]
        routes.each { |r| create_route_summary(route: rails_pulse_routes(r), count: 100, errors: 1, p95: 200.0) }

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 3, result[:routes][:healthy]
        assert_equal 0, result[:routes][:slow]
        assert_equal 0, result[:routes][:critical]
      end

      # Edge Case — All Critical Routes

      test "all critical routes returns all in critical bucket" do
        routes = [ :api_users, :api_posts, :api_test ]
        routes.each { |r| create_route_summary(route: rails_pulse_routes(r), count: 100, errors: 15, p95: 200.0) }

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 0, result[:routes][:healthy]
        assert_equal 0, result[:routes][:slow]
        assert_equal 3, result[:routes][:critical]
      end

      # Query Tier Assignment

      test "query with p95 below slow threshold is healthy" do
        query = rails_pulse_queries(:simple_query)
        create_query_summary(query: query, count: 100, p95: 50.0)

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 1, result[:queries][:healthy]
        assert_equal 0, result[:queries][:slow]
        assert_equal 0, result[:queries][:critical]
      end

      test "query with p95 >= slow threshold is slow" do
        query = rails_pulse_queries(:simple_query)
        create_query_summary(query: query, count: 100, p95: 200.0)

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 0, result[:queries][:healthy]
        assert_equal 1, result[:queries][:slow]
        assert_equal 0, result[:queries][:critical]
      end

      test "query with p95 >= critical threshold is critical" do
        query = rails_pulse_queries(:simple_query)
        create_query_summary(query: query, count: 100, p95: 1000.0)

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 0, result[:queries][:healthy]
        assert_equal 0, result[:queries][:slow]
        assert_equal 1, result[:queries][:critical]
      end

      test "multiple queries are tallied independently" do
        create_query_summary(query: rails_pulse_queries(:simple_query),  count: 100, p95: 50.0)    # healthy
        create_query_summary(query: rails_pulse_queries(:complex_query), count: 100, p95: 200.0)   # slow
        create_query_summary(query: rails_pulse_queries(:analyzed_query), count: 100, p95: 1500.0) # critical

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 1, result[:queries][:healthy]
        assert_equal 1, result[:queries][:slow]
        assert_equal 1, result[:queries][:critical]
      end

      # Edge Case — All Healthy Queries

      test "all healthy queries returns all in healthy bucket" do
        queries = [ :simple_query, :complex_query ]
        queries.each { |q| create_query_summary(query: rails_pulse_queries(q), count: 100, p95: 30.0) }

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 2, result[:queries][:healthy]
        assert_equal 0, result[:queries][:slow]
        assert_equal 0, result[:queries][:critical]
      end

      # Edge Case — All Critical Queries

      test "all critical queries returns all in critical bucket" do
        queries = [ :simple_query, :complex_query ]
        queries.each { |q| create_query_summary(query: rails_pulse_queries(q), count: 100, p95: 2000.0) }

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 0, result[:queries][:healthy]
        assert_equal 0, result[:queries][:slow]
        assert_equal 2, result[:queries][:critical]
      end

      # Job Tier Assignment

      test "job below failure rate and p95 thresholds is healthy" do
        create_job_summary(job: create_job("HealthyJob"), count: 100, errors: 2, p95: 1000.0)

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 1, result[:jobs][:healthy]
        assert_equal 0, result[:jobs][:slow]
        assert_equal 0, result[:jobs][:critical]
      end

      test "job with failure rate >= 5% and < 10% is slow" do
        create_job_summary(job: create_job("SlowJob"), count: 100, errors: 7, p95: 1000.0)

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 1, result[:jobs][:slow]
        assert_equal 0, result[:jobs][:critical]
      end

      test "job with failure rate >= 10% is critical" do
        create_job_summary(job: create_job("CriticalJob"), count: 100, errors: 10, p95: 1000.0)

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 1, result[:jobs][:critical]
        assert_equal 0, result[:jobs][:slow]
      end

      test "job with p95 >= slow threshold is slow" do
        create_job_summary(job: create_job("SlowDurationJob"), count: 100, errors: 0, p95: 6000.0)

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 1, result[:jobs][:slow]
        assert_equal 0, result[:jobs][:critical]
      end

      test "job with p95 >= critical threshold is critical" do
        create_job_summary(job: create_job("CriticalDurationJob"), count: 100, errors: 0, p95: 60_000.0)

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 1, result[:jobs][:critical]
      end

      test "jobs are classified on runs in the period, not lifetime counters" do
        job = create_job("LifetimeFailureJob")
        job.update_columns(runs_count: 11, failures_count: 2, p95_duration: 60_000.0)
        create_job_summary(job: job, count: 50, errors: 0, p95: 1000.0)

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal({ healthy: 1, slow: 0, critical: 0 }, result[:jobs])
      end

      test "jobs with no runs in the period are not counted" do
        job = create_job("OldFailureJob")
        job.update_columns(runs_count: 11, failures_count: 2)
        create_job_summary(job: job, count: 11, errors: 2, p95: 1000.0, days_ago: 30)

        result = RailsPulse::Dashboard::HealthSummary.new(period: 7).to_health_data

        assert_equal({ healthy: 0, slow: 0, critical: 0 }, result[:jobs])
      end

      test "jobs with a disabled tag are excluded" do
        create_job_summary(job: create_job("TaggedJob", tags: [ "reports" ]), count: 100, errors: 20, p95: 1000.0)
        create_job_summary(job: create_job("UntaggedJob"), count: 100, errors: 0, p95: 1000.0)

        result = RailsPulse::Dashboard::HealthSummary.new(disabled_tags: [ "reports" ]).to_health_data

        assert_equal({ healthy: 1, slow: 0, critical: 0 }, result[:jobs])
      end

      test "jobs with zero runs are excluded" do
        create_job_summary(job: create_job("IdleJob"), count: 0, errors: 0, p95: 0.0)

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 0, result[:jobs][:healthy]
        assert_equal 0, result[:jobs][:slow]
        assert_equal 0, result[:jobs][:critical]
      end

      # Edge Case — All Healthy Jobs

      test "all healthy jobs returns all in healthy bucket" do
        3.times { |i| create_job_summary(job: create_job("HealthyJob#{i}"), count: 100, errors: 1, p95: 100.0) }

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 3, result[:jobs][:healthy]
        assert_equal 0, result[:jobs][:slow]
        assert_equal 0, result[:jobs][:critical]
      end

      # Edge Case — All Critical Jobs

      test "all critical jobs returns all in critical bucket" do
        3.times { |i| create_job_summary(job: create_job("CriticalJob#{i}"), count: 100, errors: 15, p95: 100.0) }

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 0, result[:jobs][:healthy]
        assert_equal 0, result[:jobs][:slow]
        assert_equal 3, result[:jobs][:critical]
      end

      # Period Filtering Tests

      test "excludes summaries outside period range" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 20, p95: 200.0, days_ago: 10)

        result = RailsPulse::Dashboard::HealthSummary.new(period: 7).to_health_data

        assert_equal 0, result[:routes][:healthy] + result[:routes][:slow] + result[:routes][:critical]
      end

      test "includes summaries within period range" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 20, p95: 200.0, days_ago: 5)

        result = RailsPulse::Dashboard::HealthSummary.new(period: 7).to_health_data

        assert_equal 1, result[:routes][:critical]
      end

      test "period 30 includes data from 25 days ago" do
        query = rails_pulse_queries(:simple_query)
        create_query_summary(query: query, count: 100, p95: 2000.0, days_ago: 25)

        result = RailsPulse::Dashboard::HealthSummary.new(period: 30).to_health_data

        assert_equal 1, result[:queries][:critical]
      end

      private

      # Summary Granularity Tests

      test "a week row inside the window does not skew a route's P95" do
        travel_to Time.zone.parse("2026-06-10 12:00")
        route = rails_pulse_routes(:api_users)
        week_start = Time.current.beginning_of_week
        create_route_summary(route: route, count: 240, errors: 0, p95: 200.0, period_start: week_start)
        create_route_summary(route: route, count: 240, errors: 0, p95: 3000.0, period_type: "week", period_start: week_start)

        health = HealthSummary.new(period: 7).to_health_data

        assert_equal({ healthy: 1, slow: 0, critical: 0 }, health[:routes])
      end

      test "hourly rows already summarized by day do not skew a query's P95" do
        travel_to Time.zone.parse("2026-06-10 12:00")
        query = rails_pulse_queries(:simple_query)
        day_start = 2.days.ago.beginning_of_day
        24.times do |hour|
          create_query_summary(query: query, count: 10, p95: 2000.0, period_type: "hour", period_start: day_start + hour.hours)
        end
        create_query_summary(query: query, count: 240, p95: 50.0, period_start: day_start)

        health = HealthSummary.new(period: 7).to_health_data

        assert_equal({ healthy: 1, slow: 0, critical: 0 }, health[:queries])
      end

      test "a multi-day window classifies routes on today's hourly traffic" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 0, p95: 200.0)
        create_route_summary(route: route, count: 100, errors: 20, p95: 200.0, period_type: "hour", period_start: Time.current.beginning_of_hour)

        health = HealthSummary.new(period: 7).to_health_data

        assert_equal 1, health[:routes][:critical]
      end

      test "a window that ended before today does not classify on the days after it" do
        travel_to Time.zone.parse("2026-06-10 12:00")
        query = rails_pulse_queries(:simple_query)
        create_query_summary(query: query, count: 240, p95: 50.0, period_start: 3.days.ago.beginning_of_day)
        create_query_summary(query: query, count: 240, p95: 2000.0, period_start: 1.day.ago.beginning_of_day)
        window = RailsPulse::TimeWindow.new(5.days.ago.beginning_of_day, 2.days.ago.end_of_day)

        health = HealthSummary.new(window: window, period_type: "day").to_health_data

        assert_equal({ healthy: 1, slow: 0, critical: 0 }, health[:queries])
      end

      # Storage Health Tests

      test "storage value has healthy, slow, and critical keys" do
        create_overall_hourly_summary(period_end: 30.minutes.ago)

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_includes result[:storage].keys, :healthy
        assert_includes result[:storage].keys, :slow
        assert_includes result[:storage].keys, :critical
      end

      test "storage is healthy when summary is fresh" do
        create_overall_hourly_summary(period_end: 30.minutes.ago)

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 1, result[:storage][:healthy]
        assert_equal 0, result[:storage][:slow]
        assert_equal 0, result[:storage][:critical]
      end

      test "storage is slow when summary is 3 hours stale" do
        create_overall_hourly_summary(period_end: 3.hours.ago)

        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 1, result[:storage][:slow]
        assert_equal 0, result[:storage][:critical]
      end

      test "storage is critical when summary job has never run" do
        result = RailsPulse::Dashboard::HealthSummary.new.to_health_data

        assert_equal 1, result[:storage][:critical]
        assert_equal 0, result[:storage][:healthy]
      end

      def create_overall_hourly_summary(period_end:)
        RailsPulse::Summary.create!(
          summarizable_type: "RailsPulse::Request",
          summarizable_id:   0,
          period_type:       "hour",
          period_start:      period_end.beginning_of_hour,
          period_end:        period_end,
          count:             1,
          avg_duration:      100.0
        )
      end

      def create_job(name, tags: [])
        RailsPulse::Job.create!(name: name, tag_list: tags)
      end

      def create_job_summary(job:, count:, errors:, p95:, days_ago: 2)
        period_start = days_ago.days.ago.beginning_of_day
        RailsPulse::Summary.create!(
          summarizable_type: "RailsPulse::Job",
          summarizable_id:   job.id,
          period_start:      period_start,
          period_end:        RailsPulse::Summary.calculate_period_end("day", period_start),
          period_type:       "day",
          count:             count,
          error_count:       errors,
          avg_duration:      p95 * 0.7,
          p95_duration:      p95
        )
      end

      def create_route_summary(route:, count:, errors:, p95:, days_ago: 2, period_type: "day", period_start: nil)
        period_start ||= days_ago.days.ago.beginning_of_day
        RailsPulse::Summary.create!(
          summarizable_type: "RailsPulse::Route",
          summarizable_id:   route.id,
          period_start:      period_start,
          period_end:        RailsPulse::Summary.calculate_period_end(period_type, period_start),
          period_type:       period_type,
          count:             count,
          error_count:       errors,
          avg_duration:      p95 * 0.7,
          p95_duration:      p95
        )
      end

      def create_query_summary(query:, count:, p95:, days_ago: 2, period_type: "day", period_start: nil)
        period_start ||= days_ago.days.ago.beginning_of_day
        RailsPulse::Summary.create!(
          summarizable_type: "RailsPulse::Query",
          summarizable_id:   query.id,
          period_start:      period_start,
          period_end:        RailsPulse::Summary.calculate_period_end(period_type, period_start),
          period_type:       period_type,
          count:             count,
          avg_duration:      p95 * 0.7,
          p95_duration:      p95
        )
      end
    end
  end
end
