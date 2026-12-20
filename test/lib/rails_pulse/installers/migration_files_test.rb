require "test_helper"
require "tmpdir"

class MigrationFilesTest < ActiveSupport::TestCase
  setup do
    @root = Dir.mktmpdir("migration_files_test")
    @gem_dir = File.join(@root, "gem")
    @host_dir = File.join(@root, "host")
    FileUtils.mkdir_p([ @gem_dir, @host_dir ])
  end

  teardown do
    FileUtils.rm_rf(@root)
  end

  # Matching Tests

  test "reports gem migrations the app has no file for, in the gem's order" do
    gem_file "20260201000000_add_second.rb"
    gem_file "20260101000000_add_first.rb"

    assert_equal %w[20260101000000_add_first.rb 20260201000000_add_second.rb], missing
  end

  test "matches a copy by name whatever its timestamp" do
    gem_file "20260101000000_add_first.rb"
    host_file "20270505121212_add_first.rb"

    assert_empty missing
  end

  test "counts migrations listed in the install migration as present" do
    gem_file "20260101000000_add_first.rb"
    gem_file "20260201000000_add_second.rb"
    host_file "20270101000000_install_rails_pulse_tables.rb", <<~RUBY
      # rails_pulse:includes add_first
      # rails_pulse:includes add_second
      class InstallRailsPulseTables < ActiveRecord::Migration[8.0]
      end
    RUBY

    assert_empty missing
  end

  test "reports a migration shipped after the install even when its timestamp is older" do
    gem_file "20260101000000_add_first.rb"
    gem_file "20250101000000_backfill_something.rb"
    host_file "20270101000000_install_rails_pulse_tables.rb", "# rails_pulse:includes add_first\n"

    assert_equal %w[20250101000000_backfill_something.rb], missing
  end

  test "looks in every host folder" do
    other = File.join(@root, "other")
    FileUtils.mkdir_p(other)
    gem_file "20260101000000_add_first.rb"
    File.write(File.join(other, "20270101000000_add_first.rb"), "")

    assert_empty RailsPulse::Installers::MigrationFiles.missing(gem_dir: @gem_dir, host_dirs: [ @host_dir, other ])
  end

  # Edge Cases

  test "reads the list only from the install migration" do
    gem_file "20260101000000_add_first.rb"
    host_file "20270101000000_create_widgets.rb", "# rails_pulse:includes add_first\n"

    assert_equal %w[20260101000000_add_first.rb], missing
  end

  test "ignores a line that only resembles the marker" do
    gem_file "20260101000000_add_first.rb"
    host_file "20270101000000_install_rails_pulse_tables.rb", "  # rails_pulse:includes add_first\n# rails_pulse:includes\n"

    assert_equal %w[20260101000000_add_first.rb], missing
  end

  test "a host folder or gem folder that does not exist is empty" do
    gem_file "20260101000000_add_first.rb"

    assert_equal %w[20260101000000_add_first.rb],
                 RailsPulse::Installers::MigrationFiles.missing(gem_dir: @gem_dir, host_dirs: [ File.join(@root, "absent") ])
    assert_empty RailsPulse::Installers::MigrationFiles.missing(gem_dir: File.join(@root, "absent"), host_dirs: [ @host_dir ])
  end

  test "names strips the timestamp and extension and keeps filename order" do
    gem_file "20260201000000_add_second.rb"
    gem_file "20260101000000_add_first.rb"

    assert_equal %w[add_first add_second], RailsPulse::Installers::MigrationFiles.names(@gem_dir)
  end

  private

  def missing
    RailsPulse::Installers::MigrationFiles.missing(gem_dir: @gem_dir, host_dirs: [ @host_dir ])
  end

  def gem_file(name)
    File.write(File.join(@gem_dir, name), "")
  end

  def host_file(name, content = "")
    File.write(File.join(@host_dir, name), content)
  end
end
