require "test_helper"

module RailsPulse
  module Api
    module V1
      class QueriesControllerTest < ActionDispatch::IntegrationTest
        VALID_TOKEN = "test-api-token"

        setup do
          RailsPulse.configuration.api_token = VALID_TOKEN
        end

        teardown do
          RailsPulse.configuration.api_token = nil
        end

        test "returns 401 without token" do
          get rails_pulse.api_v1_queries_path

          assert_response :unauthorized
        end

        test "returns 401 with wrong token" do
          get rails_pulse.api_v1_queries_path, headers: { "X-Rails-Pulse-Token" => "wrong" }

          assert_response :unauthorized
        end

        test "returns 200 with correct token" do
          get rails_pulse.api_v1_queries_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }

          assert_response :success
        end

        test "returns expected JSON shape" do
          get rails_pulse.api_v1_queries_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }
          body = JSON.parse(response.body)

          assert body.key?("data")
          assert body.key?("meta")
          assert_equal %w[total limit offset], body["meta"].keys
        end

        test "serializes query fields" do
          get rails_pulse.api_v1_queries_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }
          body = JSON.parse(response.body)
          query = body["data"].first

          %w[id normalized_sql hashed_sql analyzed_at issues suggestions].each { |k| assert_includes query.keys, k }
        end

        test "queries carry their usual P95 and the lines it gives" do
          record = rails_pulse_queries(:simple_query)
          record.update_columns(baseline_p95_duration: 620.0, baseline_periods: 5, baseline_sample_count: 500)

          body = with_configuration(query_thresholds: :auto) do
            get rails_pulse.api_v1_queries_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }
            JSON.parse(response.body)
          end
          row = body["data"].find { |r| r["id"] == record.id }

          assert_in_delta 620.0, row["usual_p95_ms"]
          assert_equal({ "slow_ms" => 620.0, "very_slow_ms" => 1240.0, "critical_ms" => 2480.0, "source" => "baseline" }, row["thresholds"])
        end

        test "queries without enough history have a null usual P95 and the default lines" do
          record = rails_pulse_queries(:simple_query)
          record.update_columns(baseline_p95_duration: 620.0, baseline_periods: 2, baseline_sample_count: 500)

          body = with_configuration(query_thresholds: :auto) do
            get rails_pulse.api_v1_queries_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }
            JSON.parse(response.body)
          end
          row = body["data"].find { |r| r["id"] == record.id }

          assert_includes row.keys, "usual_p95_ms"
          assert_nil row["usual_p95_ms"]
          assert_equal({ "slow_ms" => 100.0, "very_slow_ms" => 500.0, "critical_ms" => 1000.0, "source" => "defaults" }, row["thresholds"])
        end

        test "meta total reflects all query records" do
          get rails_pulse.api_v1_queries_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }
          body = JSON.parse(response.body)

          assert_equal RailsPulse::Query.count, body["meta"]["total"]
        end

        test "respects limit parameter" do
          get rails_pulse.api_v1_queries_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { limit: 1 }
          body = JSON.parse(response.body)

          assert_equal 1, body["data"].length
        end

        test "respects offset parameter" do
          get rails_pulse.api_v1_queries_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { offset: 1000 }
          body = JSON.parse(response.body)

          assert_empty body["data"]
        end

        test "returns 400 for invalid since time" do
          get rails_pulse.api_v1_queries_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { since: "bad" }

          assert_response :bad_request
        end

        test "returns 400 for invalid until time" do
          get rails_pulse.api_v1_queries_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { until: "bad" }

          assert_response :bad_request
        end

        test "stats are nil without a time range" do
          get rails_pulse.api_v1_queries_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }
          body = JSON.parse(response.body)

          assert body["data"].all? { |q| q["stats"].nil? }
        end

        test "returns 400 for invalid sort" do
          get rails_pulse.api_v1_queries_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { sort: "bogus" }

          assert_response :bad_request
        end

        test "time range returns only queries with operations, with stats, sorted by total duration" do
          seed_operations

          get rails_pulse.api_v1_queries_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { since: 1.day.ago.iso8601, until: Time.current.iso8601 }
          body = JSON.parse(response.body)

          assert_response :success
          assert_equal 2, body["meta"]["total"]
          assert_equal [ @orders.id, @users.id ], body["data"].map { |q| q["id"] }

          orders = body["data"].first["stats"]

          assert_equal 2, orders["executions"]
          assert_in_delta 150.0, orders["avg_duration_ms"]
          assert_in_delta 200.0, orders["max_duration_ms"]
          assert_in_delta 300.0, orders["total_duration_ms"]
          assert_equal 5, orders["max_repetition_count"]
          assert_nil body["data"].last["stats"]["max_repetition_count"]
        end

        test "time range adds the window's distribution to query stats" do
          seed_operations
          hour = 2.hours.ago.beginning_of_hour
          RailsPulse::SummaryService.new("hour", hour).perform
          RailsPulse::SummaryService.new("hour", hour + 1.hour).perform
          get rails_pulse.api_v1_queries_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { since: hour.iso8601 }
          orders = JSON.parse(response.body)["data"].find { |q| q["id"] == @orders.id }["stats"]["distribution"]

          assert_equal 2, orders["count"]
          assert_in_delta 150.0, orders["avg_ms"]
          assert_in_delta 200.0, orders["max_ms"]
        end

        # Detail capture stores few of a busy fast query's executions, so
        # ranking by stored operations would put it below a rare slow one.
        test "time range ranks and counts all traffic, not only stored operations" do
          seed_operations
          hour = summarize_folded(@users, [ 2.0 ] * 1000)
          body = windowed(since: hour.iso8601)
          users = body["data"].first

          assert_equal @users.id, users["id"]
          assert_equal 1001, users["stats"]["executions"]
          assert_in_delta 2180.0, users["stats"]["total_duration_ms"]
          assert_equal users["stats"]["executions"], users["stats"]["distribution"]["count"]
          refute_includes body["meta"].keys, "sampled_detail"
        end

        test "time range answers for hours whose operations cleanup has deleted" do
          seed_operations
          hour = summarize_folded(@users, [ 2.0 ] * 10)
          RailsPulse::Operation.delete_all
          users = windowed(since: hour.iso8601)["data"].find { |q| q["id"] == @users.id }

          assert_equal 11, users["stats"]["executions"]
          assert_empty users["stats"]["source_locations"]
          assert_nil users["stats"]["max_repetition_count"]
        end

        test "meta reports the widened window and what the call sites were read from" do
          seed_operations
          hour = summarize_folded(@users, [ 2.0 ])
          meta = windowed(since: (hour + 20.minutes).iso8601)["meta"]

          assert_equal hour.utc.iso8601, meta["window"]["since"]
          assert_includes meta["source_locations_note"], "latest stored operations"
        end

        test "offset pages continue the ranking" do
          seed_operations

          assert_equal [ @users.id ], windowed(since: 1.day.ago.iso8601, limit: 1, offset: 1)["data"].map { |q| q["id"] }
        end

        test "a route filter says its counts cover stored detail only" do
          seed_operations
          body = with_configuration(store_full_details: :auto) { route_filtered(rails_pulse_requests(:users_request_1).route_id) }

          assert body["meta"]["sampled_detail"]
        end

        # Summaries are kept per query, not per query and route.
        test "a route filter withholds the distribution and says why" do
          seed_operations
          body = route_filtered(rails_pulse_requests(:users_request_1).route_id)

          assert body["data"].all? { |q| q["stats"]["distribution"]["note"].include?("per query") }
        end

        test "sort without since defaults to the last 24 hours" do
          seed_operations

          get rails_pulse.api_v1_queries_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { sort: "executions" }
          body = JSON.parse(response.body)

          assert_equal 2, body["meta"]["total"]
          assert_equal @orders.id, body["data"].first["id"]
        end

        test "sort by avg_duration reorders results and respects limit" do
          seed_operations

          get rails_pulse.api_v1_queries_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { since: 1.day.ago.iso8601, sort: "avg_duration", limit: 1 }
          body = JSON.parse(response.body)

          assert_equal [ @users.id ], body["data"].map { |q| q["id"] }
          assert_equal 2, body["meta"]["total"]
        end

        # Drilldown
        #
        # Knowing a query is slow is only half an investigation; these let a
        # caller reach the endpoint it ran inside and the line that issued it.

        test "stats name where each query was issued from, most frequent first" do
          seed_operations

          get rails_pulse.api_v1_queries_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { since: 1.day.ago.iso8601 }
          body = JSON.parse(response.body)
          orders = body["data"].find { |q| q["id"] == @orders.id }

          assert_equal [ { "location" => "app/models/order.rb:12", "count" => 2 } ], orders["stats"]["source_locations"]
        end

        test "source_locations is empty rather than absent when nothing was recorded" do
          seed_operations
          RailsPulse::Operation.update_all(codebase_location: nil)

          get rails_pulse.api_v1_queries_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { since: 1.day.ago.iso8601 }
          body = JSON.parse(response.body)

          assert_empty body["data"].first["stats"]["source_locations"]
        end

        test "route restricts queries to the SQL issued while serving that endpoint" do
          seed_operations
          other_route = RailsPulse::Route.create!(http_methods: '["GET"]', path: "/other", controller_action: "other#index")
          other_request = RailsPulse::Request.create!(route: other_route, duration: 10.0, status: 200, is_error: false,
            request_uuid: "drilldown-other", controller_action: "other#index", occurred_at: 1.hour.ago)
          RailsPulse::Operation.insert_all!([ op(other_request, @users, 50.0, 1.hour.ago) ])

          get rails_pulse.api_v1_queries_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { since: 1.day.ago.iso8601, route: other_route.id }
          body = JSON.parse(response.body)

          assert_equal [ @users.id ], body["data"].map { |q| q["id"] }
          assert_equal 1, body["meta"]["total"]
          assert_equal 1, body["data"].first["stats"]["executions"]
        end

        # A query shared across the app is issued from many places; filtered to
        # one endpoint, the locations must be that endpoint's call sites or the
        # drilldown points at the wrong file.
        test "route restricts source_locations to the call sites inside that endpoint" do
          seed_operations
          other_route = RailsPulse::Route.create!(http_methods: '["GET"]', path: "/other", controller_action: "other#index")
          other_request = RailsPulse::Request.create!(route: other_route, duration: 10.0, status: 200, is_error: false,
            request_uuid: "drilldown-locations", controller_action: "other#index", occurred_at: 1.hour.ago)
          RailsPulse::Operation.insert_all!([
            op(other_request, @users, 50.0, 1.hour.ago, codebase_location: "app/controllers/other_controller.rb:4")
          ])

          get rails_pulse.api_v1_queries_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { since: 1.day.ago.iso8601, route: other_route.id }
          body = JSON.parse(response.body)

          assert_equal [ { "location" => "app/controllers/other_controller.rb:4", "count" => 1 } ],
                       body["data"].first["stats"]["source_locations"]
        end

        test "route also accepts a controller action rather than an id" do
          seed_operations

          get rails_pulse.api_v1_queries_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { since: 1.day.ago.iso8601, route: "api/users" }
          body = JSON.parse(response.body)

          assert_equal 2, body["meta"]["total"]
        end

        test "route accepts a Ruby controller name for the stored controller action" do
          seed_operations
          other_route = RailsPulse::Route.create!(http_methods: '["GET"]', path: "/other", controller_action: "other#index")
          other_request = RailsPulse::Request.create!(route: other_route, duration: 10.0, status: 200, is_error: false,
            request_uuid: "drilldown-class-name", controller_action: "other#index", occurred_at: 1.hour.ago)
          RailsPulse::Operation.insert_all!([ op(other_request, @users, 50.0, 1.hour.ago) ])

          stored = route_filtered("api/users#index")
          by_class = route_filtered("Api::UsersController#index")

          refute_empty stored["data"]
          assert_equal stored["data"], by_class["data"]
          assert_equal stored["meta"]["total"], by_class["meta"]["total"]
          assert_equal stored["data"], route_filtered("Api::UsersController")["data"]
          assert_equal stored["data"], route_filtered("::Api::UsersController#index")["data"]
        end

        test "route still accepts an id, a path fragment and a stored controller action" do
          seed_operations
          expected = route_filtered("api/users#index")

          assert_equal 2, expected["meta"]["total"]
          assert_equal expected["data"], route_filtered(rails_pulse_routes(:api_users).id)["data"]
          assert_equal expected["data"], route_filtered("/api/use")["data"]
        end

        # Only a whole constant path ending in Controller is read as a class
        # name; anything else is matched as the text it is.
        test "route leaves a value that is not a controller name unconverted" do
          seed_operations

          assert_equal 0, route_filtered("Api::Users#index")["meta"]["total"]
          assert_equal 0, route_filtered("Api::UsersController#")["meta"]["total"]
        end

        test "route implies a window so it works without since" do
          seed_operations

          get rails_pulse.api_v1_queries_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { route: rails_pulse_routes(:api_users).id }
          body = JSON.parse(response.body)

          assert_equal 2, body["meta"]["total"]
          refute_nil body["data"].first["stats"]
        end

        test "route with no match returns an empty page" do
          seed_operations

          get rails_pulse.api_v1_queries_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { since: 1.day.ago.iso8601, route: "NoSuchController" }
          body = JSON.parse(response.body)

          assert_empty body["data"]
          assert_equal 0, body["meta"]["total"]
        end

        test "hashed_sql finds one query without a window" do
          query = rails_pulse_queries(:analyzed_query)

          get rails_pulse.api_v1_queries_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { hashed_sql: query.hashed_sql }
          body = JSON.parse(response.body)

          assert_equal [ query.id ], body["data"].map { |q| q["id"] }
          assert_equal query.hashed_sql, body["data"].first["hashed_sql"]
          assert_equal 1, body["meta"]["total"]
        end

        test "hashed_sql restricts the stats to that query" do
          seed_operations

          get rails_pulse.api_v1_queries_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { since: 1.day.ago.iso8601, hashed_sql: @users.hashed_sql }
          body = JSON.parse(response.body)

          assert_equal [ @users.id ], body["data"].map { |q| q["id"] }
          assert_equal 1, body["meta"]["total"]
          refute_nil body["data"].first["stats"]
        end

        test "hashed_sql with no match returns an empty page" do
          get rails_pulse.api_v1_queries_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { hashed_sql: "0" * 32 }
          body = JSON.parse(response.body)

          assert_empty body["data"]
          assert_equal 0, body["meta"]["total"]
        end

        private

        def seed_operations
          @users  = rails_pulse_queries(:simple_query)
          @orders = rails_pulse_queries(:analyzed_query)
          request = rails_pulse_requests(:users_request_1)
          now = Time.current
          RailsPulse::Operation.delete_all
          RailsPulse::Summary.delete_all

          RailsPulse::Operation.insert_all!([
            op(request, @orders, 100.0, now - 2.hours, repetition_count: 5, codebase_location: "app/models/order.rb:12"),
            op(request, @orders, 200.0, now - 1.hour, codebase_location: "app/models/order.rb:12"),
            op(request, @users, 180.0, now - 3.hours, codebase_location: "app/models/user.rb:7"),
            op(request, @users, 999.0, now - 3.days)
          ])
        end

        # Executions detail capture folded, in the hour of @users' stored one,
        # with every finished hour since summarized as SummaryJob would.
        def summarize_folded(query, durations)
          hour = 3.hours.ago.beginning_of_hour
          RailsPulse::Rollup.create!(
            rollupable: query, period_start: hour, writer_id: "host:1:folded", count: durations.size,
            sum_duration: durations.sum, min_duration: durations.min, max_duration: durations.max,
            histogram: RailsPulse::DurationHistogram.of(durations).dump
          )
          3.times { |i| RailsPulse::SummaryService.new("hour", hour + i.hours).perform }
          hour
        end

        def windowed(**params)
          get rails_pulse.api_v1_queries_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: params
          JSON.parse(response.body)
        end

        def route_filtered(route)
          get rails_pulse.api_v1_queries_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { since: 1.day.ago.iso8601, route: route }
          JSON.parse(response.body)
        end

        def op(request, query, duration, occurred_at, repetition_count: nil, codebase_location: nil)
          {
            request_id: request.id, query_id: query.id, operation_type: "sql", label: query.normalized_sql,
            duration: duration, occurred_at: occurred_at, start_time: 0.0, repetition_count: repetition_count,
            codebase_location: codebase_location, created_at: occurred_at, updated_at: occurred_at
          }
        end
      end
    end
  end
end
