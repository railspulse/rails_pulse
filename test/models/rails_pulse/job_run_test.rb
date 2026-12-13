require "test_helper"

module RailsPulse
  class JobRunTest < ActiveSupport::TestCase
    test "validations" do
      run = JobRun.new

      assert_not run.valid?
      assert_includes run.errors[:job], "must exist"
      assert_includes run.errors[:run_id], "can't be blank"
      assert_includes run.errors[:status], "is not included in the list"
      assert_includes run.errors[:occurred_at], "can't be blank"
    end

    test "database unique index enforces run_id uniqueness" do
      existing = rails_pulse_job_runs(:report_run_success)
      job = rails_pulse_jobs(:report_job)

      duplicate = JobRun.new(run_id: existing.run_id, job: job, status: "running", occurred_at: Time.current)

      assert_predicate duplicate, :valid?
      assert_raises ActiveRecord::RecordNotUnique do
        duplicate.save!(validate: false)
      end
    end

    test "all_tags combines job and run tags" do
      job = rails_pulse_jobs(:report_job)
      job.update!(tags: '["critical"]')

      run = rails_pulse_job_runs(:report_run_retried)
      run.update!(tags: '["retry"]')

      assert_equal %w[critical retry], run.all_tags.sort
    end

    test "finalized? detects transition to final status" do
      job = RailsPulse::Job.create!(name: "CallbackTestJob")
      run = job.runs.create!(run_id: "callback-run", status: "running", occurred_at: Time.current)

      run.update!(status: "success", duration: 25.0)

      assert_predicate run, :finalized?
      assert_not run.failure_like_status?

      run.update!(status: "retried", duration: 50.0)

      assert_not run.finalized?, "transition between final states should not trigger"
      assert_predicate run, :failure_like_status?
    end
  end
end
