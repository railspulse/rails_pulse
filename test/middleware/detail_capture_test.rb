require "test_helper"

# The capture decision RequestCollector makes per request under
# config.store_full_details = :auto (decision 0022). The budget itself is
# tested in test/lib/rails_pulse/detail_capture_test.rb.
class RailsPulse::Middleware::DetailCaptureTest < ActiveSupport::TestCase
  def setup
    @original_mode = RailsPulse.configuration.store_full_details
    RailsPulse.configuration.store_full_details = :auto
    @payload = nil
    RailsPulse::Tracker.stubs(:track_request).with { |data| @payload = data; true }
  end

  def teardown
    RailsPulse.configuration.store_full_details = @original_mode
  end

  OPERATIONS = [
    { operation_type: "sql", actual_sql: "SELECT * FROM widgets WHERE id = 1", label: "SELECT * FROM widgets WHERE id = 1", duration: 3.0, codebase_location: "app/models/widget.rb:1", start_time: 0.0 },
    { operation_type: "template", label: "widgets/index.html.erb", duration: 2.0 }
  ].freeze

  def call_middleware(status: 200, operations: OPERATIONS)
    app = lambda do |_env|
      RailsPulse::Current.rails_pulse_operations = operations.map(&:dup)
      [ status, { "Content-Length" => "12" }, [ "hello world!" ] ]
    end
    collector = RailsPulse::Middleware::RequestCollector.new(app)
    collector.call(Rack::MockRequest.env_for("/detail-capture-test"))
    @payload
  end

  # Capture Decision Tests

  test "with store_full_details :all the payload has no detail key and keeps everything" do
    RailsPulse.configuration.store_full_details = :all

    payload = call_middleware

    assert_not payload.key?(:detail)
    assert payload.key?(:request_uuid)
    assert payload.key?(:response_size_bytes)
    assert_equal 2, payload[:operations].size
  end

  test "a request DetailCapture keeps gets the full payload marked as detail" do
    payload = call_middleware

    assert payload[:detail]
    assert payload.key?(:request_uuid)
    assert_equal 2, payload[:operations].size
  end

  test "the decision is asked for the route's identity, duration, status and operations" do
    RailsPulse::DetailCapture.any_instance.expects(:keep?)
      .with([ nil, "/detail-capture-test" ], is_a(Numeric), 503, has_entry(:operations, OPERATIONS)).returns(true)

    call_middleware(status: 503)
  end

  test "a route's ordinary requests past its budget fold" do
    RailsPulse.configuration.stubs(:full_details_per_hour).returns(6)
    RailsPulse::DetailCapture.reset!

    kept = Array.new(3) { call_middleware[:detail] }

    assert_equal [ true, false, false ], kept
  end

  test "a request DetailCapture declines is slimmed to route identity and SQL" do
    RailsPulse::DetailCapture.any_instance.stubs(:keep?).returns(false)

    payload = call_middleware

    refute payload[:detail]
    assert_not payload.key?(:request_uuid)
    assert_not payload.key?(:response_size_bytes)
    assert_equal "GET", payload[:method]
    assert_equal "/detail-capture-test", payload[:path]
    assert_kind_of Numeric, payload[:duration]
    assert_equal 200, payload[:status]

    assert_equal 1, payload[:operations].size
    assert_equal({ operation_type: "sql", actual_sql: OPERATIONS.first[:actual_sql], label: OPERATIONS.first[:label], duration: 3.0 },
                 payload[:operations].first)
  end
end
