require "yaml"

module RailsPulse
  module CLI
    # Where the CLI and MCP server find the app to talk to. Environment
    # variables win; otherwise ~/.rails-pulse (or RAILS_PULSE_CONFIG), written
    # by `rails-pulse configure`.
    #
    # A named profile is a second file beside that one, ~/.rails-pulse.staging
    # for the profile "staging", so each file holds one app's credentials and
    # the default file keeps its shape. A profile named on the command line is
    # used alone; RAILS_PULSE_PROFILE only chooses which file fills in what
    # RAILS_PULSE_URL and RAILS_PULSE_TOKEN leave unset.
    class Config
      class ConfigError < StandardError; end

      DEFAULT_PATH = "~/.rails-pulse".freeze
      DEFAULT_MOUNT_PATH = "/rails_pulse".freeze
      URL_SCHEMES = %r{\Ahttps?://\S+\z}i

      # The file holds the API token, so nobody else on the machine may read it.
      FILE_MODE = 0o600

      # A profile name becomes part of a file name, so it may not carry a
      # path separator or a leading dot.
      PROFILE_NAME = /\A[A-Za-z0-9][A-Za-z0-9_-]*\z/

      # Profile names that claim a Rails environment. Only these can disagree
      # with the environment an app reports; "eu" or "client-a" claims nothing.
      ENVIRONMENT_NAMES = %w[production staging development test].freeze

      # profile is the named profile the credentials were read from, or nil
      # when they came from the default file or the environment alone.
      # environment is what that profile's app reported when it was saved.
      attr_reader :url, :token, :mount_path, :profile, :environment

      def initialize(url:, token:, mount_path: DEFAULT_MOUNT_PATH, profile: nil, environment: nil)
        @profile     = profile
        @environment = environment
        @url        = url.to_s.chomp("/")
        @token      = token.to_s
        # A root mount is an empty prefix, not "/", or every path gains "//".
        trimmed     = mount_path.to_s.delete_prefix("/").chomp("/")
        @mount_path = trimmed.empty? ? "" : "/#{trimmed}"

        raise ConfigError, "RAILS_PULSE_URL must start with http:// or https:// (got #{@url.inspect})" unless @url.match?(URL_SCHEMES)
        # The API path is appended to the URL, so anything after the host
        # belongs in the mount path instead.
        if @url.match?(/[?#]/)
          raise ConfigError, "RAILS_PULSE_URL must not contain a query string or fragment (got #{@url.inspect})"
        end
      end

      def self.path(profile = nil)
        base = File.expand_path(ENV.fetch("RAILS_PULSE_CONFIG", DEFAULT_PATH))
        profile ? "#{base}.#{profile}" : base
      end

      # The profile to use: the one named on the command line, otherwise
      # RAILS_PULSE_PROFILE, otherwise none.
      def self.resolve_profile(explicit = nil)
        name = explicit.to_s.empty? ? ENV["RAILS_PULSE_PROFILE"].to_s : explicit.to_s
        return nil if name.empty?

        unless name.match?(PROFILE_NAME)
          raise ConfigError, "#{name.inspect} is not a valid profile name. Use letters, digits, hyphens and underscores"
        end

        name
      end

      def self.load(profile: nil)
        explicit = !profile.to_s.empty?
        profile  = resolve_profile(profile)

        # A profile named on the command line is the whole answer: a URL or
        # token left in the environment would point it at a different app.
        url, token, mount_path = ENV.values_at("RAILS_PULSE_URL", "RAILS_PULSE_TOKEN", "RAILS_PULSE_MOUNT_PATH") unless explicit

        # Complete credentials in the environment never touch a file, so a
        # broken ~/.rails-pulse cannot block a setup that does not use it.
        from_file = url.nil? || token.nil?
        if from_file
          data       = read_file(profile)
          url        ||= data["url"]
          token      ||= data["token"]
          mount_path ||= data["mount_path"]
        end

        url = url.to_s.chomp("/")

        raise ConfigError, "RAILS_PULSE_URL is not set. Run '#{configure_command(profile)}'" if url.empty?
        raise ConfigError, "RAILS_PULSE_TOKEN is not set. Run '#{configure_command(profile)}'" if token.to_s.empty?

        new(url: url, token: token, mount_path: mount_path || DEFAULT_MOUNT_PATH,
            profile: from_file ? profile : nil, environment: (data["environment"] if from_file && profile))
      end

      # environment is the one the app reported while being saved under a
      # profile; later commands accept it without a warning.
      def self.write!(url:, token:, mount_path: nil, profile: nil, environment: nil)
        target = path(profile)
        data = { "url" => url.to_s.chomp("/"), "token" => token.to_s }
        data["mount_path"] = mount_path if mount_path && mount_path != DEFAULT_MOUNT_PATH
        data["environment"] = environment.to_s if profile && !environment.to_s.empty?
        # perm: applies only when the file is created, so an existing file is
        # narrowed before the token is written into it.
        File.chmod(FILE_MODE, target) if File.exist?(target)
        File.write(target, YAML.dump(data), perm: FILE_MODE)
        File.chmod(FILE_MODE, target)
      end

      # Every saved set of credentials: the default file first (name nil),
      # then the named profiles in order. The url is nil for a file that
      # cannot be read.
      #
      # @return [Array<Hash>] `:name`, `:path` and `:url` for each
      def self.profiles
        directory, base = File.split(path)
        names = Dir.children(directory).filter_map do |entry|
          name = entry.delete_prefix("#{base}.")
          name if entry.start_with?("#{base}.") && name.match?(PROFILE_NAME)
        end

        [ nil, *names.sort ].filter_map do |name|
          file = path(name)
          next unless File.file?(file)

          url = begin
            read_file(name)["url"]
          rescue ConfigError
            nil
          end
          { name: name, path: file, url: url }
        end
      rescue Errno::ENOENT
        []
      end

      # Whether a profile's name says which environment it should reach.
      def self.names_environment?(profile)
        ENVIRONMENT_NAMES.include?(profile.to_s.downcase)
      end

      # What to tell the user when a profile named after one environment
      # reached an app reporting another, or nil when there is nothing to say.
      #
      # acknowledged is the environment the app reported when the profile was
      # saved. Many staging apps run with RAILS_ENV=production, so a "staging"
      # profile saved against one is expected to keep reporting "production".
      def self.environment_mismatch(profile, reported, acknowledged: nil)
        return unless names_environment?(profile)

        expected = [ profile, acknowledged ].map { |name| name.to_s.downcase }
        return if reported.to_s.empty? || expected.include?(reported.to_s.downcase)

        message = %(profile "#{profile}" reached an app reporting environment "#{reported}")
        return message if acknowledged.to_s.empty? || acknowledged.to_s.casecmp?(profile.to_s)

        %(#{message} (it reported "#{acknowledged}" when the profile was saved))
      end

      def environment_mismatch(reported)
        self.class.environment_mismatch(profile, reported, acknowledged: environment)
      end

      def self.configure_command(profile)
        profile ? "rails-pulse configure --profile #{profile}" : "rails-pulse configure"
      end
      private_class_method :configure_command

      # The parsed config file. The default file may be absent, which reads
      # as empty; a named profile that is absent is a mistyped name.
      def self.read_file(profile = nil)
        file = path(profile)
        data = YAML.safe_load_file(file)
        raise ConfigError, "#{file} should be a YAML mapping with url and token keys" unless data.nil? || data.is_a?(Hash)

        data || {}
      rescue Errno::ENOENT
        return {} unless profile

        raise ConfigError, "No profile named #{profile.inspect} (#{file} not found). " \
                           "Run '#{configure_command(profile)}' to create it"
      rescue Errno::EACCES, Errno::EISDIR => e
        raise ConfigError, "#{file} cannot be read (#{e.message}). Fix its permissions or run '#{configure_command(profile)}'"
      rescue Psych::SyntaxError => e
        raise ConfigError, "#{file} is not valid YAML (#{e.message}). Fix it or run '#{configure_command(profile)}'"
      end
      private_class_method :read_file
    end
  end
end
