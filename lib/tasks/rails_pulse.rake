require "stringio"

namespace :db do
  namespace :schema do
    desc "Load Rails Pulse's table script (separate databases installed before 0.5.1)"
    task load_rails_pulse: :environment do
      schema_file = Rails.root.join("db/rails_pulse_schema.rb")

      # Only load schema if using separate database setup
      if separate_database_setup?
        if rails_pulse_install_migration?
          puts "Rails Pulse tables come from the migrations in db/rails_pulse_migrate. Run: rails db:prepare"
        elsif rails_pulse_table_script?
          # Asked before the load, because afterwards the table exists on every database.
          fresh_database = !rails_pulse_routes_table_exists?
          load_rails_pulse_schema_files(schema_file)
          # The schema file builds a fresh database complete, so the copied migrations
          # are already done there and are recorded as applied. On an existing database
          # it only creates missing tables and never alters one, so the migrations stay
          # pending and db:migrate applies them.
          if fresh_database
            record_rails_pulse_migrations_applied
          else
            puts "[RailsPulse] Existing database: pending migrations were not marked as applied"
          end
        else
          puts "Rails Pulse schema file not found. Run: rails generate rails_pulse:install --database=separate"
        end
      else
        puts "Single database setup detected. Rails Pulse tables managed via regular migrations."
      end
    end

    # No desc: a step of db:prepare, not a command to run by hand.
    task load_rails_pulse_into_empty_databases: :environment do
      load_schema_into_empty_rails_pulse_databases if rails_pulse_table_script_builds_database?
    end

    # No desc: a step of db:prepare, not a command to run by hand.
    task keep_rails_pulse_data: :environment do
      mark_built_rails_pulse_databases_initialized
    end
  end

  # Hook into common database tasks only for a separate database that has no
  # install migration, where the table script is all that can build it. An app
  # with the migration is left to Rails.
  #
  # db:prepare needs two steps. Rails' own action migrates every database and runs
  # before any action added here, and db/rails_pulse_migrate cannot build an empty
  # database: those migrations alter tables only the schema file creates. So empty
  # databases are built in a prerequisite, which runs before all actions. The action
  # below then covers an existing database, creating any table it is missing.
  #
  # keep_rails_pulse_data runs for every separate database, whatever built it.
  task prepare: [ :environment, "schema:load_rails_pulse_into_empty_databases", "schema:keep_rails_pulse_data" ] do
    if rails_pulse_table_script_builds_database? && !@rails_pulse_database_built
      Rake::Task["db:schema:load_rails_pulse"].invoke
    end
  end

  task setup: :environment do
    Rake::Task["db:schema:load_rails_pulse"].invoke if rails_pulse_table_script_builds_database?
  end
end

# Hook into test database preparation so the separate Rails Pulse DB is populated
# for test runs, not just for development/production db:prepare.
# The task may be namespaced as "app:db:schema:load_rails_pulse" in engine context
# vs "db:schema:load_rails_pulse" in a host app — try both.
#
# This fires on every single `rails test` process (once per appraisal/test_matrix
# combination, again for the migration regression process), and after the first
# run it only ever reports "tables already exist" — so its output is muted here.
# The task itself stays fully verbose when invoked directly (installs, upgrades,
# and test/lib/tasks/rails_pulse_test.rb assert on that direct-invocation output).
Rake::Task["db:test:prepare"].enhance do
  if rails_pulse_table_script_builds_database?
    task_name = %w[db:schema:load_rails_pulse app:db:schema:load_rails_pulse]
      .find { |name| Rake::Task.task_defined?(name) }
    if task_name
      Rake::Task[task_name].reenable
      original_stdout = $stdout
      $stdout = StringIO.new
      begin
        Rake::Task[task_name].invoke
      ensure
        $stdout = original_stdout
      end
    end
  end
end if Rake::Task.task_defined?("db:test:prepare")

