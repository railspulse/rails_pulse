require "test_helper"
require "rails_pulse/cli/config"
require "tmpdir"

module RailsPulse
  module CLI
    class ConfigTest < ActiveSupport::TestCase
      include ApiClientTestHelpers

      setup do
        @config_path = config_path
      end

      test "path defaults to ~/.rails-pulse and follows RAILS_PULSE_CONFIG" do
        assert_equal @config_path, Config.path

        ENV.delete("RAILS_PULSE_CONFIG")

        assert_equal File.expand_path("~/.rails-pulse"), Config.path
      end

      test "loads url and token from environment variables" do
        ENV["RAILS_PULSE_URL"]   = "https://example.com"
        ENV["RAILS_PULSE_TOKEN"] = "env-token"
        config = Config.load

        assert_equal "https://example.com", config.url
        assert_equal "env-token", config.token
      end

      test "strips trailing slash from url when loading from env" do
        ENV["RAILS_PULSE_URL"]   = "https://example.com/"
        ENV["RAILS_PULSE_TOKEN"] = "token"
        config = Config.load

        assert_equal "https://example.com", config.url
      end

      test "loads url and token from yaml config file" do
        File.write(@config_path, { "url" => "https://myapp.com", "token" => "file-token" }.to_yaml)
        config = Config.load

        assert_equal "https://myapp.com", config.url
        assert_equal "file-token", config.token
      end

      test "strips trailing slash from yaml url on load" do
        File.write(@config_path, { "url" => "https://myapp.com/", "token" => "t" }.to_yaml)
        config = Config.load

        assert_equal "https://myapp.com", config.url
      end

      test "raises ConfigError when url is missing" do
        ENV["RAILS_PULSE_TOKEN"] = "token"
        err = assert_raises(Config::ConfigError) { Config.load }

        assert_match(/RAILS_PULSE_URL/, err.message)
      end

      test "raises ConfigError when token is missing" do
        ENV["RAILS_PULSE_URL"] = "https://example.com"
        err = assert_raises(Config::ConfigError) { Config.load }

        assert_match(/RAILS_PULSE_TOKEN/, err.message)
      end

      test "raises ConfigError when config file does not exist" do
        err = assert_raises(Config::ConfigError) { Config.load }

        assert_match(/RAILS_PULSE_URL/, err.message)
      end

      test "env vars take precedence over config file" do
        File.write(@config_path, { "url" => "https://file-url.com", "token" => "file-token" }.to_yaml)
        ENV["RAILS_PULSE_URL"]   = "https://env-url.com"
        ENV["RAILS_PULSE_TOKEN"] = "env-token"
        config = Config.load

        assert_equal "https://env-url.com", config.url
        assert_equal "env-token", config.token
      end

      # A broken or unreadable file must not block a setup that never uses it.
      test "complete credentials in the environment do not read the file" do
        File.write(@config_path, "url: [unclosed")
        ENV["RAILS_PULSE_URL"]   = "https://env-url.com"
        ENV["RAILS_PULSE_TOKEN"] = "env-token"

        assert_equal "https://env-url.com", Config.load.url
      end

      test "load raises ConfigError when the config file cannot be read" do
        FileUtils.mkdir_p(@config_path)
        err = assert_raises(Config::ConfigError) { Config.load }

        assert_includes err.message, "cannot be read"
      end

      test "new rejects a url with a query string" do
        err = assert_raises(Config::ConfigError) { Config.new(url: "https://example.com/?x=1", token: "t") }

        assert_includes err.message, "query string"
      end

      test "defaults mount_path to /rails_pulse" do
        ENV["RAILS_PULSE_URL"]   = "https://example.com"
        ENV["RAILS_PULSE_TOKEN"] = "token"
        config = Config.load

        assert_equal "/rails_pulse", config.mount_path
      end

      test "loads mount_path from RAILS_PULSE_MOUNT_PATH env var" do
        ENV["RAILS_PULSE_URL"]        = "https://example.com"
        ENV["RAILS_PULSE_TOKEN"]      = "token"
        ENV["RAILS_PULSE_MOUNT_PATH"] = "/monitoring"
        config = Config.load

        assert_equal "/monitoring", config.mount_path
      end

      test "loads mount_path from yaml config file" do
        File.write(@config_path, { "url" => "https://myapp.com", "token" => "t", "mount_path" => "/custom" }.to_yaml)
        config = Config.load

        assert_equal "/custom", config.mount_path
      end

      test "normalizes mount_path to always have leading slash" do
        config = Config.new(url: "https://example.com", token: "t", mount_path: "rails_pulse")

        assert_equal "/rails_pulse", config.mount_path
      end

      test "normalizes mount_path to strip trailing slash" do
        config = Config.new(url: "https://example.com", token: "t", mount_path: "/rails_pulse/")

        assert_equal "/rails_pulse", config.mount_path
      end

      test "write! saves url and token to yaml file" do
        Config.write!(url: "https://saved.com", token: "saved-token")
        data = YAML.safe_load_file(@config_path)

        assert_equal "https://saved.com", data["url"]
        assert_equal "saved-token", data["token"]
      end

      test "write! strips trailing slash from url" do
        Config.write!(url: "https://saved.com/", token: "t")
        data = YAML.safe_load_file(@config_path)

        assert_equal "https://saved.com", data["url"]
      end

      test "write! omits mount_path when it is the default" do
        Config.write!(url: "https://saved.com", token: "t", mount_path: "/rails_pulse")
        data = YAML.safe_load_file(@config_path)

        assert_nil data["mount_path"]
      end

      test "write! saves mount_path when it differs from the default" do
        Config.write!(url: "https://saved.com", token: "t", mount_path: "/monitoring")
        data = YAML.safe_load_file(@config_path)

        assert_equal "/monitoring", data["mount_path"]
      end

      # --- named profiles ---

      def write_profile(name, url: "https://#{name}.example.com", token: "#{name}-token", **extra)
        File.write(Config.path(name), { "url" => url, "token" => token }.merge(extra.transform_keys(&:to_s)).to_yaml)
      end

      test "a profile is a file beside the default one" do
        assert_equal "#{@config_path}.staging", Config.path("staging")
      end

      test "load reads the named profile and records which one answered" do
        write_profile("staging", mount_path: "/monitoring")
        config = Config.load(profile: "staging")

        assert_equal "https://staging.example.com", config.url
        assert_equal "staging-token", config.token
        assert_equal "/monitoring", config.mount_path
        assert_equal "staging", config.profile
      end

      test "load without a profile leaves profile nil" do
        File.write(@config_path, { "url" => "https://myapp.com", "token" => "t" }.to_yaml)

        assert_nil Config.load.profile
      end

      test "a profile named on the command line ignores credentials in the environment" do
        write_profile("staging")
        ENV["RAILS_PULSE_URL"]        = "https://env-url.com"
        ENV["RAILS_PULSE_TOKEN"]      = "env-token"
        ENV["RAILS_PULSE_MOUNT_PATH"] = "/env-mount"
        config = Config.load(profile: "staging")

        assert_equal "https://staging.example.com", config.url
        assert_equal "staging-token", config.token
        assert_equal "/rails_pulse", config.mount_path
      end

      test "a profile named on the command line wins over RAILS_PULSE_PROFILE" do
        write_profile("staging")
        write_profile("production")
        ENV["RAILS_PULSE_PROFILE"] = "production"

        assert_equal "staging", Config.load(profile: "staging").profile
      end

      test "RAILS_PULSE_PROFILE selects a profile when none is named" do
        write_profile("staging")
        ENV["RAILS_PULSE_PROFILE"] = "staging"
        config = Config.load

        assert_equal "https://staging.example.com", config.url
        assert_equal "staging", config.profile
      end

      test "complete credentials in the environment win over RAILS_PULSE_PROFILE" do
        ENV["RAILS_PULSE_PROFILE"] = "missing"
        ENV["RAILS_PULSE_URL"]     = "https://env-url.com"
        ENV["RAILS_PULSE_TOKEN"]   = "env-token"
        config = Config.load

        assert_equal "https://env-url.com", config.url
        assert_nil config.profile
      end

      test "RAILS_PULSE_PROFILE fills in what the environment leaves unset" do
        write_profile("staging")
        ENV["RAILS_PULSE_PROFILE"] = "staging"
        ENV["RAILS_PULSE_URL"]     = "https://env-url.com"
        config = Config.load

        assert_equal "https://env-url.com", config.url
        assert_equal "staging-token", config.token
      end

      test "an empty RAILS_PULSE_PROFILE means no profile" do
        File.write(@config_path, { "url" => "https://myapp.com", "token" => "t" }.to_yaml)
        ENV["RAILS_PULSE_PROFILE"] = ""

        assert_equal "https://myapp.com", Config.load.url
      end

      test "a profile with no file is an error naming the file and the fix" do
        err = assert_raises(Config::ConfigError) { Config.load(profile: "stagng") }

        assert_includes err.message, %(No profile named "stagng")
        assert_includes err.message, "#{@config_path}.stagng"
        assert_includes err.message, "rails-pulse configure --profile stagng"
      end

      test "a profile name cannot leave the config directory" do
        [ "../evil", "a/b", ".hidden", "with space", "-flag" ].each do |name|
          err = assert_raises(Config::ConfigError, name) { Config.load(profile: name) }

          assert_includes err.message, "not a valid profile name"
        end
      end

      test "write! saves a named profile without touching the default file" do
        File.write(@config_path, { "url" => "https://myapp.com", "token" => "default-token" }.to_yaml)
        before = File.read(@config_path)

        Config.write!(url: "https://staging.example.com", token: "secret", profile: "staging")

        assert_equal before, File.read(@config_path)
        assert_equal "secret", YAML.safe_load_file(Config.path("staging"))["token"]
        assert_equal 0o600, File.stat(Config.path("staging")).mode & 0o777
      end

      test "profiles lists the default file first, then named profiles in order" do
        File.write(@config_path, { "url" => "https://myapp.com", "token" => "t" }.to_yaml)
        write_profile("staging")
        write_profile("eu")

        assert_equal [ nil, "eu", "staging" ], Config.profiles.map { |profile| profile[:name] }
        assert_equal [ "https://myapp.com", "https://eu.example.com", "https://staging.example.com" ],
                     Config.profiles.map { |profile| profile[:url] }
        assert_equal Config.path("eu"), Config.profiles[1][:path]
      end

      test "profiles is empty when nothing is saved" do
        assert_empty Config.profiles
      end

      test "profiles is empty when the config directory does not exist" do
        ENV["RAILS_PULSE_CONFIG"] = File.join(@config_path, "missing", ".rails-pulse")

        assert_empty Config.profiles
      end

      test "profiles lists an unreadable profile with no url and skips other files" do
        File.write(Config.path("broken"), "url: [unclosed")
        File.write("#{@config_path}.not a profile", "")
        File.write("#{@config_path}-other", "")

        assert_equal [ { name: "broken", path: Config.path("broken"), url: nil } ], Config.profiles
      end

      # --- environment mismatch ---

      test "environment_mismatch names both sides when an environment profile reaches another environment" do
        message = Config.environment_mismatch("production", "staging")

        assert_equal %(profile "production" reached an app reporting environment "staging"), message
      end

      test "environment_mismatch is nil when the profile and the environment agree" do
        assert_nil Config.environment_mismatch("production", "production")
        assert_nil Config.environment_mismatch("Production", "production")
      end

      test "environment_mismatch is nil for a profile not named after an environment" do
        assert_nil Config.environment_mismatch("eu", "production")
        assert_nil Config.environment_mismatch("client-a", "staging")
      end

      test "environment_mismatch accepts the environment acknowledged when the profile was saved" do
        assert_nil Config.environment_mismatch("staging", "production", acknowledged: "production")
        assert_nil Config.environment_mismatch("staging", "staging", acknowledged: "production")
      end

      test "environment_mismatch names the acknowledged environment when the app reports a third" do
        message = Config.environment_mismatch("staging", "development", acknowledged: "production")

        assert_equal %(profile "staging" reached an app reporting environment "development" ) +
                     %((it reported "production" when the profile was saved)), message
      end

      test "a loaded profile carries its saved environment into the check" do
        write_profile("staging", environment: "production")
        config = Config.load(profile: "staging")

        assert_equal "production", config.environment
        assert_nil config.environment_mismatch("production")
        assert_includes config.environment_mismatch("test"), %(reporting environment "test")
      end

      test "write! records the environment for a profile and never for the default file" do
        Config.write!(url: "https://a.example.com", token: "t", profile: "staging", environment: "production")
        Config.write!(url: "https://a.example.com", token: "t", environment: "production")

        assert_equal "production", YAML.safe_load_file(Config.path("staging"))["environment"]
        assert_equal %w[token url], YAML.safe_load_file(@config_path).keys.sort
      end

      test "the default file's credentials carry no environment" do
        File.write(@config_path, { "url" => "https://myapp.com", "token" => "t", "environment" => "staging" }.to_yaml)

        assert_nil Config.load.environment
      end

      test "environment_mismatch is nil without a profile or a reported environment" do
        assert_nil Config.environment_mismatch(nil, "production")
        assert_nil Config.environment_mismatch("production", nil)
        assert_nil Config.environment_mismatch("production", "")
      end

      # --- file permissions ---

      test "write! makes the file readable by its owner only" do
        Config.write!(url: "https://saved.com", token: "secret")

        assert_equal 0o600, File.stat(@config_path).mode & 0o777
      end

      test "write! tightens the mode of an existing world-readable file" do
        File.write(@config_path, "", perm: 0o644)
        File.chmod(0o644, @config_path)

        Config.write!(url: "https://saved.com", token: "secret")

        assert_equal 0o600, File.stat(@config_path).mode & 0o777
      end

      # --- malformed input ---

      test "load raises ConfigError when the config file is not valid YAML" do
        File.write(@config_path, "url: [unclosed\ntoken: t\n")

        err = assert_raises(Config::ConfigError) { Config.load }

        assert_match(/not valid YAML/, err.message)
        assert_includes err.message, @config_path
      end

      test "load raises ConfigError when the config file is not a mapping" do
        File.write(@config_path, "- just\n- a list\n")

        err = assert_raises(Config::ConfigError) { Config.load }

        assert_match(/YAML mapping/, err.message)
      end

      test "load raises ConfigError when the url has no scheme" do
        ENV["RAILS_PULSE_URL"]   = "localhost:3000"
        ENV["RAILS_PULSE_TOKEN"] = "t"

        err = assert_raises(Config::ConfigError) { Config.load }

        assert_match(%r{must start with http:// or https://}, err.message)
      end

      test "new accepts http and https urls" do
        assert_equal "http://localhost:3000", Config.new(url: "http://localhost:3000/", token: "t").url
        assert_equal "https://example.com", Config.new(url: "HTTPS://example.com", token: "t").url.downcase
      end
    end
  end
end
