require "test_helper"
require "open3"

module RailsPulse
  class ControllerReferenceTest < ActiveSupport::TestCase
    DUMMY_ROOT = File.expand_path("../../dummy", __dir__)

    # Conversion Tests

    test "converts a namespaced controller and action to the stored form" do
      assert_equal "api/v1/clients#search", ControllerReference.to_controller_action("Api::V1::ClientsController#search")
    end

    test "converts a controller with no namespace" do
      assert_equal "users#index", ControllerReference.to_controller_action("UsersController#index")
    end

    test "underscores a multi-word controller name" do
      assert_equal "evaluation/work_orders#update", ControllerReference.to_controller_action("Evaluation::WorkOrdersController#update")
    end

    test "converts a controller named without an action" do
      assert_equal "api/users", ControllerReference.to_controller_action("Api::UsersController")
    end

    test "drops a leading top-level namespace marker" do
      assert_equal "api/users#index", ControllerReference.to_controller_action("::Api::UsersController#index")
    end

    test "keeps the action name as written" do
      assert_equal "users#bulk_update", ControllerReference.to_controller_action("UsersController#bulk_update")
      assert_equal "users#valid?", ControllerReference.to_controller_action("UsersController#valid?")
    end

    test "ignores surrounding whitespace" do
      assert_equal "users#index", ControllerReference.to_controller_action(" UsersController#index ")
    end

    # Edge Cases

    test "returns nil for the stored form" do
      assert_nil ControllerReference.to_controller_action("api/users#index")
    end

    test "returns nil for a path" do
      assert_nil ControllerReference.to_controller_action("/api/users")
      assert_nil ControllerReference.to_controller_action("/admin/UsersController")
    end

    test "returns nil for a constant that is not a controller" do
      assert_nil ControllerReference.to_controller_action("Api::Users#index")
      assert_nil ControllerReference.to_controller_action("Controller#index")
    end

    test "returns nil for a controller name inside other text" do
      assert_nil ControllerReference.to_controller_action("slow UsersController#index")
      assert_nil ControllerReference.to_controller_action("userscontroller#show")
    end

    test "returns nil for an empty action" do
      assert_nil ControllerReference.to_controller_action("UsersController#")
    end

    test "returns nil for nil, blank and non-string input" do
      assert_nil ControllerReference.to_controller_action(nil)
      assert_nil ControllerReference.to_controller_action("")
      assert_nil ControllerReference.to_controller_action(42)
    end

    # Normalize Tests

    test "normalize converts a controller name" do
      assert_equal "api/users#index", ControllerReference.normalize("Api::UsersController#index")
    end

    test "normalize returns any other value unchanged" do
      assert_equal "api/users#index", ControllerReference.normalize("api/users#index")
      assert_equal "/api/Users", ControllerReference.normalize("/api/Users")
      assert_equal "", ControllerReference.normalize(nil)
    end

    # Search Terms Tests

    test "terms lists the value as given and its stored form" do
      assert_equal [ "Api::UsersController#index", "api/users#index" ], ControllerReference.terms("Api::UsersController#index")
    end

    test "terms is the value alone when it is not a controller name" do
      assert_equal [ "api/users" ], ControllerReference.terms("api/users")
    end

    # Host Inflection Tests

    # A host that declares `inflect.acronym "API"` names its controller
    # API::V1::ClientsController while the router still records api/v1/clients.
    test "converts an acronym namespace on a host that declares the acronym" do
      env = {
        "RAILS_ENV" => "test",
        "RAILS_PULSE_TEST_ACRONYMS" => "API",
        "DB" => ENV.fetch("DB", "sqlite3"),
        "COVERAGE" => nil
      }
      script = <<~RUBY
        puts RailsPulse::ControllerReference.to_controller_action("API::V1::ClientsController#search")
        puts RailsPulse::ControllerReference.to_controller_action("Api::V1::ClientsController#search")
        puts RailsPulse::ControllerReference.to_controller_action("APIKeysController#index")
      RUBY
      output, status = Open3.capture2e(env, "bundle", "exec", "rails", "runner", script, chdir: DUMMY_ROOT)

      assert_predicate status, :success?, output
      assert_equal %w[api/v1/clients#search api/v1/clients#search api_keys#index], output.lines.map(&:strip).last(3)
    end

    test "converts an all-capitals namespace on a host with no acronyms declared" do
      assert_equal "api/v1/clients#search", ControllerReference.to_controller_action("API::V1::ClientsController#search")
    end
  end
end
