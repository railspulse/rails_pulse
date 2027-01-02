require "test_helper"

module RailsPulse
  module Dashboard
    class StorageStatusTest < ActiveSupport::TestCase
      include HeartbeatFixtureHelpers

      fixtures :rails_pulse_routes, :rails_pulse_queries, :rails_pulse_requests,
               :rails_pulse_operations, :rails_pulse_summaries, :rails_pulse_jobs,
               :rails_pulse_job_runs, :rails_pulse_exception_groups,
               :rails_pulse_exception_occurrences, :rails_pulse_deployments,
               :rails_pulse_events

      def setup
        @original_max_records = RailsPulse.configuration.max_table_records
        @original_archiving = RailsPulse.configuration.archiving_enabled
        @original_retention = RailsPulse.configuration.full_retention_period
      end

      def teardown
        RailsPulse.configuration.max_table_records = @original_max_records
        RailsPulse.configuration.archiving_enabled = @original_archiving
        RailsPulse.configuration.full_retention_period = @original_retention
      end

      # Structure Tests

      # Tracking Tests

      test "tracking lists live writers with their queue depth and hourly drops" do
        travel_to_heartbeat_fixtures
        rails_pulse_events(:web_two_latest).update!(value: 7)
        tracking = StorageStatus.new.tracking

        assert_equal 2, tracking[:live_count]
        assert_equal 15, tracking[:queue_depth]
        assert_equal 7, tracking[:dropped]
        web_two = tracking[:processes].find { |p| p[:label] == "web-2:202" }

        assert_equal 7, web_two[:dropped_last_hour]
        assert_equal 3, web_two[:queue_depth]
        assert_equal 1000, web_two[:queue_size]
      end

      test "tracking reports nothing live when there are no heartbeats" do
        RailsPulse::Event.delete_all
        tracking = StorageStatus.new.tracking

        assert_equal 0, tracking[:live_count]
        assert_empty tracking[:processes]
        assert_nil tracking[:last_sampled_at]
      end

      test "tables include the events table" do
        assert_includes StorageStatus.new.tables.map { |table| table[:label] }, "Events"
      end

      test "tables includes each pulse table" do
        labels = StorageStatus.new.tables.map { |table| table[:label] }

        assert_includes labels, "Operations"
        assert_includes labels, "Requests"
        assert_includes labels, "Queries"
        assert_includes labels, "Summaries"
      end

      test "overview includes headline stats" do
        overview = StorageStatus.new.overview

        assert_kind_of Hash, overview
        assert_includes overview.keys, :hottest_label
        assert_includes overview.keys, :hottest_percent
        assert_includes overview.keys, :total_records
        assert_includes overview.keys, :display_bytes
        assert_includes overview.keys, :cleanup_health
        assert_includes overview.keys, :cleanup_label
      end

      test "overview total_records matches the sum of table counts" do
        status = StorageStatus.new

        assert_equal status.tables.sum { |table| table[:count] }, status.overview[:total_records]
      end

      test "reads live counts regardless of the Rails environment" do
        Rails.stubs(:env).returns(ActiveSupport::EnvironmentInquirer.new("production"))

        table = table_named(:rails_pulse_queries)

        assert_equal RailsPulse::Query.count, table[:count]
      end

      test "estimated status on SQLite measures no tables" do
        skip "SQLite only" unless sqlite?

        status = StorageStatus.new(estimated: true)
        statements = table_scans { status.overview }

        refute_predicate status, :counts_available?
        assert_empty status.tables
        assert_equal 0, status.overview[:total_records]
        assert_empty statements
      end

      test "estimated status on PostgreSQL and MySQL reads catalog estimates without scanning" do
        skip "PostgreSQL and MySQL only" if sqlite?
        if RailsPulse::ApplicationRecord.connection.adapter_name.downcase.include?("postgres")
          StorageStatus::TABLE_CATALOG.each { |definition| RailsPulse::ApplicationRecord.connection.execute("ANALYZE #{definition[:name]}") }
        end

        status = StorageStatus.new(estimated: true)
        statements = table_scans { status.tables }

        assert_predicate status, :counts_available?
        assert_includes status.tables.map { |table| table[:label] }, "Queries"
        assert status.tables.all? { |table| table[:count].is_a?(Integer) && table[:count] >= 0 }
        assert_empty statements
      end

      test "estimated status on MySQL counts new rows and restores the session statistics expiry" do
        skip "MySQL only: MariaDB has no information_schema_stats_expiry" if !mysql? || mariadb?
        connection = RailsPulse::ApplicationRecord.connection
        connection.execute("SET SESSION information_schema_stats_expiry = 3600")
        begin
          RailsPulse::Query.insert_all(
            Array.new(50) do |index|
              sql = "SELECT #{index} FROM storage_status_test"
              { hashed_sql: Digest::MD5.hexdigest(sql), normalized_sql: sql, created_at: Time.current, updated_at: Time.current }
            end
          )

          count = StorageStatus.new(estimated: true).tables.find { |table| table[:name] == :rails_pulse_queries }[:count]

          assert_operator count, :>=, 50
          assert_equal 3600, connection.select_value("SELECT @@SESSION.information_schema_stats_expiry").to_i
        ensure
          connection.execute("SET SESSION information_schema_stats_expiry = DEFAULT")
        end
      end

      test "estimated status on a PostgreSQL adapter with its own name reads PostgreSQL estimates and sizes" do
        skip "PostgreSQL only" unless RailsPulse::ApplicationRecord.connection.adapter_name.downcase.include?("postgres")
        connection = RailsPulse::ApplicationRecord.connection
        StorageStatus::TABLE_CATALOG.each { |definition| connection.execute("ANALYZE #{definition[:name]}") }
        # activerecord-postgis-adapter's connection is a PostgreSQLAdapter that
        # reports "PostGIS".
        connection.stubs(:adapter_name).returns("PostGIS")

        status = StorageStatus.new(estimated: true)

        assert status.tables.all? { |table| table[:count].is_a?(Integer) && table[:count] >= 0 }
        assert status.tables.all? { |table| table[:bytes].to_i.positive? }
        assert_equal "PostgreSQL", status.database[:adapter]
        assert_match(/pg_total_relation_size/, status.database[:size_note])
      end

      test "an adapter without the MySQL statistics variable still lists every table" do
        skip "SQLite only: a failed statement would abort the PostgreSQL test transaction" unless sqlite?
        RailsPulse::ApplicationRecord.connection.stubs(:adapter_name).returns("Mysql2")

        tables = StorageStatus.new.tables

        assert_equal RailsPulse::Query.count, tables.find { |table| table[:name] == :rails_pulse_queries }[:count]
      end

      test "only MySQL changes the session statistics expiry" do
        statements = []
        subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
          statements << payload[:sql] if payload[:sql].include?("information_schema_stats_expiry")
        end

        StorageStatus.new.tables

        if mariadb?
          # The read that finds no such variable, and nothing after it.
          assert_equal 1, statements.size
        elsif mysql?
          assert_equal 3, statements.size
        else
          assert_empty statements
        end
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      test "exact status counts every table" do
        status = StorageStatus.new

        refute_predicate status, :estimated?
        assert_predicate status, :counts_available?
        assert_equal RailsPulse::Query.count, table_named(:rails_pulse_queries)[:count]
      end

      # Calculation Tests

      test "reports fill percent against the configured table limit" do
        query_count = RailsPulse::Query.count
        RailsPulse.configuration.max_table_records = { rails_pulse_queries: query_count * 2 }

        table = table_named(:rails_pulse_queries)

        assert_equal query_count, table[:count]
        assert_equal query_count * 2, table[:limit]
        assert_in_delta 50.0, table[:percent], 0.1
        assert_equal :healthy, table[:severity]
        assert_equal "50.0%", table[:percent_label]
      end

      test "marks a table critical when it is at or above 90 percent of its cap" do
        RailsPulse.configuration.max_table_records = { rails_pulse_queries: 1 }

        table = table_named(:rails_pulse_queries)

        assert_operator table[:percent], :>=, 90
        assert_equal :critical, table[:severity]
      end

      test "marks tables without a cap as uncapped" do
        RailsPulse.configuration.max_table_records = { rails_pulse_queries: 500 }

        table = table_named(:rails_pulse_summaries)

        assert_nil table[:limit]
        assert_nil table[:percent]
        assert_equal :uncapped, table[:severity]
        assert_equal "No cap", table[:runway_label]
      end

      test "dashboard_tables returns at most four of the fullest capped tables" do
        RailsPulse.configuration.max_table_records = {
          rails_pulse_queries: RailsPulse::Query.count,
          rails_pulse_operations: 50_000,
          rails_pulse_requests: 10_000,
          rails_pulse_routes: 1_000
        }

        tables = StorageStatus.new.dashboard_tables

        assert_operator tables.size, :<=, 4
        assert_equal :rails_pulse_queries, tables.first[:name]
        assert tables.all? { |table| table[:limit] }
      end

      test "cleanup reflects current configuration" do
        RailsPulse.configuration.archiving_enabled = true
        RailsPulse.configuration.full_retention_period = 2.weeks

        cleanup = StorageStatus.new.cleanup

        assert cleanup[:enabled]
        assert_equal "14 days", cleanup[:retention_label]
      end

      test "retention label renders hours and minutes" do
        RailsPulse.configuration.archiving_enabled = true
        RailsPulse.configuration.full_retention_period = 3.hours

        assert_equal "3 hours", StorageStatus.new.cleanup[:retention_label]

        RailsPulse.configuration.full_retention_period = 45.minutes

        assert_equal "45 minutes", StorageStatus.new.cleanup[:retention_label]
      end

      test "cleanup reports disabled when archiving is off" do
        RailsPulse.configuration.archiving_enabled = false
        RailsPulse::Dashboard::StoragePressure.any_instance.stubs(:pressure_items).returns([])

        cleanup = StorageStatus.new.cleanup

        assert_equal :disabled, cleanup[:health]
        assert_equal "Cleanup off", cleanup[:health_label]
      end

      test "cleanup warns when a pressure item is at warning severity" do
        RailsPulse.configuration.archiving_enabled = true
        RailsPulse::Dashboard::StoragePressure.any_instance.stubs(:pressure_items).returns([ { severity: :warning } ])

        cleanup = StorageStatus.new.cleanup

        assert_equal :warning, cleanup[:health]
        assert_equal "Needs attention", cleanup[:health_label]
      end

      test "database reports the adapter" do
        database = StorageStatus.new.database

        assert_kind_of String, database[:adapter]
        refute_predicate database[:adapter], :blank?
        assert_includes [ true, false ], database[:separate]
      end

      test "database adapter label names the adapter" do
        adapter = StorageStatus.new.database[:adapter]

        if RailsPulse::ApplicationRecord.connection.adapter_name.downcase.include?("sqlite")
          assert_equal "SQLite", adapter
        else
          assert_includes [ "PostgreSQL", "MySQL" ], adapter
        end
      end

      private

      def sqlite?
        RailsPulse::ApplicationRecord.connection.adapter_name.downcase.include?("sqlite")
      end

      def mysql?
        RailsPulse::ApplicationRecord.connection.adapter_name.downcase.include?("mysql")
      end

      def mariadb?
        mysql? && RailsPulse::ApplicationRecord.connection.mariadb?
      end

      # Statements that read a Rails Pulse table's rows or walk its pages.
      def table_scans
        statements = []
        subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
          statements << payload[:sql] if payload[:name] != "SCHEMA" && payload[:sql] =~ /COUNT\(\*\)|dbstat/i
        end
        yield
        statements
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      def table_named(name)
        table = StorageStatus.new.tables.find { |entry| entry[:name] == name }

        assert table, "Expected a table named #{name}"
        table
      end
    end
  end
end
