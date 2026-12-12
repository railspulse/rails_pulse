require_relative "base_command"
require_relative "config"
require_relative "client"

module RailsPulse
  module CLI
    class Configure < BaseCommand
      default_task :setup

      desc "setup", "Prompt for URL and API token, test the connection, and write ~/.rails-pulse"
      long_desc <<~DESC
        Interactively configure credentials for the Rails Pulse JSON API.

        Prompts for:
          - Rails Pulse URL  (e.g. http://localhost:3000)
          - API token        (matches config.api_token in the app's Rails Pulse initializer)
          - Mount path       (where the engine is mounted; default /rails_pulse)

        Existing values are shown as defaults — press Enter to keep them.
        The token is not echoed as you type it.

        A test request is made before saving. If it fails, no file is written.
        Credentials are saved to ~/.rails-pulse (never to the project directory),
        readable only by you.

        More than one environment: save each under a name, then pick one per command
        or per shell session. A named profile is its own file beside the default one
        (~/.rails-pulse.staging), and the default file is left as it is.
        \x5  rails-pulse configure --profile staging
        \x5  rails-pulse routes list --profile staging
        \x5  RAILS_PULSE_PROFILE=staging rails-pulse routes list
        \x5  rails-pulse configure --list

        Which credentials a command uses, first match wins:
        \x5  1. --profile NAME
        \x5  2. RAILS_PULSE_URL and RAILS_PULSE_TOKEN (RAILS_PULSE_MOUNT_PATH optional)
        \x5  3. RAILS_PULSE_PROFILE
        \x5  4. ~/.rails-pulse

        A profile named production, staging, development or test is checked against
        the environment the app reports. Saving one that differs (a staging app running
        with RAILS_ENV=production) warns once and records what the app reported; later
        commands warn only when the app reports something else again.

        RAILS_PULSE_CONFIG moves the default file, and the profiles with it.
      DESC
      option :list, type: :boolean, default: false, desc: "List the saved profiles and the URL each points at"
      def setup
        return list_profiles if options[:list]

        profile = with_error_handling { Config.resolve_profile(options[:profile]) }
        current = begin
          Config.load(profile: options[:profile])
        rescue Config::ConfigError
          nil
        end

        url = ask_with_default("Rails Pulse URL", current&.url)
        token = ask_with_default("API token", current&.token, echo: false, mask: true)
        mount_path = ask_with_default("Mount path", current&.mount_path || Config::DEFAULT_MOUNT_PATH)

        say "Testing connection..."
        begin
          test_config = Config.new(url: url, token: token, mount_path: mount_path)
          test_client = Client.new(test_config)
          test_client.get("/routes", { limit: 1 })
        rescue Config::ConfigError, Client::ApiError => e
          say "Connection failed: #{e.message}", :red
          exit 1
        end

        environment = reported_environment(test_client) if Config.names_environment?(profile)
        if (warning = Config.environment_mismatch(profile, environment))
          # Saving is the acknowledgement: later commands accept this
          # environment and warn only when the app reports a third.
          $stderr.puts "Warning: #{warning}. Saving it as what this profile expects; " \
                       "commands will warn only if the app reports something else."
        end
        Config.write!(url: url, token: token, mount_path: test_config.mount_path, profile: profile, environment: environment)
        say "Configuration saved to #{Config.path(profile)}", :green
      end

      private

      def list_profiles
        profiles = Config.profiles
        return say("No credentials saved yet. Run 'rails-pulse configure' to save some.") if profiles.empty?

        width = profiles.map { |profile| (profile[:name] || "(default)").length }.max
        profiles.each do |profile|
          say "#{(profile[:name] || '(default)').ljust(width)}  #{profile[:url] || '(unreadable)'}  #{profile[:path]}"
        end
      end

      # Prompts with the current value as the default; an empty answer keeps
      # it. A masked default shows only that a value exists, never the token.
      def ask_with_default(label, default, echo: true, mask: false)
        prompt = if default.to_s.empty?
          "#{label}:"
        else
          "#{label} [#{mask ? 'keep current' : default}]:"
        end
        # Hiding input needs a terminal; piped input has nothing to hide from.
        hide = !echo && terminal?
        answer = ask(prompt, echo: !hide)
        say "" if hide
        answer.to_s.empty? ? default.to_s : answer
      end

      def terminal?
        $stdin.tty?
      end
    end
  end
end
