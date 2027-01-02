# frozen_string_literal: true

require "rails_pulse/database_adapter"

module RailsPulse
  # Adapter-specific unique index that groups unrecognized routes (404s, middleware
  # short-circuits) by path. PostgreSQL and SQLite use a partial unique index;
  # MySQL uses a functional unique index because it has no partial indexes.
  # MariaDB has neither, so there the same expression is a virtual generated
  # column with an ordinary unique index on it.
  #
  # Must not be added while upgrade rows still have a null controller_action on
  # different-verb REST siblings (GET /users vs POST /users). Call this after
  # RouteControllerActionBackfiller has assigned actions.
  #
  # PostgreSQL and SQLite go through `add_index(..., where:)` so `schema.rb`
  # round-trips the predicate. Raw multiline `CREATE UNIQUE INDEX ... WHERE`
  # is stored with a trailing newline that SQLite's schema dumper does not
  # parse, so `db:schema:load` (and parallel test workers) recreate a unique
  # index on every path. MySQL still uses SQL: `add_index(..., where:)` is
  # silently ignored and would unique-index every path. MariaDB's column and
  # index go through Rails, which dumps and loads a virtual column.
  module RouteIndexes
    NULL_ACTION_INDEX = "index_rails_pulse_routes_on_path_without_action"
    MARIADB_COLUMN = :path_without_action
    MINIMUM_MARIADB_VERSION = "10.11"

    # Raises on a server that cannot hold the index. The table script calls
    # this before it creates anything: MySQL does not roll DDL back, so a
    # failure part-way would leave tables a second run takes for complete.
    def self.ensure_supported!(connection)
      return unless RailsPulse::DatabaseAdapter.mysql?(connection)

      version_string = connection.select_value("SELECT VERSION()").to_s
      if version_string.include?("MariaDB")
        # Some proxies put "5.5.5-" before the real version.
        mariadb_version = version_string[/\A(?:5\.5\.5-)?(\d+\.\d+\.\d+)/, 1]
        if mariadb_version && Gem::Version.new(mariadb_version) < Gem::Version.new(MINIMUM_MARIADB_VERSION)
          raise "Rails Pulse requires MariaDB >= #{MINIMUM_MARIADB_VERSION} " \
                "(found #{mariadb_version}). Upgrade MariaDB or use MySQL/PostgreSQL/SQLite."
        end
        return
      end

      mysql_version = version_string.scan(/\A(\d+\.\d+\.\d+)/).flatten.first
      if mysql_version && Gem::Version.new(mysql_version) < Gem::Version.new("8.0.13")
        raise "Rails Pulse requires MySQL >= 8.0.13 for functional indexes " \
              "(found #{mysql_version}). Upgrade MySQL or use PostgreSQL/SQLite."
      end
    end

    def self.ensure_null_action_uniqueness!(connection)
      return if exists?(connection)

      ensure_supported!(connection)

      if mariadb?(connection)
        # One ALTER TABLE, so duplicate paths that stop the index leave no
        # column behind either.
        connection.change_table(:rails_pulse_routes, bulk: true) do |t|
          t.virtual MARIADB_COLUMN, type: :string,
            as: "CASE WHEN controller_action IS NULL THEN path ELSE NULL END",
            comment: "Path of a route with no action, otherwise null (MariaDB only)"
          t.index MARIADB_COLUMN, unique: true, name: NULL_ACTION_INDEX
        end
      elsif RailsPulse::DatabaseAdapter.mysql?(connection)
        table = connection.quote_table_name(:rails_pulse_routes)
        connection.execute(<<~SQL.strip)
          CREATE UNIQUE INDEX #{NULL_ACTION_INDEX}
          ON #{table} ((CASE WHEN controller_action IS NULL THEN path ELSE NULL END))
        SQL
      else
        connection.add_index(
          :rails_pulse_routes,
          :path,
          unique: true,
          where: "controller_action IS NULL",
          name: NULL_ACTION_INDEX
        )
      end
    end

    def self.remove_null_action_uniqueness!(connection)
      return unless exists?(connection)

      # MariaDB drops an index along with the only column it covers.
      if mariadb?(connection)
        connection.remove_column(:rails_pulse_routes, MARIADB_COLUMN)
      else
        connection.remove_index(:rails_pulse_routes, name: NULL_ACTION_INDEX)
      end
    end

    def self.exists?(connection)
      connection.indexes(:rails_pulse_routes).any? { |idx| idx.name == NULL_ACTION_INDEX }
    end

    def self.mariadb?(connection)
      RailsPulse::DatabaseAdapter.mysql?(connection) &&
        connection.select_value("SELECT VERSION()").to_s.include?("MariaDB")
    end
    private_class_method :mariadb?
  end
end
