require "test_helper"
require "generators/rails_pulse/install_cloud_generator"
require_relative "../support/generator_test_helpers"
require "ripper"

class InstallCloudGeneratorTest < Rails::Generators::TestCase
  include GeneratorTestHelpers

  tests RailsPulse::Generators::InstallCloudGenerator

  def destination_root
    # Use test-specific directory to avoid parallel test interference
    @destination_root ||= File.expand_path("../tmp/install_cloud_generator_test/#{name}", __dir__)
  end

  setup do
    prepare_destination
    FileUtils.mkdir_p(File.join(destination_root, "config"))
    write_migration "db/migrate/20261001000000_install_rails_pulse_tables.rb"
  end

  # Single Database Tests

  test "copies no Cloud table script" do
    run_generator

    assert_no_file "db/rails_pulse_cloud_schema.rb"
  end

  test "single database setup gets a migration in db/migrate that creates the Cloud tables" do
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml)
    output = run_generator

    assert_migration "db/migrate/install_rails_pulse_cloud_tables.rb" do |content|
      assert_match(/class InstallRailsPulseCloudTables/, content)
      assert_match(/connection\.create_table :rails_pulse_cloud_installations/, content)
      assert_match(/connection\.create_table :rails_pulse_cloud_batches/, content)
      assert_no_match(/RailsPulse::CloudSchema/, content)
      assert Ripper.sexp(content), "generated migration does not parse"
    end
    assert_match(/Run: rails db:migrate\n/, output)
  end

  test "the next steps name the settings, both scheduled jobs and the preview" do
    output = run_generator

    assert_match(/config\.cloud\.api_key/, output)
    assert_match(/Profile → API keys/, output)
    assert_match(/config\.cloud\.application/, output)
    assert_match(/class: RailsPulse::SummaryJob/, output)
    assert_match(/class: RailsPulse::CloudHealthJob/, output)
    assert_no_match(/needs no schedule/, output)
    assert_match(/rails rails_pulse:cloud:preview/, output)
  end

  # Separate Database Tests

  test "a separate database gets the migration in db/rails_pulse_migrate" do
    assume_separate_database
    output = run_generator

    assert_migration "db/rails_pulse_migrate/install_rails_pulse_cloud_tables.rb"
    assert_no_migration "db/migrate/install_rails_pulse_cloud_tables.rb"
    assert_match(/Run: rails db:migrate:rails_pulse/, output)
  end

  test "--database overrides detection" do
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml)
    run_generator [ "--database=separate" ]

    assert_migration "db/rails_pulse_migrate/install_rails_pulse_cloud_tables.rb"
  end

  # Edge Cases

  test "an install migration in db/rails_pulse_migrate counts as a Rails Pulse install" do
    FileUtils.rm_rf(File.join(destination_root, "db/migrate"))
    write_migration "db/rails_pulse_migrate/20261001000000_install_rails_pulse_tables.rb"

    run_generator [ "--database=separate" ]

    assert_migration "db/rails_pulse_migrate/install_rails_pulse_cloud_tables.rb"
  end

  test "refuses without a Rails Pulse install" do
    FileUtils.rm_rf(File.join(destination_root, "db/migrate"))
    RailsPulse::Generators::InstallCloudGenerator.any_instance.stubs(:rails_pulse_tables_exist?).returns(false)

    output = refused_output

    assert_match(/Rails Pulse not detected/, output)
    assert_no_directory "db/migrate"
  end

  test "an app installed by an earlier version is sent to the upgrade generator first" do
    FileUtils.rm_rf(File.join(destination_root, "db/migrate"))
    setup_test_app_with_schema
    RailsPulse::Generators::InstallCloudGenerator.any_instance.stubs(:rails_pulse_tables_exist?).returns(false)

    output = refused_output

    assert_match(/installed by an earlier version/, output)
    assert_match(/rails generate rails_pulse:upgrade/, output)
    assert_no_directory "db/migrate"
  end

  test "existing tables with no install migration also mean an earlier version" do
    FileUtils.rm_rf(File.join(destination_root, "db/migrate"))
    RailsPulse::Generators::InstallCloudGenerator.any_instance.stubs(:rails_pulse_tables_exist?).returns(true)

    assert_match(/installed by an earlier version/, refused_output)
  end

  test "a second run adds no second migration" do
    run_generator
    output = run_generator

    assert_match(/already in db\/migrate\. Run: rails db:migrate/, output)
    assert_equal 1, Dir.glob(File.join(destination_root, "db/migrate/*_install_rails_pulse_cloud_tables.rb")).size
  end

  private

  def write_migration(relative)
    path = File.join(destination_root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "")
  end

  # What the generator prints before it exits with an error
  def refused_output
    capture(:stdout) do
      error = assert_raises(SystemExit) { generator.invoke_all }

      assert_equal 1, error.status
    end
  end
end
