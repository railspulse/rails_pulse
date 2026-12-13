require "test_helper"

class RailsPulse::AutoThresholdsTest < ActiveSupport::TestCase
  # Calculation Tests

  test "slow is the subject's P95, very slow twice that and critical four times" do
    lines = RailsPulse::AutoThresholds.for(:route, 180.0)

    assert_equal({ slow: 180.0, very_slow: 360.0, critical: 720.0 }, lines)
  end

  test "a P95 under the noise floor is raised to the floor before multiplying" do
    assert_equal({ slow: 50.0, very_slow: 100.0, critical: 200.0 }, RailsPulse::AutoThresholds.for(:route, 2.0))
    assert_in_delta 5.0, RailsPulse::AutoThresholds.for(:query, 0.4)[:slow]
    assert_in_delta 100.0, RailsPulse::AutoThresholds.for(:job, 12.0)[:slow]
  end

  test "a P95 exactly at the floor stays at the floor" do
    assert_in_delta 50.0, RailsPulse::AutoThresholds.for(:route, 50.0)[:slow]
  end

  # Edge Cases

  test "no baseline gives no lines" do
    assert_nil RailsPulse::AutoThresholds.for(:route, nil)
  end

  test "an unknown kind raises" do
    assert_raises(KeyError) { RailsPulse::AutoThresholds.for(:request, 100.0) }
  end
end
