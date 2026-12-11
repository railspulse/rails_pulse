require "test_helper"

module RailsPulse
  module Api
    module V1
      class RequestsControllerTest < ActionDispatch::IntegrationTest
        VALID_TOKEN = "test-api-token"

        setup do
          RailsPulse.configuration.api_token = VALID_TOKEN
        end

        teardown do
          RailsPulse.configuration.api_token = nil
        end

        test "returns 401 without token" do
          get rails_pulse.api_v1_requests_path

          assert_response :unauthorized
        end

        test "returns 401 with wrong token" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => "wrong" }

          assert_response :unauthorized
        end

        test "returns 200 with correct token" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }

          assert_response :success
        end

        test "returns expected JSON shape" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }
          body = JSON.parse(response.body)

          assert body.key?("data")
          assert body.key?("meta")
        end

        test "serializes request fields" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }
          body = JSON.parse(response.body)
          req = body["data"].first

          %w[id route_id path occurred_at duration status is_error request_uuid controller_action response_size_bytes].each do |k|
            assert_includes req.keys, k
          end
        end

        test "meta total reflects all request records" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }
          body = JSON.parse(response.body)

          assert_equal RailsPulse::Request.count, body["meta"]["total"]
        end

        test "filters by exact status code" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { status: 500 }
          body = JSON.parse(response.body)

          assert_equal 2, body["data"].length
          assert_equal [ 500, 500 ], body["data"].map { |r| r["status"] }
        end

        test "filters by 5xx status class" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { status: "5xx" }
          body = JSON.parse(response.body)

          assert_equal 2, body["data"].length
          body["data"].each { |r| assert r["status"] >= 500 && r["status"] < 600 }
        end

        test "filters by 2xx status class" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { status: "2xx" }
          body = JSON.parse(response.body)

          refute_empty body["data"]
          body["data"].each { |r| assert r["status"] >= 200 && r["status"] < 300 }
        end

        test "filters by since time" do
          cutoff = 100.minutes.ago.iso8601
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { since: cutoff }
          body = JSON.parse(response.body)

          body["data"].each { |r| assert_operator Time.parse(r["occurred_at"]), :>=, 100.minutes.ago }
        end

        test "filters by until time" do
          cutoff = 100.minutes.ago.iso8601
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { until: cutoff }
          body = JSON.parse(response.body)

          body["data"].each { |r| assert_operator Time.parse(r["occurred_at"]), :<=, 100.minutes.ago }
        end

        test "route filters by controller action substring, case-insensitively" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { route: "userscontroller#show" }
          body = JSON.parse(response.body)

          refute_empty body["data"]
          body["data"].each { |r| assert_equal "UsersController#show", r["controller_action"] }
          assert_equal body["data"].length, body["meta"]["total"]
        end

        # Requests recorded today hold `api/users#index`; a caller reading the
        # code passes the class name.
        test "route accepts a Ruby controller name for the stored controller action" do
          route = rails_pulse_routes(:api_users)
          recorded = RailsPulse::Request.create!(route: route, duration: 10.0, status: 200, is_error: false,
            request_uuid: "class-name-filter", controller_action: "api/users#index", occurred_at: 1.hour.ago)

          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { route: "Api::UsersController#index" }
          body = JSON.parse(response.body)

          assert_equal [ recorded.id ], body["data"].map { |r| r["id"] }
          assert_equal 1, body["meta"]["total"]
        end

        # Rows written by early versions hold the class name itself, so the
        # value is matched as given as well as in its recorded form.
        test "route given as a Ruby controller name still matches rows holding the class name" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { route: "UsersController#show" }
          body = JSON.parse(response.body)

          refute_empty body["data"]
          body["data"].each { |r| assert_equal "UsersController#show", r["controller_action"] }
        end

        test "route filters by the route's path" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { route: "/api/users" }
          body = JSON.parse(response.body)

          expected = RailsPulse::Request.joins(:route).where(rails_pulse_routes: { path: "/api/users" }).count

          assert_operator expected, :>, 0
          assert_equal expected, body["meta"]["total"]
          assert_equal [ rails_pulse_routes(:api_users).id ], body["data"].map { |r| r["route_id"] }.uniq
        end

        test "route with no match returns an empty page" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { route: "NoSuchController" }
          body = JSON.parse(response.body)

          assert_empty body["data"]
          assert_equal 0, body["meta"]["total"]
        end

        # The route filter escapes LIKE metacharacters and pairs the pattern
        # with an explicit ESCAPE clause. Without it SQLite treats `_` as a
        # wildcard and an endpoint named for one matches nothing.
        test "route matches an underscore literally" do
          underscored = RailsPulse::Route.create!(http_methods: '["PATCH"]', path: "/evaluation/work_orders", controller_action: "evaluation/work_orders#update")
          decoyed = RailsPulse::Route.create!(http_methods: '["PATCH"]', path: "/evaluation/workXorders", controller_action: "evaluation/workXorders#update")
          [ underscored, decoyed ].each_with_index do |route, index|
            RailsPulse::Request.create!(route: route, duration: 10.0, status: 200, is_error: false,
              request_uuid: "like-escape-#{index}", controller_action: route.controller_action, occurred_at: 1.hour.ago)
          end

          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { route: "work_orders" }
          body = JSON.parse(response.body)

          assert_equal 1, body["meta"]["total"]
          assert_equal [ underscored.id ], body["data"].map { |r| r["route_id"] }
        end

        test "route matches a percent sign literally" do
          route = RailsPulse::Route.create!(http_methods: '["GET"]', path: "/reports/100%", controller_action: "reports#full")
          RailsPulse::Request.create!(route: route, duration: 10.0, status: 200, is_error: false,
            request_uuid: "like-escape-percent", controller_action: route.controller_action, occurred_at: 1.hour.ago)

          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { route: "100%" }
          body = JSON.parse(response.body)

          assert_equal 1, body["meta"]["total"]
          assert_equal [ route.id ], body["data"].map { |r| r["route_id"] }
        end

        # Requests the router did not recognise are stored under their raw
        # path with no controller action.
        test "path_prefix finds unmatched requests under a grouped prefix" do
          matched = seed_unmatched("/wp-admin/setup.php", "/wp-admin/install.php", "/wp-login.php")

          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { path_prefix: "/wp-admin/*", status: "404" }
          body = JSON.parse(response.body)

          assert_equal 2, body["meta"]["total"]
          assert_equal %w[/wp-admin/install.php /wp-admin/setup.php], body["data"].map { |r| r["path"] }.sort
          assert_equal matched.first(2).map(&:id).sort, body["data"].map { |r| r["route_id"] }.sort
        end

        test "path_prefix without a trailing asterisk matches the same requests" do
          seed_unmatched("/wp-admin/setup.php", "/wp-login.php")

          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { path_prefix: "/wp-login.php" }
          body = JSON.parse(response.body)

          assert_equal [ "/wp-login.php" ], body["data"].map { |r| r["path"] }
        end

        test "path_prefix matches an underscore literally" do
          seed_unmatched("/wp_admin/x", "/wpXadmin/x")

          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { path_prefix: "/wp_admin/" }
          body = JSON.parse(response.body)

          assert_equal [ "/wp_admin/x" ], body["data"].map { |r| r["path"] }
        end

        test "path_prefix combines with the route filter" do
          get rails_pulse.api_v1_requests_path,
              headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
              params: { path_prefix: "/api/", route: "/api/users" }
          body = JSON.parse(response.body)

          refute_empty body["data"]
          body["data"].each { |r| assert_equal "/api/users", r["path"] }
        end

        test "returns 400 for a status that is neither a code nor a class" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { status: "failed" }

          assert_response :bad_request
          assert_match(/Invalid status/, JSON.parse(response.body)["error"])
        end

        test "returns 400 when since is not a string" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { since: [ "2026-01-01" ] }

          assert_response :bad_request
          assert_equal "'since' must be a single value", JSON.parse(response.body)["error"]
        end

        test "returns 400 for invalid since time" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { since: "not-a-date" }

          assert_response :bad_request
          assert_includes JSON.parse(response.body)["error"], "Invalid time format for 'since'"
        end

        test "returns 400 for invalid until time" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { until: "not-a-date" }

          assert_response :bad_request
          assert_includes JSON.parse(response.body)["error"], "Invalid time format for 'until'"
        end

        # Parameter Validation
        #
        # Shared by every endpoint through BaseController; exercised here.

        test "reads a time with no zone as UTC" do
          RailsPulse::Request.update_all(occurred_at: Time.utc(2026, 9, 24, 11, 30))
          at_noon = RailsPulse::Request.first
          at_noon.update_columns(occurred_at: Time.utc(2026, 9, 24, 12, 30))

          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
            params: { since: "2026-09-24T12:00:00" }

          assert_equal [ at_noon.id ], JSON.parse(response.body)["data"].map { |r| r["id"] }
        end

        test "refuses a time that is not ISO 8601 rather than guessing" do
          %w[10 yesterday 2026-09-24T12:00:00PST].each do |since|
            get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { since: since }

            assert_response :bad_request, "since=#{since} was accepted"
          end
        end

        test "returns 400 when until is not later than since" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
            params: { since: "2026-09-25T00:00:00Z", until: "2026-09-24T00:00:00Z" }

          assert_response :bad_request
          assert_equal "'until' must be later than 'since'", JSON.parse(response.body)["error"]
        end

        test "returns 400 for a repeated or non-numeric paging value" do
          [ { limit: [ 1, 2 ] }, { offset: { a: 1 } }, { limit: "ten" }, { offset: "-5" } ].each do |params|
            get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: params

            assert_response :bad_request, "#{params} was accepted"
          end
        end

        test "an offset past any table returns an empty page rather than an error" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN },
            params: { offset: "9" * 30 }

          assert_response :success
          assert_empty JSON.parse(response.body)["data"]
        end

        test "accepts a status class in either case" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { status: "5XX" }

          assert_response :success
        end

        test "respects limit parameter" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { limit: 1 }
          body = JSON.parse(response.body)

          assert_equal 1, body["data"].length
        end

        test "respects offset parameter" do
          get rails_pulse.api_v1_requests_path, headers: { "X-Rails-Pulse-Token" => VALID_TOKEN }, params: { offset: 1000 }
          body = JSON.parse(response.body)

          assert_empty body["data"]
        end

        private

        def seed_unmatched(*paths)
          paths.each_with_index.map do |path, index|
            route = RailsPulse::Route.create!(http_methods: '["GET"]', path: path, controller_action: nil)
            RailsPulse::Request.create!(route: route, duration: 2.0, status: 404, is_error: false,
              request_uuid: "unmatched-#{index}", occurred_at: 1.hour.ago)
            route
          end
        end
      end
    end
  end
end
