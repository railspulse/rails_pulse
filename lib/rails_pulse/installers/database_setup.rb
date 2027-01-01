# frozen_string_literal: true

module RailsPulse
  module Installers
    # Which database holds Rails Pulse's tables in this app and how Rails
    # migrates it. Read from config.connects_to and the connection the models
    # use, so the generators, rails_pulse:status and the messages they print
    # all describe the database Rails Pulse actually reads and writes.
    class DatabaseSetup
      # The name the install instructions give a separate database
      CONVENTIONAL_NAME = "rails_pulse"
      INSTALL_MIGRATION = "*_install_rails_pulse_tables.rb"

      def initialize(root: Rails.root)
        @root = Pathname(root)
      end

      # config.connects_to alone does not make the database separate: an app
      # with a read replica points it at its own primary database.
      def separate?
        RailsPulse.connects_to.present? && name != ActiveRecord::Base.connection_db_config.name
      end

      def db_config
        RailsPulse::ApplicationRecord.connection_db_config
      end

      def name
        db_config.name
      end

      # Folder, relative to the app, whose migrations Rails runs against the
      # database the models use.
      def migrations_dir
        return "db/migrate" unless separate?

        path = Array(db_config.migrations_paths).compact_blank.first
        return "db/migrate" unless path

        path = Pathname(path)
        path.absolute? ? path.relative_path_from(Rails.root).to_s : path.to_s
      end

      # A separate database with no migrations_paths: Rails would run the
      # app's own db/migrate against it.
      def migrations_paths_missing?
        separate? && Array(db_config.migrations_paths).compact_blank.empty?
      end

      def migrate_command
        separate? ? "rails db:migrate:#{name}" : "rails db:migrate"
      end

      # Builds a database that does not exist yet as well as migrating one that
      # does. Rails 7.2's db:prepare also runs db/seeds.rb whenever any database
      # is new, so an app adding a Rails Pulse database would be seeded again.
      def prepare_command
        Rails.gem_version >= Gem::Version.new("8.0") ? "rails db:prepare" : "rails db:create db:migrate"
      end

      # Creates the tables where none exist yet. A separate database installed
      # before 0.5.1 has no install migration: a hook on db:prepare builds it from
      # the table script. Rails 7.2 cannot use db:prepare there (schema_dump:
      # false leaves it no dump path), so the script's own task is named instead.
      def create_tables_command
        return migrate_command unless separate?
        return prepare_command if install_migration? || Rails.gem_version >= Gem::Version.new("8.0")

        "rails db:create db:schema:load_rails_pulse db:migrate"
      end

      # Builds the database and its tables where the database itself is missing.
      # On PostgreSQL and MySQL db:migrate alone does not create the app's own.
      def create_database_command
        separate? ? create_tables_command : prepare_command
      end

      # Whether db/rails_pulse_schema.rb is the table script an earlier version
      # copied into the app. Rails writes a separate database's dump to the same
      # path, so the content decides.
      def table_script?
        path = @root.join("db/rails_pulse_schema.rb")
        path.exist? && path.read.include?("RailsPulse::Schema")
      end

      # While set, Rails keeps no schema dump for the database, so db:setup,
      # db:schema:load and db:test:prepare leave it without tables.
      def schema_dump_disabled?
        separate? && db_config.configuration_hash[:schema_dump] == false
      end

      # Whether Rails has written a schema dump for the models' database. A
      # table script an earlier version copied into the app sits at the same
      # path as a separate database's Ruby dump and is not one.
      def schema_dump?
        path = ActiveRecord::Tasks::DatabaseTasks.schema_dump_path(db_config)
        return false unless path && File.exist?(path)

        !File.read(path).include?("RailsPulse::Schema")
      end

      # A database the install instructions name in config/database.yml that
      # the models are not connected to, because config.connects_to is unset.
      def unconnected_config
        return if RailsPulse.connects_to.present?

        ActiveRecord::Base.configurations.configs_for(env_name: Rails.env, name: CONVENTIONAL_NAME)
      end

      def install_migration?(dir = migrations_dir)
        Dir.glob(@root.join(dir, INSTALL_MIGRATION).to_s).any?
      end
    end
  end
end
