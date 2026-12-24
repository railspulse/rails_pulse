require_relative "base_methods"

module RailsPulse
  module Generators
    # Writes the install migration into db/migrate for an app that has Rails
    # Pulse's files but never got its tables in the main database.
    class ConvertToMigrationsGenerator < Rails::Generators::Base
      include Rails::Generators::Migration
      include BaseMethods

      source_root File.expand_path("templates", __dir__)

      desc "Add the migration that creates Rails Pulse's tables in the main database"

      def check_current_state
        if rails_pulse_tables_exist?
          say "Rails Pulse tables already exist. No conversion needed.", :yellow
          say "Use 'rails generate rails_pulse:upgrade' to update existing installation.", :blue
          exit 0
        end

        if install_migration_exists?("db/migrate")
          say "db/migrate already has the Rails Pulse install migration. Run: rails db:migrate", :yellow
          exit 0
        end
      end

      def create_conversion_migration
        say "Writing the Rails Pulse install migration...", :green

        migration_template(
          "migrations/install_rails_pulse_tables.rb",
          "db/migrate/install_rails_pulse_tables.rb"
        )
      end

      # The migration carries the tables, so nothing reads a table script an
      # earlier version copied into the app.
      def remove_table_script
        remove_file "db/rails_pulse_schema.rb" if legacy_table_script?
      end

      def display_completion_message
        say <<~MESSAGE

          Conversion complete!

          Next steps:
          1. Run: rails db:migrate
          2. Restart your Rails server

          Future Rails Pulse updates will come as regular migrations in db/migrate/

        MESSAGE
      end
    end
  end
end
