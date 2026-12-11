require "test_helper"
require "rake"

# db:schema:load_rails_pulse (the separate-database db:prepare hook) records the
# migrations in db/rails_pulse_migrate as applied only when it builds a fresh
# database. These tests drop and rebuild the Rails Pulse tables, so they cannot be
# wrapped in transactions and manage their own schema lifecycle: teardown restores
# the current schema and the recorded migration versions.
class SchemaLoadMigrationRecordingTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  parallelize(workers: 1)

  # Skip fixture loading — tables are dropped or in a historical state during these tests
  def setup_fixtures(*); end
  def teardown_fixtures(*); end

  MIGRATE_DIR = File.expand_path("../../db/rails_pulse_migrate", __dir__)
  CURRENT_SCHEMA_FILE = File.expand_path("../../db/rails_pulse_schema.rb", __dir__)
  MIGRATION_VERSIONS = Dir.glob("#{MIGRATE_DIR}/*.rb").map { |file| File.basename(file).split("_").first }.sort.freeze
  # Opt-in tables no migration under db/rails_pulse_migrate creates; the rest of
  # the suite expects them to stay in the shared test database.
  CLOUD_TABLES = %w[rails_pulse_cloud_installations rails_pulse_cloud_batches].freeze
  TASK = "db:schema:load_rails_pulse".freeze

  Rails.application.load_tasks unless Rake::Task.task_defined?(TASK)

  def setup
    @conn = ActiveRecord::Base.connection
    @original_versions = recorded_versions
    point_host_migrations_at_gem_migrations
  end

  def teardown
    drop_all_rails_pulse_tables
    silence_output { load CURRENT_SCHEMA_FILE }
    @conn.schema_cache.clear!
    forget_versions(recorded_versions - @original_versions)
    record_versions(@original_versions - recorded_versions)
  end

  # Existing Database Tests

  test "schema load on a v0.3.3 database records no migration and leaves them to run" do
    drop_all_rails_pulse_tables
    silence_output { RailsPulse::TestSchemas::V033.call(@conn) }
    @conn.schema_cache.clear!
    forget_versions(MIGRATION_VERSIONS)

    output = invoke_schema_load

    assert_includes output, "Rails Pulse schema loaded successfully"
    assert_empty recorded_versions & MIGRATION_VERSIONS, "no migration should be recorded on an existing database"
    assert_not @conn.column_exists?(:rails_pulse_routes, :controller_action),
      "the schema file must not alter an existing table"
    assert_equal MIGRATION_VERSIONS, pending_versions

    run_pending_migrations

    assert @conn.column_exists?(:rails_pulse_routes, :controller_action), "controller_action missing on routes"
    assert @conn.column_exists?(:rails_pulse_routes, :http_methods), "http_methods missing on routes"
    assert_empty pending_versions
    assert_equal MIGRATION_VERSIONS, recorded_versions & MIGRATION_VERSIONS
  end

  # Fresh Database Tests

  test "schema load on a fresh database records every migration as applied" do
    drop_all_rails_pulse_tables
    forget_versions(MIGRATION_VERSIONS)

    output = invoke_schema_load

    assert_includes output, "Marked migration #{MIGRATION_VERSIONS.first} as applied"
    assert @conn.column_exists?(:rails_pulse_routes, :controller_action), "controller_action missing on routes"
    assert_equal MIGRATION_VERSIONS, recorded_versions & MIGRATION_VERSIONS
    assert_empty pending_versions
  end

  # Edge Cases

  test "a second schema load on the database it built records nothing more" do
    drop_all_rails_pulse_tables
    forget_versions(MIGRATION_VERSIONS)
    invoke_schema_load
    forget_versions([ MIGRATION_VERSIONS.last ])

    output = invoke_schema_load

    assert_not_includes output, "Marked migration"
    assert_equal [ MIGRATION_VERSIONS.last ], pending_versions
  end

  private

  # The dummy app keeps its migrations in db/migrate, so the directory a
  # separate-database host has is answered with the gem's own migrations. A stub
  # on one argument rejects every other, so the schema files the task also asks
  # Rails.root for are answered with their real paths.
  def point_host_migrations_at_gem_migrations
    %w[db/rails_pulse_schema.rb db/rails_pulse_cloud_schema.rb].each do |relative|
      real = Pathname.new(File.join(Rails.root.to_s, relative))
      Rails.root.stubs(:join).with(relative).returns(real)
    end
    Rails.root.stubs(:join).with("db/rails_pulse_migrate").returns(Pathname.new(MIGRATE_DIR))
  end

  def invoke_schema_load
    Rake::Task[TASK].reenable
    output = silence_output { Rake::Task[TASK].invoke }
    @conn.schema_cache.clear!
    output
  end

  def migration_context
    ActiveRecord::MigrationContext.new(MIGRATE_DIR)
  end

  def pending_versions
    migration_context.open.pending_migrations.map { |migration| migration.version.to_s }
  end

  def run_pending_migrations
    ActiveRecord::Migration.suppress_messages { migration_context.up }
    @conn.schema_cache.clear!
  end

  def recorded_versions
    @conn.select_values("SELECT version FROM schema_migrations").sort
  end

  def forget_versions(versions)
    versions.each { |version| @conn.execute("DELETE FROM schema_migrations WHERE version = #{@conn.quote(version)}") }
  end

  def record_versions(versions)
    versions.each { |version| @conn.execute("INSERT INTO schema_migrations (version) VALUES (#{@conn.quote(version)})") }
  end

  def drop_all_rails_pulse_tables
    tables = @conn.tables.select { |table| table.start_with?("rails_pulse_") } - CLOUD_TABLES
    @conn.disable_referential_integrity do
      tables.each { |table| @conn.drop_table(table, force: :cascade) }
    end
  end

  # Returns what was printed.
  def silence_output
    original_stdout = $stdout
    $stdout = StringIO.new
    yield
    $stdout.string
  ensure
    $stdout = original_stdout
  end
end
