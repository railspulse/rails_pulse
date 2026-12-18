module RailsPulse
  class RoutePathNormalizer
    SKIP_PARAMS = %i[controller action format].freeze

    # Only the router can distinguish equal parameter values or tell how
    # many segments a glob consumed. Offline backfills have no matched route.
    def self.for_request(request, path_params)
      pattern = request.route_uri_pattern
      return normalize(request.path, path_params) if pattern.blank? || path_params.empty?

      prefix = request.script_name
      if prefix.present?
        # A plain Rack app reports only the mount. An engine reports its
        # inner pattern, whose parameters must not be substituted in the mount.
        return normalize(request.path, path_params) if pattern == normalize(prefix, path_params)

        inner_keys = pattern.scan(/[:*](\w+)/).flatten.map(&:to_sym)
        prefix = normalize(prefix, path_params.except(*inner_keys))
      end

      path = pattern.delete_suffix("(.:format)").delete_suffix(".:format")
      format = path_params[:format]
      if path != pattern && format && request.path_info.end_with?(".#{format}")
        path = "#{path}.#{format}"
      end

      "#{prefix}#{path}"[0, RailsPulse::Route::MAX_PATH_LENGTH]
    end

    def self.normalize(path, path_params)
      new(path, path_params).normalize
    end

    def initialize(path, path_params)
      @path = path
      @path_params = path_params || {}
    end

    # Cut to the length of the routes.path column. Every route lookup is by
    # this value, so it is bounded here rather than at the insert: a lookup
    # by the full path would never find the row stored under the cut one.
    # Distinct paths sharing their first 255 characters share a route.
    def normalize
      return @path if @path.nil? || @path.empty?

      template[0, RailsPulse::Route::MAX_PATH_LENGTH]
    end

    private

    def template
      if route_params.empty?
        # No path params means the request missed the Rails router (404,
        # middleware short-circuit, mounted Rack app). Bucket dynamic segments
        # to prevent unbounded route cardinality from scanners and bots.
        return bucket_unrecognized_path(@path)
      end

      value_to_keys = build_value_map
      segments = @path.split("/", -1)
      segments.map { |seg| substitute_segment(seg, value_to_keys) }.join("/")
    end

    def route_params
      @route_params ||= @path_params.reject { |k, _| SKIP_PARAMS.include?(k) }
    end

    def build_value_map
      route_params.each_with_object({}) do |(key, value), map|
        str = value.to_s.b
        map[str] ||= []
        map[str] << key
      end
    end

    def substitute_segment(segment, value_to_keys)
      # Exact match — only substitute if unambiguous (one key for this value)
      if (keys = value_to_keys[decode(segment)]) && keys.length == 1
        return ":#{keys.first}"
      end

      # Format extension match: e.g. "42.json" when id="42"
      if segment.include?(".")
        base, ext = segment.split(".", 2)
        if (keys = value_to_keys[decode(base)]) && keys.length == 1
          return ":#{keys.first}.#{ext}"
        end
      end

      segment
    end

    # The path is still percent-encoded but the router hands over decoded
    # parameters, so "/posts/a%20b" has to match id "a b". Decoded only for
    # the lookup: an unmatched segment stays encoded in the stored path.
    # Both sides are compared as bytes because route recognition outside a
    # request returns binary-encoded parameters, a live request UTF-8 ones.
    def decode(segment)
      return segment.b unless segment.include?("%")

      Rack::Utils.unescape_path(segment).b
    end

    # Replace dynamic-looking segments so scanner paths, bot probes, and
    # arbitrary IDs don't create one route row per distinct URL.
    UUID_RE  = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i
    SHA_RE   = /\A[0-9a-f]{40}\z/i
    DIGIT_RE = /\A\d+\z/

    def bucket_unrecognized_path(path)
      segments = path.split("/", -1)
      segments.map! do |seg|
        case seg
        when UUID_RE  then ":uuid"
        when SHA_RE   then ":sha"
        when DIGIT_RE then ":id"
        else seg
        end
      end
      segments.join("/")
    end
  end
end
