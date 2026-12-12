require "thor"
require_relative "config"
require_relative "client"

module RailsPulse
  module CLI
    class BaseCommand < Thor
      # A usage error (unknown command, missing argument, bad flag) exits 1,
      # so a script or CI step running the CLI can tell it failed.
      def self.exit_on_failure?
        true
      end

      # A mistyped flag is an error rather than silently ignored, so
      # `--limt 5` does not quietly return the default page.
      check_unknown_options!

      class_option :profile, type: :string, banner: "NAME",
                             desc: "Use the credentials saved by 'rails-pulse configure --profile NAME'"

      no_commands do
        def with_error_handling
          result = yield
          # After the command, so an app that is down fails once rather than
          # twice, and only for a command that talked to one.
          warn_on_environment_mismatch if @client
          result
        rescue RailsPulse::CLI::Config::ConfigError => e
          say "Error: #{e.message}.", :red
          exit 1
        rescue RailsPulse::CLI::Client::ApiError => e
          say "API error: #{e.message}", :red
          exit 1
        end
      end

      private

      def config
        @config ||= Config.load(profile: options[:profile])
      end

      def client
        @client ||= Client.new(config)
      end

      # The environment the app says it is, or nil when it cannot say.
      def reported_environment(client)
        capabilities = client.get("/capabilities", {})
        capabilities["environment"] if capabilities.is_a?(Hash)
      rescue Client::ApiError
        nil
      end

      # Says so on stderr, leaving stdout to the command's own output, when a
      # profile named after one environment reached an app reporting another.
      def warn_on_environment_mismatch
        return unless Config.names_environment?(config.profile)

        warning = config.environment_mismatch(reported_environment(client))
        $stderr.puts "Warning: #{warning}." if warning
      end
    end
  end
end
