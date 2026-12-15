require "test_helper"

class RailsPulse::ThresholdsTest < ActiveSupport::TestCase
  fixtures :rails_pulse_routes, :rails_pulse_requests, :rails_pulse_jobs, :rails_pulse_job_runs

  def setup
    @route = rails_pulse_routes(:api_users)
    @route.update_columns(baseline_p95_duration: 180.0, baseline_periods: 5, baseline_sample_count: 500)
  end

  # Calculation Tests

  test "under auto, slow is the subject's P95, very slow twice that and critical four times" do
    with_configuration(route_thresholds: :auto) do
      assert_equal({ slow: 180.0, very_slow: 360.0, critical: 720.0 }, RailsPulse::Thresholds.lines(:route, @route))
    end
  end

  test "a P95 under the noise floor is raised to the floor before multiplying" do
    assert_equal({ slow: 50.0, very_slow: 100.0, critical: 200.0 }, RailsPulse::Thresholds.from_p95(:route, 2.0))
    assert_in_delta 5.0, RailsPulse::Thresholds.from_p95(:query, 0.4)[:slow]
    assert_in_delta 100.0, RailsPulse::Thresholds.from_p95(:job, 12.0)[:slow]
  end

  test "a P95 exactly at the floor stays at the floor" do
    assert_in_delta 50.0, RailsPulse::Thresholds.from_p95(:route, 50.0)[:slow]
  end

  test "a subject without enough history uses the defaults" do
    with_configuration(route_thresholds: :auto) do
      @route.update_columns(baseline_periods: 2)

      assert_equal({ slow: 500.0, very_slow: 1500.0, critical: 3000.0 }, RailsPulse::Thresholds.lines(:route, @route))

      @route.update_columns(baseline_periods: 3, baseline_sample_count: 99)

      assert_not RailsPulse::Thresholds.trusted?(@route)

      @route.update_columns(baseline_sample_count: 100)

      assert RailsPulse::Thresholds.trusted?(@route)
    end
  end

  test "a hash applies its lines to every subject, filled from the defaults" do
    with_configuration(route_thresholds: { slow: 200, critical: 900 }) do
      assert_equal({ slow: 200.0, very_slow: 1500.0, critical: 900.0 }, RailsPulse::Thresholds.lines(:route, @route))
      assert_not RailsPulse::Thresholds.auto?(:route)
    end
  end

  test "times_usual divides by the usual P95 whatever the configuration" do
    with_configuration(route_thresholds: { slow: 400 }) do
      assert_in_delta 2.5, RailsPulse::Thresholds.times_usual(:route, 450, @route)
    end
  end

  test "times_usual is nil under the noise floor and given at it" do
    @route.update_columns(baseline_p95_duration: 10.0)

    assert_nil RailsPulse::Thresholds.times_usual(:route, 49.9, @route)
    assert_in_delta 5.0, RailsPulse::Thresholds.times_usual(:route, 50.0, @route)
  end

  test "times_usual is nil without a duration, a subject, enough history or a usual above zero" do
    assert_nil RailsPulse::Thresholds.times_usual(:route, nil, @route)
    assert_nil RailsPulse::Thresholds.times_usual(:route, 450, nil)

    @route.update_columns(baseline_p95_duration: 0)

    assert_nil RailsPulse::Thresholds.times_usual(:route, 450, @route)

    @route.update_columns(baseline_p95_duration: 180.0, baseline_periods: 2)

    assert_nil RailsPulse::Thresholds.times_usual(:route, 450, @route)
  end

  test "line_reached is the worst line at or under the duration" do
    lines = { slow: 100.0, very_slow: 200.0, critical: 400.0 }

    assert_nil RailsPulse::Thresholds.line_reached(99.9, lines)
    assert_equal :slow, RailsPulse::Thresholds.line_reached(100, lines)
    assert_equal :very_slow, RailsPulse::Thresholds.line_reached(399, lines)
    assert_equal :critical, RailsPulse::Thresholds.line_reached(400, lines)
  end

  test "source says where the lines come from" do
    with_configuration(route_thresholds: :auto) do
      assert_equal "baseline", RailsPulse::Thresholds.source(:route, @route)
      assert_equal "defaults", RailsPulse::Thresholds.source(:route, nil)
    end

    with_configuration(route_thresholds: { slow: 400 }) do
      assert_equal "config", RailsPulse::Thresholds.source(:route, @route)
    end
  end

  test "request lines are the route's own under auto and request_thresholds otherwise" do
    with_configuration(route_thresholds: :auto) do
      assert_in_delta 180.0, RailsPulse::Thresholds.request_lines(@route)[:slow]
    end

    with_configuration(route_thresholds: { slow: 400 }) do
      assert_in_delta 400.0, RailsPulse::Thresholds.request_lines(@route)[:slow]
    end

    with_configuration(route_thresholds: { slow: 400 }, request_thresholds: { slow: 800, very_slow: 2000, critical: 4000 }) do
      assert_in_delta 800.0, RailsPulse::Thresholds.request_lines(@route)[:slow]
    end

    with_configuration(route_thresholds: :auto, request_thresholds: { slow: 800, very_slow: 2000, critical: 4000 }) do
      assert_in_delta 180.0, RailsPulse::Thresholds.request_lines(@route)[:slow]
    end
  end

  test "status_number maps line names to the numbers status_sql gives" do
    assert_equal 1, RailsPulse::Thresholds.status_number(:slow)
    assert_equal 2, RailsPulse::Thresholds.status_number("very_slow")
    assert_equal 3, RailsPulse::Thresholds.status_number("critical")
    assert_nil RailsPulse::Thresholds.status_number("all")
    assert_nil RailsPulse::Thresholds.status_number("750")
    assert_nil RailsPulse::Thresholds.status_number(nil)
  end

  # SQL Tests

  test "request_status_sql judges each request against its own route's lines" do
    with_configuration(route_thresholds: :auto) do
      statuses = { 100 => 0, 200 => 1, 400 => 2, 800 => 3 }.to_h do |duration, _|
        request = rails_pulse_requests(:users_request_1)
        request.update_columns(duration: duration, route_id: @route.id)
        [ duration, status_of(request) ]
      end

      assert_equal({ 100 => 0, 200 => 1, 400 => 2, 800 => 3 }, statuses)
    end
  end

  test "request_status_sql uses the defaults for a route without a trusted baseline" do
    with_configuration(route_thresholds: :auto) do
      @route.update_columns(baseline_sample_count: 0)
      request = rails_pulse_requests(:users_request_1)
      request.update_columns(duration: 800, route_id: @route.id)

      assert_equal 1, status_of(request)
    end
  end

  test "request_status_sql uses the route hash, or a deprecated request_thresholds in its place" do
    request = rails_pulse_requests(:users_request_1)
    request.update_columns(duration: 600, route_id: @route.id)

    with_configuration(route_thresholds: { slow: 400 }) do
      assert_equal 1, status_of(request)
    end

    with_configuration(route_thresholds: { slow: 400 }, request_thresholds: { slow: 800, very_slow: 2000, critical: 4000 }) do
      assert_equal 0, status_of(request)
    end
  end

  test "job runs are judged against their own job's lines" do
    with_configuration(job_thresholds: :auto) do
      run = rails_pulse_job_runs(:report_run_success)
      run.job.update_columns(baseline_p95_duration: 1_000.0, baseline_periods: 5, baseline_sample_count: 500)
      run.update_columns(duration: 2_500)

      assert_equal [ run.id ], RailsPulse::JobRun.where(id: run.id).ransack(performance_status_gteq: 2).result.pluck(:id)
      assert_empty RailsPulse::JobRun.where(id: run.id).ransack(performance_status_gteq: 3).result.pluck(:id)
    end
  end

  # Edge Cases

  test "an unknown kind raises" do
    assert_raises(KeyError) { RailsPulse::Thresholds.lines(:request) }
  end

  test "a subject of nil uses the defaults" do
    with_configuration(query_thresholds: :auto) do
      assert_equal({ slow: 100.0, very_slow: 500.0, critical: 1000.0 }, RailsPulse::Thresholds.lines(:query, nil))
    end
  end

  private

  def status_of(request)
    sql = RailsPulse::Thresholds.request_status_sql("rails_pulse_requests.duration", "rails_pulse_requests.route_id")
    RailsPulse::Request.where(id: request.id).pick(Arel.sql(sql)).to_i
  end
end
