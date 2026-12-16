require "test_helper"

module RailsPulse
  module Api
    module V1
      class RoutesControllerTest < ActionDispatch::IntegrationTest
        VALID_TOKEN = "test-api-token"

        # The summary fixtures describe traffic the request fixtures don't
        # hold, so each test writes the summaries it needs.
        setup do
          RailsPulse.configuration.api_token = VALID_TOKEN
          RailsPulse::Summary.delete_all
        end

        teardown do
          RailsPulse.configuration.api_token = nil
        end

        test "returns 401 without token" do
          get rails_pulse.api_v1_routes_path

          assert_response :unauthorized
          assert_equal "Unauthorized", JSON.parse(response.body)["error"]
        end

        test "returns 401 with wrong token" do
          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => "wrong" }

          assert_response :unauthorized
        end

        # The deployment credential writes releases; it must not also read
        # telemetry, or splitting the two buys nothing.
        test "returns 401 for the deployment token" do
          RailsPulse.configuration.deployment_token = "deploy-token"
          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => "deploy-token" }

          assert_response :unauthorized
        ensure
          RailsPulse.configuration.deployment_token = nil
        end

        test "returns 401 when token is unconfigured" do
          RailsPulse.configuration.api_token = nil
          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }

          assert_response :unauthorized
        end

        # The schema report names missing tables and columns; the token
        # check must run before it.
        test "returns 401, not the schema report, to an anonymous caller when the schema is outdated" do
          RailsPulse::SchemaCheck.stubs(:current?).returns(false)
          RailsPulse::SchemaCheck.stubs(:missing).returns({ "rails_pulse_events" => [ "table" ] })
          RailsPulse::SchemaCheck.stubs(:warn_once!)

          get rails_pulse.api_v1_routes_path

          assert_response :unauthorized
          assert_equal({ "error" => "Unauthorized" }, JSON.parse(response.body))
        end

        test "returns the JSON schema report to an authenticated caller when the schema is outdated" do
          RailsPulse::SchemaCheck.stubs(:current?).returns(false)
          RailsPulse::SchemaCheck.stubs(:missing).returns({ "rails_pulse_events" => [ "table" ] })
          RailsPulse::SchemaCheck.stubs(:warn_once!)

          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }

          assert_response :service_unavailable
          assert_match(/schema upgrade/, JSON.parse(response.body)["error"])
        end

        test "does not touch the session" do
          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }

          assert_response :success
          assert_nil session[:show_non_tagged]
        end

        test "returns 200 with correct token" do
          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }

          assert_response :success
        end

        test "returns expected JSON shape with data array and meta" do
          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }
          body = JSON.parse(response.body)

          assert body.key?("data")
          assert body.key?("meta")
          assert_equal %w[total limit offset], body["meta"].keys
        end

        test "serializes route fields" do
          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }
          body = JSON.parse(response.body)
          route = body["data"].first

          %w[id http_methods path controller_action tags created_at stats].each { |k| assert_includes route.keys, k }
          assert_nil route["stats"]
        end

        test "routes carry their usual P95 and the lines it gives" do
          record = rails_pulse_routes(:api_users)
          record.update_columns(baseline_p95_duration: 620.0, baseline_periods: 5, baseline_sample_count: 500)

          body = with_configuration(route_thresholds: :auto) do
            get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }
            JSON.parse(response.body)
          end
          row = body["data"].find { |r| r["id"] == record.id }

          assert_in_delta 620.0, row["usual_p95_ms"]
          assert_equal({ "slow_ms" => 620.0, "very_slow_ms" => 1240.0, "critical_ms" => 2480.0, "source" => "baseline" }, row["thresholds"])
        end

        test "routes without enough history have a null usual P95 and the default lines" do
          record = rails_pulse_routes(:api_users)
          record.update_columns(baseline_p95_duration: 620.0, baseline_periods: 2, baseline_sample_count: 500)

          body = with_configuration(route_thresholds: :auto) do
            get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }
            JSON.parse(response.body)
          end
          row = body["data"].find { |r| r["id"] == record.id }

          assert_includes row.keys, "usual_p95_ms"
          assert_nil row["usual_p95_ms"]
          assert_equal({ "slow_ms" => 500.0, "very_slow_ms" => 1500.0, "critical_ms" => 3000.0, "source" => "defaults" }, row["thresholds"])
        end

        test "a threshold hash is the source of every route's lines and leaves the usual P95" do
          rails_pulse_routes(:api_users).update_columns(baseline_p95_duration: 620.0, baseline_periods: 5, baseline_sample_count: 500)

          with_configuration(route_thresholds: { slow: 300, very_slow: 600, critical: 900 }) do
            get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { path: "/api/users", since: 2.days.ago.iso8601 }
          end
          row = JSON.parse(response.body)["data"].first

          assert_in_delta 620.0, row["usual_p95_ms"]
          assert_equal({ "slow_ms" => 300.0, "very_slow_ms" => 600.0, "critical_ms" => 900.0, "source" => "config" }, row["thresholds"])
          assert_not_nil row["stats"]
        end

        test "search filters by path or controller action" do
          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { search: "USERS" }
          body = JSON.parse(response.body)

          assert_equal [ "/api/users" ], body["data"].map { |r| r["path"] }
          assert_equal 1, body["meta"]["total"]
        end

        # A route is identified by its path and controller action together;
        # a substring match would also return the routes nested under it.
        test "path matches exactly, not as a substring" do
          RailsPulse::Route.create!(http_methods: '["GET"]', path: "/api/users/export", controller_action: "api/users#export")

          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { path: "/api/users" }
          body = JSON.parse(response.body)

          assert_equal [ "/api/users" ], body["data"].map { |r| r["path"] }
          assert_equal 1, body["meta"]["total"]
        end

        test "controller_action matches exactly, not as a substring" do
          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { controller_action: "api/users" }
          body = JSON.parse(response.body)

          assert_empty body["data"]

          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { controller_action: "api/users#index" }
          body = JSON.parse(response.body)

          assert_equal [ rails_pulse_routes(:api_users).id ], body["data"].map { |r| r["id"] }
        end

        test "controller_action accepts a Ruby controller name" do
          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { controller_action: "Api::UsersController#index" }
          body = JSON.parse(response.body)

          assert_equal [ rails_pulse_routes(:api_users).id ], body["data"].map { |r| r["id"] }
        end

        test "search accepts a Ruby controller name" do
          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { search: "Api::UsersController" }
          body = JSON.parse(response.body)

          assert_equal [ rails_pulse_routes(:api_users).id ], body["data"].map { |r| r["id"] }
          assert_equal 1, body["meta"]["total"]
        end

        test "path and controller_action must both match" do
          get rails_pulse.api_v1_routes_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { path: "/api/users", controller_action: "api/posts#create" }
          body = JSON.parse(response.body)

          assert_empty body["data"]
          assert_equal 0, body["meta"]["total"]
        end

        test "path and controller_action restrict the stats to that route" do
          get rails_pulse.api_v1_routes_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { since: 20.hours.ago.iso8601, path: "/api/users", controller_action: "api/users#index" }
          body = JSON.parse(response.body)

          assert_equal [ "/api/users" ], body["data"].map { |r| r["path"] }
          assert_equal 1, body["meta"]["total"]
          assert_equal 5, body["data"].first["stats"]["request_count"]
        end

        # min_requests is applied before the LIMIT, so a qualifying route that
        # ranks below the limit is still reachable. Filtering the page after
        # the fact returned nothing here.
        test "min_requests keeps a busy route that ranks below the limit" do
          busy = RailsPulse::Route.create!(http_methods: '["GET"]', path: "/busy", controller_action: "busy#index")
          12.times do |i|
            RailsPulse::Request.create!(route: busy, duration: 5.0, status: 200, is_error: false,
              request_uuid: "min-req-busy-#{i}", controller_action: "busy#index", occurred_at: 1.hour.ago)
          end
          3.times do |i|
            rare = RailsPulse::Route.create!(http_methods: '["GET"]', path: "/rare#{i}", controller_action: "rare#{i}#index")
            RailsPulse::Request.create!(route: rare, duration: 10_000.0, status: 200, is_error: false,
              request_uuid: "min-req-rare-#{i}", controller_action: "rare#{i}#index", occurred_at: 1.hour.ago)
          end

          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
            params: { since: 2.hours.ago.iso8601, sort: "avg_duration", limit: 3, min_requests: 10 }
          body = JSON.parse(response.body)

          assert_equal [ "/busy" ], body["data"].map { |r| r["path"] }
          assert_equal 1, body["meta"]["total"]
        end

        test "min_requests reports how many routes had traffic" do
          route = RailsPulse::Route.create!(http_methods: '["GET"]', path: "/quiet", controller_action: "quiet#index")
          RailsPulse::Request.create!(route: route, duration: 5.0, status: 200, is_error: false,
            request_uuid: "min-req-quiet", controller_action: "quiet#index", occurred_at: 1.hour.ago)

          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
            params: { since: 2.hours.ago.iso8601, sort: "avg_duration", min_requests: 1_000_000 }
          body = JSON.parse(response.body)

          assert_empty body["data"]
          assert_equal 0, body["meta"]["total"]
          assert_equal 1_000_000, body["meta"]["min_requests"]
          assert_operator body["meta"]["routes_with_traffic"], :>, 0
        end

        test "min_requests is absent from meta when unset" do
          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
            params: { since: 2.hours.ago.iso8601, sort: "avg_duration" }
          body = JSON.parse(response.body)

          refute_includes body["meta"].keys, "min_requests"
          refute_includes body["meta"].keys, "routes_with_traffic"
        end

        # LIKE metacharacters are escaped and paired with an explicit ESCAPE
        # clause, so a search term containing one matches it literally rather
        # than as a wildcard. SQLite has no default escape character, so
        # without the clause these searches silently return nothing.

        # Many HTTP clients send Content-Type: application/json on every
        # request. Rails' parameter wrapping would then add a `route` hash,
        # which the endpoint must not mistake for its own filter.
        test "a GET sent as JSON is answered like any other" do
          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, as: :json

          assert_response :success
        end

        test "returns 400 for a repeated search rather than failing" do
          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { search: [ "a" ] }

          assert_response :bad_request
        end

        test "search matches an underscore literally" do
          RailsPulse::Route.create!(http_methods: '["PATCH"]', path: "/evaluation/work_orders", controller_action: "evaluation/work_orders#update")
          RailsPulse::Route.create!(http_methods: '["PATCH"]', path: "/evaluation/workXorders", controller_action: "evaluation/workXorders#update")

          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { search: "work_orders" }
          body = JSON.parse(response.body)

          assert_equal [ "/evaluation/work_orders" ], body["data"].map { |r| r["path"] }
        end

        test "search matches a percent sign literally" do
          RailsPulse::Route.create!(http_methods: '["GET"]', path: "/reports/100%", controller_action: "reports#full")

          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { search: "100%" }
          body = JSON.parse(response.body)

          assert_equal [ "/reports/100%" ], body["data"].map { |r| r["path"] }
        end

        test "search matches the escape character literally" do
          RailsPulse::Route.create!(http_methods: '["GET"]', path: "/alerts/urgent!", controller_action: "alerts#urgent")

          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { search: "urgent!" }
          body = JSON.parse(response.body)

          assert_equal [ "/alerts/urgent!" ], body["data"].map { |r| r["path"] }
        end

        test "search matches a backslash literally" do
          RailsPulse::Route.create!(http_methods: '["GET"]', path: "/files/a\\b", controller_action: "files#show")

          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { search: "a\\b" }
          body = JSON.parse(response.body)

          assert_equal [ "/files/a\\b" ], body["data"].map { |r| r["path"] }
        end

        test "returns 400 for invalid sort" do
          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { sort: "bogus" }

          assert_response :bad_request
        end

        test "time range adds request stats ordered by request count" do
          get rails_pulse.api_v1_routes_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { since: 20.hours.ago.iso8601 }
          body = JSON.parse(response.body)

          assert_response :success
          assert_equal [ "/api/users", "/api/posts", "/api/other" ], body["data"].map { |r| r["path"] }
          assert_equal 3, body["meta"]["total"]

          users = body["data"].first

          assert_equal "api/users#index", users["controller_action"]
          assert_equal 5, users["stats"]["request_count"]
          assert_in_delta 1320.1, users["stats"]["avg_duration_ms"]
          assert_equal 1, users["stats"]["error_count"]
          assert_equal 0, body["data"].second["stats"]["error_count"]
        end

        # The distribution covers the whole window, read from the summaries'
        # histograms, so a before/after comparison reads the same population
        # however long ago it was and whatever cleanup has deleted since.
        test "time range adds the window's distribution to route stats" do
          hour = summarized_route_hour([ 100.0, 200.0, 300.0, 400.0, 500.0 ])
          RailsPulse::Request.where(route: @window_route).delete_all
          RailsPulse::Request.create!(route: @window_route, duration: 50.0, status: 200, request_uuid: "window-kept",
                                      occurred_at: hour + 30.minutes)

          get rails_pulse.api_v1_routes_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { since: hour.iso8601, until: (hour + 1.hour).iso8601, path: "/window" }
          distribution = JSON.parse(response.body)["data"].first["stats"]["distribution"]

          assert_equal 5, distribution["count"]
          assert_in_delta 300.0, distribution["avg_ms"]
          assert_in_delta 100.0, distribution["min_ms"]
          assert_in_delta 500.0, distribution["max_ms"]
          assert_in_delta 300.0, distribution["p50_ms"], 300.0 * 0.05
          assert_in_delta 480.0, distribution["p95_ms"], 480.0 * 0.05
          assert_equal "approximate", distribution["basis"]
          assert_equal hour.utc.iso8601, distribution["since"]
        end

        test "time range counts folded requests and their errors" do
          hour = summarized_route_hour([ 100.0, 300.0 ])
          RailsPulse::Rollup.create!(
            rollupable: @window_route, period_start: hour, writer_id: "host:1:folded", count: 98, error_count: 4,
            sum_duration: 980.0, min_duration: 10.0, max_duration: 10.0,
            histogram: RailsPulse::DurationHistogram.of([ 10.0 ] * 98).dump
          )
          RailsPulse::SummaryService.new("hour", hour).perform

          get rails_pulse.api_v1_routes_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { since: (hour + 5.minutes).iso8601, until: (hour + 1.hour).iso8601, path: "/window" }
          body = JSON.parse(response.body)
          stats = body["data"].first["stats"]

          assert_equal 100, stats["request_count"]
          assert_equal 4, stats["error_count"]
          assert_in_delta 13.8, stats["avg_duration_ms"]
          assert_equal({ "since" => hour.utc.iso8601, "until" => (hour + 1.hour).utc.iso8601 }, body["meta"]["window"])
          refute_includes body["meta"].keys, "sampled_detail"
        end

        test "the distribution is withheld with a reason when a summary in the window has no histogram" do
          hour = summarized_route_hour([ 100.0, 200.0 ])
          RailsPulse::Summary.where(period_start: hour).update_all(histogram: nil)

          get rails_pulse.api_v1_routes_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { since: hour.iso8601, until: (hour + 1.hour).iso8601, path: "/window" }
          distribution = JSON.parse(response.body)["data"].first["stats"]["distribution"]

          refute_includes distribution.keys, "p95_ms"
          assert_includes distribution["note"], "duration histograms"
        end

        test "sort by error_count without since defaults to the last 24 hours" do
          get rails_pulse.api_v1_routes_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { sort: "error_count" }
          body = JSON.parse(response.body)

          # /api/users and /api/other each had one error in the last 24 hours.
          assert_equal [ "/api/other", "/api/users" ], body["data"].first(2).map { |r| r["path"] }.sort
          assert_equal 1, body["data"].first["stats"]["error_count"]
        end

        test "search combines with stats and pagination" do
          get rails_pulse.api_v1_routes_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { since: 20.hours.ago.iso8601, search: "posts", limit: 1 }
          body = JSON.parse(response.body)

          assert_equal [ "/api/posts" ], body["data"].map { |r| r["path"] }
          assert_equal 1, body["meta"]["total"]
        end

        test "routes without traffic in the window are omitted" do
          get rails_pulse.api_v1_routes_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { since: 10.minutes.ago.iso8601 }
          body = JSON.parse(response.body)

          assert_empty body["data"]
          assert_equal 0, body["meta"]["total"]
        end

        test "meta total reflects all route records" do
          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }
          body = JSON.parse(response.body)

          assert_equal RailsPulse::Route.count, body["meta"]["total"]
        end

        test "respects limit parameter" do
          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { limit: 1 }
          body = JSON.parse(response.body)

          assert_equal 1, body["data"].length
          assert_equal 1, body["meta"]["limit"]
        end

        test "respects offset parameter" do
          get rails_pulse.api_v1_routes_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { offset: 1000 }
          body = JSON.parse(response.body)

          assert_empty body["data"]
          assert_equal RailsPulse::Route.count, body["meta"]["total"]
        end

        private

        # Requests on a route of their own in one finished hour, summarized
        # as SummaryJob would.
        def summarized_route_hour(durations)
          hour = 3.hours.ago.beginning_of_hour
          @window_route = RailsPulse::Route.create!(http_methods: '["GET"]', path: "/window", controller_action: "window#show")
          durations.each_with_index do |duration, i|
            RailsPulse::Request.create!(route: @window_route, duration: duration, status: 200,
                                        request_uuid: "window-#{i}", occurred_at: hour + i.minutes)
          end
          RailsPulse::SummaryService.new("hour", hour).perform
          hour
        end
      end
    end
  end
end
