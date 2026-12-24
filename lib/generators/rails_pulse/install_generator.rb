require_relative "base_methods"
require_relative "../../rails_pulse/installers/migration_files"
require_relative "../../rails_pulse/installers/database_setup"

module RailsPulse
  module Generators
    class InstallGenerator < Rails::Generators::Base
      include Rails::Generators::Migration
      include BaseMethods

      source_root File.expand_path("templates", __dir__)

      desc "Install Rails Pulse with flexible database setup options"

      class_option :database, type: :string, default: "single",
                   desc: "Database setup: 'single' (default) or 'separate'"

      # An app that already has Rails Pulse is left alone: a second install
      # migration would sit beside the first, and in the other migrations
      # folder Rails would never tell the two apart.
      def stop_if_already_installed
        existing = %w[db/migrate db/rails_pulse_migrate].find { |directory| install_migration_exists?(directory) }
        existing ||= "db" if legacy_table_script?
        return unless existing

        say "Rails Pulse is already installed in this app (its install files are in #{existing}).", :yellow
        say "To bring it up to date after a gem update, run: rails generate rails_pulse:upgrade", :yellow
        @already_installed = true
      end

      def copy_initializer
        return if @already_installed

        copy_file "rails_pulse.rb", "config/initializers/rails_pulse.rb"
      end

      # Without connects_to the models read and write the primary database and
      # the tables built in the separate one are never used.
      def connect_to_separate_database
        return if @already_installed || !separate_database?

        gsub_file "config/initializers/rails_pulse.rb", OPTION_1_COMMENTED, OPTION_1
      end

      # The migration that creates the tables goes where this database's
      # migrations run, so Rails builds every environment from it.
      def create_install_migration
        return if @already_installed

        say "Setting up #{separate_database? ? 'separate' : 'single'} database configuration...", :green

        # The tables are created as this version defines them, so every
        # incremental migration shipped so far is already applied.
        @included_migrations = RailsPulse::Installers::MigrationFiles.names(gem_migrations_path)

        migration_template(
          "migrations/install_rails_pulse_tables.rb",
          "#{migration_dir}/install_rails_pulse_tables.rb"
        )
      end

      def display_post_install_message
        return if @already_installed

        if separate_database?
          display_separate_database_message
        else
          display_single_database_message
        end
      end

      private

      OPTION_1 = <<~RUBY.gsub(/^(?=.)/, "  ")
        config.connects_to = {
          database: { writing: :rails_pulse, reading: :rails_pulse }
        }
      RUBY
      OPTION_1_COMMENTED = OPTION_1.gsub(/^  /, "  # ")

      def separate_database?
        options[:database] == "separate"
      end

      def migration_dir
        separate_database? ? "db/rails_pulse_migrate" : "db/migrate"
      end

      # The entry to add to config/database.yml, modelled on the app's own
      # database so it can be pasted as it is.
      def database_yml_example
        primary = ActiveRecord::Base.connection_db_config
        sqlite = primary.adapter.to_s.include?("sqlite")
        own = sqlite ? "storage/#{Rails.env}.sqlite3" : primary.database.to_s
        pulse = sqlite ? "storage/#{Rails.env}_rails_pulse.sqlite3" : "#{primary.database}_rails_pulse"
        [ own, pulse ]
      rescue StandardError
        [ "storage/#{Rails.env}.sqlite3", "storage/#{Rails.env}_rails_pulse.sqlite3" ]
      end

      def display_separate_database_message
        own, pulse = database_yml_example
        prepare = RailsPulse::Installers::DatabaseSetup.new.prepare_command
        say <<~MESSAGE

          Rails Pulse installation complete! (Separate Database Setup)

          Next steps:
          1. Add a rails_pulse database beside your app's own in config/database.yml.
             With more than one database, each sits under the environment by name,
             and Rails calls your app's own "primary":

             #{Rails.env}:
               primary:
                 <<: *default
                 database: #{own}
               rails_pulse:
                 <<: *default
                 database: #{pulse}
                 migrations_paths: db/rails_pulse_migrate

             Do the same for every environment (development, test, production).

          2. Run: #{prepare} (creates the database and its tables)
          3. Restart your Rails server

          config/initializers/rails_pulse.rb now sets config.connects_to, which points
          Rails Pulse at that database. Until step 1 is done Rails stops at boot with
          "The `rails_pulse` database is not configured".

          Rails keeps this database's schema dump in db/rails_pulse_schema.rb
          (db/rails_pulse_structure.sql with the SQL format); commit it.
          After a gem update, rails generate rails_pulse:upgrade copies new
          migrations to db/rails_pulse_migrate/

        MESSAGE
      end

      def display_single_database_message
        say <<~MESSAGE

          Rails Pulse installation complete! (Single Database Setup)

          Next steps:
          1. Run: rails db:migrate (creates Rails Pulse tables in your main database)
          2. Restart your Rails server

          After a gem update, rails generate rails_pulse:upgrade copies new
          migrations to db/migrate/

        MESSAGE
      end
    end
  end
end
