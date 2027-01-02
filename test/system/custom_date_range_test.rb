require "test_helper"
require_relative "../support/global_filters_helpers"

class CustomDateRangeTest < ApplicationSystemTestCase
  include GlobalFiltersHelpers

  def setup
    super
    # Fixtures are automatically loaded
  end

  test "custom date range picker complete workflow" do
    visit_rails_pulse_path "/routes"

    # Wait for page to fully load
    assert_selector "body", wait: 5
    sleep 0.5

    # === STEP 1: Verify time range selector is visible ===
    assert_selector ".time-range-trigger", visible: true

    # === STEP 2: Open custom date range modal ===
    # Click the time range trigger to open popover
    find(".time-range-trigger").click

    assert_selector '[data-rails-pulse--popover-target="menu"]', visible: true, wait: 3

    # Click "Custom Range..." to open modal
    find("button", text: "Custom Range...").click

    # Verify modal appears
    assert_custom_picker_visible

    # Verify there is a separate picker for each end of the range (hidden inputs)
    assert_selector "#time_range_custom_start", visible: :all, wait: 3
    assert_selector "#time_range_custom_end", visible: :all, wait: 3

    # Verify close button (X) is visible
    assert_selector '[data-action*="time-range#cancelCustom"]', visible: true

    # === STEP 3: Set custom date range ===
    start_date = 2.days.ago.strftime("%Y-%m-%d %H:%M")
    end_date = Time.current.strftime("%Y-%m-%d %H:%M")

    # Wait for flatpickr to initialize
    sleep 0.5

    # Set the date range using flatpickr API
    set_custom_range_inputs(start_date, end_date)

    sleep 0.3

    # Verify both inputs have a value
    assert_equal start_date, find("#time_range_custom_start", visible: :all).value
    assert_equal end_date, find("#time_range_custom_end", visible: :all).value

    # === STEP 4: Apply custom range ===
    within('[data-rails-pulse--time-range-target="modal"]') do
      click_button "Apply"
    end

    # Modal should close
    assert_no_selector '[data-rails-pulse--time-range-target="modalWrapper"]', visible: true, wait: 3

    # Wait for page to reload with custom range
    assert_selector "table", wait: 5

    # === STEP 5: Verify custom range was applied ===
    # The time range trigger should show the custom date range in its label
    label_text = find('[data-rails-pulse--time-range-target="label"]').text

    assert_predicate label_text, :present?, "Time range label should show custom dates"

    # Verify we have data displayed
    assert_selector "table tbody tr", minimum: 1, wait: 3

    # === STEP 6: Test canceling custom range modal ===
    # Open the modal again
    find(".time-range-trigger").click

    assert_selector '[data-rails-pulse--popover-target="menu"]', visible: true, wait: 3
    find("button", text: "Custom Range...").click

    assert_custom_picker_visible

    # Click cancel button
    close_custom_range_modal

    # Modal should be closed
    assert_no_selector '[data-rails-pulse--time-range-target="modalWrapper"]', visible: true

    # === STEP 7: Test switching to a preset range ===
    # Open time range selector
    find(".time-range-trigger").click

    assert_selector '[data-rails-pulse--popover-target="menu"]', visible: true, wait: 3

    # Select "Last 7 days" preset
    find('button[data-preset="last_7_days"]').click

    # Wait for page to reload
    assert_selector "table", wait: 5

    # Verify label updated to show "Last 7 days"
    assert_time_range_label "Last 7 days"

    # === STEP 8: Test persistence across pages ===
    # The time range should persist when navigating to another page
    visit_rails_pulse_path "/queries"

    # Wait for page load
    assert_selector "body", wait: 5
    sleep 0.5

    # Time range label should still show "Last 7 days"
    assert_time_range_label "Last 7 days"

    # === STEP 9: Set another custom range ===
    start_date_new = 10.days.ago.strftime("%Y-%m-%d %H:%M")
    end_date_new = 3.days.ago.strftime("%Y-%m-%d %H:%M")

    find(".time-range-trigger").click

    assert_selector '[data-rails-pulse--popover-target="menu"]', visible: true, wait: 3
    find("button", text: "Custom Range...").click

    assert_custom_picker_visible

    sleep 0.5

    set_custom_range_inputs(start_date_new, end_date_new)

    sleep 0.3

    within('[data-rails-pulse--time-range-target="modal"]') do
      click_button "Apply"
    end

    assert_no_selector '[data-rails-pulse--time-range-target="modalWrapper"]', visible: true, wait: 3

    # Verify custom range label is displayed
    label_text_final = find('[data-rails-pulse--time-range-target="label"]').text

    assert_predicate label_text_final, :present?, "Time range label should show new custom dates"
  end

  test "picking a one hour window on a single day through the pickers" do
    day = Date.current
    open_custom_range_modal

    pick_date_time "time_range_custom_start", day, hour: 2
    pick_date_time "time_range_custom_end", day, hour: 3

    within('[data-rails-pulse--time-range-target="modal"]') { click_button "Apply" }

    # The time field starts at 12 PM, so 2 and 3 are afternoon hours
    label = day.strftime("%b %-d")

    assert_time_range_label "#{label}, 14:00 – #{label}, 15:00"
  end

  test "an end before the start is rejected, and cancelling empties both pickers" do
    day = Date.current
    open_custom_range_modal

    pick_date_time "time_range_custom_start", day, hour: 3
    pick_date_time "time_range_custom_end", day, hour: 2

    within('[data-rails-pulse--time-range-target="modal"]') { click_button "Apply" }

    assert_text "The end must be after the start."
    assert_custom_picker_visible

    close_custom_range_modal
    find(".time-range-trigger").click
    find("button", text: "Custom Range...").click

    assert_custom_picker_visible
    assert_equal "", find("#time_range_custom_start + input").value
    assert_equal "", find("#time_range_custom_end + input").value
  end

  private

  def open_custom_range_modal
    visit_rails_pulse_path "/routes"
    find(".time-range-trigger").click
    find("button", text: "Custom Range...").click

    assert_custom_picker_visible
  end

  # Clicks through the picker the way a user does. Flatpickr hides the input
  # with the id and shows a formatted copy right after it.
  def pick_date_time(id, day, hour:)
    find("##{id} + input").click

    within(".flatpickr-calendar.open") do
      find(".flatpickr-day[aria-label='#{day.strftime('%B %-d, %Y')}']").click
      field = find(".flatpickr-hour")
      field.set(hour.to_s)
      field.send_keys(:enter)
    end

    assert_no_selector ".flatpickr-calendar.open"
  end
end
