module RailsPulse
  module Queries
    module Cards
      class PercentileQueryTimes < RailsPulse::Cards::Base
        def initialize(query: nil, **kwargs)
          super(subject: query, **kwargs)
        end

        def to_metric_card
          # Use base class helper for query construction
          base_query = base_summary_query("RailsPulse::Query")

          metrics = base_query.select(
            window_sql("SUM(CASE WHEN period_start >= :current_start THEN p95_duration * count ELSE 0 END) / NULLIF(SUM(CASE WHEN period_start >= :current_start THEN count ELSE 0 END), 0) AS current_p95"),
            window_sql("SUM(CASE WHEN period_start >= :range_start AND period_start < :current_start THEN p95_duration * count ELSE 0 END) / NULLIF(SUM(CASE WHEN period_start >= :range_start AND period_start < :current_start THEN count ELSE 0 END), 0) AS previous_p95"),
            window_sql("SUM(CASE WHEN period_start >= :current_start THEN count ELSE 0 END) AS current_count")
          ).take

          # Calculate metrics from single query result
          current_period_p95 = merged_p95(base_query.where(period_start: current_window_start..)) || metrics.current_p95 || 0
          current_count = metrics.current_count.to_i
          p95_query_time = current_period_p95.round(0)

          baseline = baseline_trend_for(@subject, metric: :p95)

          if baseline
            trend_icon, trend_amount, trend_caption = baseline
          elsif show_trend?
            previous_period_p95 = merged_p95(base_query.where(period_start: range_start...current_window_start)) || metrics.previous_p95 || 0
            trend_icon, trend_amount = trend_for(current_period_p95, previous_period_p95)
          end

          # Create a query for sparkline data using only the current period
          sparkline_query = RailsPulse::Summary
            .with_tag_filters(@disabled_tags, @show_non_tagged)
            .where(
              summarizable_type: "RailsPulse::Query",
              period_type: @period_type,
              period_start: current_window_start..now
            )
          sparkline_query = sparkline_query.where(summarizable_id: @subject.id) if @subject

          weighted_sums = bucket_by_period(sparkline_query) { |relation| relation.sum("p95_duration * count") }
          period_counts = bucket_by_period(sparkline_query) { |relation| relation.sum(:count) }

          # Weighted averages stand only for periods without histograms
          averages_by_period = weighted_sums.each_with_object({}) do |(period, weighted), hash|
            count = period_counts[period].to_i
            hash[period] = count > 0 ? (weighted.to_f / count).round(0) : 0
          end
          averages_by_period.merge!(merged_p95_by_period(sparkline_query).transform_values(&:round))

          # Use base class sparkline generation (handles hour vs day automatically)
          sparkline_data = sparkline_from(averages_by_period)

          {
            id: "percentile_query_times",
            chart_color: RailsPulse::ChartColors::P95,
            context: "queries",
            title: "P95 Query Time",
            summary: format_duration(p95_query_time),
            chart_data: sparkline_data,
            trend_icon: trend_icon,
            trend_amount: trend_amount,
            trend_text: trend_caption || (show_trend? ? comparison_period_text : nil),
            period_stat: current_count > 0 ? "Across #{format_number(current_count)} queries" : period_date_range,
            help_heading: "P95 Query Time",
            help_text: "The 95th percentile database query duration — 95% of executions in the window complete faster than this, across every query shown. Slow queries are often caused by missing indexes or N+1 patterns."
          }
        end
      end
    end
  end
end
