require "test_helper"
require "generators/rails_pulse/convert_to_migrations_generator"
require_relative "../support/generator_test_helpers"

class ConvertToMigrationsGeneratorTest < Rails::Generators::TestCase
  include GeneratorTestHelpers

  tests RailsPulse::Generators::ConvertToMigrationsGenerator

  def destination_root
    @destination_root ||= File.expand_path("../tmp/convert_generator_test/#{name}", __dir__)
  end

  setup do
    prepare_destination
    setup_test_app_with_schema
  end

  # Current State Tests

  test "exits when the install migration is already in db/migrate" do
    FileUtils.mkdir_p(File.join(destination_root, "db/migrate"))
    File.write(File.join(destination_root, "db/migrate/20261001000000_install_rails_pulse_tables.rb"), "")

    assert_raises SystemExit do
      mock_no_tables_exist { run_generator }
    end
    assert_equal 1, Dir.glob(File.join(destination_root, "db/migrate/*.rb")).size
  end

  test "exits with message when tables already exist" do
    assert_raises SystemExit do
      mock_tables_exist do
        run_generator
      end
    end
  end

  # Migration Creation Tests

  test "creates migration when no tables exist" do
    mock_no_tables_exist do
      run_generator
    end

    assert_migration "db/migrate/install_rails_pulse_tables.rb" do |content|
      assert_match(/class InstallRailsPulseTables/, content)
      assert_match(/connection\.create_table :rails_pulse_routes/, content)
    end
  end

  test "migration includes proper Rails version" do
    mock_no_tables_exist do
      run_generator
    end

    assert_migration "db/migrate/install_rails_pulse_tables.rb" do |content|
      # Should include the ActiveRecord::Migration version
      assert_match(/ActiveRecord::Migration/, content)
    end
  end

  test "the migration lists the incremental migrations its tables already include" do
    mock_no_tables_exist { run_generator }

    assert_empty migrations_to_copy
  end

  test "an app with some of the tables is still given the incremental migrations" do
    mock_tables("rails_pulse_routes", "rails_pulse_requests") { run_generator }

    assert_migration "db/migrate/install_rails_pulse_tables.rb" do |content|
      assert_no_match(/rails_pulse:includes/, content)
    end
    assert_not_empty migrations_to_copy
  end

  test "nothing is listed when the database cannot be read" do
    ActiveRecord::Base.stubs(:connection).raises(ActiveRecord::ConnectionNotEstablished)
    run_generator
    ActiveRecord::Base.unstub(:connection)

    assert_not_empty migrations_to_copy
  end

  # Output Message Tests

  test "displays conversion progress message" do
    output = mock_no_tables_exist do
      run_generator
    end

    assert_match(/Writing the Rails Pulse install migration/, output)
  end

  test "displays completion message with next steps" do
    output = mock_no_tables_exist do
      run_generator
    end

    assert_match(/Conversion complete/, output)
    assert_match(/rails db:migrate/, output)
    assert_match(/Restart your Rails server/, output)
  end

  # Edge Cases

  test "works without a table script in the app" do
    FileUtils.rm_f(File.join(destination_root, "db/rails_pulse_schema.rb"))

    mock_no_tables_exist do
      run_generator
    end

    assert_migration "db/migrate/install_rails_pulse_tables.rb" do |content|
      assert_no_match(/rails_pulse_schema/, content)
    end
  end

  private

  def migrations_to_copy
    RailsPulse::Installers::MigrationFiles.missing(
      gem_dir: RailsPulse::Engine.root.join("db/rails_pulse_migrate"),
      host_dirs: [ File.join(destination_root, "db/migrate") ]
    )
  end

  def mock_tables(*tables)
    connection = Object.new
    connection.define_singleton_method(:table_exists?) { |table| tables.include?(table.to_s) }

    ActiveRecord::Base.stubs(:connection).returns(connection)
    yield
  ensure
    ActiveRecord::Base.unstub(:connection)
  end

  def mock_tables_exist
    connection = Object.new
    def connection.table_exists?(_table)
      true
    end

    ActiveRecord::Base.stubs(:connection).returns(connection)
    result = yield if block_given?
    ActiveRecord::Base.unstub(:connection)
    result
  end

  def mock_no_tables_exist
    connection = Object.new
    def connection.table_exists?(_table)
      false
    end

    ActiveRecord::Base.stubs(:connection).returns(connection)
    result = yield if block_given?
    ActiveRecord::Base.unstub(:connection)
    result
  end
end
