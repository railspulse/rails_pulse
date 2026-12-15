module RailsPulse
  module Mcp
    module Tools
      class Routes < ::MCP::Tool
        extend Helpers

        tool_name "rails_pulse_routes"
        description "List the application's tracked routes/endpoints with request volume, average latency, and error " \
                    "counts for a period. Use this to discover endpoint names before calling rails_pulse_endpoint. " \
                    "usual_p95_ms is each route's own normal P95 (null without enough history) and thresholds its " \
                    "slow, very slow and critical lines."

        annotations(
          read_only_hint: true,
          destructive_hint: false,
          open_world_hint: false
        )

        input_schema(
          properties: {
            **Helpers.window_properties("last_7_days"),
            search: {
              type: "string",
              description: "Case-insensitive substring match on path or controller action (e.g. 'checkout'). " \
                           "A Ruby class name ('Api::OrdersController') is matched as the recorded 'api/orders'."
            },
            path: {
              type: "string",
              description: "Exact route path, e.g. '/orders/:id'. With controller_action, identifies one route " \
                           "the way Rails Pulse Cloud does."
            },
            controller_action: {
              type: "string",
              description: "Exact controller action, as recorded ('api/orders#show') or as the Ruby class name " \
                           "('Api::OrdersController#show')"
            },
            limit: {
              type: "integer",
              description: "Maximum number of routes (1-100)",
              default: 50
            },
            sort: {
              type: "string",
              description: "Order by 'request_count' (default), 'avg_duration', or 'error_count'",
              default: "request_count"
            }
          }
        )

        def self.call(period: "last_7_days", search: nil, path: nil, controller_action: nil, limit: 50, sort: "request_count", server_context:, **options)
          respond(server_context) do |client|
            window = resolve_window(period: period, since: options[:since], until_time: options[:until])
            limit = limit.to_i.clamp(1, 100)

            params = window_params(window).merge(sort: sort, limit: limit)
            params[:search] = search if search
            params[:path] = path if path
            params[:controller_action] = controller_action if controller_action
            result = client.get("/routes", params)

            routes = (result["data"] || []).map { |r| format_route(r) }

            {
              window: measured_window(window, result),
              sort: sort,
              total_routes: result.dig("meta", "total") || routes.size,
              routes: routes,
              summary: build_summary(routes, search),
              next_steps: [
                "Pass a route's controller_action (e.g. 'checkouts#create') to rails_pulse_endpoint for a full profile.",
                "Routes with traffic but no controller_action are usually engine or Rack endpoints."
              ]
            }
          end
        end

        private_class_method def self.format_route(route)
          stats = route["stats"] || {}
          {
            id: route["id"],
            http_methods: route["http_methods"],
            path: route["path"],
            controller_action: route["controller_action"],
            request_count: stats["request_count"],
            avg_duration_ms: stats["avg_duration_ms"],
            p95_duration_ms: stats.dig("distribution", "p95_ms"),
            usual_p95_ms: route["usual_p95_ms"],
            thresholds: route["thresholds"],
            error_count: stats["error_count"],
            tags: route["tags"]
          }
        end

        private_class_method def self.build_summary(routes, search)
          if routes.empty?
            return search ? "No routes matching '#{search}' had traffic in this period." : "No routes had traffic in this period."
          end

          busiest = routes.max_by { |r| r[:request_count].to_i }
          parts = [ "#{routes.size} route(s) with traffic" ]
          parts << "Busiest: #{busiest[:controller_action] || busiest[:path]} (#{busiest[:request_count]} requests)"
          slowest = routes.max_by { |r| r[:avg_duration_ms].to_f }
          parts << "Slowest: #{slowest[:controller_action] || slowest[:path]} (avg #{slowest[:avg_duration_ms]}ms)" if slowest
          parts.join(". ") + "."
        end
      end
    end
  end
end
