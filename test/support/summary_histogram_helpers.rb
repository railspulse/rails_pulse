# Writes a day summary whose figures describe the given durations, as
# SummaryService would: exact percentiles, extremes and a histogram.
# histogram: false leaves the histogram out, as on summaries written before
# histograms were stored.
module SummaryHistogramHelpers
  def day_summary_of(subject, day, durations, histogram: true)
    sorted = durations.sort
    p95 = sorted[[ (0.95 * sorted.size).ceil - 1, 0 ].max]

    RailsPulse::Summary.create!(
      summarizable: subject, period_type: "day",
      period_start: day.beginning_of_day, period_end: day.end_of_day,
      count: sorted.size, avg_duration: sorted.sum / sorted.size, total_duration: sorted.sum,
      min_duration: sorted.first, max_duration: sorted.last, p95_duration: p95,
      histogram: (RailsPulse::DurationHistogram.dump_of(sorted) if histogram)
    )
  end
end