# Helper function to detect database setup type
def separate_database_setup?
  # A .keep file alone (created by install_generator for all modes) does not
  # indicate separate-DB. Require actual migration files or a database.yml entry.
  migrate_dir = Rails.root.join("db/rails_pulse_migrate")
  has_migration_files = migrate_dir.exist? && Dir.glob("#{migrate_dir}/*.rb").any?
  has_db_config = Rails.application.config.database_configuration.dig(Rails.env, "rails_pulse").present?
  has_migration_files || has_db_config
end

# Whether the app has the migration that creates Rails Pulse's tables in a
# separate database.
def rails_pulse_install_migration?
  Dir.glob("#{Rails.root.join("db/rails_pulse_migrate")}/*_install_rails_pulse_tables.rb").any?
end

# Whether db/rails_pulse_schema.rb is Rails Pulse's table script. Rails writes a
# separate database's schema dump to the same path, and loading that here would
# create the tables in whichever database is connected.
def rails_pulse_table_script?
  schema_file = Rails.root.join("db/rails_pulse_schema.rb")
  schema_file.exist? && schema_file.read.include?("RailsPulse::Schema")
end

def rails_pulse_table_script_builds_database?
  separate_database_setup? && !rails_pulse_install_migration? && rails_pulse_table_script?
end

# Load the app's schema files on the current Rails Pulse connection.
def load_rails_pulse_schema_files(schema_file)
  load schema_file
  puts "Rails Pulse schema loaded successfully"
  # Present only when the app ran rails_pulse:install_cloud.
  cloud_schema_file = Rails.root.join("db/rails_pulse_cloud_schema.rb")
  if cloud_schema_file.exist?
    load cloud_schema_file
    puts "Rails Pulse Cloud schema loaded successfully"
  end
end

# Build the Rails Pulse database from the schema file, and record its migrations as
# applied, in every environment db:prepare is about to migrate where it is empty.
# Creates a database that does not exist yet. Sets @rails_pulse_database_built when
# the current environment's database was one of them.
def load_schema_into_empty_rails_pulse_databases
  schema_file = Rails.root.join("db/rails_pulse_schema.rb")
  return unless schema_file.exist?

  current_config = RailsPulse::ApplicationRecord.connection_db_config
  # Without config.connects_to the models use the app's own database. Recording
  # versions there would make Rails take it for initialized and skip its schema.
  return if current_config.name == ActiveRecord::Base.connection_db_config.name

  rails_pulse_environments_to_prepare.each do |environment|
    db_config = ActiveRecord::Base.configurations.configs_for(env_name: environment, name: current_config.name)
    next unless db_config

    # Rails builds the database itself when it has a dump to load. A Ruby dump
    # goes to the table script's own path, so that file is only a dump once
    # Rails has written over it.
    dump = ActiveRecord::Tasks::DatabaseTasks.schema_dump_path(db_config)
    next if dump && File.exist?(dump) && !(File.identical?(dump, schema_file) && rails_pulse_table_script?)

    with_rails_pulse_connected_to(db_config) do
      next if rails_pulse_database_built?(db_config)

      load_rails_pulse_schema_files(schema_file)
      record_rails_pulse_migrations_applied
      @rails_pulse_database_built = true if db_config == current_config
    end
  end
end

