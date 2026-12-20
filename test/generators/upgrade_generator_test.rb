require "test_helper"
require "generators/rails_pulse/upgrade_generator"
require_relative "../support/generator_test_helpers"
require "ostruct"
require "ripper"

class UpgradeGeneratorTest < Rails::Generators::TestCase
  include GeneratorTestHelpers

  tests RailsPulse::Generators::UpgradeGenerator

  def destination_root
    # Use test-specific directory to avoid parallel test interference
    @destination_root ||= File.expand_path("../tmp/upgrade_generator_test/#{name}", __dir__)
  end

  setup do
    prepare_destination
    setup_test_app_with_schema

    # Stub the generator to use test-specific gem migrations path
    RailsPulse::Generators::UpgradeGenerator.any_instance.stubs(:gem_migrations_path).returns(gem_migrations_path)
    # The database behind the generator is the dummy app's; pin the two
    # "outstanding work" probes so each test controls them explicitly.
    RailsPulse::Generators::UpgradeGenerator.any_instance.stubs(:pending_migration_files).returns([])
    RailsPulse::Generators::UpgradeGenerator.any_instance.stubs(:route_backfill_outstanding?).returns(false)
  end

  teardown do
    FileUtils.rm_rf(gem_migrations_path)
    RailsPulse::Generators::UpgradeGenerator.any_instance.unstub(:gem_migrations_path)
    RailsPulse::Generators::UpgradeGenerator.any_instance.unstub(:pending_migration_files)
    RailsPulse::Generators::UpgradeGenerator.any_instance.unstub(:route_backfill_outstanding?)
  end

  # Database Detection Tests

  test "detects single database setup by default" do
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml)

    output = mock_tables_exist do
      run_generator([], {})
    end

    assert_match(/Detected database setup: single/, output)
  end

