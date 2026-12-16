module RailsPulse
  module Api
    module V1
      class RoutesController < BaseController
        SORT_COLUMNS = %w[request_count avg_duration error_count].freeze

        def index
          parsed_range = time_range
          return unless parsed_range
          since_start, until_end = parsed_range

          sort = params[:sort].presence
          if sort && !SORT_COLUMNS.include?(sort)
            return render json: { error: "Invalid sort. Valid values: #{SORT_COLUMNS.join(', ')}" }, status: :bad_request
          end

          scope = RailsPulse::Route.all
          # Exact matches, unlike `search`: a route is identified by its path
          # and controller action together, and a substring would also return
          # `/orders/:id/items` for `/orders/:id`.
          scope = scope.where(path: params[:path]) if params[:path].present?
          # A Ruby controller name is read as the controller action it is
          # recorded as, for both the exact match and the search.
          if params[:controller_action].present?
            scope = scope.where(controller_action: RailsPulse::ControllerReference.normalize(params[:controller_action]))
          end
          if params[:search].present?
            term = RailsPulse::LikePattern.containing(RailsPulse::ControllerReference.normalize(params[:search]).downcase)
            scope = scope.where(
              "LOWER(path) LIKE :term #{RailsPulse::LikePattern::CLAUSE} " \
              "OR LOWER(controller_action) LIKE :term #{RailsPulse::LikePattern::CLAUSE}",
              term: term
            )
          end

          if since_start || until_end || sort
            since_start ||= 24.hours.ago if until_end.nil?
            render_with_stats(scope, since_start..until_end, sort || "request_count")
          else
            data, meta = paginated(scope.order(:path, :id))
            render json: { data: data.map { |route| RouteSerializer.serialize(route) }, meta: meta }
          end
        end

        private

        # Ranked over all traffic, from summaries, whatever detail capture
        # stored.
        def render_with_stats(scope, range, sort)
          totals = RailsPulse::WindowTotals.routes(range, subjects: scope)
          with_traffic = totals.call
          # Applied before paging: a route busy enough to qualify can rank
          # below the limit, and dropping it afterwards returns nothing while
          # an answer exists.
          qualifying = with_traffic.select { |total| total.count >= min_requests }
          ranked = qualifying.sort_by { |total| [ -sort_value(total, sort), total.id ] }
          page = ranked.drop(offset).first(limit)
          ids = page.map(&:id)

          routes = RailsPulse::Route.where(id: ids).index_by(&:id)
          distributions = RailsPulse::WindowDistribution.routes(range).call(ids)
          data = page.filter_map do |total|
            route = routes[total.id]
            RouteSerializer.serialize(route, stats: stats_for(total, distributions[total.id])) if route
          end

          meta = { total: ranked.size, limit: limit, offset: offset, window: window_json(totals) }
          # Lets a caller tell "nothing ran in this window" from "nothing ran
          # often enough", which are different next steps, without asking again
          # at a lower threshold.
          if min_requests > 1
            meta[:min_requests] = min_requests
            meta[:routes_with_traffic] = with_traffic.size
          end

          render json: { data: data, meta: meta }
        end

        def sort_value(total, sort)
          case sort
          when "request_count" then total.count
          when "avg_duration"  then total.avg
          when "error_count"   then total.errors
          end
        end

        def min_requests
          integer_param(:min_requests, 1, 1..MAX_INTEGER)
        end

        def stats_for(total, distribution)
          {
            request_count:   total.count,
            avg_duration_ms: total.avg.round(1),
            error_count:     total.errors,
            distribution:    distribution_json(distribution)
          }
        end
      end
    end
  end
end
