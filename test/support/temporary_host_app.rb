# frozen_string_literal: true

require "fileutils"
require "open3"

# A small Rails app in a temporary folder that the end-to-end scripts in bin/
# install Rails Pulse into, the way a host app would. It can run on this
# checkout's bundle or on its own Gemfile with a released version of the gem,
# so a script can install an old release and then upgrade it.
class TemporaryHostApp
  ENVIRONMENTS = %w[development test production].freeze
  ROOT = File.expand_path("../..", __dir__)

  class CommandFailed < StandardError; end

  attr_reader :path, :layout, :db

  # layout: :single (Rails Pulse in the app's database) or :separate (its own).
  # databases: prefix for server database names, unique to the caller.
  def initialize(path:, db:, layout:, databases:, log: nil)
    @path = path
    @db = db == "mysql" ? "mysql2" : db
    @layout = layout
    @databases = databases
    @log = log
    @env = {
      "BUNDLE_GEMFILE" => ENV.fetch("BUNDLE_GEMFILE", File.join(ROOT, "Gemfile")),
      "DISABLE_DATABASE_ENVIRONMENT_CHECK" => "1",
      "SECRET_KEY_BASE" => "smoke-test",
      "DATABASE_URL" => nil,
      "SKIP_TEST_DATABASE" => nil,
      "RAILS_ENV" => nil,
      "RACK_ENV" => nil
    }
  end

  def write_skeleton
    write "bin/rails", <<~RUBY
      APP_PATH = File.expand_path("../config/application", __dir__)
      require "bundler/setup"
      require "rails/commands"
    RUBY
    write "Rakefile", <<~RUBY
      require_relative "config/application"
      Rails.application.load_tasks
    RUBY
    write "config/application.rb", <<~RUBY
      require "rails/all"
      require "rails_pulse"

      class TemporaryHost < Rails::Application
        config.root = File.expand_path("..", __dir__)
        config.load_defaults Rails::VERSION::STRING.to_f
        config.eager_load = false
        config.logger = Logger.new(File::NULL)
      end
    RUBY
    write "config/environment.rb", <<~RUBY
      require_relative "application"
      Rails.application.initialize!
    RUBY
    write "config/routes.rb", <<~RUBY
      Rails.application.routes.draw { mount RailsPulse::Engine => "/rails_pulse" }
    RUBY
    write "db/migrate/20250101000000_create_widgets.rb", <<~RUBY
      class CreateWidgets < ActiveRecord::Migration[7.2]
        def change
          create_table(:widgets) { |t| t.string :name }
        end
      end
    RUBY
    FileUtils.mkdir_p(File.join(path, "storage"))
  end

  # Gives the app its own Gemfile and installs it. rails_pulse is a hash of
  # options for the gem line: { version: "0.4.2" } or { path: ROOT }.
  def bundle(rails:, rails_pulse:)
    source = rails_pulse[:path] ? "path: #{rails_pulse[:path].inspect}" : rails_pulse[:version].inspect
    write "Gemfile", <<~RUBY
      source "https://rubygems.org"

      gem "rails", #{rails.inspect}
      gem #{adapter_gem.inspect}
      gem "rails_pulse", #{source}
    RUBY
    FileUtils.rm_f(File.join(path, "Gemfile.lock"))
    @env = @env.merge("BUNDLE_GEMFILE" => File.join(path, "Gemfile"), "RUBYOPT" => nil, "RUBYLIB" => nil, "BUNDLE_BIN_PATH" => nil)
    run([ "bundle", "install", "--quiet" ], "development")
  end

  # The Rails Pulse entry is written when pulse is true; pulse_settings are
  # extra lines for it, such as "schema_dump: false". With replica: true the
  # app's own database gets a read replica entry, which is the same database.
  def write_database_yml(pulse: layout == :separate, pulse_settings: [], replica: false)
    if replica
      return write("config/database.yml", ENVIRONMENTS.map { |environment|
        <<~YAML
          #{environment}:
            primary:
          #{connection_settings("#{environment}_primary")}
            primary_replica:
          #{connection_settings("#{environment}_primary")}
              replica: true
        YAML
      }.join)
    end

    unless pulse
      return write("config/database.yml", ENVIRONMENTS.map { |environment|
        "#{environment}:\n#{connection_settings("#{environment}_primary").gsub(/^  /, "")}\n"
      }.join)
    end

    extra = ([ "migrations_paths: db/rails_pulse_migrate" ] + pulse_settings).map { |line| "    #{line}" }.join("\n")
    write "config/database.yml", ENVIRONMENTS.map { |environment|
      <<~YAML
        #{environment}:
          primary:
        #{connection_settings("#{environment}_primary")}
          rails_pulse:
        #{connection_settings("#{environment}_pulse")}
        #{extra}
      YAML
    }.join
  end

  # Output of a bin/rails command that must succeed
  def rails(args, environment = "development")
    out, success = try_rails(args, environment)
    raise CommandFailed, "bin/rails #{args} (#{environment}) failed:\n#{out}" unless success

    out
  end

  # Output of a bin/rails command that must fail
  def rails_failing(args, environment = "development")
    out, success = try_rails(args, environment)
    raise CommandFailed, "bin/rails #{args} (#{environment}) succeeded:\n#{out}" if success

    out
  end

  def try_rails(args, environment = "development")
    run([ RbConfig.ruby, "bin/rails", *args.split ], environment)
  end

  def runner(environment, script)
    write "step.rb", script
    rails "runner step.rb", environment
  end

  def write(relative, content)
    file = File.join(path, relative)
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, content)
  end

  def read(relative)
    File.read(File.join(path, relative))
  end

  def exist?(relative)
    File.exist?(File.join(path, relative))
  end

  def glob(pattern)
    Dir.glob(File.join(path, pattern)).sort
  end

  def migrations_dir
    layout == :separate ? "db/rails_pulse_migrate" : "db/migrate"
  end

  def migration_files
    glob("#{migrations_dir}/*.rb")
  end

  # With dumps: true the schema files Rails wrote go too, so the next db:prepare
  # has only the migrations to build from.
  def drop_databases(dumps: false, environments: ENVIRONMENTS)
    environments.each { |environment| rails "db:drop", environment }
    FileUtils.rm_f(glob("db/*schema.rb") + glob("db/*structure.sql")) if dumps
  end

  # Every Rails Pulse table's columns, indexes and foreign keys, to compare
  # databases built different ways. Column comments are left out: their
  # wording has changed between releases and no migration rewrites them.
  def pulse_schema(environment)
    runner(environment, <<~'RUBY')[/^SCHEMA=.*$/]
      connection = RailsPulse::ApplicationRecord.connection
      tables = connection.tables.grep(/\Arails_pulse_/).sort.map do |table|
        columns = connection.columns(table).map { |c| [ c.name, c.sql_type, c.null, c.default ] }.sort
        indexes = connection.indexes(table).map { |i| [ i.name, i.columns, i.unique, i.where ] }.sort_by(&:first)
        foreign_keys = connection.foreign_keys(table).map { |f| [ f.column, f.to_table ] }.sort
        [ table, columns, indexes, foreign_keys ]
      end
      puts "SCHEMA=#{tables.inspect}"
    RUBY
  end

  private

  def run(command, environment)
    out, status = Open3.capture2e(@env.merge("RAILS_ENV" => environment), *command, chdir: path)
    @log&.puts("$ #{command.drop(command.first == RbConfig.ruby ? 1 : 0).join(' ')}  [#{environment}]\n#{out}\n")
    [ out, status.success? ]
  end

  def adapter_gem
    { "sqlite3" => "sqlite3", "postgresql" => "pg", "mysql2" => "mysql2" }.fetch(db) { abort "Unknown DB #{db}; one of sqlite3, postgresql, mysql2" }
  end

  def connection_settings(name)
    settings = case db
    when "sqlite3"
      { adapter: "sqlite3", database: "storage/#{name}.sqlite3" }
    when "postgresql"
      { adapter: "postgresql", database: "#{@databases}_#{name}",
        host: ENV.fetch("POSTGRES_HOST", "localhost"), port: ENV.fetch("POSTGRES_PORT", "5432"),
        username: ENV.fetch("POSTGRES_USERNAME", "postgres"), password: ENV.fetch("POSTGRES_PASSWORD", "") }
    when "mysql2"
      { adapter: "mysql2", database: "#{@databases}_#{name}", encoding: "utf8mb4",
        host: ENV.fetch("MYSQL_HOST", "127.0.0.1"), port: ENV.fetch("MYSQL_PORT", "3306"),
        username: ENV.fetch("MYSQL_USERNAME", "root"), password: ENV.fetch("MYSQL_PASSWORD", "") }
    else
      abort "Unknown DB #{db}; one of sqlite3, postgresql, mysql2"
    end
    settings.map { |key, value| "    #{key}: #{value.to_s.inspect}" }.join("\n")
  end
end
