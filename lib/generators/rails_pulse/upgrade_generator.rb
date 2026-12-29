require_relative "base_methods"
require_relative "schema_parser"
require_relative "../../rails_pulse/installers/config_updater"
require_relative "../../rails_pulse/installers/migration_files"
require_relative "../../rails_pulse/installers/database_setup"

module RailsPulse
  module Generators
    class UpgradeGenerator < Rails::Generators::Base
      include Rails::Generators::Migration
      include BaseMethods

      source_root File.expand_path("templates", __dir__)

      desc "Upgrade Rails Pulse database schema to the latest version"

      class_option :database, type: :string, default: "detect",
                   desc: "Database setup: 'single', 'separate', or 'detect' (default)"

      def check_current_installation
        @setup = RailsPulse::Installers::DatabaseSetup.new(root: root_path)
        @database_type = detect_database_setup

        case @database_type
        when :single
          say "Detected database setup: single", :green
          note_unconnected_database
          adopt_install_migration("db/migrate")
          upgrade_installation(migration_dir: "db/migrate", migrate_command: "rails db:migrate")
        when :separate
          say "Detected database setup: separate", :green
          adopt_install_migration(separate_migration_dir)
          remove_schema_dump_false
          upgrade_installation(migration_dir: separate_migration_dir, migrate_command: separate_migrate_command)
        when :schema_only
          offer_conversion_to_migrations
        when :not_migrated
          say "Rails Pulse is installed but its tables have not been created yet. Run: #{@setup.create_tables_command}", :yellow
          say "Then run this generator again to finish the upgrade.", :yellow unless install_migration_exists?(@setup.migrations_dir)
        when :unconnected
          say_database_not_connected
          exit 1
        when :migrations_paths_missing
          say "The #{@setup.name} entry in config/database.yml has no migrations_paths, so Rails would run", :red
          say "your app's own migrations against the Rails Pulse database. Add this line to the entry", :red
          say "in every environment, then run this generator again:", :red
          say "    migrations_paths: #{SEPARATE_MIGRATION_DIR}", :red
          exit 1
        when :not_installed
          say "Rails Pulse not detected. Run 'rails generate rails_pulse:install' first.", :red
          exit 1
        end
      end

      private

      # --database forces the answer; otherwise it is whatever the models are
      # connected to. A forced "separate" on an app whose models use the
      # primary database follows the install instructions' names.
      def detect_database_setup
        forced = options[:database]
        @is_separate_db = forced == "detect" ? @setup.separate? : forced == "separate"
        return forced.to_sym unless forced == "detect"
        return :migrations_paths_missing if @setup.migrations_paths_missing?
        return (@is_separate_db ? :separate : :single) if rails_pulse_tables_exist?

        if @is_separate_db
          install_migration_exists?(separate_migration_dir) || legacy_table_script? ? :not_migrated : :not_installed
        elsif @setup.unconnected_config
          :unconnected
        elsif install_migration_exists?("db/migrate")
          :not_migrated
        elsif legacy_table_script?
          :schema_only
        else
          :not_installed
        end
      end

      def separate_migration_dir
        @setup.separate? ? @setup.migrations_dir : SEPARATE_MIGRATION_DIR
      end

      def separate_migrate_command
        @setup.separate? ? @setup.migrate_command : "rails db:migrate:#{RailsPulse::Installers::DatabaseSetup::CONVENTIONAL_NAME}"
      end

      # config/database.yml has a rails_pulse database and nothing is in the
      # primary, which is where the models look while connects_to is unset.
      def say_database_not_connected
        say "config/database.yml has a rails_pulse database, but config.connects_to is not set,", :red
        say "so Rails Pulse is using your primary database and finds no tables there.", :red
        say "\nIn config/initializers/rails_pulse.rb, set:", :red
        say "    config.connects_to = { database: { writing: :rails_pulse, reading: :rails_pulse } }", :red
        say "then run this generator again. To keep Rails Pulse in the primary database instead,", :red
        say "remove the rails_pulse entry from config/database.yml.", :red
      end

      def note_unconnected_database
        return unless options[:database] == "detect" && @setup.unconnected_config

        say "\nNote: config/database.yml has a rails_pulse database, but config.connects_to is not set,", :yellow
        say "so Rails Pulse uses your primary database, where its tables are. This upgrade works on", :yellow
        say "the primary database. Remove the unused entry, or set config.connects_to to move to it.", :yellow
      end

      # Tables every version has created. An app upgrading from an old version
      # lacks the newer ones until its migrations run, and is still installed.
      INSTALLED_TABLES = %w[rails_pulse_routes rails_pulse_requests].freeze

      def rails_pulse_tables_exist?
        return false unless defined?(ActiveRecord::Base)

        connection = if @is_separate_db && defined?(RailsPulse::ApplicationRecord)
          RailsPulse::ApplicationRecord.connection
        else
          ActiveRecord::Base.connection
        end

        INSTALLED_TABLES.all? { |table| connection.table_exists?(table) }
      rescue
        false
      end

      # Notices printed when a feature's migration is newly copied into the host app.
      # Key is a substring of the migration filename (without timestamp).
      FEATURE_NOTICES = {
        "create_rails_pulse_exceptions" => <<~NOTICE.rstrip
          Exception tracking (opt-in)

          This upgrade adds exception tables. Capture stays off for existing
          installs until you opt in. After migrating, set the following in
          config/initializers/rails_pulse.rb (the upgrade generator inserts
          it as false — review with git diff) and restart:

            config.track_exceptions = true

          New installs enable this in the generated initializer. Messages and
          request params are both redacted using Rails filter_parameters; set
          config.exception_message_filter for anything app-specific.

          Two new tables will be created:
            - rails_pulse_exception_groups
            - rails_pulse_exception_occurrences
        NOTICE
      }.freeze

      # Shared upgrade logic for both single and separate database setups
      def upgrade_installation(migration_dir:, migrate_command:)
        inline_install_migrations([ "db/migrate", SEPARATE_MIGRATION_DIR, migration_dir ].uniq)
        move_install_migration_first(migration_dir)
        sync_initializer

        new_migrations = RailsPulse::Installers::MigrationFiles.missing(
          gem_dir: gem_migrations_path, host_dirs: [ File.join(root_path, migration_dir) ]
        )

        if new_migrations.any?
          say "Found #{new_migrations.size} new migration(s) to copy:", :blue
          new_migrations.each do |migration|
            say "  - #{name_without_timestamp(migration)}", :blue
            copy_gem_migration_to(migration, migration_dir)
          end

          say "\nMigrations copied successfully!", :green
          announce_new_features(new_migrations)
          # An app can lack a migration's file and still have its change: its
          # tables may have been created after that migration was written.
          changes_routes = requires_route_backfill?(new_migrations) && !route_identity_migrated?
          say_route_backfill_warning if changes_routes
          say_next_steps(migrate_command, include_route_backfill: changes_routes || route_backfill_outstanding?)
        else
          upgrade_with_missing_columns(migration_dir: migration_dir, migrate_command: migrate_command)
        end
      end

      SEPARATE_MIGRATION_DIR = "db/rails_pulse_migrate"

      # An app whose tables were built from a table script, by a rake hook, has
      # no install migration: every separate database installed before 0.5.1 is
      # one. Give it one, so Rails can build a new environment's database from
      # the migrations or from its own schema dump. It sorts before every Rails
      # Pulse migration already there, because those alter the tables it
      # creates, and it does nothing on a database that already has the tables.
      # Its down refuses to run: the tables hold data from before it existed.
      def adopt_install_migration(directory)
        return if install_migration_exists?(directory)

        @tables_predate_migration = true

        earliest = earliest_rails_pulse_migration(directory)
        if earliest
          template "migrations/install_rails_pulse_tables.rb",
                   File.join(directory, "#{free_version_before(directory, earliest)}_install_rails_pulse_tables.rb")
        else
          migration_template "migrations/install_rails_pulse_tables.rb",
                             File.join(directory, "install_rails_pulse_tables.rb")
        end
        @tables_predate_migration = false

        say "\nAdded the Rails Pulse install migration. Rails can now build a new database's Rails Pulse", :blue
        say "tables from the migrations; on a database that already has the tables it does nothing.", :blue
      end

      # Upgrade generators before 0.5.1 copied migrations under the gem's own
      # timestamps, which can be older than the app's install migration. A
      # database built from the migrations alone then runs them first, against
      # tables that do not exist yet. Renumbering the install migration ahead
      # of them fixes the order; existing databases run it once more under the
      # new version, where it does nothing.
      def move_install_migration_first(directory)
        install = Dir.glob(File.join(root_path, directory, "*_install_rails_pulse_tables.rb")).min
        earliest = earliest_rails_pulse_migration(directory)
        return unless install && earliest && File.basename(install).to_i > earliest

        moved = File.join(File.dirname(install), "#{free_version_before(directory, earliest)}_install_rails_pulse_tables.rb")
        File.rename(install, moved) unless options[:pretend]
        say_status :rename, "#{File.join(directory, File.basename(install))} -> #{File.basename(moved)}"
        say "\nMoved the Rails Pulse install migration ahead of the migrations that change its tables, so a", :blue
        say "database built from the migrations alone runs them in order. Existing databases run it once", :blue
        say "more on the next migrate, where it does nothing.", :blue
      end

      # Version of the first migration in the folder that changes Rails Pulse's
      # tables: a copy of one of the gem's, or one this generator wrote.
      def earliest_rails_pulse_migration(directory)
        gem_names = RailsPulse::Installers::MigrationFiles.names(gem_migrations_path)
        get_user_migrations(directory).filter_map { |file|
          name = RailsPulse::Installers::MigrationFiles.name(file)
          next if name.start_with?("install_rails_pulse")

          # A separate database's folder holds nothing else.
          file.to_i if directory != "db/migrate" || gem_names.include?(name) || name.include?("rails_pulse")
        }.min
      end

      def free_version_before(directory, version)
        taken = get_user_migrations(directory).map(&:to_i)
        candidate = version - 1
        candidate -= 1 while taken.include?(candidate)
        candidate
      end

      # Install migration => the table script it loaded when written before 0.5.1
      # and the constant that script defines.
      INSTALL_MIGRATIONS = {
        "install_rails_pulse_tables" => [ "rails_pulse_schema.rb", "RailsPulse::Schema" ],
        "install_rails_pulse_cloud_tables" => [ "rails_pulse_cloud_schema.rb", "RailsPulse::CloudSchema" ]
      }.freeze

      # Rewrites, under the same version, an install migration that loads a
      # table script from the app's db/ folder, so it creates the tables itself,
      # then removes the scripts. The scripts create tables through the models'
      # connection while the migration holds a transaction on its own, which
      # locks SQLite when the two are separate connections to one database. A
      # database that has already run the migration is unaffected. Every
      # folder is covered before a script goes, so no migration is left
      # loading a file that has been removed.
      def inline_install_migrations(migration_dirs)
        INSTALL_MIGRATIONS.each do |name, (script, constant)|
          migration_dirs.each do |migration_dir|
            Dir.glob(File.join(root_path, migration_dir, "*_#{name}.rb")).each do |path|
              next unless File.read(path).include?(script)

              template "migrations/#{name}.rb", path, force: true
            end
          end

          script_path = File.join(root_path, "db", script)
          # On a separate database Rails writes its schema dump to the main
          # script's path; only a file that defines our constant is ours.
          remove_file script_path if File.exist?(script_path) && File.read(script_path).include?(constant)
        end
      end

      # The table each notice's migration creates; a database that has it
      # already has the feature.
      FEATURE_TABLES = { "create_rails_pulse_exceptions" => "rails_pulse_exception_groups" }.freeze

      def announce_new_features(new_migrations)
        notices = FEATURE_NOTICES.filter_map do |migration_key, notice|
          next if table_in_database?(FEATURE_TABLES[migration_key])

          notice if new_migrations.any? { |filename| filename.include?(migration_key) }
        end
        return if notices.empty?

        say "\n" + ("=" * 72), :yellow
        notices.each_with_index do |notice, index|
          say "" if index.positive?
          notice.each_line { |line| say line.chomp, :yellow }
        end
        say ("=" * 72) + "\n", :yellow
      end

      def upgrade_with_missing_columns(migration_dir:, migrate_command:)
        missing_columns = detect_missing_columns

        if missing_columns.empty?
          report_outstanding_work(migrate_command)
          return
        end

        missing_by_table = format_missing_columns_by_table(missing_columns)

        say "Creating upgrade migration for missing columns: #{missing_columns.keys.join(', ')}", :blue

        @migration_version = ActiveRecord::Migration.current_version
        @missing_columns = missing_by_table

        migration_template(
          "migrations/upgrade_rails_pulse_tables.rb",
          "#{migration_dir}/upgrade_rails_pulse_tables.rb"
        )

        say "\nUpgrade migration created successfully!", :green
        missing_names = missing_columns.keys.map(&:to_s)
        include_route_backfill = missing_names.intersect?(%w[controller_action http_methods])
        say_route_backfill_warning if include_route_backfill
        say_next_steps(migrate_command, include_route_backfill: include_route_backfill)
        say "\nThis migration will add: #{missing_columns.keys.join(', ')}\n"
      end

      ROUTE_BACKFILL_MIGRATIONS = %w[
        change_rails_pulse_routes_to_multi_verb_model
        add_null_action_unique_index_to_routes
      ].freeze

      # "Rails Pulse is up to date! No migration needed." used to be printed
      # whenever every migration *file* was already in the app — including the
      # common case where they were copied in one deploy and have not yet been
      # run against this database, or where the schema migrated but
      # `rails_pulse:migrate_routes` is still outstanding. A host in that state
      # is one deploy away from the 0.4 gem running against 0.3 tables. Say
      # what is actually left instead.
      def report_outstanding_work(migrate_command)
        pending = pending_migration_files
        backfill = route_backfill_outstanding?

        if pending.empty? && !backfill
          if @initializer_updated
            say "Schema is up to date. Review initializer changes with git diff.", :green
          else
            say "Rails Pulse is up to date! No migration needed.", :green
          end
          return
        end

        say "All of this version's migration files are present, but this database is not up to date:", :yellow
        if pending.any?
          say "  #{pending.size} migration file(s) have not been run:", :yellow
          pending.each { |filename| say "    - #{filename}", :yellow }
        end
        say "  Route actions have not been backfilled.", :yellow if backfill

        include_route_backfill = backfill || requires_route_backfill?(pending)
        say_route_backfill_warning if include_route_backfill
        say_next_steps(migrate_command, include_route_backfill: include_route_backfill)
      end

      # Migration files on disk whose version is not recorded on the connection
      # this install uses. Any failure (no database, stubbed connection) reads
      # as "nothing pending" so the generator never blocks on it.
      def pending_migration_files
        pool = if @is_separate_db && defined?(RailsPulse::ApplicationRecord)
          RailsPulse::ApplicationRecord.connection_pool
        else
          ActiveRecord::Base.connection_pool
        end
        context = pool.migration_context
        applied = context.get_all_versions
        context.migrations.reject { |migration| applied.include?(migration.version) }
               .map { |migration| File.basename(migration.filename) }
      rescue StandardError
        []
      end

      def upgrade_connection
        @is_separate_db ? RailsPulse::ApplicationRecord.connection : ActiveRecord::Base.connection
      end

      def table_in_database?(table)
        table.present? && upgrade_connection.table_exists?(table)
      rescue StandardError
        false
      end

      # Whether routes already carry http_methods in place of method, which is
      # what the route identity migrations change and cannot undo.
      def route_identity_migrated?
        connection = upgrade_connection
        connection.column_exists?(:rails_pulse_routes, :http_methods) && !connection.column_exists?(:rails_pulse_routes, :method)
      rescue StandardError
        false
      end

      def route_backfill_outstanding?
        defined?(RailsPulse::Route) && RailsPulse::Route.needs_action_backfill?
      rescue StandardError
        false
      end

      def requires_route_backfill?(migrations)
        migrations.any? do |name|
          ROUTE_BACKFILL_MIGRATIONS.any? { |fragment| name.include?(fragment) }
        end
      end

      def say_route_backfill_warning
        say "\nIMPORTANT: This upgrade changes how routes are identified.", :yellow
        say "Schema migrate alone leaves the Action column empty. After migrating, run:", :yellow
        say "  rails rails_pulse:migrate_routes", :yellow
        say "Skipping this leaves GET/POST on the same path unmerged in the dashboard.", :yellow
        say "\nWARNING: Migration 20260610000002 is irreversible (drops routes.method).", :red
        say "db:rollback past this point requires a database restore.", :red
      end

      def say_next_steps(migrate_command, include_route_backfill:)
        n = 1
        say "\nNext steps:", :green
        say "#{n}. Run: #{migrate_command}"
        n += 1
        if include_route_backfill
          say "#{n}. Run: rails rails_pulse:migrate_routes"
          n += 1
        end
        if @initializer_updated
          say "#{n}. Review config/initializers/rails_pulse.rb with git diff"
          n += 1
        end
        say "#{n}. Restart ALL processes (web + workers) together — a rolling restart"
        say "   that leaves old processes against the new schema breaks tracking."
      end

      def sync_initializer
        path = File.join(root_path, "config/initializers/rails_pulse.rb")
        result = RailsPulse::Installers::ConfigUpdater.update(
          destination: path,
          source: File.join(self.class.source_root, "rails_pulse.rb")
        )
        @initializer_updated = result[:status] == :updated
        return unless @initializer_updated

        if result[:keys].any? || result[:hash_keys].any?
          say "\nUpdated config/initializers/rails_pulse.rb with new settings:", :blue
          result[:keys].each { |key| say "  - config.#{key}", :blue }
          result[:hash_keys].each { |key| say "  - #{key}", :blue }
        end
        if result[:retired].any?
          say "\nCommented out thresholds still at the old fixed defaults (now read as :auto):", :blue
          result[:retired].each { |name| say "  - config.#{name}", :blue }
        end
        say "Review with git diff and keep or discard hunks.", :green
      end

      # While the setting is there Rails keeps no schema dump for the database,
      # so db:setup, db:schema:load and db:test:prepare leave it without tables,
      # and Rails 7.2 cannot prepare a new one at all. It is taken out of the
      # entry where it sits as its own line; a file that sets it another way
      # (a YAML anchor, ERB) is left for the user, with instructions.
      def remove_schema_dump_false
        path = File.join(root_path, "config/database.yml")
        return unless File.exist?(path)

        entry = @setup.separate? ? @setup.name : RailsPulse::Installers::DatabaseSetup::CONVENTIONAL_NAME
        original = File.read(path)
        updated = without_schema_dump_false(original, entry)

        if updated != original
          File.write(path, updated) unless options[:pretend]
          say_status :update, "config/database.yml"
          say "\nRemoved schema_dump: false from the #{entry} entry in config/database.yml. Rails now keeps", :blue
          say "this database's schema in db/#{entry}_schema.rb (db/#{entry}_structure.sql with the SQL", :blue
          say "format) and builds new environments from it. Commit that file after migrating.", :blue
        elsif @setup.schema_dump_disabled?
          say "\nIMPORTANT: Remove schema_dump: false from the #{entry} entry in config/database.yml,", :yellow
          say "then run #{separate_migrate_command} and commit the schema file Rails writes", :yellow
          say "(db/#{entry}_schema.rb or db/#{entry}_structure.sql). While it is set Rails cannot", :yellow
          say "rebuild this database for tests or with db:setup.", :yellow
        end
      end

      # The YAML text with any "schema_dump: false" line taken out of the
      # mappings named entry.
      def without_schema_dump_false(yaml, entry)
        entry_indent = nil
        yaml.lines.reject { |line|
          indent = line[/\A */].size
          content = line.strip
          entry_indent = nil if entry_indent && !content.empty? && !content.start_with?("#") && indent <= entry_indent
          if content.match?(/\A#{Regexp.escape(entry)}:\s*(&\S+\s*)?(#.*)?\z/)
            entry_indent = indent
            next false
          end

          entry_indent && indent > entry_indent && content.match?(/\Aschema_dump:\s*false\s*(#.*)?\z/)
        }.join
      end

      def offer_conversion_to_migrations
        say <<~MESSAGE

          Rails Pulse files detected but no tables found.

          To create the tables in your main database:
          1. Run: rails generate rails_pulse:convert_to_migrations
          2. Run: rails db:migrate

        MESSAGE
      end

      def detect_missing_columns
        return {} unless rails_pulse_tables_exist?

        connection = if @is_separate_db && defined?(RailsPulse::ApplicationRecord)
          RailsPulse::ApplicationRecord.connection
        else
          ActiveRecord::Base.connection
        end
        missing = {}

        get_expected_schema_from_file.each do |table_name, columns|
          table_symbol = table_name.to_sym

          if connection.table_exists?(table_symbol)
            existing_columns = connection.columns(table_symbol).map(&:name)

            columns.each do |column_name, definition|
              missing[column_name] = definition unless existing_columns.include?(column_name)
            end
          end
        end

        missing
      end

      def get_expected_schema_from_file
        SchemaParser.new(gem_table_script_path("rails_pulse_schema.rb")).extract_expected_schema
      end

      def format_missing_columns_by_table(missing_columns)
        missing_by_table = {}

        get_expected_schema_from_file.each do |table_name, expected_columns|
          table_missing = expected_columns.select { |col, _| missing_columns.key?(col) }
          missing_by_table[table_name] = table_missing if table_missing.any?
        end

        missing_by_table
      end

      def get_user_migrations(directory)
        full_directory = File.join(root_path, directory)

        return [] unless File.directory?(full_directory)

        Dir.glob("#{full_directory}/*.rb").map { |f| File.basename(f) }
      end

      # The copy gets a fresh timestamp instead of the gem file's own: the gem
      # timestamps only order the migrations relative to each other and predate
      # the host's install migration, so keeping them puts these before an
      # install migration that has not run on every database yet (a fresh
      # production or review-app database) and db:migrate fails on the missing
      # tables.
      def copy_gem_migration_to(migration_name, destination)
        source_file = File.join(gem_migrations_path, migration_name)

        migration_template source_file, File.join(destination, name_without_timestamp(migration_name))
      end

      def name_without_timestamp(migration_filename)
        migration_filename.sub(/\A\d+_/, "")
      end
    end
  end
end