# db:prepare takes a database with no schema_migrations table for a new one and
# loads the schema dump into it, which replaces every table. A separate Rails
# Pulse database built from the table script by a version before 0.4 is in that
# state while holding data: nothing was ever recorded in it. Giving it the empty
# table makes Rails migrate it instead, and every migration is a no-op on
# tables that already have its change.
#
# That covers the database the models use and one named rails_pulse that they
# do not: following the separate-database instructions before 0.4.0 left the
# second one built and unused, and Rails prepares it all the same.
def mark_built_rails_pulse_databases_initialized
  names = [ RailsPulse::Installers::DatabaseSetup::CONVENTIONAL_NAME ]
  names << RailsPulse::ApplicationRecord.connection_db_config.name if RailsPulse.connects_to.present?

  rails_pulse_environments_to_prepare.product(names.uniq).each do |environment, name|
    db_config = ActiveRecord::Base.configurations.configs_for(env_name: environment, name: name)
    next unless db_config

    with_rails_pulse_connected_to(db_config) do
      pool = RailsPulse::ApplicationRecord.connection_pool
      next unless rails_pulse_routes_table_exists? && !pool.schema_migration.table_exists?

      pool.schema_migration.create_table
      puts "[RailsPulse] #{db_config.name} (#{environment}) holds Rails Pulse tables no migration was ever recorded for; " \
           "it will be migrated, not rebuilt from the schema dump"
    rescue ActiveRecord::NoDatabaseError
      next
    end
  end
end

# The environments db:prepare covers: the current one, plus test when run in
# development. Same conditions as DatabaseTasks#each_current_environment, which is private.
def rails_pulse_environments_to_prepare
  environment = ActiveRecord::Tasks::DatabaseTasks.env.to_s
  with_test = environment == "development" && !ENV["SKIP_TEST_DATABASE"] && !ENV["DATABASE_URL"]
  with_test ? [ environment, "test" ] : [ environment ]
end

# The schema files and the helpers here all go through RailsPulse::ApplicationRecord,
# so reaching another environment's database means pointing that class at it.
def with_rails_pulse_connected_to(db_config)
  original_config = RailsPulse::ApplicationRecord.connection_db_config
  RailsPulse::ApplicationRecord.establish_connection(db_config)
  yield
ensure
  RailsPulse::ApplicationRecord.establish_connection(original_config)
end

# Whether the connected Rails Pulse database has its tables, creating the database
# first when the server does not have it.
def rails_pulse_database_built?(db_config)
  rails_pulse_routes_table_exists?
rescue ActiveRecord::NoDatabaseError
  # DatabaseTasks.create leaves ActiveRecord::Base connected to the new database.
  primary_config = ActiveRecord::Base.connection_db_config
  begin
    ActiveRecord::Tasks::DatabaseTasks.create(db_config)
  ensure
    ActiveRecord::Base.establish_connection(primary_config)
  end
  rails_pulse_routes_table_exists?
end

# Whether the Rails Pulse database already holds the routes table, which every
# install has and a database nothing has been loaded into does not.
def rails_pulse_routes_table_exists?
  return false unless defined?(RailsPulse::ApplicationRecord)

  RailsPulse::ApplicationRecord.connection.table_exists?(:rails_pulse_routes)
end

# Insert the version of every migration file in db/rails_pulse_migrate/ into
# schema_migrations so Rails does not report it as pending. Only correct straight
# after the schema file has built a fresh database, which then has every table
# and column those migrations would add.
def record_rails_pulse_migrations_applied
  return unless defined?(RailsPulse::ApplicationRecord)

  migrations_path = Rails.root.join("db/rails_pulse_migrate")
  return unless migrations_path.exist?

  connection = RailsPulse::ApplicationRecord.connection

  # Create schema_migrations if this is a brand-new database that has not yet
  # had any migrations run against it (e.g. just after db:create).
  unless connection.table_exists?(:schema_migrations)
    connection.create_table :schema_migrations, id: false do |t|
      t.string :version, null: false
    end
    connection.add_index :schema_migrations, :version,
      unique: true, name: "unique_schema_migrations"
  end

  Dir.glob("#{migrations_path}/*.rb").sort.each do |file|
    version = File.basename(file, ".rb").split("_").first

    next if connection.select_values(
      "SELECT version FROM schema_migrations WHERE version = #{connection.quote(version)}"
    ).any?

    connection.execute(
      "INSERT INTO schema_migrations (version) VALUES (#{connection.quote(version)})"
    )
    puts "[RailsPulse] Marked migration #{version} as applied (schema already up to date)"
  end
