module RailsPulse
  class Configuration
    # Settings for sending summaries to Rails Pulse Cloud, read as
    # `config.cloud.api_key` and so on. Sending is off unless both api_key
    # and application are set.
    class CloudSettings
      DEFAULT_URL = "https://ingest.railspulse.com".freeze
      # The prefix every Cloud key carries, so a leaked one is recognisable
      # and api_token cannot be pasted here by mistake.
      API_KEY_PREFIX = "rpc_".freeze
      APPLICATION_FORMAT = /\A[a-z0-9][a-z0-9-]{0,62}\z/
      MAX_ENVIRONMENT_LENGTH = 64
      MAX_HOST_LABEL_LENGTH = 255

      attr_accessor :api_key, :url, :application, :environment, :host_label

      def initialize
        @api_key = nil
        @url = DEFAULT_URL
        @application = nil
        @environment = Rails.env.to_s
        @host_label = ENV["RAILS_PULSE_HOST_LABEL"].presence
      end

      def enabled?
        api_key.present? && application.present?
      end

      def to_h
        { api_key: api_key, url: url, application: application, environment: environment, host_label: host_label }
      end

      def ==(other)
        other.is_a?(CloudSettings) && to_h == other.to_h
      end

      # The key is left out so it does not end up in a log or console.
      def inspect
        "#<#{self.class.name} #{to_h.merge(api_key: api_key.present? ? "[FILTERED]" : nil).inspect}>"
      end

      def validate!
        if !api_key.nil? && !(api_key.is_a?(String) && api_key.start_with?(API_KEY_PREFIX) && api_key.length > API_KEY_PREFIX.length)
          raise ArgumentError, "cloud.api_key must be a Rails Pulse Cloud key starting with #{API_KEY_PREFIX}, or nil"
        end

        unless http_url?(url)
          raise ArgumentError, "cloud.url must be an http or https URL, got #{url.inspect}"
        end

        if !application.nil? && !(application.is_a?(String) && application.match?(APPLICATION_FORMAT))
          raise ArgumentError, "cloud.application must be the Application's slug in Rails Pulse Cloud " \
                               "(lowercase letters, digits and dashes), got #{application.inspect}"
        end

        unless environment.is_a?(String) && environment.present? && environment.length <= MAX_ENVIRONMENT_LENGTH
          raise ArgumentError, "cloud.environment must be a name of 1 to #{MAX_ENVIRONMENT_LENGTH} characters, got #{environment.inspect}"
        end

        if !host_label.nil? && !(host_label.is_a?(String) && host_label.present? && host_label.length <= MAX_HOST_LABEL_LENGTH)
          raise ArgumentError, "cloud.host_label must be a name of 1 to #{MAX_HOST_LABEL_LENGTH} characters, or nil"
        end
      end

      private

      def http_url?(value)
        uri = URI.parse(value.to_s)
        uri.is_a?(URI::HTTP) && uri.host.present?
      rescue URI::InvalidURIError
        false
      end
    end

    attr_writer   :ignored_routes
    attr_accessor :enabled,
                  :api_token,
                  :api_free_text,
                  :deployment_token,
                  :ignored_requests,
                  :ignored_queries,
                  :ignored_jobs,
                  :ignored_queues,
                  :track_assets,
                  :track_jobs,
                  :track_exceptions,
                  :capture_exception_params,
                  :exception_message_filter,
                  :exception_request_headers,
                  :exception_context,
                  :operation_label_filter,
                  :capture_actual_sql,
                  :custom_asset_patterns,
                  :mount_path,
                  :full_retention_period,
                  :event_retention_period,
                  :event_retention_exempt_kinds,
                  :archiving_enabled,
                  :connects_to,
                  :authentication_enabled,
                  :authentication_method,
                  :authorize,
                  :standalone_authentication_method,
                  :authentication_redirect_path,
                  :tags,
                  :default_disabled_tags,
                  :job_tracking_mode,
                  :job_adapters,
                  :capture_job_arguments,
                  :mount_dashboard,
                  :return_to_app_url,
                  :logger,
                  :async,
                  :async_queue_size,
                  :service_level_objectives,
                  :query_service_level_objectives,
                  :warn_on_stale_summaries,
                  :schema_check_enabled,
                  :baseline_window,
                  :comparison_window,
                  :hourly_summary_retention,
                  :time_zone

    # Two credentials, so a token handed to a coding agent cannot write.
    # api_token reads the JSON API; deployment_token records deployment
    # markers. Setting both to the same value restores single-token behaviour.
    #
    # deployment_api_token is the pre-0.5 name for the deployment credential
    # and still writes deployments, which is all it ever authorized.
    alias_method :deployment_api_token, :deployment_token
    alias_method :deployment_api_token=, :deployment_token=

    # What the JSON API, and so the CLI and MCP server, does with fields that
    # hold free text recorded from the app (exception and job error messages,
    # request URLs and parameters, what config.exception_context returned).
    # :redact replaces each stored value with
    # RailsPulse::Api::V1::FreeText::MARKER, whatever was sanitized when it
    # was written.
    API_FREE_TEXT_MODES = %i[include redact].freeze

    # Request headers stored with each exception occurrence unless the host
    # sets config.exception_request_headers. Named by Rack env key; header
    # names such as "Accept-Language" are accepted too.
    DEFAULT_EXCEPTION_REQUEST_HEADERS = %w[
      HTTP_ACCEPT HTTP_ACCEPT_CHARSET HTTP_ACCEPT_ENCODING HTTP_ACCEPT_LANGUAGE
      HTTP_CACHE_CONTROL HTTP_CONNECTION CONTENT_LENGTH PATH_INFO HTTP_RANGE
      REQUEST_METHOD REQUEST_PATH SERVER_NAME SERVER_PORT SERVER_PROTOCOL
    ].freeze

    # Override the attr_accessor setter to track explicit assignment.
    # The default (enabled in production) should not trigger a warning
    # when no authentication_method is configured — only an explicit
    # opt-in without a method should warn.
    def authentication_enabled=(value)
      @authentication_enabled_explicitly_set = true
      @authentication_enabled = value
    end

    # Read-only access to thresholds (use setters for validation)
    attr_reader :cloud

    attr_reader :route_thresholds,
                :request_thresholds,
                :query_thresholds,
                :job_thresholds,
                :exception_thresholds,
                :max_table_records,
                :regression_thresholds,
                :store_full_details,
                :full_details_per_hour,
                :thresholds_at_previous_defaults

    STORE_FULL_DETAILS_MODES = %i[auto all].freeze

    # The fixed lines every install template wrote before thresholds became
    # automatic. A host hash equal to one of these was left at the template's
    # value rather than chosen, so it means :auto (decision 0025).
    PREVIOUS_THRESHOLD_DEFAULTS = {
      route_thresholds:   { slow: 500, very_slow: 1500, critical: 3000 },
      request_thresholds: { slow: 700, very_slow: 2000, critical: 4000 },
      query_thresholds:   { slow: 100, very_slow: 500, critical: 1000 },
      job_thresholds:     { slow: 5_000, very_slow: 30_000, critical: 60_000 }
    }.freeze

    # :auto keeps up to full_details_per_hour requests per route an hour in
    # full, errors and slow ones first (RailsPulse::DetailCapture); :all keeps
    # every request. Decision 0022.
    def store_full_details=(value)
      mode = value.is_a?(String) ? value.to_sym : value
      if value.is_a?(Hash)
        raise ArgumentError, "store_full_details no longer takes a threshold hash: set config.store_full_details = :auto, " \
                             "which keeps up to config.full_details_per_hour requests per route an hour in full, " \
                             "errors and slow ones first"
      end
      unless STORE_FULL_DETAILS_MODES.include?(mode)
        raise ArgumentError, "store_full_details must be :auto or :all, got #{value.inspect}"
      end

      @store_full_details = mode
    end

    def full_details_per_hour=(value)
      unless value.is_a?(Integer) && value.positive?
        raise ArgumentError, "full_details_per_hour must be a positive whole number, got #{value.inspect}"
      end

      @full_details_per_hour = value
    end

    # True when the requests table holds only the requests kept in full, so
    # pages and the API that read it say their lists are a sample.
    def sampled_detail?
      @store_full_details == :auto
    end

    # "up to 60 requests per route an hour, errors and slow ones first", or
    # "every request" under :all, for the status task and the storage page.
    def full_details_description
      return "every request" unless sampled_detail?

      "up to #{@full_details_per_hour} requests per route an hour, errors and slow ones first"
    end

    def initialize
      @enabled = true
      @api_free_text = :include
      @cloud = CloudSettings.new
      # :auto judges each route, query and job against its own baseline
      # (RailsPulse::Thresholds); a hash applies the same lines to all.
      @route_thresholds = :auto
      @request_thresholds = nil
      @query_thresholds = :auto
      @job_thresholds = :auto
      @thresholds_at_previous_defaults = []
      # Exception thresholds are occurrence counts over the dashboard period,
      # not durations — an exception has no duration.
      @exception_thresholds = { warning: 10, critical: 100 }
      @ignored_routes = []
      @ignored_requests = []
      @ignored_queries = []
      @operation_label_filter = nil
      @ignored_jobs = []
      @ignored_queues = []
      @track_assets = false
      @track_jobs = false
      # Off unless the host initializer opts in. The install template sets true
      # for new apps; existing 0.3.3 initializers omit this key, so a true
      # default would start capturing exception messages (unfiltered) on upgrade.
      @track_exceptions = false
      @capture_exception_params = true
      # Optional host hook applied to every captured exception message after
      # the built-in filter_parameters redaction. nil means no extra filtering.
      @exception_message_filter = nil
      @exception_request_headers = DEFAULT_EXCEPTION_REQUEST_HEADERS.dup
      # Optional host hook that receives the controller of a failing request
      # and returns a Hash to store with the occurrence (user id, account, …).
      @exception_context = nil
      # Off by default — actual_sql contains unparameterized SQL on mysql2
      # (prepared_statements: false) and PG behind PgBouncer transaction mode.
      # Inline literals (emails, passwords) would be stored in plaintext.
      @capture_actual_sql = false
      @custom_asset_patterns = []
      @mount_path = nil
      @full_retention_period = 30.days
      @event_retention_period = 90.days
      @event_retention_exempt_kinds = []
      @archiving_enabled = true
      @max_table_records = {
        rails_pulse_operations: 100_000,
        rails_pulse_requests: 50_000,
        rails_pulse_job_runs: 50_000,
        rails_pulse_queries: 10_000,
        rails_pulse_routes: 1_000,
        rails_pulse_jobs: 1_000,
        rails_pulse_exception_occurrences: 50_000,
        rails_pulse_exception_groups: 10_000,
        rails_pulse_deployments: 1_000
      }
      @connects_to = nil
      @authentication_enabled = !(Rails.env.development? || Rails.env.test?)
      @authentication_enabled_explicitly_set = false
      @authentication_method = nil
      # Fail-closed predicate: ->(controller) { true to allow }. Anything
      # falsy is a 403. Runs after authentication_method, if both are set.
      @authorize = nil
      # Used instead of authentication_method / authorize by the standalone
      # dashboard server, where host session helpers are unavailable. nil
      # means HTTP Basic against RAILS_PULSE_USERNAME / RAILS_PULSE_PASSWORD.
      @standalone_authentication_method = nil
      @authentication_redirect_path = "/"
      @tags = [ "ignored", "critical", "experimental" ]
      # Tags hidden in a dashboard session that has not saved its own Tag
      # Visibility yet. Each must also appear in tags.
      @default_disabled_tags = []
      @job_tracking_mode = :universal
      @job_adapters = {
        sidekiq: { enabled: true, track_queue_depth: false },
        solid_queue: { enabled: true, track_recurring: false },
        good_job: { enabled: true, track_cron: false },
        delayed_job: { enabled: true },
        resque: { enabled: true }
      }
      @capture_job_arguments = false

      # Dashboard settings
      @mount_dashboard = true
      # The zone summaries are cut in and the dashboard and API display.
      # nil follows Time.zone, which is the host's config.time_zone unless
      # something sets it per request or per job.
      @time_zone = nil
      @return_to_app_url = "/"
      @logger = nil

      # Tracking mode settings. With async, one writer thread per process
      # drains a queue of this many pending requests; when it is full the
      # newest request is dropped rather than blocking the host.
      @async = true
      @async_queue_size = 1_000

      # Service Level Objectives (default: [] = no SLOs configured)
      @service_level_objectives = []
      @query_service_level_objectives = []

      # Show a warning banner when summaries haven't been generated recently
      @warn_on_stale_summaries = true

      # Pause tracking and gate the dashboard when the tables are behind this
      # gem version (see RailsPulse::SchemaCheck). Off only as an escape hatch.
      @schema_check_enabled = true

      # Historical comparison. The baseline is the traffic-weighted metric across
      # `baseline_window` of day summaries; `comparison_window` is the recent
      # slice measured against it.
      @baseline_window   = 28.days
      @comparison_window = 1.day

      # Hourly summaries are what give a change point its precision. They are
      # pruned aggressively because the 1-day UI view is all that reads them, so
      # raising this is the knob that buys hour-accurate change points further
      # back, at the cost of summary-table growth.
      @hourly_summary_retention = 7.days

      # Deterministic regression rules. A change must clear both the ratio and
      # the absolute floor: without the floor, 2ms to 4ms reports as a 100%
      # regression. min_samples keeps low-traffic routes from generating noise.
      @regression_thresholds = {
        ratio:                1.5,
        min_delta_ms:         50.0,
        min_delta_rate:       1.0,
        min_samples:          100,
        min_baseline_periods: 3
      }

      # Development keeps every request, since a developer clicking around
      # expects to open each one. Decision 0022.
      @store_full_details = Rails.env.development? ? :all : :auto
      @full_details_per_hour = 60

      # Validate defaults eagerly so that a misconfigured initializer raises at
      # boot time rather than at the first request. Auth settings are not
      # validated against defaults — only when the user explicitly enables
      # authentication without configuring a method.
      validate_configuration!
    end

    # The configured zone as an ActiveSupport::TimeZone, or nil when Rails
    # Pulse follows Time.zone.
    def resolved_time_zone
      return if @time_zone.nil?

      @time_zone.is_a?(ActiveSupport::TimeZone) ? @time_zone : ActiveSupport::TimeZone[@time_zone]
    end

    # Custom setters for thresholds with validation to prevent SQL injection
    # via configuration values interpolated into queries
    def route_thresholds=(value)
      @thresholds_at_previous_defaults -= [ :route_thresholds ]
      @route_thresholds = subject_thresholds(value, "route_thresholds")
    end

    # Deprecated: route_thresholds judges individual requests too. A custom
    # hash still applies to individual requests while route_thresholds is a
    # hash, for one release.
    def request_thresholds=(value)
      @thresholds_at_previous_defaults -= [ :request_thresholds ]
      if value.nil? || previous_default?(:request_thresholds, value)
        @request_thresholds = nil
        return
      end

      validate_threshold_hash!(value, "request_thresholds")
      RailsPulse.logger.warn "config.request_thresholds is deprecated and will be removed in the next " \
                             "release: route_thresholds now judges individual requests as well. It still applies to " \
                             "requests while route_thresholds is a hash, and is ignored under route_thresholds = :auto."
      @request_thresholds = value
    end

    def query_thresholds=(value)
      @thresholds_at_previous_defaults -= [ :query_thresholds ]
      @query_thresholds = subject_thresholds(value, "query_thresholds")
    end

    def job_thresholds=(value)
      @thresholds_at_previous_defaults -= [ :job_thresholds ]
      @job_thresholds = subject_thresholds(value, "job_thresholds")
    end

    # Merge user-supplied caps into the defaults so tables added in newer
    # versions still have a cap when the user carries an older explicit hash.
    # A nil value explicitly disables count-based cleanup.
    def max_table_records=(value)
      return @max_table_records = nil if value.nil?

      @max_table_records = (@max_table_records || {}).merge(value)
    end

    # Get all routes to ignore, including asset patterns if track_assets is false
    def ignored_routes
      routes = @ignored_routes.dup

      unless @track_assets
        routes.concat(default_asset_patterns)
        routes.concat(@custom_asset_patterns)
      end

      routes
    end

    # Validate configuration settings
    def validate_configuration!
      validate_thresholds!
      validate_retention_settings!
      validate_patterns!
      validate_database_settings!
      validate_authentication_settings!
      validate_tags!
      validate_default_disabled_tags!
      validate_job_settings!
      validate_dashboard_settings!
      validate_time_zone!
      validate_tracking_settings!
      validate_exception_settings!
      validate_api_settings!
      validate_service_level_objectives_settings!
      validate_query_service_level_objectives_settings!
      validate_comparison_settings!
      validate_schema_check_settings!
      @cloud.validate!
    end

    private

    def validate_threshold_hash!(thresholds, name)
      unless thresholds.is_a?(Hash)
        raise ArgumentError, "#{name} must be a hash, got #{thresholds.class}"
      end

      thresholds.each do |key, value|
        unless value.is_a?(Numeric) && value > 0
          raise ArgumentError, "#{name}[:#{key}] must be a positive number, got #{value.inspect}"
        end
      end
    end

    def validate_thresholds!
      subject_thresholds(@route_thresholds, "route_thresholds")
      validate_threshold_hash!(@request_thresholds, "request_thresholds") if @request_thresholds
      subject_thresholds(@query_thresholds, "query_thresholds")
      subject_thresholds(@job_thresholds, "job_thresholds")
      validate_threshold_hash!(@exception_thresholds, "exception_thresholds")
    end

    # :auto (or "auto"), or a hash of positive numbers. A hash equal to the
    # previous template default is :auto, and is remembered so
    # `rails rails_pulse:status` can say so.
    def subject_thresholds(value, name)
      return :auto if value.to_s == "auto"

      unless value.is_a?(Hash)
        raise ArgumentError, "#{name} must be :auto or a hash of milliseconds, got #{value.inspect}"
      end

      validate_threshold_hash!(value, name)
      return :auto if previous_default?(name.to_sym, value)

      value
    end

    def previous_default?(name, value)
      return false unless value.is_a?(Hash)

      matches = value.to_h { |key, number| [ key.to_sym, number.to_f ] } ==
        PREVIOUS_THRESHOLD_DEFAULTS.fetch(name).transform_values(&:to_f)
      @thresholds_at_previous_defaults |= [ name ] if matches
      matches
    end

    def validate_retention_settings!
      unless @full_retention_period.respond_to?(:seconds)
        raise ArgumentError, "full_retention_period must be a time duration (e.g., 2.weeks), got #{@full_retention_period}"
      end

      unless @event_retention_period.is_a?(ActiveSupport::Duration)
        raise ArgumentError, "event_retention_period must be a time duration (e.g., 90.days), got #{@event_retention_period.inspect}"
      end

      unless @event_retention_exempt_kinds.is_a?(Array) && @event_retention_exempt_kinds.all?(String)
        raise ArgumentError, "event_retention_exempt_kinds must be an array of strings, got #{@event_retention_exempt_kinds.inspect}"
      end

      @max_table_records.each do |table, count|
        unless count.is_a?(Integer) && count > 0
          raise ArgumentError, "max_table_records[#{table}] must be a positive integer, got #{count}"
        end
      end
    end

    def validate_comparison_settings!
      {
        baseline_window:          @baseline_window,
        comparison_window:        @comparison_window,
        hourly_summary_retention: @hourly_summary_retention
      }.each do |name, value|
        unless value.respond_to?(:seconds) && value.to_i > 0
          raise ArgumentError, "#{name} must be a positive time duration (e.g., 7.days), got #{value.inspect}"
        end
      end

      if @baseline_window.to_i <= @comparison_window.to_i
        raise ArgumentError,
          "baseline_window (#{@baseline_window.inspect}) must be longer than " \
          "comparison_window (#{@comparison_window.inspect})"
      end

      unless @regression_thresholds.is_a?(Hash)
        raise ArgumentError, "regression_thresholds must be a hash, got #{@regression_thresholds.class}"
      end

      %i[ratio min_delta_ms min_delta_rate min_samples min_baseline_periods].each do |key|
        value = @regression_thresholds[key]
        unless value.is_a?(Numeric) && value > 0
          raise ArgumentError, "regression_thresholds[:#{key}] must be a positive number, got #{value.inspect}"
        end
      end

      if @regression_thresholds[:ratio] <= 1
        raise ArgumentError,
          "regression_thresholds[:ratio] must be greater than 1 — it is a multiple of the baseline, " \
          "got #{@regression_thresholds[:ratio].inspect}"
      end
    end

    def validate_patterns!
      [ @ignored_routes, @ignored_requests, @ignored_queries, @custom_asset_patterns ].each do |patterns|
        patterns.each do |pattern|
          unless pattern.is_a?(String) || pattern.is_a?(Regexp)
            raise ArgumentError, "Ignored patterns must be strings or regular expressions, got #{pattern.class}"
          end

          # Test regex patterns to ensure they're valid
          if pattern.is_a?(Regexp)
            begin
              "test" =~ pattern
            rescue RegexpError => e
              raise ArgumentError, "Invalid regular expression pattern: #{e.message}"
            end
          end
        end
      end
    end

    def validate_database_settings!
      if @connects_to && !@connects_to.is_a?(Hash)
        raise ArgumentError, "connects_to must be a hash with database connection configuration"
      end
    end

    def validate_authentication_settings!
      if @authentication_enabled && @authentication_enabled_explicitly_set && @authentication_method.nil? && @authorize.nil?
        RailsPulse.logger.warn "Authentication is enabled but no authentication method is configured. This will deny all access."
      end

      if @authentication_method && ![ Proc, Symbol, String ].include?(@authentication_method.class)
        raise ArgumentError, "authentication_method must be a Proc, Symbol, String, or nil, got #{@authentication_method.class}"
      end

      if @authorize && !@authorize.respond_to?(:call)
        raise ArgumentError, "authorize must respond to #call (a proc or lambda receiving the controller and returning true to allow), got #{@authorize.class}"
      end

      if @standalone_authentication_method && !@standalone_authentication_method.is_a?(Proc)
        raise ArgumentError, "standalone_authentication_method must be a Proc or nil, got #{@standalone_authentication_method.class}"
      end
    end

    def validate_schema_check_settings!
      return if [ true, false ].include?(@schema_check_enabled)

      raise ArgumentError, "schema_check_enabled must be true or false, got #{@schema_check_enabled.inspect}"
    end

    def validate_tags!
      unless @tags.is_a?(Array)
        raise ArgumentError, "tags must be an array, got #{@tags.class}"
      end

      @tags.each do |tag|
        unless tag.is_a?(String)
          raise ArgumentError, "tags must be strings, got #{tag.class}"
        end
      end
    end

    # Entries must come from tags, which validate_tags! has already checked
    # are strings. "non_tagged" is not a tag: its visibility lives in its own
    # session key (show_non_tagged), which this default does not reach.
    def validate_default_disabled_tags!
      unless @default_disabled_tags.is_a?(Array)
        raise ArgumentError, "default_disabled_tags must be an array, got #{@default_disabled_tags.class}"
      end

      unknown = @default_disabled_tags - @tags
      return if unknown.empty?

      raise ArgumentError, "default_disabled_tags must list only tags from config.tags (#{@tags.inspect}), got #{unknown.inspect}"
    end

    def validate_job_settings!
      unless @ignored_jobs.is_a?(Array) && @ignored_queues.is_a?(Array)
        raise ArgumentError, "ignored_jobs and ignored_queues must be arrays"
      end

      unless [ true, false ].include?(@track_jobs)
        raise ArgumentError, "track_jobs must be a boolean"
      end

      unless @job_adapters.is_a?(Hash)
        raise ArgumentError, "job_adapters must be a hash"
      end

      unless @job_tracking_mode.is_a?(Symbol)
        raise ArgumentError, "job_tracking_mode must be a symbol"
      end

      unless [ true, false ].include?(@capture_job_arguments)
        raise ArgumentError, "capture_job_arguments must be a boolean"
      end
    end

    def validate_dashboard_settings!
      unless [ true, false ].include?(@mount_dashboard)
        raise ArgumentError, "mount_dashboard must be true or false, got #{@mount_dashboard}"
      end

      unless @return_to_app_url.nil? || (@return_to_app_url.is_a?(String) && @return_to_app_url.present?)
        raise ArgumentError, "return_to_app_url must be a non-empty string or nil, got #{@return_to_app_url.inspect}"
      end
    end

    def validate_time_zone!
      return if @time_zone.nil?
      return if @time_zone.is_a?(ActiveSupport::TimeZone)
      return if @time_zone.is_a?(String) && ActiveSupport::TimeZone[@time_zone]

      raise ArgumentError, "time_zone must be nil or a zone name ActiveSupport::TimeZone recognises " \
        "(\"UTC\", \"Pacific Time (US & Canada)\", \"America/Los_Angeles\"), got #{@time_zone.inspect}"
    end

    def validate_tracking_settings!
      unless [ true, false ].include?(@async)
        raise ArgumentError, "async must be true or false, got #{@async}"
      end

      unless @async_queue_size.is_a?(Integer) && @async_queue_size.positive?
        raise ArgumentError, "async_queue_size must be a positive integer, got #{@async_queue_size.inspect}"
      end

      unless @operation_label_filter.nil? || @operation_label_filter.respond_to?(:call)
        raise ArgumentError, "operation_label_filter must respond to #call (taking the operation type and label), got #{@operation_label_filter.class}"
      end
    end

    def validate_exception_settings!
      unless [ true, false ].include?(@track_exceptions)
        raise ArgumentError, "track_exceptions must be a boolean"
      end

      unless [ true, false ].include?(@capture_exception_params)
        raise ArgumentError, "capture_exception_params must be a boolean"
      end

      if @exception_message_filter && !@exception_message_filter.respond_to?(:call)
        raise ArgumentError, "exception_message_filter must respond to #call (a proc or lambda taking the message and the exception), got #{@exception_message_filter.class}"
      end

      unless @exception_request_headers.is_a?(Array) &&
             @exception_request_headers.all? { |name| (name.is_a?(String) || name.is_a?(Symbol)) && name.to_s.strip.present? }
        raise ArgumentError, "exception_request_headers must be an array of header names (\"HTTP_ACCEPT\" or \"Accept\"), got #{@exception_request_headers.inspect}"
      end

      if @exception_context && !@exception_context.respond_to?(:call)
        raise ArgumentError, "exception_context must respond to #call (a proc or lambda taking the controller and returning a Hash), got #{@exception_context.class}"
      end
    end

    def validate_api_settings!
      return if API_FREE_TEXT_MODES.include?(@api_free_text)

      raise ArgumentError, "api_free_text must be one of #{API_FREE_TEXT_MODES.map(&:inspect).join(', ')}, got #{@api_free_text.inspect}"
    end

    def validate_service_level_objectives_settings!
      unless @service_level_objectives.is_a?(Array)
        raise ArgumentError, "service_level_objectives must be an array, got #{@service_level_objectives.class}"
      end

      @service_level_objectives.each do |slo|
        validate_slo_entry!(slo, "service_level_objectives")
      end
    end

    def validate_query_service_level_objectives_settings!
      unless @query_service_level_objectives.is_a?(Array)
        raise ArgumentError, "query_service_level_objectives must be an array, got #{@query_service_level_objectives.class}"
      end

      @query_service_level_objectives.each do |slo|
        validate_slo_entry!(slo, "query_service_level_objectives")
      end
    end

    def validate_slo_entry!(slo, config_name)
      unless slo.is_a?(Hash)
        raise ArgumentError, "#{config_name} entries must be hashes with :percentile and :threshold keys, got #{slo.class}"
      end

      unless slo.key?(:percentile) && slo.key?(:threshold)
        raise ArgumentError, "#{config_name} entries must contain both :percentile and :threshold keys"
      end

      percentile = slo[:percentile]
      threshold = slo[:threshold]

      unless [ 95, 99 ].include?(percentile)
        raise ArgumentError, "#{config_name} entry :percentile must be 95 or 99, got #{percentile}"
      end

      unless threshold.is_a?(Numeric) && threshold > 0
        raise ArgumentError, "#{config_name} entry :threshold must be a positive number, got #{threshold}"
      end
    end

    # Default patterns for common asset types and paths
    def default_asset_patterns
      [
        # Asset file extensions
        %r{\.(png|jpg|jpeg|gif|svg|css|js|ico|woff|woff2|ttf|eot|map)$}i,

        # Common Rails asset paths
        %r{^/assets/},
        %r{^/packs/},
        %r{^/.*?/assets/},  # Catches /connect/assets/, /admin/assets/, etc.

        # Webpack dev server
        %r{^/__webpack_hmr},
        %r{^/sockjs-node/},

        # Common health check endpoints
        "/health",
        "/health_check",
        "/status",
        "/ping",

        # Favicon requests
        "/favicon.ico",
        "/apple-touch-icon.png",
        "/apple-touch-icon-precomposed.png",

        # Robots and sitemaps
        "/robots.txt",
        "/sitemap.xml"
      ]
    end
  end
end
