require "test_helper"

module RailsPulse
  module Jobs
    module Cards
      class P95DurationTest < ActiveSupport::TestCase
        fixtures :rails_pulse_jobs

        def setup
          ENV["TEST_TYPE"] = "functional"
          super
          @job = rails_pulse_jobs(:report_job)
          @card = P95Duration.new(job: @job, period: 7)
          @index_card = P95Duration.new(period: 7)
          @now = Time.current
          travel_to @now

          # Clean up any existing summaries
          RailsPulse::Summary.delete_all
        end

        def teardown
          travel_back
          super
        end

        test "returns a metric card hash for a specific job" do
          card_data = @card.to_metric_card

          assert_kind_of Hash, card_data
          assert_equal "jobs_p95_duration", card_data[:id]
          assert_equal "jobs", card_data[:context]
          assert_equal "95th Percentile Duration", card_data[:title]
          assert_includes card_data.keys, :summary
          assert_includes card_data.keys, :chart_data
          assert_includes card_data.keys, :trend_icon
          assert_includes card_data.keys, :trend_amount
          assert_includes card_data.keys, :trend_text
        end

        test "returns a metric card hash for all jobs (index page)" do
          card_data = @index_card.to_metric_card

          assert_kind_of Hash, card_data
          assert_equal "jobs_p95_duration", card_data[:id]
          assert_equal "jobs", card_data[:context]
          assert_equal "95th Percentile Duration", card_data[:title]
        end

        test "calculates weighted P95 duration" do
          # Create summary data for the last 14 days
          14.times do |i|
            period_start = (@now - i.days).beginning_of_day
            RailsPulse::Summary.create!(
              summarizable: @job,
              period_type: "day",
              period_start: period_start,
              period_end: period_start.end_of_day,
              count: 10,
              p95_duration: 100 + (i * 10),  # Increasing duration
              p99_duration: 150 + (i * 10),
              avg_duration: 80 + (i * 10)
            )
          end

          card_data = @card.to_metric_card

          # The P95 should be around the weighted average
          assert_predicate card_data[:summary], :present?
          assert_match(/\d+ ms/, card_data[:summary])
        end

        test "generates sparkline data" do
          # Create summary data for the last 7 days (period=7)
          7.times do |i|
            period_start = (@now - i.days).beginning_of_day
            RailsPulse::Summary.create!(
              summarizable: @job,
              period_type: "day",
              period_start: period_start,
              period_end: period_start.end_of_day,
              count: 10,
              p95_duration: 100 + (i * 10),
              p99_duration: 150 + (i * 10),
              avg_duration: 80 + (i * 10)
            )
          end

          card_data = @card.to_metric_card

          assert_kind_of Hash, card_data[:chart_data]
          # Range is 7 days from now - 7 days to now = 8 days inclusive
          assert_equal 8, card_data[:chart_data].keys.size
        end

        test "calculates trend" do
          # Create summary data for two windows
          # Previous week (8-14 days ago)
          7.times do |i|
            period_start = (@now - (8 + i).days).beginning_of_day
            RailsPulse::Summary.create!(
              summarizable: @job,
              period_type: "day",
              period_start: period_start,
              period_end: period_start.end_of_day,
              count: 10,
              p95_duration: 100,
              p99_duration: 150,
              avg_duration: 80
            )
          end

          # Current week (0-7 days ago) - higher values
          7.times do |i|
            period_start = (@now - i.days).beginning_of_day
            RailsPulse::Summary.create!(
              summarizable: @job,
              period_type: "day",
              period_start: period_start,
              period_end: period_start.end_of_day,
              count: 10,
              p95_duration: 200,
              p99_duration: 250,
              avg_duration: 180
            )
          end

          card_data = @card.to_metric_card

          assert_predicate card_data[:trend_icon], :present?
          assert_predicate card_data[:trend_amount], :present?
          assert_predicate card_data[:trend_text], :present?
          # Should show an upward trend since P95 increased
          assert_equal "trending-up", card_data[:trend_icon]
        end

        test "handles no data gracefully" do
          # Clear any existing summaries for this job
          RailsPulse::Summary.where(summarizable: @job, summarizable_type: "RailsPulse::Job").delete_all

          card_data = @card.to_metric_card

          assert_equal "0 ms", card_data[:summary]
          assert_equal "move-right", card_data[:trend_icon]
          assert_equal "0.0%", card_data[:trend_amount]
        end

        test "headline covers the selected window only, not the previous one" do
          create_day_summary(3.days.ago.beginning_of_day, count: 10, p95: 100)
          create_day_summary(10.days.ago.beginning_of_day, count: 10, p95: 500)

          card_data = @card.to_metric_card

          assert_equal "100 ms", card_data[:summary]
          assert_equal "Across 10 runs", card_data[:period_stat]
          assert_equal "trending-down", card_data[:trend_icon]
        end

        private

        def create_day_summary(period_start, count:, p95:)
          RailsPulse::Summary.create!(
            summarizable: @job,
            period_type: "day",
            period_start: period_start,
            period_end: period_start.end_of_day,
            count: count,
            p95_duration: p95,
            p99_duration: p95,
            avg_duration: p95
          )
        end

        # P95 Across Periods Tests

        include SummaryHistogramHelpers

        test "the P95 across several jobs is taken from their histograms, not averaged" do
          RailsPulse::Summary.delete_all
          day = 1.day.ago
          day_summary_of(rails_pulse_jobs(:mailer_job), day, [ 10.0 ] * 900)
          day_summary_of(rails_pulse_jobs(:report_job), day, [ 1000.0 ] * 100)

          card = P95Duration.new(period: 7).to_metric_card

          # Averaging the two P95s by volume gives 109ms; across all 1,000
          # the slowest 5% took a second.
          assert_in_delta 1000, card[:summary].to_f, 50
          assert_in_delta 1000, card[:chart_data].to_h.fetch(day.strftime("%b %-d"))[:value], 50
        end

        test "one job's P95 across several days is taken from their histograms" do
          RailsPulse::Summary.delete_all
          day_summary_of(rails_pulse_jobs(:mailer_job), 1.day.ago, [ 100.0 ] * 80)
          day_summary_of(rails_pulse_jobs(:mailer_job), 2.days.ago, [ 1000.0 ] * 20)

          card = P95Duration.new(job: rails_pulse_jobs(:mailer_job), period: 7).to_metric_card

          assert_in_delta 1000, card[:summary].to_f, 50
        end

        test "jobs without histograms keep the volume-weighted average" do
          RailsPulse::Summary.delete_all
          day = 1.day.ago
          day_summary_of(rails_pulse_jobs(:mailer_job), day, [ 10.0 ] * 900, histogram: false)
          day_summary_of(rails_pulse_jobs(:report_job), day, [ 1000.0 ] * 100)

          card = P95Duration.new(period: 7).to_metric_card

          assert_in_delta 109, card[:summary].to_f, 1
        end
      end
    end
  end
end