test "detects separate database setup from database.yml" do
    File.write(File.join(destination_root, "config/database.yml"), separate_database_yml)

    output = run_generator([], { database: "separate" })

    assert_match(/Detected database setup: separate/, output)
  end

  test "detects single database setup when database.yml uses YAML aliases" do
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml_with_aliases)

    output = mock_tables_exist do
      run_generator([], {})
    end

    assert_match(/Detected database setup: single/, output)
  end

  test "detects separate database setup when database.yml uses YAML aliases" do
    File.write(File.join(destination_root, "config/database.yml"), separate_database_yml_with_aliases)

    # Tables exist only on the ApplicationRecord connection (separate DB), not on
    # the primary ActiveRecord::Base connection — the real separate-database scenario.
    output = mock_tables_exist_on_app_record_only do
      run_generator([], {})
    end

    assert_match(/Detected database setup: separate/, output)
  end

  test "auto-detects separate database without explicit flag when tables are on separate connection" do
    # This is the regression test for issue #166 Bug 1: the generator was returning
    # :schema_only for separate-DB users because it checked ActiveRecord::Base.connection
    # (primary DB, no tables) before checking has_separate_database_config?.
    File.write(File.join(destination_root, "config/database.yml"), separate_database_yml)

    output = mock_tables_exist_on_app_record_only do
      run_generator([], {})
    end

    assert_match(/Detected database setup: separate/, output)
    assert_no_match(/detected but no tables found/, output)
  end

  test "detects schema_only when a table script exists but no tables" do
    output = mock_no_tables_exist do
      run_generator([], {})
    end

    assert_match(/files detected but no tables found/, output)
  end

  test "points at db:migrate when the install migration exists but no tables" do
    FileUtils.rm_f(File.join(destination_root, "db/rails_pulse_schema.rb"))
    FileUtils.mkdir_p(File.join(destination_root, "db/migrate"))
    File.write(File.join(destination_root, "db/migrate/20261001000000_install_rails_pulse_tables.rb"), "")

    output = mock_no_tables_exist do
      run_generator([], {})
    end

    assert_match(/install migration has not been run\. Run: rails db:migrate/, output)
  end

  test "detects not_installed when no schema and no tables" do
    FileUtils.rm_f(File.join(destination_root, "db/rails_pulse_schema.rb"))

    assert_raises SystemExit do
      mock_no_tables_exist do
        run_generator([], {})
      end
    end
  end

  # Single Database Migration Copying Tests

  test "single database upgrade copies new migrations from gem" do
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml)
    create_gem_migration("add_new_feature", "20251019000000")

    output = mock_tables_exist do
      run_generator([], {})
    end

    assert_match(/Found 1 new migration/, output)
    assert_migration "db/migrate/add_new_feature.rb"
    assert_no_match(/rails rails_pulse:migrate_routes/, output)
    assert_no_match(/IMPORTANT: This upgrade changes how routes are identified/, output)
  end

  test "copied migrations get a fresh timestamp that sorts after an unrun install migration" do
    # The gem's migration timestamps predate any host's install migration. A
    # copy keeping its original timestamp would run before the install
    # migration on a database that has not run it yet (issue #420).
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml)
    create_gem_migration("add_new_feature", "20251019000000")
    FileUtils.mkdir_p(File.join(destination_root, "db/migrate"))
    File.write(
      File.join(destination_root, "db/migrate/20261001000000_install_rails_pulse_tables.rb"),
      "# install migration"
    )

    mock_tables_exist do
      run_generator([], {})
    end

    copied = Dir.glob(File.join(destination_root, "db/migrate/*_add_new_feature.rb"))

    assert_equal 1, copied.size
    assert_operator File.basename(copied.first).to_i, :>, 20261001000000
  end

  test "upgrade rewrites install migrations that load a table script and removes the scripts" do
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml)
    File.write(File.join(destination_root, "db/rails_pulse_cloud_schema.rb"), "RailsPulse::CloudSchema = lambda { |connection| }\n")
    FileUtils.mkdir_p(File.join(destination_root, "db/migrate"))
    File.write(File.join(destination_root, "db/migrate/20250101000000_install_rails_pulse_tables.rb"),
               %(load File.join(Rails.root.to_s, "db/rails_pulse_schema.rb")\n))
    File.write(File.join(destination_root, "db/migrate/20261006000001_install_rails_pulse_cloud_tables.rb"),
               %(load File.join(Rails.root.to_s, "db/rails_pulse_cloud_schema.rb")\n))

    mock_tables_exist { run_generator([], {}) }

    assert_file "db/migrate/20250101000000_install_rails_pulse_tables.rb" do |content|
      assert_match(/connection\.create_table :rails_pulse_routes/, content)
      assert_no_match(/rails_pulse_schema\.rb/, content)
    end
    assert_file "db/migrate/20261006000001_install_rails_pulse_cloud_tables.rb" do |content|
      assert_match(/connection\.create_table :rails_pulse_cloud_batches/, content)
      assert_no_match(/rails_pulse_cloud_schema\.rb/, content)
    end
    assert_equal 2, Dir.glob(File.join(destination_root, "db/migrate/*_install_rails_pulse_*.rb")).size
    assert_no_file "db/rails_pulse_schema.rb"
    assert_no_file "db/rails_pulse_cloud_schema.rb"
  end

  test "upgrade leaves an install migration that already creates the tables itself" do
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml)
    FileUtils.rm_f(File.join(destination_root, "db/rails_pulse_schema.rb"))
    FileUtils.mkdir_p(File.join(destination_root, "db/migrate"))
    File.write(File.join(destination_root, "db/migrate/20250101000000_install_rails_pulse_tables.rb"), "# edited by the app\n")

    mock_tables_exist { run_generator([], {}) }

    assert_file "db/migrate/20250101000000_install_rails_pulse_tables.rb", "# edited by the app\n"
  end

  test "upgrade does not add the Cloud schema file to an app that never installed Cloud" do
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml)

    mock_tables_exist { run_generator([], {}) }

    assert_no_file "db/rails_pulse_cloud_schema.rb"
  end

  test "single database upgrade copies multiple new migrations" do
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml)
    create_gem_migration("add_feature_one", "20251019000000")
    create_gem_migration("add_feature_two", "20251019000001")

    output = mock_tables_exist do
      run_generator([], {})
    end

    assert_match(/Found 2 new migration/, output)
    assert_migration "db/migrate/add_feature_one.rb"
    assert_migration "db/migrate/add_feature_two.rb"

    # The copies keep the gem migrations' relative order under their new timestamps.
    one = File.basename(Dir.glob(File.join(destination_root, "db/migrate/*_add_feature_one.rb")).first).to_i
    two = File.basename(Dir.glob(File.join(destination_root, "db/migrate/*_add_feature_two.rb")).first).to_i

    assert_operator one, :<, two
  end

  test "single database upgrade warns when copying route identity migrations" do
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml)
    create_gem_migration("change_rails_pulse_routes_to_multi_verb_model", "20260610000002")

    output = mock_tables_exist do
      run_generator([], {})
    end

    assert_match(/IMPORTANT: This upgrade changes how routes are identified/, output)
    assert_match(/Action column empty/, output)
    assert_match(/rails rails_pulse:migrate_routes/, output)
  end

  test "single database upgrade doesn't copy existing migrations" do
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml)
    create_gem_migration("add_tags_to_rails_pulse_tables", "20251018000000")

    # Pre-create the migration in user's app
    FileUtils.mkdir_p(File.join(destination_root, "db/migrate"))
    File.write(
      File.join(destination_root, "db/migrate/20251018000000_add_tags_to_rails_pulse_tables.rb"),
      "# Already migrated"
    )

    mock_tables_exist do
      run_generator([], {})
    end

    # File should not be overwritten - verify content is unchanged
    assert_file "db/migrate/20251018000000_add_tags_to_rails_pulse_tables.rb" do |content|
      assert_match(/# Already migrated/, content)
      assert_no_match(/add_column/, content)
    end
  end

  test "single database upgrade doesn't re-copy migrations the app has under a different timestamp" do
    # Copies carry a fresh timestamp, so the same gem migration in the app
    # never shares the gem file's name exactly; the comparison must ignore
    # timestamps or every upgrade would copy everything again.
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml)
    create_gem_migration("add_tags_to_rails_pulse_tables", "20251018000000")

    FileUtils.mkdir_p(File.join(destination_root, "db/migrate"))
    File.write(
      File.join(destination_root, "db/migrate/20261020123456_add_tags_to_rails_pulse_tables.rb"),
      "# Already migrated"
    )

    output = mock_tables_exist do
      run_generator([], {})
    end

    assert_no_match(/Found 1 new migration/, output)
    assert_equal 1, Dir.glob(File.join(destination_root, "db/migrate/*_add_tags_to_rails_pulse_tables.rb")).size
  end

  test "prints exception tracking notice when exceptions migration is newly copied" do
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml)
    create_gem_migration("create_rails_pulse_exceptions", "20260506000001")

    output = mock_tables_exist do
      run_generator([], {})
    end

    assert_match(/Exception tracking \(opt-in\)/, output)
    assert_match(/rails_pulse_exception_groups/, output)
    assert_match(/rails_pulse_exception_occurrences/, output)
    assert_match(/config\.track_exceptions = true/, output)
    assert_match(/delete the copied/, output)
    assert_migration "db/migrate/create_rails_pulse_exceptions.rb"
  end

  test "appends missing initializer settings and preserves existing values" do
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml)
    FileUtils.mkdir_p(File.join(destination_root, "config/initializers"))
    File.write(
      File.join(destination_root, "config/initializers/rails_pulse.rb"),
      <<~RUBY
        RailsPulse.configure do |config|
          config.enabled = true
          config.tags = [ "keep-me" ]
          config.max_table_records = {
            rails_pulse_requests: 42,
            rails_pulse_queries: 500
          }
        end
      RUBY
    )
    create_gem_migration("add_new_feature", "20251019000000")

    output = mock_tables_exist do
      run_generator([], {})
    end

    assert_match(/Updated config\/initializers\/rails_pulse\.rb/, output)
    assert_match(/config\.track_exceptions/, output)
    assert_match(/git diff/, output)
    assert_file "config/initializers/rails_pulse.rb" do |content|
      assert_match(/config\.tags = \[ "keep-me" \]/, content)
      assert_match(/rails_pulse_requests: 42/, content)
      assert_match(/config\.track_exceptions = false/, content)
      assert_match(/config\.capture_exception_params = true/, content)
      assert_match(/rails_pulse_exception_occurrences/, content)
    end
  end

  test "does not print exception tracking notice when exceptions migration already present" do
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml)
    create_gem_migration("create_rails_pulse_exceptions", "20260506000001")
    create_gem_migration("add_unrelated_feature", "20260507000001")

    FileUtils.mkdir_p(File.join(destination_root, "db/migrate"))
    File.write(
      File.join(destination_root, "db/migrate/20260506000001_create_rails_pulse_exceptions.rb"),
      "# Already migrated"
    )

    output = mock_tables_exist do
      run_generator([], {})
    end

    assert_match(/Found 1 new migration/, output)
    assert_no_match(/Exception tracking \(new\)/, output)
  end

