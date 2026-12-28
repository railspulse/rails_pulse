require "test_helper"
require "generators/rails_pulse/install_generator"
require_relative "../support/generator_test_helpers"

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

  test "single database install copies schema file" do
    run_generator

    assert_file "db/rails_pulse_schema.rb" do |content|
      assert_match(/RailsPulse::Schema = lambda/, content)
      assert_match(/create_table :rails_pulse_routes/, content)
    end
  end

  test "single database install creates rails_pulse_migrate directory" do
    run_generator

    assert_file "db/rails_pulse_migrate/.keep"
  end

  test "single database install copies initializer" do
    run_generator

    assert_file "config/initializers/rails_pulse.rb" do |content|
      assert_match(/RailsPulse.configure/, content)
      assert_match(/schema_dump: false/, content)
      assert_match(/migrations_paths: db\/rails_pulse_migrate/, content)
      assert_match(/config\.async = false if Rails\.env\.test\?/, content)
    end
  end

  test "single database install creates installation migration" do
    run_generator

    assert_migration "db/migrate/install_rails_pulse_tables.rb" do |content|
      assert_match(/class InstallRailsPulseTables/, content)
      assert_match(/RailsPulse::Schema.call/, content)
    end
  end

  test "a fresh install covers only the migrations shipped when it was generated" do
    run_generator
    host = File.join(destination_root, "db/migrate")
    source = RailsPulse::Engine.root.join("db/rails_pulse_migrate")

    assert_empty RailsPulse::Installers::MigrationFiles.missing(gem_dir: source, host_dirs: [ host ])

    # A newly shipped migration can be older than every file in the install.
    new_file = create_gem_migration("backfill_data", "20240101000000")

    assert_equal [ new_file ], RailsPulse::Installers::MigrationFiles.missing(gem_dir: gem_migrations_path, host_dirs: [ host ])
  end

  test "an existing schema does not claim coverage for the current gem" do
    setup_test_app_with_schema
    run_generator
    host = File.join(destination_root, "db/migrate")
    source = RailsPulse::Engine.root.join("db/rails_pulse_migrate")

    assert_equal Dir.glob("*.rb", base: source), RailsPulse::Installers::MigrationFiles.missing(gem_dir: source, host_dirs: [ host ])
  end

  # Note: Output message tests are difficult to capture in generator tests
  # The generator displays messages correctly but they're not easily testable
  # test "single database install displays correct post-install message" do
  #   ...
  # end

  # Separate Database Tests

  test "separate database install copies schema file" do
    run_generator [ "--database=separate" ]

    assert_file "db/rails_pulse_schema.rb"
  end

  test "separate database install creates rails_pulse_migrate directory" do
    run_generator [ "--database=separate" ]

    assert_file "db/rails_pulse_migrate/.keep"
  end

  test "separate database install does not create installation migration" do
    run_generator [ "--database=separate" ]

    # Should not create migration in db/migrate for separate database
    assert_no_file "db/migrate/install_rails_pulse_tables.rb"
  end

  test "separate database install message includes schema_dump false" do
    output = run_generator [ "--database=separate" ]

    assert_match(/schema_dump: false/, output)
    assert_match(/migrations_paths: db\/rails_pulse_migrate/, output)
    refute_match(/database_tasks:\s*false/, output)
  end

  # Note: Output message tests are difficult to capture in generator tests
  # test "separate database install displays correct post-install message" do
  #   ...
  # end
end
