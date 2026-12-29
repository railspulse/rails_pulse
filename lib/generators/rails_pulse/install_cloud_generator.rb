require_relative "base_methods"
require_relative "../../rails_pulse/installers/database_setup"

module RailsPulse
  module Generators
    # Adds the tables Rails Pulse Cloud's sync needs to an existing Rails
    # Pulse install. Kept out of rails_pulse:install so an app that never
    # uses Cloud never has them: like the main install, it writes one
    # migration that creates them.
    class InstallCloudGenerator < Rails::Generators::Base
      include Rails::Generators::Migration
      include BaseMethods

      source_root File.expand_path("templates", __dir__)

      desc "Install the Rails Pulse Cloud tables into an existing Rails Pulse setup"

      class_option :database, type: :string, default: "detect",
                   desc: "Database setup: 'single', 'separate', or 'detect' (default)"

      # An app installed before 0.5.1 has no install migration and builds new
      # databases from a table script until it has been upgraded. That path
      # knows nothing of a migration added here, so the Cloud tables would be
      # missing from every database built afterwards.
      def check_rails_pulse_installed
        return if install_migration_exists?("db/migrate") || install_migration_exists?("db/rails_pulse_migrate")

        if legacy_table_script? || rails_pulse_tables_exist?
          say "This app was installed by an earlier version of Rails Pulse.", :red
          say "Run 'rails generate rails_pulse:upgrade' and migrate first, then run this generator again.", :red
        else
          say "Rails Pulse not detected. Run 'rails generate rails_pulse:install' first.", :red
        end
        exit 1
      end

      def check_not_already_installed
        return unless install_migration_exists?(migration_dir, "install_rails_pulse_cloud_tables")

        @already_installed = true
        say "The Rails Pulse Cloud install migration is already in #{migration_dir}. Run: #{migrate_command}", :yellow
      end

      # The migration goes where Rails Pulse's own migrations run: on a
      # separate database that is db/rails_pulse_migrate.
      def copy_migration
        return if @already_installed

        migration_template(
          "migrations/install_rails_pulse_cloud_tables.rb",
          "#{migration_dir}/install_rails_pulse_cloud_tables.rb"
        )
      end

      def display_post_install_message
        return if @already_installed

        say <<~MESSAGE

          Rails Pulse Cloud tables ready to install (#{separate_database? ? 'separate' : 'single'} database setup).

          Next steps:
          1. Run: #{migrate_command}
          2. Set these in config/initializers/rails_pulse.rb (create the key under
             Profile → API keys in Rails Pulse Cloud; application is your app's slug):

               config.cloud.api_key = ENV["RAILS_PULSE_CLOUD_API_KEY"]
               config.cloud.application = "your-app"

          3. Schedule both jobs, for example in config/recurring.yml. Nothing reaches
             Rails Pulse Cloud until they run: RailsPulse::SummaryJob starts the hourly
             sync, and RailsPulse::CloudHealthJob sends the health update every minute.

               rails_pulse_summary:
                 class: RailsPulse::SummaryJob
                 schedule: "5 * * * *"
               rails_pulse_cloud_health:
                 class: RailsPulse::CloudHealthJob
                 schedule: every minute

          4. Check what will be sent: rails rails_pulse:cloud:preview
          5. Restart your Rails server and workers

        MESSAGE
      end

      private

      def rails_pulse_tables_exist?
        RailsPulse::ApplicationRecord.connection.table_exists?(:rails_pulse_routes)
      rescue StandardError
        false
      end

      def setup
        @setup ||= RailsPulse::Installers::DatabaseSetup.new(root: root_path)
      end

      def separate_database?
        return options[:database] == "separate" unless options[:database] == "detect"

        setup.separate?
      end

      def migration_dir
        return "db/migrate" unless separate_database?

        setup.separate? ? setup.migrations_dir : "db/rails_pulse_migrate"
      end

      def migrate_command
        return "rails db:migrate" unless separate_database?

        setup.separate? ? setup.migrate_command : "rails db:migrate:rails_pulse"
      end
    end
  end
end
