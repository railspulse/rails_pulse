require "test_helper"

class RailsPulse::ThresholdsHelperTest < ActionView::TestCase
  include RailsPulse::ThresholdsHelper
  fixtures :rails_pulse_routes, :rails_pulse_queries

  def setup
    @route = rails_pulse_routes(:api_users)
    super
  end

  # threshold_lines_summary Tests

  test "a route with enough history shows its own lines and where they come from" do
    @route.update_columns(baseline_p95_duration: 180.0, baseline_periods: 5, baseline_sample_count: 500)

    with_configuration(route_thresholds: :auto) do
      assert_equal "Slow ≥ 180ms · very slow ≥ 360ms · critical ≥ 720ms, from this route's usual P95 over the " \
                   "last 28 days. Needs Attention lists it from twice its usual P95.",
                   threshold_lines_summary(:route, @route)
    end
  end

  test "a subject without enough history says it uses the defaults for now" do
    query = rails_pulse_queries(:simple_query)

    with_configuration(query_thresholds: :auto) do
      assert_equal "Slow ≥ 100ms · very slow ≥ 500ms · critical ≥ 1000ms, fixed defaults until this query has " \
                   "3 days and 100 executions of history.",
                   threshold_lines_summary(:query, query)
    end
  end

  test "fixed thresholds name the setting" do
    with_configuration(route_thresholds: { slow: 400, very_slow: 1200, critical: 2500 }) do
      assert_equal "Slow ≥ 400ms · very slow ≥ 1200ms · critical ≥ 2500ms, set in config.route_thresholds.",
                   threshold_lines_summary(:route, @route)
    end
  end

  # times_usual_tag Tests

  test "a duration is compared with its route's usual P95 and coloured by the line it reached" do
    @route.update_columns(baseline_p95_duration: 200.0, baseline_periods: 5, baseline_sample_count: 500)

    with_configuration(route_thresholds: :auto) do
      tag = times_usual_tag(:route, 900, @route)

      assert_includes tag, ">4.5× its usual P95<"
      assert_includes tag, "text-negative"
      assert_includes tag, "usual P95 is 200ms. Slow ≥ 200ms · very slow ≥ 400ms · critical ≥ 800ms"
      assert_includes times_usual_tag(:route, 100, @route), 'data-times-usual="normal"'
    end
  end

  test "under fixed thresholds the colour follows them and the ratio is still shown" do
    @route.update_columns(baseline_p95_duration: 200.0, baseline_periods: 5, baseline_sample_count: 500)

    with_configuration(route_thresholds: { slow: 1000, very_slow: 2000, critical: 4000 }) do
      tag = times_usual_tag(:route, 900, @route)

      assert_includes tag, "4.5× its usual P95"
      assert_includes tag, 'data-times-usual="normal"'
    end
  end

  test "there is no comparison without enough history or without a duration" do
    assert_nil times_usual_tag(:route, 900, @route)

    @route.update_columns(baseline_p95_duration: 200.0, baseline_periods: 5, baseline_sample_count: 500)

    assert_nil times_usual_tag(:route, nil, @route)
  end

  test "a tiny ratio does not read as zero and a huge one has delimiters" do
    @route.update_columns(baseline_p95_duration: 9_000.0, baseline_periods: 5, baseline_sample_count: 500)

    assert_equal "under 0.1× its usual P95", times_usual_text(:route, 60, @route)
    assert_equal "1,500.0× its usual P95", times_usual_text(:route, 13_500_000, @route)
  end

  # attention_threshold_explanation Tests

  test "under auto Needs Attention explains the two lines and points at Total time" do
    with_configuration(route_thresholds: :auto, query_thresholds: :auto, job_thresholds: :auto) do
      text = attention_threshold_explanation

      assert_includes text, "twice its usual"
      assert_includes text, "Total time"
      assert_not_includes text, "fixed thresholds"
    end
  end

  test "kinds with fixed thresholds are named" do
    with_configuration(route_thresholds: :auto, query_thresholds: { slow: 50 }, job_thresholds: { slow: 900 }) do
      assert_includes attention_threshold_explanation, "Queries and Jobs use the fixed thresholds set in config."
    end
  end

  test "with every kind fixed the explanation is about the configured thresholds" do
    with_configuration(route_thresholds: { slow: 400 }, query_thresholds: { slow: 50 }, job_thresholds: { slow: 900 }) do
      assert_equal "Routes, queries and jobs are listed when their P95 passes the slow or critical threshold set in config.",
                   attention_threshold_explanation
    end
  end

  # attention_threshold_rule Tests

  test "the short rule under auto says when something is listed" do
    with_configuration(route_thresholds: :auto, query_thresholds: :auto, job_thresholds: :auto) do
      assert_equal "Routes, queries and jobs are listed at 2× their usual P95, critical at 4×. " \
                   "A request can be slow without its route being listed.", attention_threshold_rule
      assert_predicate self, :any_automatic_thresholds?
    end
  end

  test "the short rule names the kinds on fixed thresholds" do
    with_configuration(route_thresholds: :auto, query_thresholds: :auto, job_thresholds: { slow: 900 }) do
      assert_equal "Routes and queries are listed at 2× their usual P95, critical at 4×. Jobs use fixed thresholds.",
                   attention_threshold_rule
    end
  end

  test "the short rule with every kind fixed points at the config" do
    with_configuration(route_thresholds: { slow: 400 }, query_thresholds: { slow: 50 }, job_thresholds: { slow: 900 }) do
      assert_equal "Listed past the slow or critical thresholds set in config.", attention_threshold_rule
      assert_not any_automatic_thresholds?
    end
  end
end
