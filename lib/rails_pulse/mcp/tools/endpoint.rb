require "json"

module RailsPulse
  module Mcp
    module Tools
      class Endpoint < ::MCP::Tool
        extend Helpers

        tool_name "rails_pulse_endpoint"
        description "Detailed performance profile for a single endpoint, computed from its most recent requests " \
                    "in the period: latency distribution, error rate and status codes. " \
                    "Use this to deep-dive into a specific route's performance."

        annotations(
          read_only_hint: true,
          destructive_hint: false,
          open_world_hint: false
        )

        input_schema(
          properties: {
            endpoint: {
              type: "string",
              description: "Controller action, as the Ruby class name ('CheckoutController#create') or as recorded " \
                           "('checkout#create'), or path (e.g. '/checkout'); case-insensitive substring match. " \
                           "If unknown, use rails_pulse_routes first."
            },
            **Helpers.window_properties("last_7_days"),
            limit: {
              type: "integer",
              description: "Most recent requests of this endpoint to analyze (1-500). More data = more accurate percentiles.",
              default: 200
            }
          },
          required: [ "endpoint" ]
        )

        def self.call(endpoint:, period: "last_7_days", limit: 200, server_context:, **options)
          respond(server_context) do |client|
            window = resolve_window(period: period, since: options[:since], until_time: options[:until])
            limit = limit.to_i.clamp(1, 500)

            # The API matches the endpoint against the request's controller
            # action and its route's path, so the page holds only this
            # endpoint's requests rather than the newest across the app.
            result = client.get("/requests", window_params(window).merge(route: endpoint, limit: limit, offset: 0))
            matching = result["data"] || []

            if matching.empty?
              {
                endpoint: endpoint,
                window: window,
                error: "No requests found matching '#{endpoint}'. Use rails_pulse_routes to see available endpoints."
              }
            else
              build_profile(endpoint, window, matching, result.dig("meta", "total"))
            end
          end
        end

        private_class_method def self.build_profile(endpoint, window, requests, total)
          durations = requests.map { |r| r["duration"].to_f }.sort
          errors = requests.select { |r| r["is_error"] }
          statuses = requests.map { |r| r["status"] }.tally.sort_by { |_, c| -c }
          sorted_by_time = requests.sort_by { |r| r["occurred_at"].to_s }

          # A substring can match several routes ('/users' also matches
          # '/admin/users'). The figures then cover all of them, so the profile
          # is labelled as such and offers no single route_id to drill into.
          routes = requests.group_by { |r| r["route_id"] }
          single = routes.size == 1

          profile = {
            endpoint: single ? (requests.first["controller_action"] || endpoint) : "#{routes.size} routes matching '#{endpoint}'",
            # The handle for the next hop: rails_pulse_queries takes it to show
            # the SQL that ran inside this endpoint.
            route_id: single ? requests.first["route_id"] : nil,
            window: window,
            request_count: total || requests.size,
            sampled_requests: requests.size,
            latency: {
              avg_ms: (durations.sum / durations.size).round(1),
              min_ms: durations.first.round(1),
              max_ms: durations.last.round(1),
              p50_ms: percentile(durations, 50).round(1),
              p95_ms: percentile(durations, 95).round(1),
              p99_ms: percentile(durations, 99).round(1)
            },
            errors: {
              count: errors.size,
              rate: ((errors.size.to_f / requests.size) * 100).round(1)
            },
            status_distribution: statuses.map { |code, count| { status: code, count: count } },
            time_range: {
              first_request: sorted_by_time.first&.dig("occurred_at"),
              last_request: sorted_by_time.last&.dig("occurred_at")
            }
          }

          unless single
            profile[:matched_routes] = routes.map do |route_id, reqs|
              { route_id: route_id, controller_action: reqs.first["controller_action"], sampled_requests: reqs.size }
            end.sort_by { |r| -r[:sampled_requests] }
          end

          # Percentiles are computed over the sampled page, which is the most
          # recent requests rather than the whole window. Said beside the
          # numbers so they are not read as the window's own statistics: a
          # window whose older half was slow reports a much lower p95 here.
          if profile[:sampled_requests] < profile[:request_count]
            profile[:latency][:computed_over] =
              "the #{profile[:sampled_requests]} most recent requests, not all #{profile[:request_count]} in the window"
          end

          # Add recent errors detail if any
          if errors.any?
            profile[:recent_errors] = errors.sort_by { |r| r["occurred_at"].to_s }.reverse.first(5).map do |r|
              {
                status: r["status"],
                duration_ms: r["duration"].to_f.round(1),
                occurred_at: r["occurred_at"]
              }
            end
          end

          profile[:summary] = build_summary(profile)
          profile[:next_steps] = build_next_steps(profile)
          profile
        end

        private_class_method def self.build_summary(profile)
          parts = []
          parts << "#{profile[:request_count]} requests (#{profile[:sampled_requests]} most recent analyzed)"
          parts << "avg #{profile[:latency][:avg_ms]}ms (p95: #{profile[:latency][:p95_ms]}ms)"
          parts << "#{profile[:errors][:rate]}% error rate" if profile[:errors][:count] > 0
          parts.join(", ") + "."
        end

        private_class_method def self.build_next_steps(profile)
          steps = []
          if profile[:matched_routes]
            steps << "'#{profile[:endpoint]}' covers several routes, so these figures mix them. Call rails_pulse_endpoint " \
                     "again with one controller_action from matched_routes, or pass a route_id from it to rails_pulse_queries."
          end
          if profile[:latency][:computed_over]
            steps << "Percentiles cover only the sampled requests. Narrow the window with since/until until " \
                     "sampled_requests equals request_count for statistics over the whole window."
          end
          if profile[:latency][:p95_ms] > 1000
            steps << "P95 latency is over 1s — investigate slow database queries or N+1s in the controller."
          end
          if profile[:latency][:p95_ms] > profile[:latency][:avg_ms] * 3
            steps << "High p95/avg ratio suggests occasional very slow requests — look for intermittent issues."
          end
          if profile[:errors][:rate] > 5
            steps << "Error rate is above 5% — check recent_errors and investigate the failure pattern."
          end
          steps << "Use rails_pulse_errors to see error details for this endpoint." if profile[:errors][:count] > 0
          if profile[:route_id]
            steps << "Call rails_pulse_queries with route: #{profile[:route_id]} for the SQL that ran inside this endpoint and the file and line each query came from."
          end
          steps << "Inspect the controller source code and associated SQL queries for optimization opportunities."
          steps
        end
      end
    end
  end
end
