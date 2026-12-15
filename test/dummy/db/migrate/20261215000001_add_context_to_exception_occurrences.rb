class AddContextToExceptionOccurrences < ActiveRecord::Migration[7.0]
  def change
    return unless table_exists?(:rails_pulse_exception_occurrences)

    unless column_exists?(:rails_pulse_exception_occurrences, :context)
      add_column :rails_pulse_exception_occurrences, :context, :text,
        comment: "JSON hash returned by config.exception_context (user id, account, …), filtered — web requests only"
    end
  end
end
