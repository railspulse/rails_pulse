require "test_helper"
require "rails_pulse/cli/configure"
require "tmpdir"

module RailsPulse
  module CLI
    class ConfigureTest < ActiveSupport::TestCase
      include ApiClientTestHelpers

      SUCCESS_BODY = '{"data":[],"meta":{"total":0,"limit":1,"offset":0}}'.freeze

      def setup
        @config_path = config_path
      end

      # Answers the URL, token and mount path prompts in turn and records
      # each prompt with the options it was asked with.
      # A failed connection exits 1 so a scripted setup can tell it failed.
      def setup_expecting_failure(cmd)
        error = nil
        out, _err = capture_io { error = assert_raises(SystemExit) { cmd.setup } }

        assert_equal 1, error.status
        out
      end

      def make_cmd(url_input, token_input, mount_input = "")
        cmd = Configure.new([])
        inputs = [ url_input, token_input, mount_input ]
        prompts = []
        cmd.define_singleton_method(:ask) { |prompt, **opts| prompts << [ prompt, opts ]; inputs.shift }
        cmd.define_singleton_method(:prompts) { prompts }
        cmd
      end

      # --- successful setup ---

      test "outputs 'Testing connection' before making the request" do
        stub_http_response(200, SUCCESS_BODY)
        cmd = make_cmd("https://example.com", "my-token")

        out, _err = capture_io { cmd.setup }

        assert_includes out, "Testing connection"
      end

      test "saves config file on successful connection" do
        stub_http_response(200, SUCCESS_BODY)
        cmd = make_cmd("https://example.com", "my-token")

        capture_io { cmd.setup }

        assert_path_exists @config_path
      end

      test "outputs confirmation on successful save" do
        stub_http_response(200, SUCCESS_BODY)
        cmd = make_cmd("https://example.com", "my-token")

        out, _err = capture_io { cmd.setup }

        assert_includes out, "Configuration saved to #{@config_path}"
      end

      test "saved file contains provided url and token" do
        stub_http_response(200, SUCCESS_BODY)
        cmd = make_cmd("https://example.com", "my-token")

        capture_io { cmd.setup }

        data = YAML.safe_load_file(@config_path)

        assert_equal "https://example.com", data["url"]
        assert_equal "my-token",            data["token"]
        assert_nil data["mount_path"]
      end

      test "asks for the token without echoing it" do
        stub_http_response(200, SUCCESS_BODY)
        cmd = make_cmd("https://example.com", "my-token")

        cmd.define_singleton_method(:terminal?) { true }
        capture_io { cmd.setup }

        token_prompt = cmd.prompts.find { |prompt, _opts| prompt.start_with?("API token") }

        assert_equal({ echo: false }, token_prompt.last)
      end

      # Hiding input needs a terminal; with piped input Thor's noecho raises.
      test "reads the token normally when input is piped" do
        stub_http_response(200, SUCCESS_BODY)
        cmd = make_cmd("https://example.com", "my-token")

        cmd.define_singleton_method(:terminal?) { false }
        capture_io { cmd.setup }

        token_prompt = cmd.prompts.find { |prompt, _opts| prompt.start_with?("API token") }

        assert_equal({ echo: true }, token_prompt.last)
      end

      # --- mount path ---

      test "tests the connection against the given mount path and saves it" do
        requested = nil
        stub_http_response(200, SUCCESS_BODY) { |req, _uri| requested = req.path }
        cmd = make_cmd("https://example.com", "my-token", "/monitoring")

        capture_io { cmd.setup }

        assert_equal "/monitoring/api/v1/routes?limit=1", requested
        assert_equal "/monitoring", YAML.safe_load_file(@config_path)["mount_path"]
      end

      test "keeps an existing mount path when the answer is blank" do
        File.write(@config_path, { "url" => "https://existing.com", "token" => "existing-token", "mount_path" => "/monitoring" }.to_yaml)
        stub_http_response(200, SUCCESS_BODY)
        cmd = make_cmd("", "", "")

        capture_io { cmd.setup }

        assert_equal "/monitoring", YAML.safe_load_file(@config_path)["mount_path"]
        assert_includes cmd.prompts.map(&:first), "Mount path [/monitoring]:"
      end

      # --- connection failure ---

      test "does not save config on API error" do
        stub_http_response(401, '{"error":"Unauthorized"}')
        cmd = make_cmd("https://example.com", "bad-token")

        setup_expecting_failure(cmd)

        refute_path_exists @config_path
      end

      test "outputs 'Connection failed' with the API's reason" do
        stub_http_response(401, '{"error":"Unauthorized"}')
        cmd = make_cmd("https://example.com", "bad-token")

        out = setup_expecting_failure(cmd)

        assert_includes out, "Connection failed: 401: Unauthorized"
      end

      test "does not save config on generic connection error" do
        stub_http_response(500, "Internal Server Error")
        cmd = make_cmd("https://example.com", "token")

        setup_expecting_failure(cmd)

        refute_path_exists @config_path
      end

      test "rejects a url without a scheme before making a request" do
        cmd = make_cmd("localhost:3000", "token")

        out = setup_expecting_failure(cmd)

        assert_includes out, "Connection failed"
        assert_includes out, "must start with http:// or https://"
        refute_path_exists @config_path
      end

      # --- named profiles ---

      def make_profile_cmd(options, url_input = "https://staging.example.com", token_input = "staging-token")
        cmd = Configure.new([], options.transform_keys(&:to_s))
        inputs = [ url_input, token_input, "" ]
        cmd.define_singleton_method(:ask) { |_prompt, **_opts| inputs.shift }
        cmd
      end

      def stub_app_environment(environment)
        capabilities = environment ? { "environment" => environment } : {}
        stub_http_response_by_path({ "/capabilities" => capabilities, "/routes" => JSON.parse(SUCCESS_BODY) })
      end

      test "--profile saves to the profile's own file and leaves the default file alone" do
        File.write(@config_path, { "url" => "https://existing.com", "token" => "existing-token" }.to_yaml)
        before = File.read(@config_path)
        stub_app_environment("staging")

        out, err = capture_io { make_profile_cmd(profile: "staging").setup }

        assert_equal before, File.read(@config_path)
        assert_equal "staging-token", YAML.safe_load_file("#{@config_path}.staging")["token"]
        assert_includes out, "Configuration saved to #{@config_path}.staging"
        assert_empty err
      end

      test "--profile offers that profile's saved values as defaults, not the default file's" do
        File.write(@config_path, { "url" => "https://existing.com", "token" => "existing-token" }.to_yaml)
        File.write("#{@config_path}.staging", { "url" => "https://staging.example.com", "token" => "old-token" }.to_yaml)
        stub_app_environment("staging")

        capture_io { make_profile_cmd({ profile: "staging" }, "", "").setup }

        data = YAML.safe_load_file("#{@config_path}.staging")

        assert_equal "https://staging.example.com", data["url"]
        assert_equal "old-token", data["token"]
      end

      test "RAILS_PULSE_PROFILE chooses the file configure writes" do
        ENV["RAILS_PULSE_PROFILE"] = "staging"
        stub_app_environment("staging")

        capture_io { make_profile_cmd({}).setup }

        assert_path_exists "#{@config_path}.staging"
        refute_path_exists @config_path
      end

      test "--profile warns on stderr when the app reports another environment, and still saves" do
        stub_app_environment("staging")

        _out, err = capture_io { make_profile_cmd(profile: "production").setup }

        assert_includes err, %(Warning: profile "production" reached an app reporting environment "staging".)
        assert_equal "staging", YAML.safe_load_file("#{@config_path}.production")["environment"]
      end

      test "--profile records the reported environment when it matches, and for no other kind of profile" do
        stub_app_environment("staging")

        capture_io { make_profile_cmd(profile: "staging").setup }
        capture_io { make_profile_cmd(profile: "eu").setup }

        assert_equal "staging", YAML.safe_load_file("#{@config_path}.staging")["environment"]
        assert_nil YAML.safe_load_file("#{@config_path}.eu")["environment"]
      end

      test "saving a profile again warns again, whatever was recorded before" do
        File.write("#{@config_path}.staging",
                   { "url" => "https://staging.example.com", "token" => "t", "environment" => "production" }.to_yaml)
        stub_app_environment("production")

        _out, err = capture_io { make_profile_cmd({ profile: "staging" }, "", "").setup }

        assert_includes err, %(profile "staging" reached an app reporting environment "production")
      end

      test "--profile saves without a warning when the app cannot say which environment it is" do
        stub_app_environment(nil)

        _out, err = capture_io { make_profile_cmd(profile: "production").setup }

        assert_empty err
        assert_nil YAML.safe_load_file("#{@config_path}.production")["environment"]
      end

      test "an invalid profile name exits 1 before prompting" do
        cmd = make_profile_cmd(profile: "../evil")
        cmd.define_singleton_method(:ask) { |*| raise "should not prompt" }

        out = setup_expecting_failure(cmd)

        assert_includes out, "not a valid profile name"
      end

      test "--list shows the default file and each profile with its url, never a token" do
        File.write(@config_path, { "url" => "https://myapp.com", "token" => "default-secret" }.to_yaml)
        File.write("#{@config_path}.staging", { "url" => "https://staging.example.com", "token" => "staging-secret" }.to_yaml)

        out, _err = capture_io { Configure.new([], { "list" => true }).setup }
        lines = out.lines.map(&:split)

        assert_equal [ "(default)", "https://myapp.com", @config_path ], lines[0]
        assert_equal [ "staging", "https://staging.example.com", "#{@config_path}.staging" ], lines[1]
        refute_includes out, "secret"
      end

      test "--list says so when nothing is saved" do
        out, _err = capture_io { Configure.new([], { "list" => true }).setup }

        assert_includes out, "No credentials saved yet"
      end

      # --- existing config as default ---

      test "keeps existing url and token when input is blank" do
        File.write(@config_path, { "url" => "https://existing.com", "token" => "existing-token" }.to_yaml)
        stub_http_response(200, SUCCESS_BODY)
        cmd = make_cmd("", "")

        capture_io { cmd.setup }

        data = YAML.safe_load_file(@config_path)

        assert_equal "https://existing.com", data["url"]
        assert_equal "existing-token",       data["token"]
      end

      test "never shows the existing token in the prompt" do
        File.write(@config_path, { "url" => "https://existing.com", "token" => "existing-token" }.to_yaml)
        stub_http_response(200, SUCCESS_BODY)
        cmd = make_cmd("", "")

        capture_io { cmd.setup }

        token_prompt = cmd.prompts.map(&:first).find { |prompt| prompt.start_with?("API token") }

        assert_equal "API token [keep current]:", token_prompt
      end
    end
  end
end
