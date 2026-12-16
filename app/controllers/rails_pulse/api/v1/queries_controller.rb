module RailsPulse
  module Api
    module V1
      class QueriesController < BaseController
        SORT_COLUMNS = %w[total_duration avg_duration executions max_duration].freeze

        def index
          parsed_range = time_range
          return unless parsed_range
          since_start, until_end = parsed_range

          sort = params[:sort].presence
          if sort && !SORT_COLUMNS.include?(sort)
            return render json: { error: "Invalid sort. Valid values: #{SORT_COLUMNS.join(', ')}" }, status: :bad_request
          end

          # A route filter asks what ran inside the endpoint, so it implies a
          # window the same way a sort does.
          if since_start || until_end || sort || params[:route].present?
            since_start ||= 24.hours.ago if until_end.nil?
            range = since_start..until_end
            sort ||= "total_duration"
            params[:route].present? ? render_route_stats(range, sort) : render_stats(range, sort)
          else
            data, meta = paginated(queries_scope.order(:id))
            render json: { data: data.map { |query| QuerySerializer.serialize(query) }, meta: meta }
          end
        end

        private

        # `hashed_sql` is the key Rails Pulse Cloud holds for a query, so an
        # exact match on it is how a caller gets from Cloud back to the SQL.
        def queries_scope
          scope = RailsPulse::Query.all
          scope = scope.where(hashed_sql: params[:hashed_sql]) if params[:hashed_sql].present?
          scope
        end

        # Ranked over all traffic, from summaries. Only the call sites and the
        # repetition count come from stored operations, which is where they
        # are kept.
        def render_stats(range, sort)
          totals = RailsPulse::WindowTotals.queries(range, subjects: queries_scope)
          ranked = totals.call.sort_by { |total| [ -sort_value(total, sort), total.id ] }
          page = ranked.drop(offset).first(limit)
          ids = page.map(&:id)

          queries = RailsPulse::Query.where(id: ids).index_by(&:id)
          distributions = RailsPulse::WindowDistribution.queries(range).call(ids)
          recent = RailsPulse::RecentOperations.new(ids, totals.since..totals.until)
          details = recent.call

          data = page.filter_map do |total|
            query = queries[total.id]
            QuerySerializer.serialize(query, stats: total_stats(total, details[total.id], distributions[total.id])) if query
          end

          meta = { total: ranked.size, limit: limit, offset: offset, window: window_json(totals) }
          meta[:source_locations_note] = recent_operations_note(recent.per_query)
          render json: { data: data, meta: meta }
        end

        def sort_value(total, sort)
          case sort
          when "total_duration" then total.duration
          when "avg_duration"   then total.avg
          when "executions"     then total.count
          when "max_duration"   then total.max
          end
        end

        def recent_operations_note(per_query)
          "source_locations and max_repetition_count are read from each query's latest stored operations in the " \
            "window, up to #{per_query} of them; the other figures count every execution."
        end

        # Summaries are kept per query, not per query and route, so one
        # route's share of a query is counted from its stored operations.
        def render_route_stats(range, sort)
          base = RailsPulse::Operation.where.not(query_id: nil).where(occurred_at: range)
          base = apply_route_filter(base)
          base = base.where(query_id: queries_scope.select(:id)) if params[:hashed_sql].present?
          total = base.distinct.count(:query_id)

          rows = base
            .group(:query_id)
            # Qualified: the route filter joins requests, which has its own
            # duration column.
            .select(
              "rails_pulse_operations.query_id, COUNT(*) AS executions, " \
              "AVG(rails_pulse_operations.duration) AS avg_duration, " \
              "MAX(rails_pulse_operations.duration) AS max_duration, " \
              "SUM(rails_pulse_operations.duration) AS total_duration, " \
              "MAX(rails_pulse_operations.repetition_count) AS max_repetition_count"
            )
            # query_id breaks ties so offset pages neither repeat nor skip rows.
            .order(Arel.sql("#{sort} DESC, rails_pulse_operations.query_id ASC"))
            .limit(limit)
            .offset(offset)
            .to_a

          queries = RailsPulse::Query.where(id: rows.map(&:query_id)).index_by(&:id)
          locations = source_locations(base, rows.map(&:query_id))
          data = rows.filter_map do |row|
            query = queries[row.query_id]
            QuerySerializer.serialize(query, stats: route_stats(row, locations[row.query_id])) if query
          end

          render json: { data: data, meta: apply_sampled_detail({ total: total, limit: limit, offset: offset }) }
        end

        # Restricts the operations to those issued while serving one route, so
        # "what is slow inside this endpoint" is one call rather than a guess.
        # A bare integer is a route id; anything else matches the controller
        # action or path the way the routes endpoint's search does, with a
        # Ruby controller name read as the controller action it is recorded as.
        def apply_route_filter(scope)
          route = params[:route].to_s
          scope = scope.joins(request: :route)
          return scope.where(rails_pulse_routes: { id: route.to_i }) if route.match?(/\A\d+\z/)

          term = RailsPulse::LikePattern.containing(RailsPulse::ControllerReference.normalize(route).downcase)
          scope.where(
            "LOWER(rails_pulse_routes.controller_action) LIKE :term #{RailsPulse::LikePattern::CLAUSE} " \
            "OR LOWER(rails_pulse_routes.path) LIKE :term #{RailsPulse::LikePattern::CLAUSE}",
            term: term
          )
        end

        # Where each query was issued from, most frequent first. Without this a
        # caller knows a query is slow but not which line of code runs it.
        # Counted over the same operations as the stats, so a query shared
        # across the app names the call sites in this endpoint.
        def source_locations(operations, query_ids, per_query: 3)
          return {} if query_ids.empty?

          counts = operations
            .where(query_id: query_ids)
            .where.not(codebase_location: nil)
            .group("rails_pulse_operations.query_id", "rails_pulse_operations.codebase_location")
            .count

          counts.group_by { |(query_id, _), _| query_id }.transform_values do |entries|
            entries.sort_by { |(_, location), count| [ -count, location ] }
              .first(per_query)
              .map { |(_, location), count| { location: location, count: count } }
          end
        end

        def total_stats(total, detail, distribution)
          {
            executions:           total.count,
            avg_duration_ms:      total.avg.round(1),
            max_duration_ms:      total.max.round(1),
            total_duration_ms:    total.duration.round(1),
            max_repetition_count: detail&.max_repetition_count,
            source_locations:     detail&.source_locations || [],
            distribution:         distribution_json(distribution)
          }
        end

        def route_stats(row, locations)
          {
            executions:           row.executions.to_i,
            avg_duration_ms:      row.avg_duration.to_f.round(1),
            max_duration_ms:      row.max_duration.to_f.round(1),
            total_duration_ms:    row.total_duration.to_f.round(1),
            max_repetition_count: row.max_repetition_count&.to_i,
            source_locations:     locations || [],
            distribution:         { note: ROUTE_DISTRIBUTION_NOTE }
          }
        end

        # Summaries and their histograms are kept per query, not per query and
        # route.
        ROUTE_DISTRIBUTION_NOTE = "Omitted: percentiles are kept per query across every route, not per route. " \
          "Call without route for this query's percentiles over the window.".freeze
      end
    end
  end
end
