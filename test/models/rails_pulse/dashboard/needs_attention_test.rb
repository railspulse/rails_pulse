require "test_helper"

module RailsPulse
  module Dashboard
    class NeedsAttentionTest < ActiveSupport::TestCase
      fixtures :rails_pulse_routes, :rails_pulse_queries, :rails_pulse_jobs

      def setup
        RailsPulse::Summary.delete_all
        # Zero out all jobs so they don't appear in results unless the test creates them
        RailsPulse::Job.update_all(runs_count: 0, failures_count: 0, p95_duration: nil)
        # Neutralize the query_with_issues fixture so it doesn't pollute unrelated tests
        rails_pulse_queries(:query_with_issues).update_columns(analyzed_at: nil)
        @now = Time.current
        travel_to @now
      end

      def teardown
        travel_back
      end

      # Structure Tests

      test "returns hash with critical, warning, and total keys" do
        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data

        assert_kind_of Hash, result
        assert_includes result.keys, :critical
        assert_includes result.keys, :warning
        assert_includes result.keys, :total
      end

      test "critical and warning values are arrays" do
        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data

        assert_kind_of Array, result[:critical]
        assert_kind_of Array, result[:warning]
      end

      test "each item has required keys" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 20, p95: 400.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data
        item = (result[:critical] + result[:warning]).first

        assert_includes item.keys, :type
        assert_includes item.keys, :name
        assert_includes item.keys, :reason
        assert_includes item.keys, :metric
        assert_includes item.keys, :metric_sub
        assert_includes item.keys, :link
        assert_includes item.keys, :severity
        assert_includes item.keys, :sort_score
      end

      # Automatic Thresholds

      test "under auto a route is judged against twice and four times its own usual P95" do
        quiet = rails_pulse_routes(:api_users)
        slow = rails_pulse_routes(:api_posts)
        worst = rails_pulse_routes(:api_test)
        [ quiet, slow, worst ].each do |route|
          route.update_columns(baseline_p95_duration: 100.0, baseline_periods: 5, baseline_sample_count: 500)
        end
        create_route_summary(route: quiet, count: 100, errors: 0, p95: 150.0)
        create_route_summary(route: slow, count: 100, errors: 0, p95: 250.0)
        create_route_summary(route: worst, count: 100, errors: 0, p95: 410.0)

        result = with_configuration(route_thresholds: :auto) { RailsPulse::Dashboard::NeedsAttention.new.to_attention_data }

        critical = result[:critical].select { |item| item[:type] == "ROUTE" }
        warning = result[:warning].select { |item| item[:type] == "ROUTE" }

        assert_equal [ worst.path ], critical.map { |item| item[:name] }
        assert_equal [ slow.path ], warning.map { |item| item[:name] }
        assert_equal "410ms P95 · 4.1× its usual 100ms", critical.first[:reason]
      end

      test "under auto a route without enough history uses the default lines" do
        route = rails_pulse_routes(:api_users)
        route.update_columns(baseline_p95_duration: 100.0, baseline_periods: 1, baseline_sample_count: 500)
        create_route_summary(route: route, count: 100, errors: 0, p95: 450.0)

        result = with_configuration(route_thresholds: :auto) { RailsPulse::Dashboard::NeedsAttention.new.to_attention_data }

        assert_empty (result[:critical] + result[:warning]).select { |item| item[:type] == "ROUTE" }
      end

      test "under auto queries and jobs use their own baselines" do
        query = rails_pulse_queries(:simple_query)
        query.update_columns(baseline_p95_duration: 10.0, baseline_periods: 5, baseline_sample_count: 500)
        create_query_summary(query: query, count: 100, p95: 45.0)
        job = rails_pulse_jobs(:mailer_job)
        job.update_columns(baseline_p95_duration: 200.0, baseline_periods: 5, baseline_sample_count: 500)
        create_job_summary(job: job, count: 100, errors: 0, p95: 500.0)

        result = with_configuration(query_thresholds: :auto, job_thresholds: :auto, track_jobs: true) do
          RailsPulse::Dashboard::NeedsAttention.new.to_attention_data
        end

        assert_equal [ "QUERY" ], result[:critical].map { |item| item[:type] } & %w[QUERY JOB]
        assert_equal [ "JOB" ], result[:warning].map { |item| item[:type] } & %w[QUERY JOB]
      end

      # Tier Assignment - Routes

      test "route with error rate >= 10% is classified as critical" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 10, p95: 200.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data
        critical_routes = result[:critical].select { |i| i[:type] == "ROUTE" }

        assert_equal 1, critical_routes.size
        assert_equal "/api/users", critical_routes.first[:name]
      end

      test "error rate reason names the selected window length" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 10, p95: 200.0, period_type: "hour", period_start: Time.current.beginning_of_hour)

        week = RailsPulse::Dashboard::NeedsAttention.new(window: RailsPulse::TimeWindow.new(7.days.ago, Time.current)).to_attention_data
        day  = RailsPulse::Dashboard::NeedsAttention.new(window: RailsPulse::TimeWindow.new(24.hours.ago, Time.current)).to_attention_data

        assert_includes week[:critical].find { |i| i[:type] == "ROUTE" }[:reason], "in the last 7 days"
        assert_includes day[:critical].find { |i| i[:type] == "ROUTE" }[:reason], "in the last 24 hours"
      end

      test "route with P95 >= 3000ms is classified as critical" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 0, p95: 3000.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data
        critical_routes = result[:critical].select { |i| i[:type] == "ROUTE" }

        assert_equal 1, critical_routes.size
      end

      test "route with error rate >= 5% and < 10% is classified as warning" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 7, p95: 200.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data
        warning_routes = result[:warning].select { |i| i[:type] == "ROUTE" }

        assert_equal 0, result[:critical].count { |i| i[:type] == "ROUTE" }
        assert_equal 1, warning_routes.size
      end

      test "route with P95 >= 500ms and < 3000ms is classified as warning" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 0, p95: 800.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data
        warning_routes = result[:warning].select { |i| i[:type] == "ROUTE" }

        assert_equal 0, result[:critical].count { |i| i[:type] == "ROUTE" }
        assert_equal 1, warning_routes.size
      end

      test "route below all thresholds is not included" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 2, p95: 300.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data
        route_items = (result[:critical] + result[:warning]).select { |i| i[:type] == "ROUTE" }

        assert_equal 0, route_items.size
      end

      test "route with exactly 10% error rate is classified as critical" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 10, p95: 200.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data
        critical_routes = result[:critical].select { |i| i[:type] == "ROUTE" }

        assert_equal 1, critical_routes.size
      end

      test "route with exactly 5% error rate is classified as warning" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 5, p95: 200.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data
        warning_routes = result[:warning].select { |i| i[:type] == "ROUTE" }

        assert_equal 1, warning_routes.size
        assert_equal 0, result[:critical].count { |i| i[:type] == "ROUTE" }
      end

      # Tier Assignment - Queries

      test "query with P95 >= 1000ms is classified as critical" do
        query = rails_pulse_queries(:complex_query)
        create_query_summary(query: query, count: 500, p95: 1000.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data
        critical_queries = result[:critical].select { |i| i[:type] == "QUERY" }

        assert_equal 1, critical_queries.size
      end

      test "query with P95 >= 100ms and < 1000ms is classified as warning" do
        query = rails_pulse_queries(:complex_query)
        create_query_summary(query: query, count: 500, p95: 200.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data
        warning_queries = result[:warning].select { |i| i[:type] == "QUERY" }

        assert_equal 0, result[:critical].count { |i| i[:type] == "QUERY" }
        assert_equal 1, warning_queries.size
      end

      test "query with detected critical issues is classified as warning" do
        query = rails_pulse_queries(:query_with_issues)
        query.update_columns(analyzed_at: Time.current)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data

        warning_queries = result[:warning].select { |i| i[:type] == "QUERY" }

        assert_operator warning_queries.size, :>=, 1
        issue_item = warning_queries.find { |i| i[:name].include?("email") }

        assert_not_nil issue_item
        assert_includes issue_item[:reason], "critical issue"
      end

      test "query with critical issues is not duplicated if already classified by P95" do
        query = rails_pulse_queries(:query_with_issues)
        query.update_columns(analyzed_at: Time.current)
        create_query_summary(query: query, count: 200, p95: 1500.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data

        query_items = (result[:critical] + result[:warning]).select { |i| i[:type] == "QUERY" && i[:name].include?("email") }

        assert_equal 1, query_items.size
      end

      test "query below P95 threshold with no issues is not included" do
        query = rails_pulse_queries(:simple_query)
        create_query_summary(query: query, count: 100, p95: 50.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data

        query_items = (result[:critical] + result[:warning]).select { |i| i[:type] == "QUERY" }

        assert_equal 0, query_items.size
      end

      # Tier Assignment - Jobs

      test "job with failure rate >= 10% is classified as critical" do
        create_job_summary(job: create_job("CriticalJob"), count: 10, errors: 1, p95: 100.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data
        critical_jobs = result[:critical].select { |i| i[:type] == "JOB" }

        assert_equal 1, critical_jobs.size
        assert_equal "CriticalJob", critical_jobs.first[:name]
      end

      test "job with failure rate >= 5% and < 10% is classified as warning" do
        create_job_summary(job: create_job("WarningRateJob"), count: 100, errors: 7, p95: 100.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data
        warning_jobs = result[:warning].select { |i| i[:type] == "JOB" }

        assert_operator warning_jobs.size, :>=, 1
        assert_includes warning_jobs.map { |j| j[:name] }, "WarningRateJob"
      end

      test "job items are excluded when track_jobs is disabled" do
        saved_track_jobs = RailsPulse.configuration.track_jobs
        RailsPulse.configuration.track_jobs = false
        create_job_summary(job: create_job("HighFailureJob"), count: 10, errors: 9, p95: 100.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data

        job_items = (result[:critical] + result[:warning]).select { |i| i[:type] == "JOB" }

        assert_equal 0, job_items.size
      ensure
        RailsPulse.configuration.track_jobs = saved_track_jobs
      end

      test "job item reports runs and failures from the period, not lifetime counters" do
        job = create_job("ReportJob")
        job.update_columns(runs_count: 200, failures_count: 2)
        create_job_summary(job: job, count: 11, errors: 2, p95: 100.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data
        item = result[:critical].find { |i| i[:type] == "JOB" }

        assert_equal "ReportJob", item[:name]
        assert_equal "2 / 11 failed", item[:metric]
      end

      test "job with lifetime failures but none in the period is not listed" do
        job = create_job("RecoveredJob")
        job.update_columns(runs_count: 11, failures_count: 2, p95_duration: 60_000.0)
        create_job_summary(job: job, count: 50, errors: 0, p95: 100.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data

        assert_empty job_items(result)
      end

      test "job with failures only before the period is not listed" do
        create_job_summary(job: create_job("OldFailureJob"), count: 11, errors: 2, p95: 100.0, days_ago: 30)

        result = RailsPulse::Dashboard::NeedsAttention.new(period: 7).to_attention_data

        assert_empty job_items(result)
      end

      test "job with a disabled tag is not listed" do
        create_job_summary(job: create_job("TaggedJob", tags: [ "reports" ]), count: 10, errors: 5, p95: 100.0)

        result = RailsPulse::Dashboard::NeedsAttention.new(disabled_tags: [ "reports" ]).to_attention_data

        assert_empty job_items(result)
      end

      # Ranking Tests

      test "high absolute error count ranks above high error rate on low traffic" do
        high_volume_route = rails_pulse_routes(:api_users)   # 1000 requests, 12% = 120 errors, score 120000
        low_volume_route  = rails_pulse_routes(:api_posts)   # 20 requests, 50% = 10 errors, score 200

        create_route_summary(route: high_volume_route, count: 1000, errors: 120, p95: 200.0)
        create_route_summary(route: low_volume_route,  count: 20,   errors: 10,  p95: 200.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data
        critical_routes = result[:critical].select { |i| i[:type] == "ROUTE" }

        assert_equal 2, critical_routes.size
        assert_equal "/api/users", critical_routes.first[:name]
        assert_equal "/api/posts", critical_routes.last[:name]
      end

      test "items within same tier are sorted by sort_score descending" do
        route_a = rails_pulse_routes(:api_users)  # 1000 requests, 6% = 60 errors, score 60000
        route_b = rails_pulse_routes(:api_posts)  # 200 requests, 8% = 16 errors, score 3200

        create_route_summary(route: route_a, count: 1000, errors: 60, p95: 200.0)
        create_route_summary(route: route_b, count: 200,  errors: 16, p95: 200.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data
        warning_routes = result[:warning].select { |i| i[:type] == "ROUTE" }

        assert_equal 2, warning_routes.size
        assert_equal "/api/users", warning_routes.first[:name]
      end

      test "critical items rank above warning items in output" do
        critical_route = rails_pulse_routes(:api_users)
        warning_route  = rails_pulse_routes(:api_posts)

        create_route_summary(route: critical_route, count: 100, errors: 10, p95: 200.0)
        create_route_summary(route: warning_route,  count: 100, errors: 6,  p95: 200.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data

        assert_equal 1, result[:critical].count { |i| i[:type] == "ROUTE" }
        assert_equal 1, result[:warning].count { |i| i[:type] == "ROUTE" }
      end

      # 10-item Cap Tests

      test "returns at most 10 items total" do
        routes = [
          rails_pulse_routes(:api_users),
          rails_pulse_routes(:api_posts),
          rails_pulse_routes(:api_test),
          rails_pulse_routes(:api_other),
          rails_pulse_routes(:api_cleanup)
        ]
        queries = [
          rails_pulse_queries(:simple_query),
          rails_pulse_queries(:complex_query),
          rails_pulse_queries(:analyzed_query),
          rails_pulse_queries(:stale_analyzed_query)
        ]

        routes.each { |r| create_route_summary(route: r, count: 100, errors: 15, p95: 200.0) }
        queries.each { |q| create_query_summary(query: q, count: 100, p95: 200.0) }

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data

        assert_operator result[:total], :<=, 10
        assert_equal result[:total], result[:critical].size + result[:warning].size
      end

      test "critical items are preserved over warning items when hitting cap" do
        routes = [
          rails_pulse_routes(:api_users),
          rails_pulse_routes(:api_posts),
          rails_pulse_routes(:api_test),
          rails_pulse_routes(:api_other),
          rails_pulse_routes(:api_cleanup)
        ]
        queries = [
          rails_pulse_queries(:simple_query),
          rails_pulse_queries(:complex_query),
          rails_pulse_queries(:analyzed_query),
          rails_pulse_queries(:stale_analyzed_query)
        ]

        routes.each { |r| create_route_summary(route: r, count: 100, errors: 20, p95: 200.0) }
        queries.each { |q| create_query_summary(query: q, count: 100, p95: 200.0) }

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data

        assert_operator result[:critical].size, :>=, result[:warning].size
      end

      # Period Filtering Tests

      test "excludes route summaries outside period range" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 20, p95: 200.0, days_ago: 10)

        result = RailsPulse::Dashboard::NeedsAttention.new(period: 7).to_attention_data

        route_items = (result[:critical] + result[:warning]).select { |i| i[:name] == "/api/users" }

        assert_equal 0, route_items.size
      end

      test "includes route summaries within period range" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 20, p95: 200.0, days_ago: 5)

        result = RailsPulse::Dashboard::NeedsAttention.new(period: 7).to_attention_data

        route_items = (result[:critical] + result[:warning]).select { |i| i[:name] == "/api/users" }

        assert_equal 1, route_items.size
      end

      test "period 30 includes data from 25 days ago" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 20, p95: 200.0, days_ago: 25)

        result = RailsPulse::Dashboard::NeedsAttention.new(period: 30).to_attention_data

        route_items = (result[:critical] + result[:warning]).select { |i| i[:name] == "/api/users" }

        assert_equal 1, route_items.size
      end

      # Summary Granularity Tests

      test "traffic summarized by the hour and by the day is counted once" do
        travel_to Time.zone.parse("2026-06-10 12:00")
        route = rails_pulse_routes(:api_users)
        day_start = 2.days.ago.beginning_of_day
        24.times do |hour|
          create_route_summary(route: route, count: 10, errors: 1, p95: 200.0, period_type: "hour", period_start: day_start + hour.hours)
        end
        create_route_summary(route: route, count: 240, errors: 24, p95: 200.0, period_start: day_start)

        item = route_item(NeedsAttention.new(period: 7).to_attention_data)

        assert_includes item[:reason], "10.0% error rate · 240 requests"
        assert_equal "24 errors", item[:metric]
      end

      test "a week row inside the window is not added to its day rows" do
        travel_to Time.zone.parse("2026-06-10 12:00")
        route = rails_pulse_routes(:api_users)
        week_start = Time.current.beginning_of_week
        create_route_summary(route: route, count: 240, errors: 24, p95: 200.0, period_start: week_start)
        create_route_summary(route: route, count: 240, errors: 24, p95: 200.0, period_type: "week", period_start: week_start)

        item = route_item(NeedsAttention.new(period: 7).to_attention_data)

        assert_includes item[:reason], "240 requests"
      end

      test "a multi-day window includes today's hourly traffic" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 0, p95: 200.0)
        create_route_summary(route: route, count: 100, errors: 20, p95: 200.0, period_type: "hour", period_start: Time.current.beginning_of_hour)

        item = route_item(NeedsAttention.new(period: 7).to_attention_data)

        assert_includes item[:reason], "10.0% error rate · 200 requests"
      end

      test "a window of a day or less reads only hourly rows" do
        travel_to Time.zone.parse("2026-06-10 00:30")
        route = rails_pulse_routes(:api_users)
        day_start = 1.day.ago.beginning_of_day
        24.times do |hour|
          create_route_summary(route: route, count: 10, errors: 1, p95: 200.0, period_type: "hour", period_start: day_start + hour.hours)
        end
        create_route_summary(route: route, count: 240, errors: 24, p95: 200.0, period_start: day_start)
        window = RailsPulse::TimeWindow.new(day_start, Time.current)

        item = route_item(NeedsAttention.new(window: window, period_type: "hour").to_attention_data)

        assert_includes item[:reason], "240 requests"
      end

      test "a window that ended before today reads only day rows" do
        travel_to Time.zone.parse("2026-06-10 12:00")
        route = rails_pulse_routes(:api_users)
        day_start = 3.days.ago.beginning_of_day
        24.times do |hour|
          create_route_summary(route: route, count: 10, errors: 1, p95: 200.0, period_type: "hour", period_start: day_start + hour.hours)
        end
        create_route_summary(route: route, count: 240, errors: 24, p95: 200.0, period_start: day_start)
        window = RailsPulse::TimeWindow.new(5.days.ago.beginning_of_day, 2.days.ago.end_of_day)

        item = route_item(NeedsAttention.new(window: window, period_type: "day").to_attention_data)

        assert_includes item[:reason], "240 requests"
      end

      test "a window that ended before today leaves out the days after it" do
        travel_to Time.zone.parse("2026-06-10 12:00")
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 240, errors: 24, p95: 200.0, period_start: 3.days.ago.beginning_of_day)
        create_route_summary(route: route, count: 1000, errors: 0, p95: 200.0, period_start: 1.day.ago.beginning_of_day)
        window = RailsPulse::TimeWindow.new(5.days.ago.beginning_of_day, 2.days.ago.end_of_day)

        item = route_item(NeedsAttention.new(window: window, period_type: "day").to_attention_data)

        assert_includes item[:reason], "10.0% error rate · 240 requests"
      end

      test "query counts are not inflated by overlapping hour rows" do
        travel_to Time.zone.parse("2026-06-10 12:00")
        query = rails_pulse_queries(:simple_query)
        day_start = 2.days.ago.beginning_of_day
        24.times do |hour|
          create_query_summary(query: query, count: 10, p95: 2000.0, period_type: "hour", period_start: day_start + hour.hours)
        end
        create_query_summary(query: query, count: 240, p95: 2000.0, period_start: day_start)

        result = NeedsAttention.new(period: 7).to_attention_data
        item = (result[:critical] + result[:warning]).find { |i| i[:type] == "QUERY" && i[:link].end_with?("/#{query.id}") }

        assert_equal "240 executions", item[:metric_sub]
      end

      # Edge Cases

      test "returns empty results when no route or query issues exist and summary is fresh" do
        create_overall_hourly_summary(period_end: 30.minutes.ago)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data

        assert_empty (result[:critical] + result[:warning]).select { |item| item[:type] == "ROUTE" }
        assert_empty result[:critical]
        assert_empty result[:warning]
      end

      test "handles route with zero requests gracefully" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 0, errors: 0, p95: 0.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data
        route_items = (result[:critical] + result[:warning]).select { |i| i[:type] == "ROUTE" }

        assert_equal 0, route_items.size
      end

      test "total matches sum of critical and warning sizes" do
        route = rails_pulse_routes(:api_users)
        query = rails_pulse_queries(:complex_query)

        create_route_summary(route: route, count: 100, errors: 15, p95: 200.0)
        create_query_summary(query: query, count: 100, p95: 200.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data

        assert_equal result[:total], result[:critical].size + result[:warning].size
      end

      test "route with P95 triggering critical overrides warning-level error rate" do
        route = rails_pulse_routes(:api_users)
        create_route_summary(route: route, count: 100, errors: 6, p95: 3500.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data
        critical_routes = result[:critical].select { |i| i[:type] == "ROUTE" }

        assert_equal 1, critical_routes.size
      end

      test "query items include monospace flag" do
        query = rails_pulse_queries(:complex_query)
        create_query_summary(query: query, count: 100, p95: 200.0)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data
        query_item = (result[:critical] + result[:warning]).find { |i| i[:type] == "QUERY" }

        assert query_item[:monospace]
      end

      # Storage Pressure Tests

      test "storage pressure critical item appears in critical when summary job has never run" do
        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data

        storage_items = result[:critical].select { |i| i[:type] == "STORAGE" }

        assert_operator storage_items.size, :>=, 1
      end

      test "storage pressure items appear outside the 10-item cap" do
        # Fill cap with 10 critical route items
        routes = [
          rails_pulse_routes(:api_users), rails_pulse_routes(:api_posts),
          rails_pulse_routes(:api_test), rails_pulse_routes(:api_other),
          rails_pulse_routes(:api_cleanup)
        ]
        queries = [
          rails_pulse_queries(:simple_query), rails_pulse_queries(:complex_query),
          rails_pulse_queries(:analyzed_query), rails_pulse_queries(:stale_analyzed_query)
        ]
        routes.each  { |r| create_route_summary(route: r, count: 100, errors: 20, p95: 200.0) }
        queries.each { |q| create_query_summary(query: q, count: 100, p95: 200.0) }

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data

        # Storage items should appear even though cap is full
        storage_items = (result[:critical] + result[:warning]).select { |i| i[:type] == "STORAGE" }

        assert_operator storage_items.size, :>=, 1
      end

      test "no storage pressure items when summary is fresh" do
        create_overall_hourly_summary(period_end: 30.minutes.ago)

        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data

        storage_items = (result[:critical] + result[:warning]).select { |i| i[:type] == "STORAGE" }

        assert_empty storage_items
      end

      test "total count includes storage pressure items" do
        # No summaries exist → will generate a storage critical item
        result = RailsPulse::Dashboard::NeedsAttention.new.to_attention_data

        assert_equal result[:total], result[:critical].size + result[:warning].size
        assert_operator result[:total], :>=, 1
      end

      private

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

      def route_item(result)
        (result[:critical] + result[:warning]).find { |i| i[:type] == "ROUTE" }
      end

      def job_items(result)
        (result[:critical] + result[:warning]).select { |i| i[:type] == "JOB" }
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
