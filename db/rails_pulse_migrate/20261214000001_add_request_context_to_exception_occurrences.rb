class AddRequestContextToExceptionOccurrences < ActiveRecord::Migration[7.0]
  def change
    return unless table_exists?(:rails_pulse_exception_occurrences)

    unless column_exists?(:rails_pulse_exception_occurrences, :request_context)
      add_column :rails_pulse_exception_occurrences, :request_context, :text,
        comment: "JSON of where a web request came from: filtered referrer, kind (html, turbo_frame, turbo_stream, …) and Turbo Frame id"
    end
  end
end
