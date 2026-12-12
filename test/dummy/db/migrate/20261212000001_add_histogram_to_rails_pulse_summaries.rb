class AddHistogramToRailsPulseSummaries < ActiveRecord::Migration[7.0]
  def change
    return unless table_exists?(:rails_pulse_summaries)

    unless column_exists?(:rails_pulse_summaries, :histogram)
      add_column :rails_pulse_summaries, :histogram, :text,
        comment: "JSON of DurationHistogram bucket index => count, merged across periods for window percentiles"
    end
  end
end