rescue => e
  # Not `warn`: an app run with -W0 would lose the only sign that recording failed.
  $stderr.puts "[RailsPulse] Could not mark migrations as applied: #{e.message}"
end

namespace :rails_pulse do
  desc "Backfill summary data from existing requests and operations"
  task backfill_summaries: :environment do
    # Day boundaries in the zone SummaryJob cuts them in.
    RailsPulse.with_time_zone do
      puts "Starting Rails Pulse summary backfill..."

      # Find earliest data
      earliest_request = RailsPulse::Request.minimum(:occurred_at)
      earliest_operation = RailsPulse::Operation.minimum(:occurred_at)

      historical_start_time = if earliest_request && earliest_operation
        [ earliest_request, earliest_operation ].min.beginning_of_day
      elsif earliest_request
        earliest_request.beginning_of_day
      elsif earliest_operation
        earliest_operation.beginning_of_day
      else
        puts "No Rails Pulse data found - skipping summary generation"
        next
      end

      historical_end_time = Time.current

      # Generate hourly and daily summaries from beginning of data
      puts "\nCreating hourly and daily summaries from #{historical_start_time.strftime('%B %d, %Y')} to #{historical_end_time.strftime('%B %d, %Y')}"
      RailsPulse::BackfillSummariesJob.perform_now(historical_start_time, historical_end_time, [ "hour", "day" ])

      puts "\nSummary backfill completed!"
      puts "Total summaries: #{RailsPulse::Summary.count}"
      puts "\nTo keep summaries up to date, schedule RailsPulse::SummaryJob to run hourly"
    end
  end

  desc "Record a deployment event. Usage: rake rails_pulse:record_deployment[revision]"
  task :record_deployment, [ :revision ] => :environment do |_t, args|
    revision = args[:revision]
    abort "ERROR: revision is required. Usage: rake rails_pulse:record_deployment[abc1234]" if revision.blank?

    attributes = { revision: revision, started_at: Time.current }
    metadata = deployment_metadata_from_env
    attributes[:metadata] = metadata if metadata

    deployment = RailsPulse::Deployment.create!(attributes)
    puts "[RailsPulse] Deployment recorded: #{deployment.revision} at #{deployment.started_at}"
  rescue ActiveRecord::RecordInvalid => e
    abort "ERROR: #{e.message}"
  end

  desc "Mark the latest deployment for a revision as finished. Usage: rake rails_pulse:finish_deployment[revision]"
  task :finish_deployment, [ :revision ] => :environment do |_t, args|
    revision = args[:revision]
    abort "ERROR: revision is required. Usage: rake rails_pulse:finish_deployment[abc1234]" if revision.blank?

    deployment = RailsPulse::Deployment.latest_for_revision(revision)
    abort "ERROR: no deployment recorded for revision #{revision}" unless deployment

    deployment.update!(finished_at: Time.current)
    puts "[RailsPulse] Deployment finished: #{deployment.revision} at #{deployment.finished_at} (#{deployment.duration.round}s)"
  rescue ActiveRecord::RecordInvalid => e
    abort "ERROR: #{e.message}"
  end
end

# Optional metadata for rails_pulse:record_deployment, as a JSON object:
#   RAILS_PULSE_DEPLOYMENT_METADATA='{"environment":"production"}'
# Rake splits task arguments on commas, so JSON cannot be passed positionally.
def deployment_metadata_from_env
  raw = ENV["RAILS_PULSE_DEPLOYMENT_METADATA"]
  return nil if raw.blank?

  parsed = JSON.parse(raw)
  abort "ERROR: RAILS_PULSE_DEPLOYMENT_METADATA must be a JSON object" unless parsed.is_a?(Hash)
  parsed.to_json
rescue JSON::ParserError => e
  abort "ERROR: RAILS_PULSE_DEPLOYMENT_METADATA is not valid JSON: #{e.message}"
end
