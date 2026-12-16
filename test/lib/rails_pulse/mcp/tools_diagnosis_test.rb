require "test_helper"
require "rails_pulse/mcp/server"

module RailsPulse
  module Mcp
    class ToolsDiagnosisTest < ActiveSupport::TestCase
      include ApiClientTestHelpers

      class StubClient
        attr_reader :calls

        def initialize(responses = {})
          @responses = responses
          @calls = []
        end

        def get(path, params = {})
          @calls << [ path, params ]
          @responses[path] || { "data" => [], "meta" => { "total" => 0, "limit" => 25, "offset" => 0 } }
        end
      end

      QUERIES_RESPONSE = {
        "data" => [
          {
            "id" => 1, "normalized_sql" => "SELECT   *  FROM orders\n WHERE user_id = ?", "issues" => [ "a" ],
            "suggestions" => [ "Add an index on orders.user_id" ],
            "n_plus_one" => { "likely" => true, "confidence" => 80 },
            "stats" => { "executions" => 400, "avg_duration_ms" => 12.5, "max_duration_ms" => 90.0, "total_duration_ms" => 5000.0, "max_repetition_count" => 25 }
          },
          {
            "id" => 2, "normalized_sql" => "SELECT * FROM users WHERE id = ?", "issues" => [], "suggestions" => [],
            "n_plus_one" => { "likely" => false, "confidence" => 0 },
            "stats" => { "executions" => 2000, "avg_duration_ms" => 1.2, "max_duration_ms" => 4.0, "total_duration_ms" => 2400.0, "max_repetition_count" => nil }
          },
          {
            "id" => 3, "normalized_sql" => "SELECT * FROM reports", "issues" => [], "suggestions" => [],
            "n_plus_one" => { "likely" => false, "confidence" => 0 },
            "stats" => { "executions" => 3, "avg_duration_ms" => 350.0, "max_duration_ms" => 900.0, "total_duration_ms" => 1050.0, "max_repetition_count" => nil }
          }
        ],
        "meta" => { "total" => 3, "limit" => 10, "offset" => 0 }
      }.freeze

      JOBS_RESPONSE = {
        "data" => [
          { "id" => 1, "name" => "UserMailerJob", "queue_name" => "mailers", "runs_count" => 100, "failures_count" => 0,
            "avg_duration" => 150.0, "p95_duration" => 200.0, "p99_duration" => 220.0, "failure_rate" => 0.0,
            "stats" => { "runs_count" => 100, "failures_count" => 0, "failure_rate" => 0.0, "avg_duration" => 150.0,
                         "max_duration" => 240.0, "p95_duration" => 200.0, "p99_duration" => 220.0 } },
          { "id" => 2, "name" => "GenerateReportJob", "queue_name" => "default", "runs_count" => 50, "failures_count" => 5,
            "avg_duration" => 45_000.0, "p95_duration" => 70_000.0, "p99_duration" => 90_000.0, "failure_rate" => 10.0,
            "stats" => { "runs_count" => 50, "failures_count" => 5, "failure_rate" => 10.0, "avg_duration" => 45_000.0,
                         "max_duration" => 95_000.0, "p95_duration" => 70_000.0, "p99_duration" => 90_000.0 } }
        ],
        "meta" => { "total" => 2, "limit" => 500, "offset" => 0, "window" => { "period_type" => "hour" } }
      }.freeze

      JOB_RUNS_RESPONSE = {
        "data" => [
          { "id" => 10, "job_name" => "GenerateReportJob", "status" => "failed", "occurred_at" => "2026-06-01T12:00:00Z",
            "error_class" => "Timeout::Error", "error_message" => "x" * 300, "attempts" => 3 },
          { "id" => 11, "job_name" => "GenerateReportJob", "status" => "discarded", "occurred_at" => "2026-06-01T11:00:00Z",
            "error_class" => "Timeout::Error", "error_message" => "expired", "attempts" => 5 },
          { "id" => 12, "job_name" => "GenerateReportJob", "status" => "failed", "occurred_at" => "2026-06-01T10:00:00Z",
            "error_class" => nil, "error_message" => nil, "attempts" => 1 }
        ],
        "meta" => { "total" => 3, "limit" => 100, "offset" => 0 }
      }.freeze

      ROUTES_RESPONSE = {
        "data" => [
          { "id" => 1, "http_methods" => [ "GET" ], "path" => "/", "controller_action" => "HomeController#index", "tags" => nil,
            "stats" => { "request_count" => 500, "avg_duration_ms" => 120.0, "error_count" => 0 } },
          { "id" => 2, "http_methods" => [ "POST" ], "path" => "/checkout", "controller_action" => "CheckoutController#create", "tags" => nil,
            "stats" => { "request_count" => 40, "avg_duration_ms" => 900.0, "error_count" => 3 } },
          { "id" => 3, "http_methods" => [ "GET" ], "path" => "/rails/active_storage/blobs", "controller_action" => nil, "tags" => nil,
            "stats" => { "request_count" => 10, "avg_duration_ms" => 5.0, "error_count" => 0 } }
        ],
        "meta" => { "total" => 3, "limit" => 50, "offset" => 0 }
      }.freeze

      def client(responses = {})
        StubClient.new(responses)
      end

      # A wide SELECT list, which fills the tool's list length before the WHERE.
      LONG_SQL = "SELECT #{(1..40).map { |n| "orders.column_#{n}" }.join(', ')} FROM orders WHERE orders.user_id = ?".freeze

      # The long query first, then one short enough to be listed whole.
      def long_sql_response
        long = QUERIES_RESPONSE["data"].first.merge("id" => 7, "hashed_sql" => "e4d909c2", "normalized_sql" => LONG_SQL)
        QUERIES_RESPONSE.merge("data" => [ long, QUERIES_RESPONSE["data"].first ])
      end

      def call(tool, client, **args)
        result = tool.call(**args, server_context: { client: client })
        [ result, JSON.parse(result.content.first[:text]) ]
      end

      def error_client
        Object.new.tap do |c|
          def c.get(*, **)
            raise CLI::Client::ApiError, "500 Internal Server Error"
          end
        end
      end

      # --- Queries ---

      test "queries passes since, sort, and clamped limit to the API" do
        c = client("/queries" => QUERIES_RESPONSE)
        call(Tools::Queries, c, period: "last_hour", limit: 500, sort: "executions")

        path, params = c.calls.first

        assert_equal "/queries", path
        assert_equal 50, params[:limit]
        assert_equal "executions", params[:sort]
        assert_in_delta Time.now - 3600, Time.iso8601(params[:since]), 5
      end

      test "queries passes hashed_sql to the API and returns it on each query" do
        response = QUERIES_RESPONSE.merge("data" => [ QUERIES_RESPONSE["data"].first.merge("hashed_sql" => "e4d909c2") ])
        c = client("/queries" => response)
        _, data = call(Tools::Queries, c, hashed_sql: "e4d909c2")

        assert_equal "e4d909c2", c.calls.first[1][:hashed_sql]
        assert_equal [ "e4d909c2" ], data["queries"].map { |q| q["hashed_sql"] }
      end

      test "queries leaves hashed_sql out of the API call when it is not given" do
        c = client("/queries" => QUERIES_RESPONSE)
        call(Tools::Queries, c)

        refute_includes c.calls.first[1].keys, :hashed_sql
      end

      test "queries formats stats, compacts SQL, and flags N+1" do
        _, data = call(Tools::Queries, client("/queries" => QUERIES_RESPONSE))
        first = data["queries"].first

        assert_equal 3, data["total_queries"]
        assert_equal "SELECT * FROM orders WHERE user_id = ?", first["sql"]
        assert_equal 400, first["executions"]
        assert_in_delta 5000.0, first["total_duration_ms"]
        assert first["n_plus_one"]["likely"]
        assert_equal 25, first["n_plus_one"]["max_repetition_count"]
        assert_equal 1, first["issue_count"]
        assert_equal [ "Add an index on orders.user_id" ], first["suggestions"]
        assert_nil data["queries"].last["n_plus_one"]["max_repetition_count"]
      end

      test "queries n_plus_one_only filters and summary mentions N+1" do
        _, data = call(Tools::Queries, client("/queries" => QUERIES_RESPONSE), n_plus_one_only: true)

        assert_equal [ 1 ], data["queries"].map { |q| q["id"] }
        assert_includes data["summary"], "1 likely N+1 query"
        assert data["next_steps"].any? { |s| s.include?("preload") }
      end

      test "queries does not flag transaction statements as N+1 however often they repeat" do
        response = {
          "data" => [
            { "id" => 9, "normalized_sql" => "COMMIT", "issues" => [], "suggestions" => [],
              "n_plus_one" => { "likely" => false, "confidence" => nil },
              "stats" => { "executions" => 9, "avg_duration_ms" => 10.0, "max_duration_ms" => 68.7, "total_duration_ms" => 89.9, "max_repetition_count" => 2 } },
            { "id" => 10, "normalized_sql" => "SELECT * FROM words WHERE id = ?", "issues" => [], "suggestions" => [],
              "n_plus_one" => { "likely" => false, "confidence" => nil },
              "stats" => { "executions" => 10, "avg_duration_ms" => 0.7, "max_duration_ms" => 3.4, "total_duration_ms" => 7.2, "max_repetition_count" => 2 } }
          ],
          "meta" => { "total" => 2 }
        }
        _, data = call(Tools::Queries, client("/queries" => response))

        commit, select = data["queries"]

        refute commit["n_plus_one"]["likely"]
        assert select["n_plus_one"]["likely"]
        assert_includes data["summary"], "1 likely N+1 query"
      end

      test "queries next_steps cover slow and very frequent queries" do
        _, data = call(Tools::Queries, client("/queries" => QUERIES_RESPONSE))

        assert data["next_steps"].any? { |s| s.include?("EXPLAIN") }
        assert data["next_steps"].any? { |s| s.include?("caching") }
      end

      test "queries cuts long SQL in a list and marks the entry as truncated" do
        _, data = call(Tools::Queries, client("/queries" => long_sql_response))
        long, short = data["queries"]

        assert_equal "#{LONG_SQL[0, 300]}...", long["sql"]
        assert long["sql_truncated"]
        assert_equal "SELECT * FROM orders WHERE user_id = ?", short["sql"]
        refute short["sql_truncated"]
        assert data["next_steps"].any? { |s| s.include?("sql_truncated") && s.include?("hashed_sql") && s.include?("same period") }
      end

      test "queries returns the full SQL when called with hashed_sql" do
        response = long_sql_response
        response = response.merge("data" => [ response["data"].first ])
        _, data = call(Tools::Queries, client("/queries" => response), hashed_sql: "e4d909c2")
        query = data["queries"].first

        assert_operator LONG_SQL.length, :>, 300
        assert_equal LONG_SQL, query["sql"]
        assert query["sql"].end_with?("WHERE orders.user_id = ?")
        refute query["sql_truncated"]
        assert data["next_steps"].none? { |s| s.include?("sql_truncated") }
      end

      test "queries returns the full SQL as stored, keeping its line breaks" do
        stored = "SELECT * FROM orders -- recent only\nWHERE user_id = ?"
        commented = QUERIES_RESPONSE["data"].first.merge("hashed_sql" => "e4d909c2", "normalized_sql" => stored)
        response = QUERIES_RESPONSE.merge("data" => [ commented ])

        _, looked_up = call(Tools::Queries, client("/queries" => response), hashed_sql: "e4d909c2")
        _, listed = call(Tools::Queries, client("/queries" => response))

        assert_equal stored, looked_up["queries"].first["sql"]
        assert_equal "SELECT * FROM orders -- recent only WHERE user_id = ?", listed["queries"].first["sql"]
      end

      test "queries does not mark SQL of exactly the list length as truncated" do
        sql = "SELECT #{'x' * 293}"
        exact = QUERIES_RESPONSE["data"].first.merge("normalized_sql" => sql)
        _, data = call(Tools::Queries, client("/queries" => QUERIES_RESPONSE.merge("data" => [ exact ])))
        query = data["queries"].first

        assert_equal 300, sql.length
        assert_equal sql, query["sql"]
        refute query["sql_truncated"]
        assert data["next_steps"].none? { |s| s.include?("sql_truncated") }
      end

      test "queries says how to get the full SQL in its description and hashed_sql input" do
        assert_includes Tools::Queries.description, "hashed_sql"
        assert_includes Tools::Queries.description, "same period"
        assert_includes Tools::Queries.input_schema.to_h[:properties][:hashed_sql][:description], "full SQL"
        assert_includes Tools::Queries.input_schema.to_h[:properties][:hashed_sql][:description], "period"
      end

      test "queries reports the bounds its figures were read over beside the ones asked for" do
        response = QUERIES_RESPONSE.merge("meta" => {
          "total" => 2, "window" => { "since" => "2026-06-01T09:00:00Z", "until" => "2026-06-01T12:00:00Z" },
          "source_locations_note" => "source_locations are read from the latest stored operations"
        })
        _, data = call(Tools::Queries, client("/queries" => response), since: "2026-06-01T09:20:00Z", until: "2026-06-01T12:00:00Z")

        assert_equal "2026-06-01T09:20:00Z", data["window"]["since"]
        assert_equal "2026-06-01T09:00:00Z", data["window"]["measured_since"]
        assert_includes data["note"], "latest stored operations"
      end

      test "queries for one route says its counts leave out requests not stored in full" do
        response = QUERIES_RESPONSE.merge("meta" => { "total" => 2, "sampled_detail" => true })
        _, data = call(Tools::Queries, client("/queries" => response), route: 7)

        assert_includes data["note"], "stored in full"
        refute_includes data["window"].keys, "measured_since"
      end

      test "queries handles no data" do
        _, data = call(Tools::Queries, client)

        assert_empty data["queries"]
        assert_includes data["summary"], "No query activity"
      end

      test "queries handles API error" do
        result = Tools::Queries.call(server_context: { client: error_client })

        assert_predicate result, :error?
      end

      # --- Jobs ---

      test "jobs combines aggregates with recent failures" do
        c = client("/jobs" => JOBS_RESPONSE, "/job_runs" => JOB_RUNS_RESPONSE)
        _, data = call(Tools::Jobs, c)

        assert_equal %w[GenerateReportJob UserMailerJob], data["jobs"].map { |j| j["name"] }
        assert_in_delta 10.0, data["jobs"].first["failure_rate"]

        failure = data["recent_failures"].first

        assert_equal "GenerateReportJob", failure["job"]
        assert_equal 3, failure["count"]
        assert_equal({ "Timeout::Error" => 2, "unknown" => 1 }, failure["error_classes"])
        assert_equal "2026-06-01T12:00:00Z", failure["latest"]["occurred_at"]
        assert_equal 203, failure["latest"]["error_message"].length
        assert_includes data["summary"], "3 failed run(s)"
        assert_includes data["summary"], "GenerateReportJob (10.0%)"
      end

      test "jobs passes job filter and period to job_runs" do
        c = client("/jobs" => JOBS_RESPONSE, "/job_runs" => JOB_RUNS_RESPONSE)
        _, data = call(Tools::Jobs, c, job: "UserMailerJob", period: "last_7_days", limit: 0)

        jobs_call = c.calls.find { |path, _| path == "/jobs" }
        run_call = c.calls.find { |path, _| path == "/job_runs" }

        # The API does the name filtering, so the tool must pass it on both calls.
        assert_equal "UserMailerJob", jobs_call[1][:job]
        assert_equal "UserMailerJob", run_call[1][:job]
        assert_equal "failed", run_call[1][:status]
        assert_equal 1, data["jobs"].size
      end

      # The job row's counters are lifetime totals. Asking the API for a window
      # is what makes them cover the same period as recent_failures.
      test "jobs asks for job aggregates over the window" do
        c = client("/jobs" => JOBS_RESPONSE, "/job_runs" => JOB_RUNS_RESPONSE)
        call(Tools::Jobs, c, since: "2026-09-24T12:00:00Z", until: "2026-09-25T12:00:00Z")

        jobs_call = c.calls.find { |path, _| path == "/jobs" }

        assert_equal "2026-09-24T12:00:00Z", jobs_call[1][:since]
        assert_equal "2026-09-25T12:00:00Z", jobs_call[1][:until]
      end

      test "jobs prefers the window's figures over the lifetime counters" do
        windowed = {
          "data" => [
            { "id" => 2, "name" => "GenerateReportJob", "queue_name" => "default", "runs_count" => 50,
              "failures_count" => 5, "avg_duration" => 45_000.0, "p95_duration" => 70_000.0,
              "p99_duration" => 90_000.0, "failure_rate" => 10.0,
              "stats" => { "runs_count" => 8, "failures_count" => 4, "failure_rate" => 50.0,
                           "avg_duration" => 900.0, "p95_duration" => 1_200.0, "p99_duration" => 1_500.0 } }
          ],
          "meta" => { "total" => 1, "window" => { "period_type" => "hour" } }
        }
        c = client("/jobs" => windowed, "/job_runs" => JOB_RUNS_RESPONSE)
        _, data = call(Tools::Jobs, c, since: "2026-09-24T12:00:00Z")
        job = data["jobs"].first

        assert_equal 8, job["runs"]
        assert_in_delta 50.0, job["failure_rate"]
        assert_in_delta 900.0, job["avg_ms"]
        assert_equal "hour", data["window"]["summary_period"]
      end

      # The job row's p95 is a lifetime figure. When the window's is withheld
      # it must stay absent rather than be replaced by that one, or an all-time
      # number is reported as the window's beside a note saying there is none.
      test "jobs never substitutes lifetime percentiles for withheld ones" do
        withheld = {
          "data" => [
            { "id" => 2, "name" => "GenerateReportJob", "queue_name" => "default", "runs_count" => 50,
              "failures_count" => 5, "avg_duration" => 45_000.0, "p95_duration" => 999_999.0,
              "p99_duration" => 999_999.0, "failure_rate" => 10.0,
              "stats" => { "runs_count" => 8, "failures_count" => 4, "failure_rate" => 50.0, "avg_duration" => 900.0,
                           "percentiles_note" => "Omitted: the window spans 25 summary periods." } }
          ],
          "meta" => { "total" => 1, "window" => { "period_type" => "hour" } }
        }
        _, data = call(Tools::Jobs, client("/jobs" => withheld, "/job_runs" => JOB_RUNS_RESPONSE))
        job = data["jobs"].first

        assert_nil job["p95_ms"]
        assert_nil job["p99_ms"]
        assert_includes data["summary"], "Slowest: GenerateReportJob (avg 900.0ms)"
      end

      test "jobs ranks every job, not the first page the API returns" do
        c = client
        pages = [
          { "data" => Array.new(500) { |i| { "name" => "Job#{i}", "stats" => { "runs_count" => 1, "failure_rate" => 0.0 } } },
            "meta" => { "total" => 501 } },
          { "data" => [ { "name" => "ZzzFailingJob", "stats" => { "runs_count" => 4, "failures_count" => 4, "failure_rate" => 100.0 } } ],
            "meta" => { "total" => 501 } }
        ]
        c.define_singleton_method(:get) do |path, params = {}|
          @calls << [ path, params ]
          path == "/jobs" ? pages[params[:offset] / 500] : { "data" => [], "meta" => { "total" => 0 } }
        end
        _, data = call(Tools::Jobs, c, limit: 1)

        assert_equal [ "ZzzFailingJob" ], data["jobs"].map { |j| j["name"] }
        assert_includes data["summary"], "501 job(s) ran"
      end

      test "jobs reports the API's failed run total, not the sample it grouped" do
        runs = JOB_RUNS_RESPONSE.merge("meta" => { "total" => 340 })
        _, data = call(Tools::Jobs, client("/jobs" => JOBS_RESPONSE, "/job_runs" => runs))

        assert_equal 340, data["failed_runs"]
        assert_includes data["summary"], "340 failed run(s) in period (latest 3 grouped in recent_failures)"
      end

      test "jobs relays why percentiles were withheld for a multi-period window" do
        withheld = {
          "data" => [
            { "id" => 2, "name" => "GenerateReportJob", "queue_name" => "default", "runs_count" => 50,
              "failures_count" => 5, "avg_duration" => 45_000.0, "failure_rate" => 10.0,
              "stats" => { "runs_count" => 8, "failures_count" => 4, "failure_rate" => 50.0,
                           "avg_duration" => 900.0,
                           "percentiles_note" => "Omitted: the window spans 3 summary periods, which cannot be combined into one percentile." } }
          ],
          "meta" => { "total" => 1, "window" => { "period_type" => "hour" } }
        }
        _, data = call(Tools::Jobs, client("/jobs" => withheld, "/job_runs" => JOB_RUNS_RESPONSE), since: "2026-09-24T12:00:00Z")

        assert_includes data["note"], "cannot be combined"
      end

      test "jobs next_steps flag failure rates, slow jobs, and errors" do
        _, data = call(Tools::Jobs, client("/jobs" => JOBS_RESPONSE, "/job_runs" => JOB_RUNS_RESPONSE))

        assert data["next_steps"].any? { |s| s.include?("failure rate above 5%") }
        assert data["next_steps"].any? { |s| s.include?("over 60s") }
        assert data["next_steps"].any? { |s| s.include?("error_class") }
      end

      test "jobs handles no jobs tracked" do
        _, data = call(Tools::Jobs, client)

        assert_includes data["summary"], "No background jobs"
        assert data["next_steps"].any? { |s| s.include?("track_jobs") }
      end

      test "jobs handles API error" do
        result = Tools::Jobs.call(server_context: { client: error_client })

        assert_predicate result, :error?
      end

      # --- Routes ---

      test "routes lists routes with stats and discovery next_steps" do
        c = client("/routes" => ROUTES_RESPONSE)
        _, data = call(Tools::Routes, c, period: "last_24_hours", limit: 1000, sort: "avg_duration")

        _, params = c.calls.first

        assert_equal 100, params[:limit]
        assert_equal "avg_duration", params[:sort]
        assert_equal 3, data["total_routes"]
        assert_equal "CheckoutController#create", data["routes"][1]["controller_action"]
        assert_equal 40, data["routes"][1]["request_count"]
        assert_includes data["summary"], "Busiest: HomeController#index (500 requests)"
        assert_includes data["summary"], "Slowest: CheckoutController#create"
        assert data["next_steps"].any? { |s| s.include?("rails_pulse_endpoint") }
      end

      # The API reads a Ruby controller name as the recorded controller
      # action, so the rows it returns need not contain the search text and
      # are not filtered against it again here.
      test "routes search is passed to the API and its matches are returned as they are" do
        c = client("/routes" => ROUTES_RESPONSE)
        _, data = call(Tools::Routes, c, search: "Shop::CheckoutsController")

        assert_equal "Shop::CheckoutsController", c.calls.first[1][:search]
        assert_equal ROUTES_RESPONSE["data"].map { |r| r["path"] }, data["routes"].map { |r| r["path"] }
      end

      test "controller action inputs say a Ruby class name is accepted" do
        descriptions = [
          Tools::Routes.input_schema.to_h[:properties][:search][:description],
          Tools::Routes.input_schema.to_h[:properties][:controller_action][:description],
          Tools::Queries.input_schema.to_h[:properties][:route][:description],
          Tools::Endpoint.input_schema.to_h[:properties][:endpoint][:description]
        ]

        descriptions.each { |description| assert_match(/Controller/, description) }
      end

      test "routes passes an exact path and controller action to the API" do
        c = client("/routes" => ROUTES_RESPONSE)
        call(Tools::Routes, c, path: "/checkout", controller_action: "CheckoutController#create")
        params = c.calls.first[1]

        assert_equal "/checkout", params[:path]
        assert_equal "CheckoutController#create", params[:controller_action]
        assert_nil params[:search]
      end

      test "routes summary explains empty results with and without search" do
        _, without = call(Tools::Routes, client)
        _, with = call(Tools::Routes, client, search: "nothing")

        assert_includes without["summary"], "No routes had traffic"
        assert_includes with["summary"], "matching 'nothing'"
      end

      JUDGED = {
        "usual_p95_ms" => 620.0,
        "thresholds" => { "slow_ms" => 620.0, "very_slow_ms" => 1240.0, "critical_ms" => 2480.0, "source" => "baseline" }
      }.freeze

      test "routes, queries and jobs carry each item's usual P95 and thresholds" do
        {
          Tools::Routes  => [ "/routes", ROUTES_RESPONSE, "routes" ],
          Tools::Queries => [ "/queries", QUERIES_RESPONSE, "queries" ],
          Tools::Jobs    => [ "/jobs", JOBS_RESPONSE, "jobs" ]
        }.each do |tool, (path, response, key)|
          judged = response.merge("data" => [ response["data"].first.merge(JUDGED) ])
          _, data = call(tool, client(path => judged))

          assert_equal JUDGED, data[key].first.slice("usual_p95_ms", "thresholds"), tool.name
        end
      end

      # An app on an older Rails Pulse does not return either field.
      test "an API without usual P95s gives nulls rather than an error" do
        _, data = call(Tools::Routes, client("/routes" => ROUTES_RESPONSE))

        assert_nil data["routes"].first["usual_p95_ms"]
        assert_nil data["routes"].first["thresholds"]
      end

      test "routes handles API error" do
        result = Tools::Routes.call(server_context: { client: error_client })

        assert_predicate result, :error?
      end

      # --- Queries drilldown ---

      test "queries forwards a route to scope the SQL to one endpoint" do
        c = client("/queries" => QUERIES_RESPONSE)
        _, data = call(Tools::Queries, c, route: 42)

        _path, params = c.calls.first

        assert_equal 42, params[:route]
        assert_equal 42, data["route"]
      end

      test "queries omits the route key when unscoped" do
        _, data = call(Tools::Queries, client("/queries" => QUERIES_RESPONSE))

        refute_includes data.keys, "route"
      end

      test "queries reports where each query was issued from" do
        located = {
          "data" => [
            { "id" => 1, "normalized_sql" => "SELECT * FROM orders WHERE user_id = ?", "issues" => [], "suggestions" => [],
              "n_plus_one" => { "likely" => false, "confidence" => 0 },
              "stats" => { "executions" => 10, "avg_duration_ms" => 5.0, "max_duration_ms" => 9.0,
                           "total_duration_ms" => 50.0, "max_repetition_count" => nil,
                           "source_locations" => [ { "location" => "app/models/order.rb:12", "count" => 10 } ] } }
          ],
          "meta" => { "total" => 1 }
        }
        _, data = call(Tools::Queries, client("/queries" => located))

        assert_equal "app/models/order.rb:12", data["queries"].first["source_locations"].first["location"]
        assert data["next_steps"].any? { |s| s.include?("source_locations names the file and line") }
      end

      # --- Coverage ---

      COVERAGE_RESPONSE = {
        "as_of" => "2026-09-26T12:00:00Z",
        "telemetry" => {
          "requests" => { "oldest" => "2026-08-27T12:00:00Z", "newest" => "2026-09-26T11:59:00Z", "count" => 5000, "tracked" => true },
          "job_runs" => { "oldest" => nil, "newest" => nil, "count" => 0, "tracked" => true },
          "exceptions" => { "tracked" => false, "reason" => "config.track_exceptions is false" }
        },
        "summaries" => { "hourly_from" => "2026-09-24T12:00:00Z", "hourly_through" => "2026-09-26T11:00:00Z", "stale" => false, "note" => nil },
        "retention" => { "raw_records" => { "seconds" => 2_592_000, "days" => 30.0 } },
        "collection" => { "known" => true, "live_writers" => 2, "dropped_last_hour" => 0, "gap_suspected" => false, "note" => nil }
      }.freeze

      CAPABILITIES_RESPONSE = {
        "rails_pulse_version" => "0.5.0",
        "environment" => "production",
        "application" => "Shop"
      }.freeze

      def coverage_client(coverage: COVERAGE_RESPONSE, capabilities: CAPABILITIES_RESPONSE)
        client("/coverage" => coverage, "/capabilities" => capabilities)
      end

      # Results gathered against staging read exactly like production ones
      # unless the tool says which answered.
      test "coverage identifies which installation answered" do
        _, data = call(Tools::Coverage, coverage_client)

        assert_equal "Shop", data["installation"]["application"]
        assert_equal "production", data["installation"]["environment"]
        assert_equal "0.5.0", data["installation"]["rails_pulse_version"]
      end

      def profile_config(profile, environment: nil)
        CLI::Config.new(url: "https://example.com", token: "t", profile: profile, environment: environment)
      end

      def coverage_for(config)
        result = Tools::Coverage.call(server_context: { client: coverage_client, config: config })
        JSON.parse(result.content.first[:text])
      end

      test "coverage warns when the server's profile names another environment" do
        data = coverage_for(profile_config("staging"))

        assert_includes data["warning"], %(profile "staging" reached an app reporting environment "production")
        assert_equal "warning", data.keys.first
      end

      test "coverage carries no warning when the profile matches or names no environment" do
        [ "production", "eu", nil ].each do |profile|
          refute_includes coverage_for(profile_config(profile)).keys, "warning", profile.inspect
        end
      end

      # A staging app running with RAILS_ENV=production, saved as such.
      test "coverage carries no warning for the environment the profile was saved against" do
        refute_includes coverage_for(profile_config("staging", environment: "production")).keys, "warning"
      end

      test "coverage reports the span of what was recorded" do
        _, data = call(Tools::Coverage, coverage_client)

        assert_equal 5000, data["telemetry"]["requests"]["count"]
        assert_includes data["summary"], "5000 rows"
      end

      # An agent that reads "no errors" without this caveat reports an
      # all-clear the data does not support.
      test "coverage warns that untracked exceptions make an empty result meaningless" do
        _, data = call(Tools::Coverage, coverage_client)

        assert data["next_steps"].any? { |s| s.include?("Exceptions are not being recorded") }
      end

      test "coverage warns about untracked job runs the same way" do
        untracked = COVERAGE_RESPONSE.merge(
          "telemetry" => COVERAGE_RESPONSE["telemetry"].merge(
            "job_runs" => { "tracked" => false, "reason" => "config.track_jobs is false" }
          )
        )
        _, data = call(Tools::Coverage, coverage_client(coverage: untracked))

        assert data["next_steps"].any? { |s| s.include?("Job runs are not being recorded (config.track_jobs is false)") }
      end

      test "coverage relays a collection gap as a next step" do
        gapped = COVERAGE_RESPONSE.merge(
          "collection" => { "known" => true, "live_writers" => 0, "dropped_last_hour" => 12, "gap_suspected" => true,
                            "note" => "12 request(s) were dropped in the last hour because the writer queue was full, so counts understate traffic." }
        )
        _, data = call(Tools::Coverage, coverage_client(coverage: gapped))

        assert_includes data["summary"], "Collection gap suspected"
        assert data["next_steps"].any? { |s| s.include?("understate traffic") }
      end

      test "coverage says nothing was recorded rather than implying health" do
        empty = COVERAGE_RESPONSE.merge(
          "telemetry" => { "requests" => { "oldest" => nil, "newest" => nil, "count" => 0, "tracked" => true } }
        )
        _, data = call(Tools::Coverage, coverage_client(coverage: empty))

        assert_includes data["summary"], "No requests have been recorded"
      end

      test "coverage handles API error" do
        result = Tools::Coverage.call(server_context: { client: error_client })

        assert_predicate result, :error?
      end
    end
  end
end
