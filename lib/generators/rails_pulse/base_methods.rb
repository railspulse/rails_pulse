# frozen_string_literal: true

module RailsPulse
  module Generators
    module BaseMethods
      # Every table db/rails_pulse_schema.rb creates
      RAILS_PULSE_TABLES = %w[
        rails_pulse_routes
        rails_pulse_queries
        rails_pulse_requests
        rails_pulse_operations
        rails_pulse_jobs
        rails_pulse_job_runs
        rails_pulse_summaries
        rails_pulse_deployments
        rails_pulse_exception_groups
        rails_pulse_exception_occurrences
        rails_pulse_events
        rails_pulse_rollups
      ].freeze

      # Generate next migration number for timestamped migrations
      # Used by all three generators (install, upgrade, convert)
      # This method is called by Rails generators, so it needs to be defined
      # on the class that includes this module
      module ClassMethods
        def next_migration_number(path)
          next_number = current_migration_number(path) + 1
          ActiveRecord::Migration.next_migration_number(next_number)
        end
      end

      def self.included(base)
        base.extend(ClassMethods)
      end

      private

      # Check if Rails Pulse tables exist in database
      # Returns false if database connection unavailable or tables missing
      def rails_pulse_tables_exist?
        return false unless defined?(ActiveRecord::Base)

        connection = ActiveRecord::Base.connection
        RAILS_PULSE_TABLES.all? { |table| connection.table_exists?(table) }
      rescue ActiveRecord::ConnectionNotEstablished, StandardError
        false
      end

      # True when config/database.yml names a rails_pulse database in any
      # environment.
      def has_separate_database_config?
        config_path = File.join(root_path, "config/database.yml")
        return false unless File.exist?(config_path)

        require "yaml"
        require "erb"
        # Process ERB before YAML parsing — database.yml files commonly use ERB
        # for environment-specific values. YAML.safe_load alone raises SyntaxError
        # on ERB tags.
        yaml_content = ERB.new(File.read(config_path)).result
        db_config = YAML.safe_load(yaml_content, aliases: true)
        db_config.values.any? { |env| env.is_a?(Hash) && env.key?("rails_pulse") }
      rescue
        false
      end

      # Get root path (destination_root in tests, Rails.root in production)
      def root_path
        respond_to?(:destination_root) ? destination_root : Rails.root
      end

      # Path to gem's incremental migrations directory
      def gem_migrations_path
        File.expand_path("../../../db/rails_pulse_migrate", __dir__)
      end

      # One of the gem's table scripts (db/rails_pulse_schema.rb,
      # db/rails_pulse_cloud_schema.rb)
      def gem_table_script_path(script)
        File.expand_path("../../../db/#{script}", __dir__)
      end

      # The statements inside a table script's lambda, indented to sit in a
      # migration's `up` and reporting through the migration's `say`. Install
      # migrations carry the tables themselves, so the app needs no file of
      # ours beside its migrations.
      def table_definitions(script, constant)
        source = File.read(gem_table_script_path(script))
        opening = "#{constant} = lambda do |connection|\n"
        closing = "end unless defined?(#{constant})"
        start = source.index(opening)
        finish = source.index(closing)
        raise "#{script} does not define #{constant} as expected" unless start && finish

        source[(start + opening.length)...finish]
          .gsub(%(puts "[#{constant}] ), 'say "')
          .gsub(/^(?=.)/, "  ").chomp
      end

      # An install migration already in the app, in either migrations folder
      def install_migration_exists?(directory, name = "install_rails_pulse_tables")
        Dir.glob(File.join(root_path, directory, "*_#{name}.rb")).any?
      end

      # A table script copied into the app by an earlier version. On a
      # separate database Rails writes its own schema dump to the same path,
      # so the file's content decides which one it is.
      def legacy_table_script?
        path = File.join(root_path, "db/rails_pulse_schema.rb")
        File.exist?(path) && File.read(path).include?("RailsPulse::Schema")
      end
    end
  end
end
