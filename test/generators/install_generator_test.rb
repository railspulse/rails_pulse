require "test_helper"
require "generators/rails_pulse/install_generator"
require_relative "../support/generator_test_helpers"
require "ripper"

class InstallGeneratorTest < Rails::Generators::TestCase
  include GeneratorTestHelpers

  tests RailsPulse::Generators::InstallGenerator

  def destination_root
    # Use test-specific directory to avoid parallel test interference
    @destination_root ||= File.expand_path("../tmp/install_generator_test/#{name}", __dir__)
  end

  setup do
    prepare_destination
  end

  # Single Database Tests

  test "single database install copies no table script and no separate migrations folder" do
    run_generator

    assert_no_file "db/rails_pulse_schema.rb"
    assert_no_directory "db/rails_pulse_migrate"
  end

  test "single database install copies initializer" do
    run_generator

    assert_file "config/initializers/rails_pulse.rb" do |content|
      assert_match(/RailsPulse.configure/, content)
      assert_no_match(/schema_dump: false/, content)
      assert_match(/migrations_paths: db\/rails_pulse_migrate/, content)
      assert_match(/config\.async = false if Rails\.env\.test\?/, content)
    end
  end

  test "single database install creates installation migration" do
    run_generator

    assert_migration "db/migrate/install_rails_pulse_tables.rb" do |content|
      assert_match(/class InstallRailsPulseTables/, content)
      assert_match(/connection\.create_table :rails_pulse_routes/, content)
      assert_no_match(/RailsPulse::Schema/, content)
      assert_no_match(/rails_pulse_schema\.rb/, content)
    end
  end

  test "the install migration creates every Rails Pulse table and is valid Ruby" do
    run_generator

    assert_migration "db/migrate/install_rails_pulse_tables.rb" do |content|
      RailsPulse::Generators::BaseMethods::RAILS_PULSE_TABLES.each do |table|
        assert_includes content, "connection.create_table :#{table} "
        assert_includes content, "drop_table :#{table}, if_exists: true"
      end
      assert Ripper.sexp(content), "generated migration does not parse"
    end
  end

  # Note: Output message tests are difficult to capture in generator tests
  # The generator displays messages correctly but they're not easily testable
  # test "single database install displays correct post-install message" do
  #   ...
  # end

  # Separate Database Tests

  test "separate database install copies no table script" do
    run_generator [ "--database=separate" ]

    assert_no_file "db/rails_pulse_schema.rb"
  end

  test "separate database install puts the installation migration in db/rails_pulse_migrate" do
    run_generator [ "--database=separate" ]

    assert_migration "db/rails_pulse_migrate/install_rails_pulse_tables.rb" do |content|
      assert_match(/connection\.create_table :rails_pulse_routes/, content)
    end
    assert_no_directory "db/migrate"
  end

  test "separate database install message leaves schema dumping to Rails" do
    output = run_generator [ "--database=separate" ]

    assert_no_match(/schema_dump: false/, output)
    assert_match(/migrations_paths: db\/rails_pulse_migrate/, output)
    refute_match(/database_tasks:\s*false/, output)
  end

  # Note: Output message tests are difficult to capture in generator tests
  # test "separate database install displays correct post-install message" do
  #   ...
  # end
end
