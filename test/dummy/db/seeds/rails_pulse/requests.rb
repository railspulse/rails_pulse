module RailsPulse
  module Seeds
    module Requests
      # Routes that owe their time to one expensive query, and the query each
      # one runs. Every other route only runs cheap queries, so the queries
      # index ranks a few clearly expensive statements above many cheap ones
      # and a slow route leads to the query that explains it.
      HEAVY_QUERIES = {
        "/slow" => /LEFT JOIN tags/i,
        "/api_complex" => /FROM \(SELECT/i,
        "/search" => /LOWER\(title\)/i,
        "/api/v1/search" => /LOWER\(title\)/i,
        "/admin/dashboard" => /SUM\(posts\.view_count\)/i,
        "/admin/users" => /SELECT DISTINCT users/i
      }.freeze

      # The route with an N+1: it lists posts and counts the comments of each
      # one with its own query, so that query's page has an N+1 to report.
      N_PLUS_ONE_ROUTE = "/api/v1/posts"
      N_PLUS_ONE_QUERY = /COUNT\(\*\) FROM comments/i
      N_PLUS_ONE_REPETITIONS = (18..42)

      # The route that got slower with the latest deploy, and by how much.
      REGRESSED_ROUTE = "/api_complex"
      REGRESSION_FACTOR = 2.4

      # regression_since: when the latest deploy went out. REGRESSED_ROUTE and
      # its query are slower from then on, so the dashboard has a regression
      # that lines up with a deploy marker.
      def self.seed!(routes, queries, request_count: 5000, regression_since: nil)
        @regression_since = regression_since
        print "Generating #{request_count} requests"

        start_time = SeedConfig.days_ago.days.ago

        # 6-hour performance issue period (2 weeks ago, only if we have enough history)
        slowdown_start = nil
        slowdown_end = nil
        if SeedConfig.days_ago >= 14
          slowdown_start = 2.weeks.ago + 14.hours
          slowdown_end = slowdown_start + 6.hours
        end

        requests_created = []
        request_count.times do |i|
          route = select_route(routes, i, request_count)
          occurred_at = rand(start_time..Time.current)

          duration = calculate_duration(route, occurred_at, slowdown_start, slowdown_end)
          is_error, status = determine_status(route)

          response_size = calculate_response_size(route, status)

          request = ::RailsPulse::Request.create!(
            route: route,
            method: route.http_methods_list.first,
            duration: duration,
            status: status,
            is_error: is_error,
            request_uuid: SecureRandom.uuid,
            controller_action: SeedHelpers.controller_action_for(route),
            occurred_at: occurred_at,
            response_size_bytes: response_size
          )

          create_operations(request, route, queries, occurred_at)
          requests_created << request

          print "." if i % (request_count / 50).ceil == 0
        end

        puts "\nCreated #{requests_created.count} requests with #{::RailsPulse::Operation.count} operations"
        requests_created
      end

      private

      def self.select_route(routes, index, total)
        # 40% chance to select long paths (if they exist) to make them prominent
        if index % 10 < 4
          long_paths = routes.select { |r| r.path.length > 80 }
          long_paths.any? ? long_paths.sample : routes.sample
        else
          routes.sample
        end
      end

      def self.calculate_duration(route, occurred_at, slowdown_start, slowdown_end)
        base = case route.path
        when "/"           then rand(45..110)
        when "/fast"       then rand(5..18)
        when "/slow"       then rand(700..1100)
        when "/error_prone" then rand(20..90)
        when "/search", "/api/v1/search" then rand(260..400)
        when "/api_simple" then rand(8..28)
        when "/api_complex" then rand(380..560)
        when "/admin/dashboard" then rand(300..440)
        when "/admin/users" then rand(220..340)
        when N_PLUS_ONE_ROUTE then rand(170..260)
        when "/sign_in"    then rand(30..80)
        when "/up", "/health", "/robots.txt" then rand(1..5)
        else
                 if route.path.include?("/rails/active_storage/")
                   rand(70..180)
                 elsif route.path.include?("/api/v2/organizations/")
                   rand(60..160)
                 elsif route.path.include?("/webhooks/")
                   rand(35..110)
                 elsif route.path.include?("/admin/system/configuration/")
                   rand(110..280)
                 else
                   rand(15..65)
                 end
        end

        duration = base + rand(-base * 0.3..base * 0.5)
        duration = [ duration, 10 ].max

        # 3× slowdown during performance incident (if configured)
        if slowdown_start && slowdown_end && occurred_at >= slowdown_start && occurred_at <= slowdown_end
          duration *= 3.0
        end
        duration *= REGRESSION_FACTOR if regressed?(route, occurred_at)
        duration
      end

      def self.regressed?(route, occurred_at)
        @regression_since && route.path == REGRESSED_ROUTE && occurred_at >= @regression_since
      end

      def self.calculate_response_size(route, status)
        # Error responses are small (just an error page/body)
        return rand(500..3_000) if status >= 400

        base = case route.path
        when "/"            then rand(8_000..25_000)   # Full HTML page
        when "/fast"        then rand(500..2_000)       # Minimal response
        when "/slow"        then rand(50_000..200_000)  # Large payload (why it's slow)
        when "/error_prone" then rand(1_000..8_000)
        when "/search"      then rand(15_000..60_000)   # Search results page
        when "/api_simple"  then rand(200..2_000)       # Small JSON
        when "/api_complex" then rand(10_000..80_000)   # Large JSON payload
        when "/sign_in"     then rand(3_000..12_000)    # Login form / redirect
        when "/up", "/health", "/robots.txt" then rand(20..200) # Tiny health/static response
        else
          if route.path.include?("/rails/active_storage/")
            rand(20_000..5_000_000)   # File downloads vary widely
          elsif route.path.include?("/api/v2/organizations/")
            rand(5_000..40_000)       # API JSON response
          elsif route.path.include?("/webhooks/")
            rand(100..1_000)          # Webhook acknowledgement
          elsif route.path.include?("/admin/system/configuration/")
            rand(20_000..80_000)      # Admin page with lots of data
          else
            rand(3_000..20_000)
          end
        end

        # Add ±20% jitter
        jitter = rand(-base * 0.2..base * 0.2).to_i
        [ base + jitter, 100 ].max
      end

      def self.determine_status(route)
        error_roll = case route.path
        when "/error_prone" then rand < 0.04
        else rand < 0.005
        end

        status = error_roll ? [ 400, 404, 422, 500, 503 ].sample : [ 200, 201, 204 ].sample
        is_error = status >= 500
        [ is_error, status ]
      end

      def self.create_operations(request, route, queries, occurred_at)
        operation_count = case route.path
        when "/"           then rand(8..15)
        when "/fast"       then rand(1..3)
        when "/slow"       then rand(15..30)
        when "/error_prone" then rand(5..20)
        when "/search"     then rand(6..12)
        when "/api_complex" then rand(10..25)
        else rand(3..8)
        end

        heavy_query = heavy_query_for(route, queries)

        current_time = 0.0
        operation_count.times do |index|
          # A heavy route runs its expensive query once per request.
          operation_type = heavy_query && index.zero? ? "sql" : [ "sql", "template", "controller" ].sample
          query = if operation_type == "sql"
            heavy_query && index.zero? ? heavy_query : select_query(queries, operation_type)
          end
          operation_duration = case operation_type
          when "sql"        then sql_duration(query, regressed: regressed?(route, occurred_at))
          when "template"   then rand(5..40)
          when "controller" then request.duration
          end

          location = codebase_location(operation_type, query, route, request)

          attrs = {
            request: request,
            operation_type: operation_type,
            duration: operation_duration,
            codebase_location: location,
            start_time: current_time,
            occurred_at: occurred_at
          }

          if operation_type == "sql"
            attrs[:actual_sql] = query&.normalized_sql
          else
            attrs[:label] = operation_label(operation_type, request)
          end

          ::RailsPulse::Operation.create!(attrs)

          current_time += operation_duration
        end

        create_n_plus_one(request, queries, occurred_at, current_time) if route.path == N_PLUS_ONE_ROUTE
      end

      # The same query once per listed post, marked the way the tracker marks
      # a query a request repeats.
      def self.create_n_plus_one(request, queries, occurred_at, start_time)
        query = queries.find { |q| q.normalized_sql.match?(N_PLUS_ONE_QUERY) }
        return unless query

        repetitions = rand(N_PLUS_ONE_REPETITIONS)
        repetitions.times do
          duration = sql_duration(query)
          ::RailsPulse::Operation.create!(
            request: request,
            operation_type: "sql",
            actual_sql: query.normalized_sql,
            duration: duration,
            codebase_location: sql_location(query),
            start_time: start_time,
            occurred_at: occurred_at,
            repeated_query_group: query.normalized_sql,
            repetition_count: repetitions
          )
          start_time += duration
        end
      end

      def self.heavy_query_for(route, queries)
        pattern = HEAVY_QUERIES[route.path]
        pattern && queries.find { |q| q.normalized_sql.match?(pattern) }
      end

      def self.heavy?(query)
        HEAVY_QUERIES.values.any? { |pattern| query.normalized_sql.match?(pattern) }
      end

      # The queries any route may run: everything but the expensive ones,
      # which belong to the routes in HEAVY_QUERIES.
      def self.select_query(queries, operation_type)
        return nil unless operation_type == "sql"

        @everyday_queries ||= queries.reject { |q| heavy?(q) }
        @everyday_queries.sample
      end

      # Milliseconds for one execution. Each query shape has its own typical
      # cost, against the default query thresholds (slow 100, very slow 500).
      def self.sql_duration(query, regressed: false)
        low, high = case query&.normalized_sql.to_s
        when /LEFT JOIN tags/i                 then [ 380, 640 ]
        when /FROM \(SELECT/i                  then regressed ? [ 520, 900 ] : [ 170, 310 ]
        when /LOWER\(title\)/i                 then [ 120, 240 ]
        when /SUM\(posts\.view_count\)/i       then [ 110, 190 ]
        when /SELECT DISTINCT users/i          then [ 80, 150 ]
        when /LEFT JOIN/i                      then [ 30, 75 ]
        when /LIKE/i                           then [ 22, 60 ]
        when /created_at [<>]/i                then [ 12, 38 ]
        when /\A\s*(INSERT|UPDATE|DELETE)/i    then [ 3, 12 ]
        when /COUNT\(/i, /ORDER BY/i           then [ 2, 9 ]
        else [ 1, 5 ]
        end
        rand(low..high)
      end

      def self.operation_label(operation_type, request)
        case operation_type
        when "template"   then [ "layouts/application", "home/index", "posts/show", "users/index" ].sample
        when "controller" then request.controller_action
        end
      end

      def self.codebase_location(operation_type, query, route, request)
        case operation_type
        when "sql"       then sql_location(query)
        when "template"  then "app/views/#{route.path.split('/').reject(&:empty?).first || 'home'}/index.html.erb:#{rand(1..20)}"
        when "controller" then "app/controllers/#{route.path.split('/').reject(&:empty?).first || 'home'}_controller.rb:#{rand(5..75)}"
        else "app/controllers/application_controller.rb:10"
        end
      end

      def self.sql_location(query)
        return "app/models/application_record.rb:12" unless query

        case query.normalized_sql
        when /SELECT id, name, email FROM users WHERE id = \?/
          "app/models/user.rb:15"
        when /SELECT \* FROM posts WHERE user_id = \?/
          "app/models/user.rb:23"
        when /COUNT\(\*\) FROM comments/
          "app/models/post.rb:18"
        when /INSERT INTO posts/
          "app/models/post.rb:8"
        when /UPDATE posts SET title/
          "app/models/post.rb:35"
        when /DELETE FROM posts/
          "app/models/post.rb:42"
        when /SELECT \* FROM users WHERE id = \?/
          "app/models/user.rb:18"
        when /SELECT name FROM users$/
          "app/controllers/admin_controller.rb:67"
        when /title LIKE.*content LIKE/
          "app/controllers/search_controller.rb:12"
        when /LEFT JOIN.*LEFT JOIN.*WHERE.*AND.*OR/
          "app/controllers/analytics_controller.rb:45"
        when /COUNT\(DISTINCT posts\.id\)/
          "app/controllers/dashboard_controller.rb:78"
        when /UPDATE posts SET view_count/
          "app/models/post.rb:67"
        when /DELETE FROM comments WHERE created_at/
          "app/jobs/cleanup_job.rb:23"
        else
          "app/models/application_record.rb:12"
        end
      end
    end
  end
end
