require "test_helper"

module RailsPulse
  # Job runs and exceptions recorded inside the app's own transaction, while
  # another connection changes the same rows. The second connection only sees
  # committed rows, so these tests commit and clean up after themselves.
  class SnapshotIsolationTest < ActiveSupport::TestCase
    self.use_transactional_tests = false

    FakeJob = Struct.new(:job_id, :queue_name) do
      def self.name = "SnapshotIsolationFakeJob"
      def arguments = []
    end

    setup do
      @revision = "snapshot-#{SecureRandom.hex(4)}"
      @original_track_jobs = RailsPulse.configuration.track_jobs
      RailsPulse.configuration.track_jobs = true
      set_snapshot_isolation("ON") if snapshot_isolation
    end

    teardown do
      set_snapshot_isolation("DEFAULT") if snapshot_isolation
      RailsPulse.configuration.track_jobs = @original_track_jobs
      Deployment.where(revision: @revision).delete_all
      Job.where(name: FakeJob.name).destroy_all
      ExceptionGroup.where(exception_class: "RailsPulse::SnapshotIsolationTest::AppError").destroy_all
    end

    class AppError < StandardError; end

    test "a job recorded in the app's transaction keeps the app's writes when another process records the same job" do
      track_job

      write_in_transaction(meanwhile: -> { track_job }) { track_job }

      assert Deployment.exists?(revision: @revision)
      assert_equal 3, Job.find_by!(name: FakeJob.name).runs.count
    end

    test "an exception recorded in the app's transaction keeps the app's writes when another process records the same exception" do
      capture_exception

      write_in_transaction(meanwhile: -> { capture_exception }) { capture_exception }

      assert Deployment.exists?(revision: @revision)
      assert_equal 3, ExceptionGroup.find_by!(exception_class: AppError.name).occurrence_count
    end

    test "switching snapshot isolation is not recorded as a query of the app when a job fails in its transaction" do
      job = FakeJob.new(SecureRandom.uuid, "default")

      ApplicationRecord.transaction do
        assert_raises(AppError) do
          JobRunCollector.track(job) do
            Deployment.connection.select_value("SELECT 42")
            raise AppError, "boom"
          end
        end
      end

      operations = JobRun.find_by!(run_id: job.job_id).operations.where(operation_type: "sql")

      assert_equal [ "SELECT ?" ], operations.map { |operation| operation.query.normalized_sql }
    end

    test "snapshot isolation is off inside the block and on again after it" do
      skip "MariaDB with innodb_snapshot_isolation only" unless snapshot_isolation

      ApplicationRecord.transaction do
        DatabaseAdapter.without_snapshot_isolation(connection) { assert_equal "OFF", snapshot_isolation }

        assert_equal "ON", snapshot_isolation
      end
    end

    # Edge Cases

    test "snapshot isolation is on again after the block raises" do
      skip "MariaDB with innodb_snapshot_isolation only" unless snapshot_isolation

      ApplicationRecord.transaction do
        assert_raises(AppError) { DatabaseAdapter.without_snapshot_isolation(connection) { raise AppError } }

        assert_equal "ON", snapshot_isolation
      end
    end

    test "snapshot isolation is left alone outside a transaction" do
      skip "MariaDB with innodb_snapshot_isolation only" unless snapshot_isolation

      DatabaseAdapter.without_snapshot_isolation(connection) { assert_equal "ON", snapshot_isolation }
    end

    test "the block's result is returned with and without a transaction" do
      assert_equal :result, DatabaseAdapter.without_snapshot_isolation(connection) { :result }

      ApplicationRecord.transaction do
        assert_equal :result, DatabaseAdapter.without_snapshot_isolation(connection) { :result }
      end
    end

    private

    # The app writes a row and reads, which fixes what its transaction sees.
    # Then another connection commits, and Rails Pulse records in the
    # transaction. SQLite allows one writer, so there the other one goes first.
    def write_in_transaction(meanwhile:)
      sqlite = DatabaseAdapter.sqlite?(connection)
      Thread.new { meanwhile.call }.join if sqlite

      ApplicationRecord.transaction do
        Deployment.create!(revision: @revision, started_at: Time.current)
        Job.count
        Thread.new { meanwhile.call }.join unless sqlite
        yield
      end
    end

    def track_job
      JobRunCollector.track(FakeJob.new(SecureRandom.uuid, "default")) { nil }
    end

    def capture_exception
      error = AppError.new("boom")
      error.set_backtrace([ "#{Rails.root}/app/models/order.rb:1:in 'save'" ])
      ExceptionCaptureService.capture(error)
    end

    def connection
      ApplicationRecord.connection
    end

    # "ON" or "OFF"; nil on a server without the setting.
    def snapshot_isolation
      return unless DatabaseAdapter.mysql?(connection)

      connection.uncached { connection.select_rows("SHOW SESSION VARIABLES LIKE 'innodb_snapshot_isolation'") }.flatten.last
    end

    def set_snapshot_isolation(value)
      connection.execute("SET SESSION innodb_snapshot_isolation = #{value}")
    end
  end
end
