require "test_helper"
require "tmpdir"

class DatabaseSetupTest < ActiveSupport::TestCase
  setup do
    @root = Dir.mktmpdir("database_setup_test")
    @setup = RailsPulse::Installers::DatabaseSetup.new(root: @root)
  end

  teardown do
    FileUtils.rm_rf(@root)
  end

  # Single Database Tests

  test "without connects_to the models use the primary database and db/migrate" do
    RailsPulse.configuration.stubs(:connects_to).returns(nil)

    assert_not @setup.separate?
    assert_equal "db/migrate", @setup.migrations_dir
    assert_equal "rails db:migrate", @setup.migrate_command
    assert_not @setup.schema_dump_disabled?
    assert_not @setup.migrations_paths_missing?
  end

  test "a rails_pulse database the models are not connected to is reported" do
    RailsPulse.configuration.stubs(:connects_to).returns(nil)
    entry = pulse_config
    ActiveRecord::Base.configurations.stubs(:configs_for).with(env_name: Rails.env, name: "rails_pulse").returns(entry)

    assert_equal entry, @setup.unconnected_config
  end

  test "connects_to naming the app's own primary database is a single database setup" do
    connect_to pulse_config(ActiveRecord::Base.connection_db_config.name, "migrations_paths" => nil)

    assert_not_predicate @setup, :separate?
    assert_not_predicate @setup, :migrations_paths_missing?
    assert_equal "db/migrate", @setup.migrations_dir
    assert_equal "rails db:migrate", @setup.migrate_command
    assert_equal "rails db:migrate", @setup.create_tables_command
  end

  test "an unused rails_pulse entry is not reported when connects_to names the primary database" do
    connect_to pulse_config(ActiveRecord::Base.connection_db_config.name)
    ActiveRecord::Base.configurations.stubs(:configs_for).with(env_name: Rails.env, name: "rails_pulse").returns(pulse_config)

    assert_nil @setup.unconnected_config
  end

  # Separate Database Tests

  test "with connects_to everything follows the database the models use" do
    connect_to pulse_config("metrics", "migrations_paths" => "db/metrics_migrate")

    assert_predicate @setup, :separate?
    assert_equal "metrics", @setup.name
    assert_equal "db/metrics_migrate", @setup.migrations_dir
    assert_equal "rails db:migrate:metrics", @setup.migrate_command
    assert_nil @setup.unconnected_config
  end

  test "an absolute migrations path is given relative to the app" do
    connect_to pulse_config("rails_pulse", "migrations_paths" => [ Rails.root.join("db/rails_pulse_migrate").to_s ])

    assert_equal "db/rails_pulse_migrate", @setup.migrations_dir
  end

  test "a separate database with no migrations_paths is flagged" do
    connect_to pulse_config("rails_pulse", "migrations_paths" => nil)

    assert_predicate @setup, :migrations_paths_missing?
    assert_equal "db/migrate", @setup.migrations_dir
  end

  test "schema_dump false on the models' database is reported" do
    connect_to pulse_config("rails_pulse", "schema_dump" => false)

    assert_predicate @setup, :schema_dump_disabled?
  end

  # Install Migration Tests

  test "finds the install migration in the folder Rails migrates the database from" do
    connect_to pulse_config

    assert_not @setup.install_migration?

    FileUtils.mkdir_p(File.join(@root, "db/rails_pulse_migrate"))
    File.write(File.join(@root, "db/rails_pulse_migrate/20261001000000_install_rails_pulse_tables.rb"), "")

    assert_predicate @setup, :install_migration?
    assert_not @setup.install_migration?("db/migrate")
  end

  # Command Tests

  test "the command that builds a new database avoids db:prepare on Rails 7.2" do
    Rails.stubs(:gem_version).returns(Gem::Version.new("7.2.4"))

    assert_equal "rails db:create db:migrate", @setup.prepare_command

    Rails.stubs(:gem_version).returns(Gem::Version.new("8.0.0"))

    assert_equal "rails db:prepare", @setup.prepare_command
  end

  test "a separate database without an install migration is built by the table script's task on Rails 7.2" do
    connect_to pulse_config
    Rails.stubs(:gem_version).returns(Gem::Version.new("7.2.4"))

    assert_equal "rails db:create db:schema:load_rails_pulse db:migrate", @setup.create_tables_command

    Rails.stubs(:gem_version).returns(Gem::Version.new("8.0.0"))

    assert_equal "rails db:prepare", @setup.create_tables_command
  end

  test "a separate database with its install migration is built by Rails" do
    connect_to pulse_config
    FileUtils.mkdir_p(File.join(@root, "db/rails_pulse_migrate"))
    File.write(File.join(@root, "db/rails_pulse_migrate/20261001000000_install_rails_pulse_tables.rb"), "")

    assert_equal @setup.prepare_command, @setup.create_tables_command
  end

  test "Rails' schema dump is not taken for the table script" do
    assert_not_predicate @setup, :table_script?

    FileUtils.mkdir_p(File.join(@root, "db"))
    File.write(File.join(@root, "db/rails_pulse_schema.rb"), "ActiveRecord::Schema[8.1].define(version: 1) {}")

    assert_not_predicate @setup, :table_script?

    File.write(File.join(@root, "db/rails_pulse_schema.rb"), "RailsPulse::Schema = lambda { |connection| }")

    assert_predicate @setup, :table_script?
  end

  # Missing Database Tests

  test "a missing primary database is created as well as migrated" do
    Rails.stubs(:gem_version).returns(Gem::Version.new("7.2.4"))

    assert_equal "rails db:create db:migrate", @setup.create_database_command

    Rails.stubs(:gem_version).returns(Gem::Version.new("8.0.0"))

    assert_equal "rails db:prepare", @setup.create_database_command
  end

  test "a missing separate database is built the way its tables are" do
    connect_to pulse_config
    Rails.stubs(:gem_version).returns(Gem::Version.new("7.2.4"))

    assert_equal @setup.create_tables_command, @setup.create_database_command
  end

  private

  def pulse_config(name = "rails_pulse", settings = {})
    ActiveRecord::DatabaseConfigurations::HashConfig.new(
      Rails.env, name,
      { "adapter" => "sqlite3", "database" => "pulse", "migrations_paths" => "db/rails_pulse_migrate" }.merge(settings)
    )
  end

  def connect_to(db_config)
    RailsPulse.configuration.stubs(:connects_to).returns(database: { writing: db_config.name.to_sym })
    RailsPulse::ApplicationRecord.stubs(:connection_db_config).returns(db_config)
  end
end
