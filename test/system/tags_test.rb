require "test_helper"

class TagsTest < ApplicationSystemTestCase
  def setup
    super
    @job = rails_pulse_jobs(:mailer_job)

    # Configure tags for testing
    @original_tags = RailsPulse.configuration.tags
    RailsPulse.configure do |config|
      config.tags = [ "critical", "monitoring", "scheduled" ]
    end
  end

  def teardown
    # Restore the dummy app's configured tags
    RailsPulse.configure do |config|
      config.tags = @original_tags
    end
    super
  end

  test "can add and remove tags" do
    visit_rails_pulse_path "/jobs/#{@job.id}"

    # Wait for page to load
    assert_selector ".tag-manager", wait: 5

    # === Add a tag ===
    # Click the "tag +" button to open the tag menu
    find(".tag-add-button", text: "tag +").click

    # Wait for popover menu to appear
    assert_selector ".popover", visible: true, wait: 3

    # Click on "Critical" tag in the menu
    within(".menu") do
      click_button "Critical"
    end

    # Brief pause to allow full page redirect to complete
    sleep 0.1

    # Verify tag was added and appears in the tag list
    assert_selector ".badge", text: "Critical", wait: 5

    # === Remove the tag ===
    # Find and click the remove button (X) on the tag
    within(".tag-list") do
      # The tag badge should have a remove button with class "tag-remove"
      tag_badge = find(".badge", text: "Critical")
      within(tag_badge) do
        find("button.tag-remove").click
      end
    end

    # Brief pause to allow full page redirect to complete
    sleep 0.1

    # Verify tag was removed
    assert_no_selector ".badge", text: "Critical", wait: 5

    # === Add multiple tags ===
    # Click the "tag +" button again
    find(".tag-add-button", text: "tag +").click

    assert_selector ".popover", visible: true, wait: 3

    within(".menu") do
      click_button "Monitoring"
    end

    # Brief pause to allow full page redirect to complete
    sleep 0.1

    assert_selector ".badge", text: "Monitoring", wait: 5

    # Add another tag
    find(".tag-add-button", text: "tag +").click

    assert_selector ".popover", visible: true, wait: 3

    within(".menu") do
      click_button "Scheduled"
    end

    # Brief pause to allow full page redirect to complete
    sleep 0.1

    # Verify both tags are present
    assert_selector ".badge", text: "Monitoring", wait: 5
    assert_selector ".badge", text: "Scheduled"

    # === Remove one of the tags ===
    within(".tag-list") do
      tag_badge = find(".badge", text: "Monitoring")
      within(tag_badge) do
        find("button.tag-remove").click
      end
    end

    # Brief pause to allow full page redirect to complete
    sleep 0.1

    # Verify only one tag remains
    assert_no_selector ".badge", text: "Monitoring", wait: 5
    assert_selector ".badge", text: "Scheduled"
  end

  test "table tags wrap within their cell" do
    # The hyphenated and two-word tags would break inside their badge if it could wrap
    tags = %w[admin report needs_review billing slow-path api competition weekly background external]
    route = rails_pulse_routes(:api_users)
    job = rails_pulse_jobs(:report_job)
    [ RailsPulse::Route, RailsPulse::Request, RailsPulse::Query, RailsPulse::Job, RailsPulse::JobRun ].each do |model|
      model.update_all(tags: tags.to_json)
    end
    # The job page lists runs that fall inside a summarized period
    job.runs.update_all(occurred_at: rails_pulse_summaries(:job_summary_report_day).period_start)

    [ "/routes", "/routes/#{route.id}", "/requests", "/queries", "/jobs", "/jobs/#{job.id}" ].each do |path|
      visit_rails_pulse_path path

      cell = find(".table-scroll td:last-child:has(.badge)", match: :first)
      cell.assert_selector ".badge", count: tags.size
      layout = cell.evaluate_script(<<~JS)
        (() => {
          const boxes = Array.from(this.querySelectorAll(".badge")).map(badge => badge.getBoundingClientRect())
          return {
            overflow: Math.max(...boxes.map(box => box.right)) - this.getBoundingClientRect().right,
            heights: [...new Set(boxes.map(box => Math.round(box.height)))],
            lines: [...new Set(boxes.map(box => Math.round(box.top)))]
          }
        })()
      JS

      assert_operator layout["overflow"], :<=, 0, "#{path}: tags run #{layout["overflow"]}px past their cell"
      assert_equal 1, layout["heights"].size, "#{path}: a tag breaks inside its badge"
      assert_operator layout["lines"].size, :>, 1, "#{path}: tags do not wrap"
      assert_operator layout["lines"].size, :<, tags.size, "#{path}: every tag is on its own line"
      layout["lines"].each_cons(2) do |upper, lower|
        assert_operator lower - upper, :>=, layout["heights"].first + 4, "#{path}: wrapped lines of tags touch"
      end
    end
  end
end
