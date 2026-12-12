require "json"

module RailsPulse
  module Mcp
    module Tools
      class Endpoint < ::MCP::Tool
        extend Helpers

        tool_name "rails_pulse_endpoint"
        description "Detailed performance profile for a single endpoint: latency distribution, error rate and " \
                    "status codes. When the name matches one route, latency and errors cover every request in the " \
                    "period; status codes and recent errors come from its most recent requests. " \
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
              description: "Most recent requests of this endpoint to read for status codes and recent errors (1-500). " \
                           "Latency covers the whole period when one route matches, whatever the limit.",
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
              stats = window_stats(client, window, matching)
              build_profile(endpoint, window, matching, result.dig("meta", "total"), stats)
            end
          end
        end

        # The route's own figures for the whole window, from the routes
        # endpoint, when the requests matched exactly one route. Its path is
        # an exact filter there; the id picks the route out from any that
        # share the path under another controller action.
        private_class_method def self.window_stats(client, window, requests)
          route_ids = requests.map { |r| r["route_id"] }.uniq
          path = requests.first["path"]
          return unless route_ids.size == 1 && route_ids.first && path

          routes = client.get("/routes", window_params(window).merge(path: path, limit: 50))["data"] || []
          routes.find { |route| route["id"] == route_ids.first }&.dig("stats")
        end

        private_class_method def self.build_profile(endpoint, window, requests, total, stats = nil)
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
          if stats
            apply_window_stats(profile, stats)
          elsif profile[:sampled_requests] < profile[:request_count]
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

        # Replaces the sampled page's latency with the route's distribution over
        # the whole window, which summaries keep however long ago it was. When
        # the API withheld it, the sampled figures stay, labelled as such,
        # beside the API's reason.
        private_class_method def self.apply_window_stats(profile, stats)
          distribution = stats["distribution"] || {}

          if distribution["p95_ms"]
            profile[:latency] = {
              avg_ms: distribution["avg_ms"].to_f,
              min_ms: distribution["min_ms"].to_f,
              max_ms: distribution["max_ms"].to_f,
              p50_ms: distribution["p50_ms"].to_f,
              p95_ms: distribution["p95_ms"].to_f,
              p99_ms: distribution["p99_ms"].to_f,
              count: distribution["count"],
              basis: distribution["basis"],
              computed_over: "#{distribution['count']} requests from #{distribution['since'] || 'the first recorded'} " \
                             "to #{distribution['until']}"
            }
          else
            if profile[:sampled_requests] < profile[:request_count]
              profile[:latency][:computed_over] =
                "the #{profile[:sampled_requests]} most recent requests, not all #{profile[:request_count]} in the window"
            end
            profile[:latency][:percentiles_note] = distribution["note"] if distribution["note"]
          end
        end

        private_class_method def self.build_summary(profile)
          parts = []
          parts << if profile[:latency][:basis]
            "#{profile[:latency][:count]} requests"
          else
            "#{profile[:request_count]} requests (#{profile[:sampled_requests]} most recent analyzed)"
          end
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
          if profile[:latency][:percentiles_note]
            steps << "Percentiles cover only the sampled requests: #{profile[:latency][:percentiles_note]}"
          elsif profile[:latency][:computed_over] && !profile[:latency][:basis]
            steps << "Percentiles cover only the sampled requests. Narrow the window with since/until until " \
                     "sampled_requests equals request_count for statistics over the whole window."
          end
          if profile[:latency][:basis] == "approximate"
            steps << "Percentiles are merged from the summaries' duration histograms: each is within about 5% " \
                     "of the true value, and the window is widened to the summary periods it touches (see computed_over)."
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
