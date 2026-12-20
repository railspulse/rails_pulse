class AddSummarizableIndexToRailsPulseSummaries < ActiveRecord::Migration[7.2]
  def change
    return unless table_exists?(:rails_pulse_summaries)

    # Databases first built by 0.2.x lack this index; every later install has it.
    add_index :rails_pulse_summaries, [ :summarizable_type, :summarizable_id ],
      name: "index_rails_pulse_summaries_on_summarizable", if_not_exists: true
  end
end
