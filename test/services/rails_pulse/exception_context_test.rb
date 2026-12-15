require "test_helper"

module RailsPulse
  class ExceptionContextTest < ActiveSupport::TestCase
    FakeController = Struct.new(:current_user_id)

    def teardown
      RailsPulse.configuration.exception_context = nil
    end

    # for_controller Tests

    test "for_controller calls the hook with the controller" do
      RailsPulse.configuration.exception_context = ->(controller) { { user_id: controller.current_user_id } }

      assert_equal({ user_id: 5 }, ExceptionContext.for_controller(FakeController.new(5)))
    end

    test "for_controller returns nil when no hook is configured" do
      assert_nil ExceptionContext.for_controller(FakeController.new(5))
    end

    test "for_controller returns nil without calling the hook when there is no controller" do
      called = false
      RailsPulse.configuration.exception_context = ->(_controller) { called = true }

      assert_nil ExceptionContext.for_controller(nil)
      assert_not called
    end

    test "for_controller logs and returns nil when the hook raises" do
      RailsPulse.configuration.exception_context = ->(_controller) { raise NoMethodError, "undefined method 'current_user'" }

      logged = capture_log { assert_nil ExceptionContext.for_controller(FakeController.new(5)) }

      assert_includes logged, "config.exception_context raised NoMethodError"
    end

    # sanitize Tests

    test "sanitize stringifies keys and runs values through filter_parameters" do
      result = ExceptionContext.sanitize(user_id: 9, email: "a@example.com", account: { name: "Acme", api_token: "t" })

      assert_equal({ "user_id" => 9, "email" => "[FILTERED]", "account" => { "name" => "Acme", "api_token" => "[FILTERED]" } }, result)
    end

    test "sanitize turns values into JSON-safe ones" do
      result = ExceptionContext.sanitize(signed_in_at: Time.utc(2026, 12, 15, 10), role: :admin)

      assert_equal "admin", result["role"]
      assert_kind_of String, result["signed_in_at"]
    end

    # Edge Cases

    test "sanitize returns nil for nil and an empty Hash" do
      assert_nil ExceptionContext.sanitize(nil)
      assert_nil ExceptionContext.sanitize({})
    end

    test "sanitize logs and returns nil for a value that is not a Hash" do
      logged = capture_log { assert_nil ExceptionContext.sanitize(42) }

      assert_includes logged, "must return a Hash, got Integer"
    end

    test "sanitize keeps a context of exactly MAX_BYTES" do
      key_overhead = { "k" => "" }.to_json.bytesize
      context = { "k" => "x" * (ExceptionContext::MAX_BYTES - key_overhead) }

      assert_equal context, ExceptionContext.sanitize(context)
    end

    test "sanitize logs and returns nil for a context over MAX_BYTES" do
      logged = capture_log { assert_nil ExceptionContext.sanitize("k" => "x" * ExceptionContext::MAX_BYTES) }

      assert_includes logged, "more than #{ExceptionContext::MAX_BYTES} bytes"
    end

    private

    def capture_log
      io = StringIO.new
      original = Rails.logger
      Rails.logger = ActiveSupport::Logger.new(io)
      yield
      io.string
    ensure
      Rails.logger = original
    end
  end
end
