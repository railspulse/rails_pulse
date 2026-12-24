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

  test "the install migration lists the incremental migrations its tables already include" do
    run_generator
    gem_dir = RailsPulse::Engine.root.join("db/rails_pulse_migrate")

    assert_migration "db/migrate/install_rails_pulse_tables.rb" do |content|
      RailsPulse::Installers::MigrationFiles.names(gem_dir).each do |name|
        assert_includes content, "# rails_pulse:includes #{name}\n"
      end
      assert Ripper.sexp(content), "generated migration does not parse"
    end
    assert_empty RailsPulse::Installers::MigrationFiles.missing(
      gem_dir: gem_dir, host_dirs: [ File.join(destination_root, "db/migrate") ]
    )
  end

  test "a migration shipped after the install is still reported" do
    run_generator
    FileUtils.mkdir_p(gem_migrations_path)
    FileUtils.cp(Dir.glob(RailsPulse::Engine.root.join("db/rails_pulse_migrate/*.rb")), gem_migrations_path)
    # Older than every file the install listed
    later = create_gem_migration("backfill_data", "20240101000000")

    assert_equal [ later ], RailsPulse::Installers::MigrationFiles.missing(
      gem_dir: gem_migrations_path, host_dirs: [ File.join(destination_root, "db/migrate") ]
    )
  end

  test "separate database install lists the included migrations too" do
    run_generator [ "--database=separate" ]

    assert_empty RailsPulse::Installers::MigrationFiles.missing(
      gem_dir: RailsPulse::Engine.root.join("db/rails_pulse_migrate"),
      host_dirs: [ File.join(destination_root, "db/rails_pulse_migrate") ]
    )
  end

  # Note: Output message tests are difficult to capture in generator tests
  # The generator displays messages correctly but they're not easily testable
  # test "single database install displays correct post-install message" do
  #   ...
  # end

  # Separate Database Tests

  test "separate database install points the models at the rails_pulse database" do
    run_generator [ "--database=separate" ]

    assert_file "config/initializers/rails_pulse.rb" do |content|
      assert_match(/^  config\.connects_to = \{\n    database: \{ writing: :rails_pulse, reading: :rails_pulse \}\n  \}\n/, content)
      assert Ripper.sexp(content), "initializer does not parse"
    end
  end

  test "single database install leaves connects_to commented out" do
    run_generator

    assert_file "config/initializers/rails_pulse.rb" do |content|
      assert_no_match(/^\s*config\.connects_to/, content)
    end
  end

  test "separate database instructions show the rails_pulse entry beside primary" do
    output = run_generator [ "--database=separate" ]

    assert_match(/^\s+primary:\n\s+<<: \*default\n\s+database: \S+\n\s+rails_pulse:\n\s+<<: \*default\n\s+database: \S*rails_pulse\S*\n\s+migrations_paths: db\/rails_pulse_migrate$/, output)
    assert_match(/config\.connects_to/, output)
    assert_no_match(/schema_dump/, output)
  end

  test "separate database instructions avoid db:prepare on Rails 7.2, which would seed again" do
    Rails.stubs(:gem_version).returns(Gem::Version.new("7.2.4"))

    output = run_generator [ "--database=separate" ]

    assert_match(/2\. Run: rails db:create db:migrate \(/, output)
  end

  test "separate database instructions use db:prepare from Rails 8.0" do
    Rails.stubs(:gem_version).returns(Gem::Version.new("8.0.0"))

    output = run_generator [ "--database=separate" ]

    assert_match(/2\. Run: rails db:prepare \(/, output)
  end

  # Edge Cases

  test "a second install adds nothing and points at the upgrade generator" do
    run_generator
    initializer = File.read(File.join(destination_root, "config/initializers/rails_pulse.rb"))

    output = run_generator [ "--database=separate" ]

    assert_match(/already installed in this app/, output)
    assert_match(/rails generate rails_pulse:upgrade/, output)
    assert_no_directory "db/rails_pulse_migrate"
    assert_equal 1, Dir.glob(File.join(destination_root, "db/migrate/*_install_rails_pulse_tables.rb")).size
    assert_file "config/initializers/rails_pulse.rb", initializer
  end

  test "an app with an earlier version's table script counts as installed" do
    setup_test_app_with_schema

    output = run_generator

    assert_match(/already installed in this app/, output)
    assert_no_file "config/initializers/rails_pulse.rb"
  end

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
