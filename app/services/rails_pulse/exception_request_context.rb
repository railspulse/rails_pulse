module RailsPulse
  # Where a failing web request came from: the page that sent it and how it
  # was sent. With Turbo, one endpoint can be reached as a full page load, a
  # Drive visit, a frame load or a stream submission, and each fails differently.
  #
  # Stored on an exception occurrence as a small hash with string keys:
  #   "referrer"    - the Referer header, as a path when it is the app's own
  #                   page (like request_url) and a full URL otherwise, with
  #                   query values run through filter_parameters (or the query
  #                   dropped entirely when config.capture_exception_params is false)
  #   "kind"        - turbo_stream, turbo_frame, turbo_drive, xhr, or the
  #                   request format (html, json, …)
  #   "turbo_frame" - the id of the frame that made the request
  class ExceptionRequestContext
    TURBO_STREAM_MIME = "text/vnd.turbo-stream.html"

    MAX_REFERRER_LENGTH = 2048
    MAX_FIELD_LENGTH    = 255

    KEYS = %w[referrer kind turbo_frame].freeze

    # The key=value pairs Rails itself filters in request.filtered_path.
    QUERY_PAIR = /([^&;=]+)=([^&;]*)/

    KINDS = {
      "turbo_stream" => "Turbo Stream",
      "turbo_frame"  => "Turbo Frame",
      "turbo_drive"  => "Turbo Drive visit",
      "xhr"          => "XHR"
    }.freeze

    class << self
      # Reads the context from request headers: an ActionDispatch::Http::Headers
      # (as in the process_action payload or request.headers) or a Hash keyed
      # by header name. format is the request's format, a Symbol or Mime::Type.
      def from_headers(headers, format: nil)
        return {} if headers.nil?

        frame = header(headers, "Turbo-Frame")
        {
          "referrer"    => relative_to_host(header(headers, "Referer"), header(headers, "Host")),
          "kind"        => kind(headers, format, frame),
          "turbo_frame" => frame
        }.compact
      end

      # Filters and caps a context before it is stored. Unknown keys are
      # dropped; nil when nothing is left.
      def sanitize(context)
        return nil if context.blank?

        context = context.to_h.transform_keys(&:to_s).slice(*KEYS)
        sanitized = {
          "referrer"    => filter_referrer(context["referrer"]),
          "kind"        => cap(context["kind"], MAX_FIELD_LENGTH),
          "turbo_frame" => cap(context["turbo_frame"], MAX_FIELD_LENGTH)
        }.compact

        sanitized.presence
      end

      # "Turbo Frame", "HTML", … for display.
      def kind_label(kind)
        return nil if kind.blank?

        KINDS.fetch(kind.to_s) { kind.to_s.upcase }
      end

      private

      def header(headers, name)
        headers[name].to_s.strip.presence
      end

      # A stream submission inside a frame carries both signals; the stream
      # wins because it decides how the response is rendered, and the frame id
      # is kept separately.
      def kind(headers, format, frame)
        format_name = format_name(format)
        accept = header(headers, "Accept").to_s

        return "turbo_stream" if format_name == "turbo_stream" || accept.include?(TURBO_STREAM_MIME)
        return "turbo_frame" if frame
        return "turbo_drive" if header(headers, "X-Turbo-Request-Id")
        return "xhr" if header(headers, "X-Requested-With") == "XMLHttpRequest"

        format_name
      end

      def relative_to_host(referrer, host)
        return referrer if referrer.nil? || host.nil?

        match = referrer.match(%r{\A[a-z][a-z0-9+.-]*://([^/?#]+)(.*)\z}im)
        return referrer unless match && match[1].casecmp?(host)

        match[2].presence || "/"
      end

      def format_name(format)
        name = format.respond_to?(:to_sym) ? format.to_sym : nil
        name.to_s.presence
      end

      def filter_referrer(url)
        url = url.to_s.strip
        return nil if url.empty?

        url = url.split("#", 2).first
        url = url.sub(%r{\A([a-z][a-z0-9+.-]*://)[^/@]*@}i, '\1[FILTERED]@')
        base, query = url.split("?", 2)

        filtered =
          if query.nil? || !RailsPulse.configuration.capture_exception_params
            base
          else
            "#{base}?#{filter_query(query)}"
          end

        cap(filtered, MAX_REFERRER_LENGTH)
      end

      def filter_query(query)
        filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
        query.gsub(QUERY_PAIR) { filter.filter($1 => $2).first.join("=") }
      end

      def cap(value, length)
        value.to_s.strip.slice(0, length).presence
      end
    end
  end
end
