require "test_helper"

# A real request through the dummy app whose view renders an empty collection,
# the one render Rails instruments without a template identifier.
class RailsPulse::Middleware::EmptyCollectionTrackingTest < ActionDispatch::IntegrationTest
  setup do
    @original_store_full_details = RailsPulse.configuration.store_full_details
    RailsPulse.configuration.store_full_details = :all
    RailsPulse::SchemaCheck.reset!
  end

  teardown do
    RailsPulse.configuration.store_full_details = @original_store_full_details
    RailsPulse::SchemaCheck.reset!
  end

  test "a request rendering an empty collection is tracked with its other operations" do
    ActiveRecord::Base.connection.clear_query_cache

    assert_difference "RailsPulse::Request.count", 1 do
      get "/empty_collection"
    end

    assert_response :success

    route = RailsPulse::Route.find_by!(controller_action: "home#empty_collection")
    operations = RailsPulse::Request.find_by!(route: route).operations
    collection = operations.find_by!(operation_type: "collection")

    assert_equal "render_collection.action_view", collection.label
    assert_includes operations.pluck(:operation_type), "sql"
    assert_includes operations.pluck(:operation_type), "controller"
    assert_includes operations.pluck(:label), "app/views/home/empty_collection.html.erb"
  end
end