# Separate Database Migration Copying Tests

test "separate database upgrade copies migrations to rails_pulse_migrate" do
    File.write(File.join(destination_root, "config/database.yml"), separate_database_yml)
    create_gem_migration("add_new_feature", "20251019000000")

    output = mock_tables_exist do
      run_generator([], { database: "separate" })
    end

    assert_match(/Found 1 new migration/, output)
    assert_migration "db/rails_pulse_migrate/add_new_feature.rb"
    assert_match(/rails db:migrate:rails_pulse/, output)
    assert_no_match(/rails rails_pulse:migrate_routes/, output)
  end

  test "separate database upgrade advises removing schema_dump false" do
    File.write(File.join(destination_root, "config/database.yml"), separate_database_yml)
    create_gem_migration("add_new_feature", "20251019000000")

    output = mock_tables_exist do
      run_generator([], { database: "separate" })
    end

    assert_match(/schema_dump: false from the rails_pulse entry/, output)
    assert_match(/rails db:migrate:rails_pulse and commit/, output)
  end

  test "separate database upgrade says nothing about schema_dump when it is not set" do
    File.write(File.join(destination_root, "config/database.yml"), separate_database_yml_without_schema_dump)
    create_gem_migration("add_new_feature", "20251019000000")

    output = mock_tables_exist do
      run_generator([], { database: "separate" })
    end

    assert_no_match(/schema_dump/, output)
  end

  test "removing schema_dump false is required on Rails 7.2" do
    File.write(File.join(destination_root, "config/database.yml"), separate_database_yml)
    Rails.stubs(:gem_version).returns(Gem::Version.new("7.2.4"))

    output = mock_tables_exist do
      run_generator([], { database: "separate" })
    end

    assert_match(/IMPORTANT: Remove schema_dump: false/, output)
    assert_match(/On Rails 7\.2, db:prepare fails on a new database/, output)
  end

  # Install Migration Adoption Tests

  test "separate database upgrade adds the install migration before every migration already there" do
    File.write(File.join(destination_root, "config/database.yml"), separate_database_yml)
    FileUtils.mkdir_p(File.join(destination_root, "db/rails_pulse_migrate"))
    File.write(File.join(destination_root, "db/rails_pulse_migrate/20260417000001_add_diagnostic_fields.rb"), "")
    File.write(File.join(destination_root, "db/rails_pulse_migrate/20261101120000_add_other_things.rb"), "")

    output = mock_tables_exist do
      run_generator([], { database: "separate" })
    end

    assert_file "db/rails_pulse_migrate/20260417000000_install_rails_pulse_tables.rb" do |content|
      assert_match(/connection\.create_table :rails_pulse_routes/, content)
      assert Ripper.sexp(content), "generated migration does not parse"
    end
    assert_match(/Added the Rails Pulse install migration/, output)
  end

  test "the install migration added to an existing separate database refuses to roll back" do
    File.write(File.join(destination_root, "config/database.yml"), separate_database_yml)

    mock_tables_exist do
      run_generator([], { database: "separate" })
    end

    assert_migration "db/rails_pulse_migrate/install_rails_pulse_tables.rb" do |content|
      assert_no_match(/rails_pulse:includes/, content)
      assert_match(/raise ActiveRecord::IrreversibleMigration/, content)
      assert_no_match(/drop_table/, content)
      assert Ripper.sexp(content), "generated migration does not parse"
    end
  end

  test "an install migration rewritten in place still drops its tables on rollback" do
    FileUtils.mkdir_p(File.join(destination_root, "db/migrate"))
    File.write(File.join(destination_root, "db/migrate/20250101000000_install_rails_pulse_tables.rb"),
               "load Rails.root.join('db/rails_pulse_schema.rb')\n")

    mock_tables_exist do
      run_generator
    end

    assert_file "db/migrate/20250101000000_install_rails_pulse_tables.rb" do |content|
      assert_match(/drop_table :rails_pulse_routes, if_exists: true/, content)
      assert_no_match(/IrreversibleMigration/, content)
      assert_no_match(/rails_pulse:includes/, content)
    end
  end

  test "upgrade copies only migrations the install migration does not list" do
    create_gem_migration("add_included_feature", "20251019000000")
    create_gem_migration("add_later_feature", "20251020000000")
    FileUtils.mkdir_p(File.join(destination_root, "db/migrate"))
    File.write(File.join(destination_root, "db/migrate/20260101000000_install_rails_pulse_tables.rb"),
               "# rails_pulse:includes add_included_feature\n")

    output = mock_tables_exist do
      run_generator
    end

    assert_match(/Found 1 new migration/, output)
    assert_migration "db/migrate/add_later_feature.rb"
    assert_empty Dir.glob(File.join(destination_root, "db/migrate/*_add_included_feature.rb"))
  end

  test "running the separate database upgrade twice adds one install migration and no second copies" do
    File.write(File.join(destination_root, "config/database.yml"), separate_database_yml)
    create_gem_migration("add_new_feature", "20251019000000")

    2.times do
      mock_tables_exist do
        run_generator([], { database: "separate" })
      end
    end

    %w[install_rails_pulse_tables add_new_feature].each do |name|
      assert_equal 1, Dir.glob(File.join(destination_root, "db/rails_pulse_migrate/*_#{name}.rb")).size, name
    end
  end

  test "separate database upgrade with no migrations yet puts the install migration ahead of the copies" do
    File.write(File.join(destination_root, "config/database.yml"), separate_database_yml)
    create_gem_migration("add_new_feature", "20251019000000")

    mock_tables_exist do
      run_generator([], { database: "separate" })
    end

    versions = %w[install_rails_pulse_tables add_new_feature].map do |name|
      File.basename(Dir.glob(File.join(destination_root, "db/rails_pulse_migrate/*_#{name}.rb")).first).to_i
    end

    assert_operator versions.first, :<, versions.last
  end

  test "separate database upgrade removes the table script the install migration replaces" do
    File.write(File.join(destination_root, "config/database.yml"), separate_database_yml)

    mock_tables_exist do
      run_generator([], { database: "separate" })
    end

    assert_no_file "db/rails_pulse_schema.rb"
  end

  test "separate database upgrade keeps Rails' schema dump and adds no second install migration" do
    dump = "ActiveRecord::Schema[8.1].define(version: 2026_12_01_000000) do\nend\n"
    File.write(File.join(destination_root, "config/database.yml"), separate_database_yml_without_schema_dump)
    File.write(File.join(destination_root, "db/rails_pulse_schema.rb"), dump)
    FileUtils.mkdir_p(File.join(destination_root, "db/rails_pulse_migrate"))
    File.write(File.join(destination_root, "db/rails_pulse_migrate/20261001000000_install_rails_pulse_tables.rb"), "")

    output = mock_tables_exist do
      run_generator([], { database: "separate" })
    end

    assert_file "db/rails_pulse_schema.rb", dump
    assert_equal 1, Dir.glob(File.join(destination_root, "db/rails_pulse_migrate/*_install_rails_pulse_tables.rb")).size
    assert_no_match(/Added the Rails Pulse install migration/, output)
  end

  # Missing Column Detection Tests

  # Outstanding Work Tests

  test "says up to date only when nothing is pending" do
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml)
    RailsPulse::Generators::UpgradeGenerator.any_instance.stubs(:detect_missing_columns).returns({})

    output = mock_complete_tables { run_generator([], {}) }

    assert_match(/Rails Pulse is up to date! No migration needed/, output)
    assert_no_match(/not up to date/, output)
  end

  test "reports migration files that are present but have not been run" do
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml)
    RailsPulse::Generators::UpgradeGenerator.any_instance.stubs(:detect_missing_columns).returns({})
    RailsPulse::Generators::UpgradeGenerator.any_instance.stubs(:pending_migration_files)
      .returns([ "20260610000002_change_rails_pulse_routes_to_multi_verb_model.rb" ])

    output = mock_complete_tables { run_generator([], {}) }

    assert_no_match(/up to date! No migration needed/, output)
    assert_match(/1 migration file\(s\) have not been run/, output)
    assert_match(/20260610000002_change_rails_pulse_routes_to_multi_verb_model\.rb/, output)
    assert_match(/1\. Run: rails db:migrate/, output)
    # The unrun file is a route identity migration, so the backfill is announced too.
    assert_match(/rails rails_pulse:migrate_routes/, output)
    assert_match(/IMPORTANT: This upgrade changes how routes are identified/, output)
  end

  test "reports an outstanding route backfill even when every migration has run" do
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml)
    RailsPulse::Generators::UpgradeGenerator.any_instance.stubs(:detect_missing_columns).returns({})
    RailsPulse::Generators::UpgradeGenerator.any_instance.stubs(:route_backfill_outstanding?).returns(true)

    output = mock_complete_tables { run_generator([], {}) }

    assert_no_match(/up to date! No migration needed/, output)
    assert_match(/Route actions have not been backfilled/, output)
    assert_match(/rails rails_pulse:migrate_routes/, output)
  end

  test "separate database pending migrations name the rails_pulse migrate command" do
    File.write(File.join(destination_root, "config/database.yml"), separate_database_yml)
    RailsPulse::Generators::UpgradeGenerator.any_instance.stubs(:pending_migration_files)
      .returns([ "20260419000001_add_p95_p99_duration_to_rails_pulse_jobs.rb" ])

    output = run_generator([], { database: "separate" })

    assert_match(/have not been run/, output)
    assert_match(/1\. Run: rails db:migrate:rails_pulse/, output)
    assert_no_match(/migrate_routes/, output)
  end

  test "generates migration for missing columns when no new migrations" do
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml)

    output = mock_tables_with_missing_columns do
      run_generator([], {})
    end

    assert_match(/Creating upgrade migration for missing columns/, output)
    assert_migration "db/migrate/upgrade_rails_pulse_tables.rb" do |content|
      assert_match(/add_column :rails_pulse_routes, :tags, :text/, content)
    end
  end

  test "generated migration escapes quotes inside column comments" do
    File.write(File.join(destination_root, "config/database.yml"), single_database_yml)

    mock_tables_with_missing_columns do
      run_generator([], {})
    end

    assert_migration "db/migrate/upgrade_rails_pulse_tables.rb" do |content|
      assert_includes content,
        %{comment: "JSON array of HTTP methods accepted by this route (e.g., [\\"GET\\",\\"POST\\"])"}
      assert_not_nil Ripper.sexp(content), "Generated migration is not valid Ruby:\n#{content}"
    end
  end

  test "separate database generates migration for missing columns" do
    File.write(File.join(destination_root, "config/database.yml"), separate_database_yml)

    output = mock_tables_with_missing_columns do
      run_generator([], { database: "separate" })
    end

    assert_migration "db/rails_pulse_migrate/upgrade_rails_pulse_tables.rb" do |content|
      assert_match(/add_column :rails_pulse_routes, :tags, :text/, content)
    end
  end

  # Helper Methods

  private

  def mock_tables_exist
    connection = build_connection_with_tables(complete_schema_columns)
    ActiveRecord::Base.stubs(:connection).returns(connection)
    RailsPulse::ApplicationRecord.stubs(:connection).returns(connection)
    result = yield if block_given?
    ActiveRecord::Base.unstub(:connection)
    RailsPulse::ApplicationRecord.unstub(:connection)
    result
  end

  # Simulates a separate-database user: Rails Pulse tables exist only on the
  # ApplicationRecord connection, not on the primary ActiveRecord::Base connection.
  # This is the scenario that previously triggered the :schema_only false positive.
  def mock_tables_exist_on_app_record_only
    tables_connection = build_connection_with_tables(complete_schema_columns)
    no_tables_connection = build_connection_without_tables

    ActiveRecord::Base.stubs(:connection).returns(no_tables_connection)
    RailsPulse::ApplicationRecord.stubs(:connection).returns(tables_connection)
    result = yield if block_given?
    ActiveRecord::Base.unstub(:connection)
    RailsPulse::ApplicationRecord.unstub(:connection)
    result
  end

  def mock_no_tables_exist
    connection = build_connection_without_tables
    ActiveRecord::Base.stubs(:connection).returns(connection)
    RailsPulse::ApplicationRecord.stubs(:connection).returns(connection)
    result = yield if block_given?
    ActiveRecord::Base.unstub(:connection)
    RailsPulse::ApplicationRecord.unstub(:connection)
    result
  end

  def mock_tables_with_missing_columns
    connection = build_connection_with_tables(schema_without_tags)
    ActiveRecord::Base.stubs(:connection).returns(connection)
    RailsPulse::ApplicationRecord.stubs(:connection).returns(connection)
    result = yield if block_given?
    ActiveRecord::Base.unstub(:connection)
    RailsPulse::ApplicationRecord.unstub(:connection)
    result
  end

  def mock_complete_tables
    connection = build_connection_with_tables(complete_schema_columns)
    ActiveRecord::Base.stubs(:connection).returns(connection)
    RailsPulse::ApplicationRecord.stubs(:connection).returns(connection)
    result = yield if block_given?
    ActiveRecord::Base.unstub(:connection)
    RailsPulse::ApplicationRecord.unstub(:connection)
    result
  end

  def build_connection_with_tables(schema)
    connection = Object.new
    def connection.table_exists?(_table) = true
    connection.define_singleton_method(:columns) do |table|
      (schema[table.to_s.to_sym] || []).map { |col| OpenStruct.new(name: col) }
    end
    connection
  end

  def build_connection_without_tables
    connection = Object.new
    def connection.table_exists?(_table) = false
    connection
  end
end
