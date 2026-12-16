# Durations such as 10.minutes are evaluated while the files below load, and only
# some of Rails' frameworks load this themselves; `rails new --minimal` has none that do.
require "active_support"
require "active_support/core_ext/numeric/time"

require "rails_pulse/version"
require "rails_pulse/engine"
require "rails_pulse/packaged_assets"
require "rails_pulse/configuration"
require "rails_pulse/paginator"
require "rails_pulse/cleanup_service"
require "rails_pulse/tracker"
require "rails_pulse/standalone"
require "rails_pulse/schema_check"

module RailsPulse
  class << self
    attr_accessor :configuration

    def register_nav_item(label:, path_helper:, icon:, position: 100)
      @nav_items ||= []
      @nav_items << { label: label, path_helper: path_helper, icon: icon, position: position }
      @nav_items.sort_by! { |item| item[:position] }
    end

    def nav_items
      @nav_items || []
    end

    def configure
      self.configuration ||= Configuration.new
      yield(configuration)
      configuration.validate_configuration!
    end

    def logger
      configured = configuration&.logger
      return configured if configured

      if defined?(Rails) && Rails.respond_to?(:logger) && Rails.logger
        @logger ||= ActiveSupport::TaggedLogging.new(Rails.logger).tagged("RailsPulse")
      else
        Logger.new($stdout)
      end
    end

    # The zone day, week and month summaries are cut in, and the zone the
    # dashboard, the API and the jobs that write summaries run in:
    # config.time_zone when set, otherwise Time.zone. Decision 0020.
    def time_zone
      configuration&.resolved_time_zone || Time.zone
    end

    # Runs the block with Time.zone set to config.time_zone, so every
    # implicit conversion inside it (ActiveRecord timestamps, in_time_zone,
    # beginning_of_day) agrees with the zone summaries are cut in. Without a
    # configured zone it runs the block as it is.
    def with_time_zone(&block)
      zone = configuration&.resolved_time_zone
      zone ? Time.use_zone(zone, &block) : yield
    end

    def connects_to
      configuration&.connects_to
    end
  end

  # Ensure configuration is initialized
  self.configuration ||= Configuration.new
end
