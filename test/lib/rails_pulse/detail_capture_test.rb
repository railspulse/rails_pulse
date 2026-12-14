require "test_helper"

class RailsPulse::DetailCaptureTest < ActiveSupport::TestCase
  fixtures :rails_pulse_routes

  ROUTE = [ "widgets#index", "/widgets" ].freeze
  OTHER_ROUTE = [ "widgets#show", "/widgets/:id" ].freeze
  # 10:00 is the start of an hour and of its first ten-minute slot.
  HOUR = Time.zone.parse("2026-12-01 10:00:00")

  def setup
    @original_request_thresholds = RailsPulse.configuration.request_thresholds
    @original_query_thresholds = RailsPulse.configuration.query_thresholds
    RailsPulse.configuration.request_thresholds = { slow: 700, very_slow: 2000, critical: 4000 }
    RailsPulse.configuration.query_thresholds = { slow: 100, very_slow: 500, critical: 1000 }
    # 60 an hour: 10 per ten-minute slot, at most 5 of them ordinary.
    @capture = RailsPulse::DetailCapture.new(per_hour: 60)
  end

  def teardown
    RailsPulse.configuration.request_thresholds = @original_request_thresholds
    RailsPulse.configuration.query_thresholds = @original_query_thresholds
    RailsPulse::DetailCapture.reset!
  end

  def kept(times, route: ROUTE, duration: 20.0, status: 200, operations: [], at: HOUR)
    Array.new(times) { @capture.keep?(route, duration, status, operations: operations, now: at) }.count(true)
  end

  def sql(duration)
    { operation_type: "sql", label: "SELECT 1", duration: duration }
  end

  # Budget Tests

  test "ordinary requests fill half of a slot's budget" do
    assert_equal 5, kept(8)
  end

  test "slow requests fill the whole slot, including what ordinary ones left" do
    assert_equal 5, kept(5)
    assert_equal 5, kept(8, duration: 900.0)
  end

  test "ordinary requests cannot take the room slow ones need" do
    assert_equal 10, kept(12, duration: 900.0)
    assert_equal 0, kept(3)
  end

  test "each ten-minute slot starts with a fresh budget" do
    assert_equal 10, kept(15, duration: 900.0, at: HOUR)
    assert_equal 10, kept(15, duration: 900.0, at: HOUR + 10.minutes)
    assert_equal 0, kept(1, duration: 900.0, at: HOUR + 19.minutes)
  end

  test "every route has its own budget" do
    assert_equal 5, kept(8, route: ROUTE)
    assert_equal 5, kept(8, route: OTHER_ROUTE)
  end

  test "a quiet route keeps every request" do
    assert_equal 4, kept(4)
  end

  test "an hour keeps at most per_hour slow and ordinary requests" do
    total = (0...6).sum { |slot| kept(20, duration: 900.0, at: HOUR + (slot * 10).minutes) }

    assert_equal 60, total
  end

  # Always-Kept Tests

  test "errors are kept whatever the slot has used, up to per_hour an hour" do
    kept(12, duration: 900.0)

    assert_equal 60, kept(70, status: 500)
    assert_equal 0, kept(1, status: 503, at: HOUR + 50.minutes)
    assert_equal 1, kept(1, status: 500, at: HOUR + 1.hour)
  end

  test "a request over the critical line is kept like an error" do
    kept(12, duration: 900.0)

    assert_equal 3, kept(3, duration: 4000.0)
  end

  test "4xx responses are not errors" do
    assert_equal 5, kept(8, status: 404)
  end

  # Line Tests

  test "without a baseline the default route lines decide what is slow" do
    kept(5)

    assert_equal 0, kept(1, duration: 499.0)
    assert_equal 1, kept(1, duration: 500.0)
  end

  test "under a route hash a deprecated request_thresholds still decides what is slow" do
    with_configuration(route_thresholds: { slow: 400 }, request_thresholds: { slow: 800, very_slow: 2000, critical: 4000 }) do
      kept(5)

      assert_equal 0, kept(1, duration: 799.0)
      assert_equal 1, kept(1, duration: 800.0)
    end
  end

  test "a fast request that ran a query over the query slow line counts as slow" do
    kept(5)

    assert_equal 0, kept(1, operations: [ sql(99.0) ])
    assert_equal 5, kept(6, operations: [ sql(3.0), sql(100.0) ])
  end

  test "under auto query thresholds a slow query is judged by the default query line" do
    RailsPulse.configuration.query_thresholds = :auto
    capture = RailsPulse::DetailCapture.new(per_hour: 60)
    keep = ->(duration) { capture.keep?(ROUTE, 20.0, 200, operations: [ sql(duration) ], now: HOUR) }
    5.times { keep.call(1.0) }

    refute keep.call(RailsPulse::Thresholds::DEFAULTS[:query][:slow] - 1)
    assert keep.call(RailsPulse::Thresholds::DEFAULTS[:query][:slow])
  end

  test "only SQL operations count towards a slow query" do
    kept(5)

    assert_equal 0, kept(1, operations: [ { operation_type: "template", label: "index", duration: 900.0 } ])
  end

  test "a route's baseline P95 decides what is slow once lines are loaded" do
    route = trusted_baseline(rails_pulse_routes(:api_users), 120.0)
    key = [ route.controller_action, route.path ]

    with_configuration(route_thresholds: :auto) do
      @capture.refresh_lines_if_due(now: HOUR)
      kept(5, route: key)

      assert_equal 0, kept(1, route: key, duration: 119.0)
      assert_equal 5, kept(6, route: key, duration: 120.0)
      assert_equal 0, kept(1, route: key, duration: 479.0)
      assert_equal 1, kept(1, route: key, duration: 480.0), "four times the baseline is critical"
    end
  end

  test "lines reload only after the refresh interval" do
    route = rails_pulse_routes(:api_users)
    key = [ route.controller_action, route.path ]

    with_configuration(route_thresholds: :auto) do
      @capture.refresh_lines_if_due(now: HOUR)
      trusted_baseline(route, 120.0)

      @capture.refresh_lines_if_due(now: HOUR + 9.minutes)

      assert_nil @capture.line_for(key)

      @capture.refresh_lines_if_due(now: HOUR + 10.minutes)

      assert_in_delta 120.0, @capture.line_for(key)[:slow]
    end
  end

  test "a route without enough history uses the default lines under auto" do
    route = rails_pulse_routes(:api_users)
    route.update_columns(baseline_p95_duration: 120.0, baseline_periods: 1, baseline_sample_count: 500)
    key = [ route.controller_action, route.path ]

    with_configuration(route_thresholds: :auto) do
      @capture.refresh_lines_if_due(now: HOUR)

      assert_nil @capture.line_for(key)
      kept(5, route: key)

      assert_equal 0, kept(1, route: key, duration: 499.0)
      assert_equal 1, kept(1, route: key, duration: 500.0)
    end
  end

  test "fixed route thresholds ignore baselines" do
    route = trusted_baseline(rails_pulse_routes(:api_users), 120.0)

    with_configuration(route_thresholds: { slow: 400, very_slow: 1500, critical: 3000 }) do
      @capture.refresh_lines_if_due(now: HOUR)

      assert_nil @capture.line_for([ route.controller_action, route.path ])
    end
  end

  # Edge Cases

  test "a route with no controller action is keyed by its path" do
    route = trusted_baseline(rails_pulse_routes(:api_users), 300.0)
    route.update_columns(controller_action: nil)

    with_configuration(route_thresholds: :auto) do
      @capture.refresh_lines_if_due(now: HOUR)

      assert_in_delta 300.0, @capture.line_for([ nil, route.path ])[:slow]
    end
  end

  test "per_hour under six still keeps at least one request a slot" do
    capture = RailsPulse::DetailCapture.new(per_hour: 1)

    assert capture.keep?(ROUTE, 20.0, 200, now: HOUR)
    assert_not capture.keep?(ROUTE, 900.0, 200, now: HOUR)
  end

  test "current is built from the configured per_hour and reset! discards it" do
    original = RailsPulse.configuration.full_details_per_hour
    RailsPulse.configuration.full_details_per_hour = 6
    RailsPulse::DetailCapture.reset!

    assert_equal 6, RailsPulse::DetailCapture.current.per_hour
    assert_same RailsPulse::DetailCapture.current, RailsPulse::DetailCapture.current
  ensure
    RailsPulse.configuration.full_details_per_hour = original
  end

  private

  def trusted_baseline(route, p95)
    route.update_columns(baseline_p95_duration: p95, baseline_periods: 5, baseline_sample_count: 500)
    route
  end
end
