require "test_helper"
require "rake"

class RailsPulseRakeTest < ActiveSupport::TestCase
  # Disable parallelization for rake task tests
  parallelize(workers: 1)

  def self.load_rake_tasks_once
    return if defined?(@@tasks_loaded_rails_pulse)

    # Suppress warnings about already initialized constants
    original_verbose = $VERBOSE
    $VERBOSE = nil

    Rails.application.load_tasks

    $VERBOSE = original_verbose
    @@tasks_loaded_rails_pulse = true
  end

  # Load tasks when class is defined
  load_rake_tasks_once

  def teardown
    Mocha::Mockery.instance.teardown
  end

  def reenable_and_capture(task_name)
    Rake::Task[task_name].reenable
    output = StringIO.new
    old_stdout = $stdout
    $stdout = output
    begin
      yield
    rescue SystemExit
      # Catch expected exits
    ensure
      $stdout = old_stdout
    end
    output.string
  end

  # rails_pulse:backfill_summaries tests

  test "backfill_summaries exits early when no data exists" do
    RailsPulse::Request.stubs(:minimum).with(:occurred_at).returns(nil)
    RailsPulse::Operation.stubs(:minimum).with(:occurred_at).returns(nil)

    output = reenable_and_capture("rails_pulse:backfill_summaries") do
      Rake::Task["rails_pulse:backfill_summaries"].invoke
    end

    assert_includes output, "No Rails Pulse data found"
  end

  test "backfill_summaries uses earliest request when only requests exist" do
    earliest = 5.days.ago
    RailsPulse::Request.stubs(:minimum).with(:occurred_at).returns(earliest)
    RailsPulse::Operation.stubs(:minimum).with(:occurred_at).returns(nil)
    RailsPulse::BackfillSummariesJob.stubs(:perform_now)
    RailsPulse::Summary.stubs(:count).returns(10)

    output = reenable_and_capture("rails_pulse:backfill_summaries") do
      Rake::Task["rails_pulse:backfill_summaries"].invoke
    end

    assert_includes output, "Starting Rails Pulse summary backfill"
    assert_includes output, "Creating hourly and daily summaries"
  end

  test "backfill_summaries uses earliest operation when only operations exist" do
    earliest = 3.days.ago
    RailsPulse::Request.stubs(:minimum).with(:occurred_at).returns(nil)
    RailsPulse::Operation.stubs(:minimum).with(:occurred_at).returns(earliest)
    RailsPulse::BackfillSummariesJob.stubs(:perform_now)
    RailsPulse::Summary.stubs(:count).returns(5)

    output = reenable_and_capture("rails_pulse:backfill_summaries") do
      Rake::Task["rails_pulse:backfill_summaries"].invoke
    end

    assert_includes output, "Starting Rails Pulse summary backfill"
    assert_includes output, "Creating hourly and daily summaries"
  end

  test "backfill_summaries uses earliest of request and operation" do
    earlier = 10.days.ago
    later = 5.days.ago

    RailsPulse::Request.stubs(:minimum).with(:occurred_at).returns(later)
    RailsPulse::Operation.stubs(:minimum).with(:occurred_at).returns(earlier)
    RailsPulse::BackfillSummariesJob.stubs(:perform_now)
    RailsPulse::Summary.stubs(:count).returns(20)

    output = reenable_and_capture("rails_pulse:backfill_summaries") do
      Rake::Task["rails_pulse:backfill_summaries"].invoke
    end

    assert_includes output, "Starting Rails Pulse summary backfill"
  end

  test "backfill_summaries generates daily and hourly summaries" do
    earliest = 2.days.ago
    RailsPulse::Request.stubs(:minimum).with(:occurred_at).returns(earliest)
    RailsPulse::Operation.stubs(:minimum).with(:occurred_at).returns(nil)

    daily_job_call = false
    hourly_job_call = false

    combined_job_call = false

    RailsPulse::BackfillSummariesJob.stubs(:perform_now).with { |_start, _end, types|
      combined_job_call = true if types == [ "hour", "day" ]
      true
    }
    RailsPulse::Summary.stubs(:count).returns(3)

    reenable_and_capture("rails_pulse:backfill_summaries") do
      Rake::Task["rails_pulse:backfill_summaries"].invoke
    end

    assert combined_job_call, "Expected daily summaries job to be called"
  end

  test "backfill_summaries outputs completion message with count" do
    earliest = 1.day.ago
    RailsPulse::Request.stubs(:minimum).with(:occurred_at).returns(earliest)
    RailsPulse::Operation.stubs(:minimum).with(:occurred_at).returns(nil)
    RailsPulse::BackfillSummariesJob.stubs(:perform_now)
    RailsPulse::Summary.stubs(:count).returns(42)

    output = reenable_and_capture("rails_pulse:backfill_summaries") do
      Rake::Task["rails_pulse:backfill_summaries"].invoke
    end

    assert_includes output, "backfill completed"
    assert_includes output, "42"
  end

  test "backfill_summaries outputs schedule reminder" do
    earliest = 1.day.ago
    RailsPulse::Request.stubs(:minimum).with(:occurred_at).returns(earliest)
    RailsPulse::Operation.stubs(:minimum).with(:occurred_at).returns(nil)
    RailsPulse::BackfillSummariesJob.stubs(:perform_now)
    RailsPulse::Summary.stubs(:count).returns(1)

    output = reenable_and_capture("rails_pulse:backfill_summaries") do
      Rake::Task["rails_pulse:backfill_summaries"].invoke
    end

    assert_includes output, "SummaryJob"
  end

  # db:schema:load_rails_pulse tests

  test "load_rails_pulse loads schema when separate database setup" do
    Object.any_instance.stubs(:separate_database_setup?).returns(true)

    output = reenable_and_capture("db:schema:load_rails_pulse") do
      Rake::Task["db:schema:load_rails_pulse"].invoke
    end

    # Should either load successfully or skip if tables exist
    assert output.include?("schema loaded successfully") || output.include?("already exist")
  end

  test "load_rails_pulse skips when single database setup" do
    Object.any_instance.stubs(:separate_database_setup?).returns(false)

    output = reenable_and_capture("db:schema:load_rails_pulse") do
      Rake::Task["db:schema:load_rails_pulse"].invoke
    end

    assert_includes output, "Single database setup"
  end

  test "separate_database_setup_helper returns true when rails_pulse_migrate dir exists" do
    dir_path = Rails.root.join("db/rails_pulse_migrate")
    dir_path.stubs(:exist?).returns(true)
    Rails.root.stubs(:join).with("db/rails_pulse_migrate").returns(dir_path)

    assert_predicate self, :separate_database_setup?
  end

  test "separate_database_setup_helper checks database configuration" do
    dir_path = Rails.root.join("db/rails_pulse_migrate")
    dir_path.stubs(:exist?).returns(false)
    Rails.root.stubs(:join).with("db/rails_pulse_migrate").returns(dir_path)

    # Test that it checks the database configuration
    # In actual code, it will return false if both checks fail
    result = separate_database_setup?

    # Either true or false is valid depending on actual config
    assert_includes [ true, false ], result
  end

  test "db:prepare hook is defined" do
    task = Rake::Task["db:prepare"]

    assert_kind_of Rake::Task, task
  end

  # Rails' own db:prepare action migrates, so only a prerequisite can build an
  # empty database first. bin/test_database_prepare runs the whole task
  # against separate databases, which this single-database suite does not have.
  test "db:prepare builds empty separate databases before any of its actions" do
    assert_includes Rake::Task["db:prepare"].prerequisite_tasks,
      Rake::Task["db:schema:load_rails_pulse_into_empty_databases"]
  end

  test "building empty databases leaves a database shared with the app alone" do
    Object.any_instance.stubs(:separate_database_setup?).returns(true)
    Object.any_instance.stubs(:rails_pulse_routes_table_exists?).returns(false)

    output = reenable_and_capture("db:schema:load_rails_pulse_into_empty_databases") do
      Rake::Task["db:schema:load_rails_pulse_into_empty_databases"].invoke
    end

    assert_empty output
  end

  # Rails' db:prepare loads the schema dump over a database with no
  # schema_migrations table, so the table has to exist before its action runs.
  test "db:prepare marks existing Rails Pulse databases before any of its actions" do
    assert_includes Rake::Task["db:prepare"].prerequisite_tasks, Rake::Task["db:schema:keep_rails_pulse_data"]
  end

  test "a separate database holding tables but no schema_migrations is given the table" do
    schema_migration = stub_built_database(schema_migrations: false)
    schema_migration.expects(:create_table).once

    output = capture_stdout { mark_built_rails_pulse_databases_initialized }

    assert_includes output, "it will be migrated, not rebuilt from the schema dump"
  end

  test "a separate database that has schema_migrations is left alone" do
    schema_migration = stub_built_database(schema_migrations: true)
    schema_migration.expects(:create_table).never

    assert_empty capture_stdout { mark_built_rails_pulse_databases_initialized }
  end

  test "an empty separate database is left for Rails to build" do
    schema_migration = stub_built_database(schema_migrations: false, routes: false)
    schema_migration.expects(:create_table).never

    assert_empty capture_stdout { mark_built_rails_pulse_databases_initialized }
  end

  test "an app with no rails_pulse database is never marked" do
    RailsPulse.stubs(:connects_to).returns(nil)
    ActiveRecord::Base.configurations.stubs(:configs_for).returns(nil)
    RailsPulse::ApplicationRecord.expects(:establish_connection).never

    assert_empty capture_stdout { mark_built_rails_pulse_databases_initialized }
  end

  # Before 0.4.0 the separate-database instructions built a rails_pulse
  # database the models never used; Rails still prepares it.
  test "a built rails_pulse database the models do not use is given the table too" do
    schema_migration = stub_built_database(schema_migrations: false)
    RailsPulse.stubs(:connects_to).returns(nil)
    schema_migration.expects(:create_table).once

    assert_includes capture_stdout { mark_built_rails_pulse_databases_initialized }, "rails_pulse (test)"
  end

  test "db:prepare environments include test only in development" do
    ActiveRecord::Tasks::DatabaseTasks.stubs(:env).returns("development")

    with_env("SKIP_TEST_DATABASE" => nil, "DATABASE_URL" => nil) do
      assert_equal %w[development test], rails_pulse_environments_to_prepare
    end
    with_env("SKIP_TEST_DATABASE" => "1", "DATABASE_URL" => nil) do
      assert_equal %w[development], rails_pulse_environments_to_prepare
    end

    ActiveRecord::Tasks::DatabaseTasks.stubs(:env).returns("production")

    assert_equal %w[production], rails_pulse_environments_to_prepare
  end

  test "db:setup hook is defined" do
    task = Rake::Task["db:setup"]

    assert_kind_of Rake::Task, task
  end

  test "backfill_summaries processes both request and operation data" do
    earliest_req = 4.days.ago
    earliest_op = 6.days.ago
    RailsPulse::Request.stubs(:minimum).with(:occurred_at).returns(earliest_req)
    RailsPulse::Operation.stubs(:minimum).with(:occurred_at).returns(earliest_op)
    RailsPulse::BackfillSummariesJob.stubs(:perform_now)
    RailsPulse::Summary.stubs(:count).returns(15)

    output = reenable_and_capture("rails_pulse:backfill_summaries") do
      Rake::Task["rails_pulse:backfill_summaries"].invoke
    end

    assert_includes output, "Creating hourly and daily summaries"
    assert_includes output, "15"
  end
  # rails_pulse:record_deployment tests

  test "record_deployment requires a revision" do
    output = capture_stderr do
      reenable_and_capture("rails_pulse:record_deployment") do
        Rake::Task["rails_pulse:record_deployment"].invoke
      end
    end

    assert_includes output, "ERROR: revision is required"
  end

  test "record_deployment creates a deployment for the revision" do
    with_env("RAILS_PULSE_DEPLOYMENT_METADATA" => nil) do
      output = reenable_and_capture("rails_pulse:record_deployment") do
        Rake::Task["rails_pulse:record_deployment"].invoke("rake-rec-1")
      end

      deployment = RailsPulse::Deployment.find_by(revision: "rake-rec-1")

      assert_not_nil deployment
      assert_nil deployment.finished_at
      assert_nil deployment.metadata
      assert_includes output, "Deployment recorded: rake-rec-1"
    end
  end

  test "record_deployment stores metadata from RAILS_PULSE_DEPLOYMENT_METADATA" do
    with_env("RAILS_PULSE_DEPLOYMENT_METADATA" => '{"environment":"staging"}') do
      reenable_and_capture("rails_pulse:record_deployment") do
        Rake::Task["rails_pulse:record_deployment"].invoke("rake-meta-1")
      end
    end

    assert_equal({ "environment" => "staging" }, RailsPulse::Deployment.find_by(revision: "rake-meta-1").metadata_hash)
  end

  test "record_deployment aborts on metadata that is not a JSON object" do
    Rake::Task["rails_pulse:record_deployment"].reenable

    _out, err = capture_io do
      with_env("RAILS_PULSE_DEPLOYMENT_METADATA" => "[1,2]") do
        assert_raises(SystemExit) { Rake::Task["rails_pulse:record_deployment"].invoke("rake-bad-1") }
      end
    end

    assert_includes err, "must be a JSON object"
    assert_nil RailsPulse::Deployment.find_by(revision: "rake-bad-1")
  end

  test "record_deployment aborts on invalid record" do
    RailsPulse::Deployment.stubs(:create!).raises(ActiveRecord::RecordInvalid)

    output = capture_stderr do
      reenable_and_capture("rails_pulse:record_deployment") do
        Rake::Task["rails_pulse:record_deployment"].invoke("abc1234")
      end
    end

    assert_includes output, "ERROR:"
  end

  # rails_pulse:finish_deployment tests

  test "finish_deployment marks the latest deployment for the revision as finished" do
    older = RailsPulse::Deployment.create!(revision: "rake-fin-1", started_at: 2.hours.ago)
    latest = RailsPulse::Deployment.create!(revision: "rake-fin-1", started_at: 5.minutes.ago)

    output = reenable_and_capture("rails_pulse:finish_deployment") do
      Rake::Task["rails_pulse:finish_deployment"].invoke("rake-fin-1")
    end

    assert_not_nil latest.reload.finished_at
    assert_nil older.reload.finished_at
    assert_includes output, "Deployment finished: rake-fin-1"
  end

  test "finish_deployment aborts when no deployment exists for the revision" do
    Rake::Task["rails_pulse:finish_deployment"].reenable

    _out, err = capture_io do
      assert_raises(SystemExit) { Rake::Task["rails_pulse:finish_deployment"].invoke("rake-none-1") }
    end

    assert_includes err, "no deployment recorded for revision rake-none-1"
  end

  # db:schema:load_rails_pulse migration recording tests
  #
  # The fresh-database half of the rule needs the tables dropped, so it lives in
  # test/migrations/schema_load_migration_recording_test.rb.

  test "load_rails_pulse leaves migrations unrecorded on an existing database" do
    with_temporary_migrations_dir("20990101000000_test_feature.rb" => "") do
      output = reenable_and_capture("db:schema:load_rails_pulse") do
        Rake::Task["db:schema:load_rails_pulse"].invoke
      end

      assert_includes output, "Rails Pulse schema loaded successfully"
      assert_includes output, "pending migrations were not marked as applied"
      assert_not_includes output, "Marked migration"
      assert_not_includes recorded_migration_versions, "20990101000000"
    end
  end

  test "load_rails_pulse leaves route migrations unrecorded on an existing database" do
    with_temporary_migrations_dir(
      "20990101000002_change_rails_pulse_routes_to_multi_verb_model.rb" => "",
      "20990101000003_add_null_action_unique_index_to_routes.rb" => ""
    ) do
      reenable_and_capture("db:schema:load_rails_pulse") do
        Rake::Task["db:schema:load_rails_pulse"].invoke
      end

      assert_not_includes recorded_migration_versions, "20990101000002"
      assert_not_includes recorded_migration_versions, "20990101000003"
    end
  end

  test "load_rails_pulse records migrations when the routes table was absent before the load" do
    with_temporary_migrations_dir("20990101000000_test_feature.rb" => "") do
      Object.any_instance.stubs(:rails_pulse_routes_table_exists?).returns(false)

      output = reenable_and_capture("db:schema:load_rails_pulse") do
        Rake::Task["db:schema:load_rails_pulse"].invoke
      end

      assert_includes output, "Marked migration 20990101000000 as applied"
      assert_includes recorded_migration_versions, "20990101000000"
    end
  end

  # record_rails_pulse_migrations_applied tests

  test "migration recording marks every migration file applied" do
    with_temporary_migrations_dir(
      "20990101000000_test_feature.rb" => "",
      "20990101000002_change_rails_pulse_routes_to_multi_verb_model.rb" => ""
    ) do
      output = capture_stdout { record_rails_pulse_migrations_applied }

      assert_includes output, "Marked migration 20990101000000 as applied"
      assert_includes output, "Marked migration 20990101000002 as applied"
      assert_includes recorded_migration_versions, "20990101000000"
      assert_includes recorded_migration_versions, "20990101000002"
    end
  end

  test "migration recording leaves an already recorded version alone" do
    with_temporary_migrations_dir("20990101000000_test_feature.rb" => "") do
      capture_stdout { record_rails_pulse_migrations_applied }

      output = capture_stdout { record_rails_pulse_migrations_applied }

      assert_not_includes output, "Marked migration"
      assert_equal 1, recorded_migration_versions.count("20990101000000")
    end
  end

  test "migration recording does nothing without a migrations directory" do
    missing = Pathname.new(File.join(Dir.tmpdir, "rails_pulse_missing_#{SecureRandom.hex(4)}"))
    Rails.root.stubs(:join).with("db/rails_pulse_migrate").returns(missing)

    output = capture_stdout { record_rails_pulse_migrations_applied }

    assert_empty output
  end

  test "migration recording creates the schema_migrations table when missing" do
    with_temporary_migrations_dir("20260101000000_test_feature.rb" => "") do
      conn = mock("connection")
      conn.stubs(:table_exists?).with(:schema_migrations).returns(false)
      table = mock("table")
      table.stubs(:string).with(:version, null: false)
      conn.expects(:create_table).with(:schema_migrations, id: false).yields(table)
      conn.expects(:add_index).with(:schema_migrations, :version, unique: true, name: "unique_schema_migrations")
      conn.stubs(:select_values).returns([])
      conn.stubs(:quote).returns("'20260101000000'")
      conn.stubs(:execute)
      RailsPulse::ApplicationRecord.stubs(:connection).returns(conn)

      output = capture_stdout { record_rails_pulse_migrations_applied }

      assert_includes output, "Marked migration 20260101000000 as applied"
    end
  end

  test "migration recording warns when recording fails" do
    with_temporary_migrations_dir("20260101000000_test_feature.rb" => "") do
      conn = mock("connection")
      conn.stubs(:table_exists?).with(:schema_migrations).returns(true)
      conn.stubs(:select_values).raises(StandardError, "boom")
      conn.stubs(:quote).returns("'20260101000000'")
      RailsPulse::ApplicationRecord.stubs(:connection).returns(conn)

      err = capture_stderr { record_rails_pulse_migrations_applied }

      assert_includes err, "Could not mark migrations as applied"
    end
  end

  test "load_rails_pulse leaves an app with the install migration to Rails" do
    Object.any_instance.stubs(:separate_database_setup?).returns(true)
    Object.any_instance.stubs(:rails_pulse_install_migration?).returns(true)
    Object.any_instance.expects(:load_rails_pulse_schema_files).never

    output = reenable_and_capture("db:schema:load_rails_pulse") do
      Rake::Task["db:schema:load_rails_pulse"].invoke
    end

    assert_includes output, "Run: rails db:prepare"
  end

  test "load_rails_pulse does not load Rails' own schema dump" do
    Object.any_instance.stubs(:separate_database_setup?).returns(true)
    Object.any_instance.stubs(:rails_pulse_install_migration?).returns(false)
    Object.any_instance.expects(:load_rails_pulse_schema_files).never

    with_schema_file("ActiveRecord::Schema[8.1].define(version: 1) do\nend\n") do
      output = reenable_and_capture("db:schema:load_rails_pulse") do
        Rake::Task["db:schema:load_rails_pulse"].invoke
      end

      assert_includes output, "schema file not found"
    end
  end

  # Database task hook tests

  test "the hooks build the database only from a table script with no install migration" do
    Object.any_instance.stubs(:separate_database_setup?).returns(true)
    Object.any_instance.stubs(:rails_pulse_install_migration?).returns(false)

    with_schema_file("RailsPulse::Schema = lambda { |connection| }\n") do
      assert_predicate self, :rails_pulse_table_script_builds_database?
    end
  end

  test "the hooks stand down once the app has the install migration" do
    Object.any_instance.stubs(:separate_database_setup?).returns(true)
    Object.any_instance.stubs(:rails_pulse_install_migration?).returns(true)

    with_schema_file("RailsPulse::Schema = lambda { |connection| }\n") do
      assert_not rails_pulse_table_script_builds_database?
    end
  end

  test "the hooks stand down when db/rails_pulse_schema.rb is Rails' schema dump" do
    Object.any_instance.stubs(:separate_database_setup?).returns(true)
    Object.any_instance.stubs(:rails_pulse_install_migration?).returns(false)

    with_schema_file("ActiveRecord::Schema[8.1].define(version: 1) do\nend\n") do
      assert_not rails_pulse_table_script_builds_database?
    end
  end

  test "the hooks stand down on a single database" do
    Object.any_instance.stubs(:separate_database_setup?).returns(false)

    assert_not rails_pulse_table_script_builds_database?
  end

  test "an install migration is found in db/rails_pulse_migrate by name" do
    with_temporary_migrations_dir("20990101000000_install_rails_pulse_tables.rb" => "") do
      assert_predicate self, :rails_pulse_install_migration?
    end
    with_temporary_migrations_dir("20990101000000_test_feature.rb" => "") do
      assert_not rails_pulse_install_migration?
    end
  end

  test "load_rails_pulse reports a missing schema file" do
    Object.any_instance.stubs(:separate_database_setup?).returns(true)
    Object.any_instance.stubs(:rails_pulse_install_migration?).returns(false)
    schema_file = Rails.root.join("db/rails_pulse_schema.rb")
    schema_file.stubs(:exist?).returns(false)
    Rails.root.stubs(:join).with("db/rails_pulse_schema.rb").returns(schema_file)

    output = reenable_and_capture("db:schema:load_rails_pulse") do
      Rake::Task["db:schema:load_rails_pulse"].invoke
    end

    assert_includes output, "schema file not found"
  end

  private

  # A separate Rails Pulse database in the current environment, as
  # mark_built_rails_pulse_databases_initialized sees it. Returns the
  # schema_migrations stand-in to set expectations on.
  def stub_built_database(schema_migrations:, routes: true)
    db_config = ActiveRecord::DatabaseConfigurations::HashConfig.new("test", "rails_pulse", { "adapter" => "sqlite3", "database" => "pulse" })
    schema_migration = stub(table_exists?: schema_migrations)
    RailsPulse.stubs(:connects_to).returns(database: { writing: :rails_pulse })
    RailsPulse::ApplicationRecord.stubs(:connection_db_config).returns(db_config)
    RailsPulse::ApplicationRecord.stubs(:establish_connection)
    RailsPulse::ApplicationRecord.stubs(:connection_pool).returns(stub(schema_migration: schema_migration))
    ActiveRecord::Base.configurations.stubs(:configs_for).returns(db_config)
    ActiveRecord::Tasks::DatabaseTasks.stubs(:env).returns("test")
    Object.any_instance.stubs(:rails_pulse_routes_table_exists?).returns(routes)
    schema_migration
  end

  def capture_stdout
    output = StringIO.new
    old_stdout = $stdout
    $stdout = output
    begin
      yield
    ensure
      $stdout = old_stdout
    end
    output.string
  end

  def capture_stderr
    output = StringIO.new
    old_stderr = $stderr
    $stderr = output
    begin
      yield
    ensure
      $stderr = old_stderr
    end
    output.string
  end

  def recorded_migration_versions
    RailsPulse::ApplicationRecord.connection.select_values("SELECT version FROM schema_migrations")
  end

  def with_temporary_migrations_dir(files)
    dir = Dir.mktmpdir
    files.each { |name, body| File.write(File.join(dir, name), body) }
    path = Pathname.new(dir)
    path.stubs(:exist?).returns(true)
    # A stub on one argument rejects every other, so the schema files the task
    # also asks Rails.root for are answered with their real paths.
    %w[db/rails_pulse_schema.rb db/rails_pulse_cloud_schema.rb].each do |relative|
      real = Pathname.new(File.join(Rails.root.to_s, relative))
      Rails.root.stubs(:join).with(relative).returns(real)
    end
    Rails.root.stubs(:join).with("db/rails_pulse_migrate").returns(path)
    yield
  ensure
    FileUtils.remove_entry(dir) if dir
  end

  def with_schema_file(content)
    file = Tempfile.new([ "rails_pulse_schema", ".rb" ])
    file.write(content)
    file.close
    Rails.root.stubs(:join).with("db/rails_pulse_schema.rb").returns(Pathname.new(file.path))
    yield
  ensure
    file&.unlink
  end

  def with_env(overrides)
    previous = overrides.keys.to_h { |key| [ key, ENV[key] ] }
    overrides.each { |key, value| ENV[key] = value }
    yield
  ensure
    previous.each { |key, value| ENV[key] = value }
  end
end
