module RailsPulse
  class ApplicationJob < ActiveJob::Base
    # SummaryJob's midnight and Monday checks, and every other date a job
    # works out, must agree with the zone summaries are cut in.
    around_perform { |_job, block| RailsPulse.with_time_zone(&block) }
  end
end
