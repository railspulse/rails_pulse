require_relative "base_methods"
require_relative "../../rails_pulse/installers/migration_files"

module RailsPulse
  module Generators
    class InstallGenerator < Rails::Generators::Base
      include Rails::Generators::Migration
      include BaseMethods

      source_root File.expand_path("templates", __dir__)

      desc "Install Rails Pulse with flexible database setup options"

      class_option :database, type: :string, default: "single",
                   desc: "Database setup: 'single' (default) or 'separate'"

      def copy_initializer
        copy_file "rails_pulse.rb", "config/initializers/rails_pulse.rb"
      end

      # The migration that creates the tables goes where this database's
      # migrations run, so Rails builds every environment from it.
      def create_install_migration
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
        if separate_database?
          display_separate_database_message
        else
          display_single_database_message
        end
      end

      private

      def separate_database?
        options[:database] == "separate"
      end

      def migration_dir
        separate_database? ? "db/rails_pulse_migrate" : "db/migrate"
      end

      def display_separate_database_message
        say <<~MESSAGE

          Rails Pulse installation complete! (Separate Database Setup)

          Next steps:
          1. Add Rails Pulse database configuration to config/database.yml:

             #{Rails.env}:
               rails_pulse:
                 <<: *default
                 database: storage/#{Rails.env}_rails_pulse.sqlite3
                 migrations_paths: db/rails_pulse_migrate

          Repeat this entry for each environment (development, test, production).

          2. Uncomment config.connects_to in config/initializers/rails_pulse.rb
             so Rails Pulse models use the rails_pulse connection. Without it
             every model keeps writing to your primary database.
          3. Run: rails db:prepare (creates the database and its tables)
          4. Restart your Rails server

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
