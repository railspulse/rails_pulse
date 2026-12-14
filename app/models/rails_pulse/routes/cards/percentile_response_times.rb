module RailsPulse
  module Routes
    module Cards
      class PercentileResponseTimes < RailsPulse::Cards::Base
        def initialize(route: nil, **kwargs)
          super(subject: route, **kwargs)
        end

        def to_metric_card
          # Use base class helper for query construction
          base_query = base_summary_query("RailsPulse::Route")

          metrics = base_query.select(
            window_sql("SUM(CASE WHEN period_start >= :current_start THEN p95_duration * count ELSE 0 END) / NULLIF(SUM(CASE WHEN period_start >= :current_start THEN count ELSE 0 END), 0) AS current_p95"),
            window_sql("SUM(CASE WHEN period_start >= :range_start AND period_start < :current_start THEN p95_duration * count ELSE 0 END) / NULLIF(SUM(CASE WHEN period_start >= :range_start AND period_start < :current_start THEN count ELSE 0 END), 0) AS previous_p95"),
            window_sql("SUM(CASE WHEN period_start >= :current_start THEN count ELSE 0 END) AS current_count")
          ).take

          # Calculate metrics from single query result
          current_period_p95 = merged_p95(base_query.where(period_start: current_window_start..)) || metrics&.current_p95 || 0
          current_count = metrics&.current_count.to_i
          p95_response_time = current_period_p95.round(0)

          has_data = current_count > 0

          # Prefer a comparison against this route's own history; fall back to
          # period-over-period on the index, where there is no single subject.
          baseline = baseline_trend_for(@subject, metric: :p95)

          if baseline
            trend_icon, trend_amount, trend_caption = baseline
          elsif show_trend?
            previous_period_p95 = merged_p95(base_query.where(period_start: range_start...current_window_start)) || metrics&.previous_p95 || 0
            trend_icon, trend_amount = has_data ? trend_for(current_period_p95, previous_period_p95) : [ "move-right", "—" ]
          end

          # Build sparkline data using base class helpers
          sparkline_query = build_sparkline_query("RailsPulse::Route")
          weighted_sums = group_sparkline_by_period(sparkline_query, "p95_duration * count")
          period_counts = group_sparkline_by_period(sparkline_query, :count)

          # Weighted averages stand only for periods without histograms
          averages_by_period = weighted_sums.each_with_object({}) do |(period, weighted), hash|
            count = period_counts[period].to_i
            hash[period] = count > 0 ? (weighted.to_f / count).round(0) : 0
          end
          averages_by_period.merge!(merged_p95_by_period(sparkline_query).transform_values(&:round))

          # Use base class sparkline generation (handles hour vs day automatically)
          sparkline_data = sparkline_from(averages_by_period)

          {
            id: "percentile_response_times",
            chart_color: RailsPulse::ChartColors::P95,
            context: "routes",
            title: "P95 Response Time",
            summary: has_data ? "#{p95_response_time} ms" : "—",
            chart_data: sparkline_data,
            trend_icon: trend_icon,
            trend_amount: trend_amount,
            trend_text: trend_caption || (show_trend? ? comparison_period_text : nil),
            period_stat: has_data ? "Across #{format_number(current_count)} requests" : period_date_range,
            help_heading: "P95 Response Time",
            help_text: "The 95th percentile response time — 95% of requests in the window are faster than this, across every route shown. A rising P95 indicates increasing slowness affecting your users."
          }
        end
      end
    end
  end
end
