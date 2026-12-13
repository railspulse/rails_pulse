require "test_helper"

class RailsPulse::StorageControllerTest < ActionDispatch::IntegrationTest
  include Rails::Controller::Testing::TestProcess
  include Rails::Controller::Testing::TemplateAssertions
  include Rails::Controller::Testing::Integration

  fixtures :rails_pulse_routes, :rails_pulse_queries, :rails_pulse_requests,
           :rails_pulse_operations, :rails_pulse_summaries

  def setup
    ENV["TEST_TYPE"] = "functional"
    super
  end

  test "show responds successfully" do
    get rails_pulse.storage_path

    assert_response :success
  end

  test "show highlights Dashboard in the sidebar" do
    get rails_pulse.storage_path

    assert_select "#sidebar a[aria-current=page]", text: /Dashboard/
  end

  test "show assigns status" do
    get rails_pulse.storage_path

    assert_not_nil assigns(:status)
    assert_kind_of RailsPulse::Dashboard::StorageStatus, assigns(:status)
  end

  test "show says every request is stored in full under :all" do
    with_configuration(store_full_details: :all) { get rails_pulse.storage_path }

    assert_response :success
    assert_includes response.body, "All requests are stored in full"
  end

  test "show says what :auto keeps" do
    with_configuration(store_full_details: :auto) { get rails_pulse.storage_path }

    assert_response :success
    assert_includes response.body, "Up to 60 requests per route an hour, errors and slow ones first"
    assert_includes response.body, "The rest are counted in charts and totals but not stored"
  end

  test "show lists pulse tables" do
    get rails_pulse.storage_path

    assert_response :success
    assert_includes response.body, "Operations"
    assert_includes response.body, "Requests"
    assert_includes response.body, "Queries"
  end

  test "show includes cleanup and database sections" do
    get rails_pulse.storage_path

    assert_response :success
    assert_includes response.body, "Cleanup"
    assert_includes response.body, "Database"
  end

  private

  def rails_pulse
    RailsPulse::Engine.routes.url_helpers
  end
end
