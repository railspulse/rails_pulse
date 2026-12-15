require "test_helper"

# Raises through a real controller in the dummy app, so the hook is called
# with the controller ActionController put on the notification's request.
class RailsPulse::ExceptionContextIntegrationTest < ActionDispatch::IntegrationTest
  teardown do
    RailsPulse.configuration.exception_context = nil
  end

  test "a failing request stores what config.exception_context returns for its controller" do
    RailsPulse.configuration.exception_context = ->(controller) {
      { controller: controller.class.name, type: controller.params[:type], session_token: "abc" }
    }

    assert_difference -> { RailsPulse::ExceptionOccurrence.count }, 1 do
      post "/exceptions_test/raise", params: { type: "record_not_found" }
    end

    assert_equal(
      { "controller" => "ExceptionsTestController", "type" => "record_not_found", "session_token" => "[FILTERED]" },
      RailsPulse::ExceptionOccurrence.order(:created_at).last.context
    )
  end
end
