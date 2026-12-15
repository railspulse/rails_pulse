require "test_helper"

class RailsPulse::JobRunsControllerTest < ActionDispatch::IntegrationTest
  include Rails::Controller::Testing::TestProcess
  include Rails::Controller::Testing::TemplateAssertions
  include Rails::Controller::Testing::Integration

  def setup
    ENV["TEST_TYPE"] = "functional"
    super
    @job = rails_pulse_jobs(:report_job)
    @run = rails_pulse_job_runs(:report_run_retried)
  end

  test "controller includes required concerns" do
    assert_includes RailsPulse::JobRunsController.included_modules, TagFilterConcern

    assert_includes RailsPulse::JobRunsController.private_instance_methods(true), :paginate
  end

  test "controller has index and show actions" do
    controller = RailsPulse::JobRunsController.new

    assert_respond_to controller, :index
    assert_respond_to controller, :show
  end

  # Index Action Tests
  test "index action loads successfully" do
    get rails_pulse.job_runs_path(@job)

    assert_response :success
    assert_not_nil assigns(:job)
    assert_not_nil assigns(:ransack_query)
    assert_not_nil assigns(:pagination)
    assert_not_nil assigns(:runs)
    assert_not_nil assigns(:table_data)
    assert_equal @job, assigns(:job)
  end

  test "index frames the table like other list pages" do
    get rails_pulse.job_runs_path(@job)

    assert_select "nav.breadcrumb"
    assert_select ".card .panel-header h2", text: "Runs of #{@job.name}"
    assert_select ".card #index_table table"
  end

  test "index action orders runs by occurred_at desc" do
    get rails_pulse.job_runs_path(@job)

    assert_response :success
    runs = assigns(:runs)

    # Verify runs are ordered by occurred_at desc (most recent first)
    assert_operator runs.size, :>, 1
    runs.each_cons(2) do |current, next_run|
      assert_operator current.occurred_at, :>=, next_run.occurred_at
    end
  end

  test "index action with ransack search by status" do
    get rails_pulse.job_runs_path(@job), params: { q: { status_eq: "success" } }

    assert_response :success
    runs = assigns(:runs)

    # All returned runs should have status "success"
    assert runs.all? { |run| run.status == "success" }
  end

  test "index action with ransack search by adapter" do
    get rails_pulse.job_runs_path(@job), params: { q: { adapter_eq: "sidekiq" } }

    assert_response :success
    runs = assigns(:runs)

    # All returned runs should have adapter "sidekiq"
    assert runs.all? { |run| run.adapter == "sidekiq" }
  end

  test "index action respects pagination" do
    get rails_pulse.job_runs_path(@job), params: { limit: 10 }

    assert_response :success
    pagination = assigns(:pagination)
    runs = assigns(:runs)

    # Should have pagination set up correctly
    assert_not_nil pagination
    assert_operator runs.size, :<=, 10
  end

  # Show Action Tests
  test "show action loads successfully" do
    get rails_pulse.job_run_path(@job, @run)

    assert_response :success
    assert_not_nil assigns(:job)
    assert_not_nil assigns(:run)
    assert_not_nil assigns(:operations)
    assert_not_nil assigns(:operation_timeline)
    assert_not_nil assigns(:operations_by_type)
    assert_not_nil assigns(:sql_operations)
    assert_equal @job, assigns(:job)
    assert_equal @run, assigns(:run)
  end

  test "show compares the duration with the job's usual P95" do
    @job.update_columns(baseline_p95_duration: 200.0, baseline_periods: 5, baseline_sample_count: 500)

    with_configuration(job_thresholds: :auto) { get rails_pulse.job_run_path(@job, @run) }

    assert_select "dd span[data-times-usual=very_slow]", text: "3.3× its usual P95"
  end

  test "show gives the plain duration when the job has too little history" do
    with_configuration(job_thresholds: :auto) { get rails_pulse.job_run_path(@job, @run) }

    assert_response :success
    assert_select "[data-times-usual]", count: 0
  end

  test "show renders a run that has no duration yet" do
    @job.update_columns(baseline_p95_duration: 200.0, baseline_periods: 5, baseline_sample_count: 500)
    @run.update_columns(duration: nil)

    get rails_pulse.job_run_path(@job, @run)

    assert_response :success
    assert_select "[data-times-usual]", count: 0
  end

  test "show flags a sql row against its own query" do
    operation = RailsPulse::Operation.create!(
      job_run: @run, operation_type: "sql", label: "SELECT * FROM invoices WHERE id = ?",
      duration: 90.0, start_time: 1.0, occurred_at: @run.occurred_at
    )
    operation.query.update_columns(baseline_p95_duration: 20.0, baseline_periods: 5, baseline_sample_count: 500)

    with_configuration(query_thresholds: :auto) { get rails_pulse.job_run_path(@job, @run) }

    assert_select ".operations-table span[title=?]", "Critical - 90.0 ms, 4.5× its usual P95"
  end

  test "show action orders operations by start_time" do
    get rails_pulse.job_run_path(@job, @run)

    assert_response :success
    operations = assigns(:operations)

    # Operations should be ordered by start_time ascending if there are multiple
    if operations.size > 1
      operations.each_cons(2) do |current, next_op|
        assert_operator current.start_time, :<=, next_op.start_time
      end
    end
  end

  test "show action groups operations by type" do
    get rails_pulse.job_run_path(@job, @run)

    assert_response :success
    operations_by_type = assigns(:operations_by_type)

    # operations_by_type should be a hash grouping operations by their type
    assert_instance_of Hash, operations_by_type

    # Each group should only contain operations of that type
    operations_by_type.each do |type, ops|
      assert ops.all? { |op| op.operation_type == type }
    end
  end

  test "show action loads sql operations with includes" do
    get rails_pulse.job_run_path(@job, @run)

    assert_response :success
    sql_operations = assigns(:sql_operations)

    # SQL operations should be filtered to only sql type
    assert sql_operations.all? { |op| op.operation_type == "sql" }

    # Check that query associations are eager loaded (no N+1)
    assert_no_queries do
      sql_operations.each { |op| op.query&.normalized_sql }
    end
  end

  test "show action orders sql operations by duration desc" do
    get rails_pulse.job_run_path(@job, @run)

    assert_response :success
    sql_operations = assigns(:sql_operations)

    # SQL operations should be ordered by duration desc (slowest first)
    if sql_operations.size > 1
      sql_operations.each_cons(2) do |current, next_op|
        assert_operator current.duration.to_f, :>=, next_op.duration.to_f
      end
    end
  end

  test "show action creates operation timeline chart" do
    get rails_pulse.job_run_path(@job, @run)

    assert_response :success
    operation_timeline = assigns(:operation_timeline)

    assert_instance_of RailsPulse::Charts::OperationsChart, operation_timeline
  end

  private

  def rails_pulse
    RailsPulse::Engine.routes.url_helpers
  end

  def assert_no_queries(&block)
    queries = []
    query_subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      queries << payload[:sql] unless payload[:name] == "SCHEMA"
    end

    block.call

    assert_equal 0, queries.size, "Expected no queries, but #{queries.size} were executed:\n#{queries.join("\n")}"
  ensure
    ActiveSupport::Notifications.unsubscribe(query_subscriber) if query_subscriber
  end
end
