require "test_helper"

class RailsPulse::Tasks::StatusReporterTest < ActiveSupport::TestCase
  include HeartbeatFixtureHelpers

  fixtures :rails_pulse_summaries, :rails_pulse_events, :rails_pulse_routes

  def setup
    super
    @output = StringIO.new
    RailsPulse::SchemaCheck.reset!
  end

  def teardown
    RailsPulse::SchemaCheck.reset!
    super
  end

  # Structure Tests

  test "reports every section against the dummy app" do
    report

    assert_match(/\ARails Pulse #{Regexp.escape(RailsPulse::VERSION)}/, @output.string)
    %w[Database: Schema: Migrations: Routes: Initializer: Tracking: Dashboard: API: Writer: Summaries: Retention: Cleanup: Jobs: Thresholds: Cloud:].each do |label|
      assert_includes @output.string, label
    end
  end

  test "returns true and says OK when nothing needs action" do
    assume_clean_install

    assert report
    assert_includes @output.string, "Schema:     up to date"
    assert_includes @output.string, "Migrations: none pending"
    assert_includes @output.string, "OK — nothing to do."
    assert_not_includes @output.string, "Action needed"
  end

  test "writer heartbeats are summed across processes" do
    travel_to_heartbeat_fixtures
    assume_clean_install

    assert report
    assert_match(/Writer:     2 live process\(es\), queue depth 15\/1000, 0 request\(s\) dropped in the last hour/, @output.string)
  end

  test "no heartbeats yet is called out but is not an action" do
    assume_clean_install
    RailsPulse::Event.delete_all

    assert report
    assert_includes @output.string, "Writer:     no heartbeats yet"
  end

  # Action Tests

  test "requests dropped in the last hour fail the report" do
    travel_to_heartbeat_fixtures
    assume_clean_install
    rails_pulse_events(:web_two_latest).update!(value: 7)

    assert_not report
    assert_match(/Writer:     2 live process\(es\).*7 request\(s\) dropped in the last hour/, @output.string)
    assert_match(/Action needed:.*dropped 7 request\(s\) in the last hour. Raise config.async_queue_size/m, @output.string)
  end

  test "dropped requests under :all suggest :auto to take load off the writer" do
    travel_to_heartbeat_fixtures
    assume_clean_install
    rails_pulse_events(:web_two_latest).update!(value: 7)

    with_config(store_full_details: :all) { report }

    assert_match(/Suggestions:.*config.store_full_details = :auto keeps up to 60 requests per route an hour/m, @output.string)
  end

  test "schema drift is reported with the upgrade commands and fails the report" do
    assume_clean_install
    RailsPulse::SchemaCheck.stubs(:expected_schema).returns("rails_pulse_routes" => %w[http_methods ghost])

    assert_not report
    assert_includes @output.string, "Schema:     BEHIND this gem version"
    assert_includes @output.string, "rails_pulse_routes: missing ghost"
    assert_includes @output.string, "Routes:     (skipped — schema is behind)"
    assert_match(/Action needed:.*rails generate rails_pulse:upgrade/m, @output.string)
  end

  test "migration files present but not run are listed" do
    assume_clean_install
    RailsPulse::Tasks::StatusReporter.any_instance.stubs(:pending_migrations).returns([ "20990101000000_future_change.rb" ])

    assert_not report
    assert_includes @output.string, "1 migration file(s) present but not run"
    assert_includes @output.string, "20990101000000_future_change.rb"
    assert_match(/Run pending migrations: rails db:migrate/, @output.string)
  end

  test "gem migrations not yet copied into the app point at the upgrade generator" do
    assume_clean_install
    RailsPulse::Tasks::StatusReporter.any_instance.stubs(:gem_migrations_not_in_host).returns([ "20990101000000_new_feature.rb" ])

    assert_not report
    assert_includes @output.string, "not yet copied into this app"
    assert_match(/Copy this version's migrations: rails generate rails_pulse:upgrade/, @output.string)
  end

  test "a separate database without the install migration points at the upgrade generator" do
    assume_clean_install
    assume_separate_database(install_migration: false)

    assert_not report
    assert_match(/neither a Rails Pulse install migration nor a schema dump.*Run: rails generate rails_pulse:upgrade/, @output.string)
  end

  test "a separate database Rails has a schema dump for can do without the install migration" do
    assume_clean_install
    assume_separate_database(install_migration: false, schema_dump: true)

    assert report
  end

  test "a separate database with the install migration needs nothing" do
    assume_clean_install
    assume_separate_database

    assert report
    assert_not_includes @output.string, "schema_dump"
  end

  test "a separate database with no migrations_paths is an action" do
    assume_clean_install
    assume_separate_database(migrations_paths_missing: true)

    assert_not report
    assert_match(/has no migrations_paths.*Add: migrations_paths: db\/rails_pulse_migrate/, @output.string)
  end

  test "a separate database under another name is migrated by that name" do
    assume_separate_database(name: "metrics")
    RailsPulse::Tasks::StatusReporter.any_instance.stubs(:gem_migrations_not_in_host).returns([])
    RailsPulse::Tasks::StatusReporter.any_instance.stubs(:pending_migrations).returns([ "20990101000000_future_change.rb" ])

    assert_not report
    assert_match(/Run pending migrations: rails db:migrate:metrics/, @output.string)
  end

  test "a single database is not asked for a separate install migration" do
    assume_clean_install
    RailsPulse::Installers::DatabaseSetup.any_instance.expects(:install_migration?).never

    assert report
  end

  test "schema_dump false on a separate database is an action on every Rails version" do
    assume_clean_install
    assume_separate_database(schema_dump_disabled: true)
    Rails.stubs(:gem_version).returns(Gem::Version.new("8.1.0"))

    assert_not report
    assert_match(/Action needed:.*Remove schema_dump: false from the rails_pulse entry.*rails db:migrate:rails_pulse.*cannot rebuild this database for tests/m, @output.string)
    assert_no_match(/Rails 7\.2/, @output.string)
  end

  test "schema_dump false on Rails 7.2 also names the db:prepare failure" do
    assume_clean_install
    assume_separate_database(schema_dump_disabled: true)
    Rails.stubs(:gem_version).returns(Gem::Version.new("7.2.4"))

    assert_not report
    assert_match(/on Rails 7\.2 db:prepare fails on a new one/, @output.string)
  end

  test "an unused rails_pulse database is a suggestion while the primary has the tables" do
    assume_clean_install
    RailsPulse::Installers::DatabaseSetup.any_instance.stubs(:unconnected_config).returns(Object.new)

    assert report
    assert_match(/Suggestions:.*rails_pulse database that Rails Pulse does not use/m, @output.string)
  end

  test "missing tables with an unconnected rails_pulse database point at connects_to" do
    assume_clean_install
    RailsPulse::Installers::DatabaseSetup.any_instance.stubs(:unconnected_config).returns(Object.new)
    RailsPulse::SchemaCheck.stubs(:missing).returns(RailsPulse::SchemaCheck::REQUIRED_TABLES.index_with { [ :table ] })

    assert_not report
    assert_match(/config\.connects_to is not set/, @output.string)
    assert_no_match(/Schema is behind the gem/, @output.string)
  end

  test "missing tables with the install migration present point at creating them" do
    assume_clean_install
    RailsPulse::Installers::DatabaseSetup.any_instance.stubs(:install_migration?).returns(true)
    RailsPulse::SchemaCheck.stubs(:missing).returns(RailsPulse::SchemaCheck::REQUIRED_TABLES.index_with { [ :table ] })

    assert_not report
    assert_match(/tables have not been created\. Run: rails db:migrate/, @output.string)
  end

  test "missing tables on an earlier separate install point at creating them" do
    assume_clean_install
    assume_separate_database(install_migration: false)
    RailsPulse::Installers::DatabaseSetup.any_instance.stubs(:table_script?).returns(true)
    RailsPulse::SchemaCheck.stubs(:missing).returns(RailsPulse::SchemaCheck::REQUIRED_TABLES.index_with { [ :table ] })
    Rails.stubs(:gem_version).returns(Gem::Version.new("7.2.4"))

    assert_not report
    assert_includes @output.string, "tables have not been created. Run: rails db:create db:schema:load_rails_pulse db:migrate\n"
  end

  test "connects_to naming the primary database needs no migrations_paths" do
    assume_clean_install
    RailsPulse.configuration.stubs(:connects_to).returns(database: { writing: :primary, reading: :primary_replica })

    assert report
    assert_no_match(/migrations_paths|separate Pulse database/, @output.string)
  end

  test "a database that does not exist is reported with the command that creates it" do
    assume_clean_install
    assume_no_connection(ActiveRecord::NoDatabaseError.new("Unknown database"))
    Rails.stubs(:gem_version).returns(Gem::Version.new("8.1.0"))

    assert_not report
    assert_match(/Database:   .* does not exist/, @output.string)
    assert_includes @output.string, "Schema:     not checked"
    assert_match(/Action needed:.*database has not been created\. Run: rails db:prepare$/m, @output.string)
    assert_no_match(/up to date|none pending|could not check|OK —/, @output.string)
  end

  test "a missing separate database from an earlier install names the task that builds it" do
    assume_clean_install
    assume_separate_database(install_migration: false)
    assume_no_connection(ActiveRecord::NoDatabaseError.new("Unknown database"))
    Rails.stubs(:gem_version).returns(Gem::Version.new("7.2.4"))

    assert_not report
    assert_match(/The rails_pulse database has not been created\. Run: rails db:create db:schema:load_rails_pulse db:migrate$/, @output.string)
  end

  test "a database that cannot be reached is not reported as up to date" do
    assume_clean_install
    assume_no_connection(ActiveRecord::ConnectionNotEstablished.new("connection refused\nIs the server running?"))

    assert_not report
    assert_includes @output.string, "Database:   unavailable (ActiveRecord::ConnectionNotEstablished: connection refused)"
    assert_match(/Action needed:.*Could not connect to the database/m, @output.string)
    assert_no_match(/up to date|none pending|has not been created|OK —/, @output.string)
  end

  test "an outstanding route backfill is reported" do
    assume_clean_install
    RailsPulse::Route.stubs(:needs_action_backfill?).returns(true)

    assert_not report
    assert_includes @output.string, "actions NOT backfilled"
    assert_match(/rails rails_pulse:migrate_routes/, @output.string)
  end

  test "initializer settings this version added but the host does not mention are listed" do
    assume_clean_install
    RailsPulse::Installers::ConfigUpdater.stubs(:missing).returns(keys: %w[authorize], hash_keys: %w[rails_pulse_deployments])

    assert_not report
    assert_includes @output.string, "2 setting(s) from this version not mentioned: authorize, rails_pulse_deployments"
    assert_match(/Append the new settings to the initializer/, @output.string)
  end

  test "a missing initializer points at the install generator" do
    assume_clean_install
    Rails.stubs(:root).returns(Pathname.new(Dir.mktmpdir))

    assert_not report
    assert_includes @output.string, "config/initializers/rails_pulse.rb not found"
    assert_match(/rails generate rails_pulse:install/, @output.string)
  end

  # Edge Cases

  test "stale summaries are a suggestion, not an action" do
    assume_clean_install
    RailsPulse::Summary.stubs(:maximum).returns(3.hours.ago)

    assert report
    assert_match(/Summaries:  last generated 3h ago — stale/, @output.string)
    assert_match(/Suggestions:.*RailsPulse::SummaryJob last ran 3h ago/m, @output.string)
  end

  test "a day summary that starts at midnight in the configured zone needs no comment" do
    assume_clean_install
    RailsPulse::Summary.overall_requests.where(period_type: "day").delete_all
    create_day_summary(Time.utc(2024, 3, 3, 15))

    with_configuration(time_zone: "Asia/Tokyo") do
      assert report
    end
    assert_not_includes @output.string, "not midnight"
  end

  test "a day summary cut at another zone's midnight is a suggestion, not an action" do
    assume_clean_install
    RailsPulse::Summary.overall_requests.where(period_type: "day").delete_all
    create_day_summary(Time.utc(2024, 3, 4))

    with_configuration(time_zone: "Asia/Tokyo") do
      assert report
    end
    assert_includes @output.string, "daily: the latest day starts at 09:00 in Asia/Tokyo, not midnight"
    assert_match(/Suggestions:.*If config.time_zone changed recently/m, @output.string)
  end

  test "with config.time_zone unset, a mismatched day points at setting it" do
    assume_clean_install
    RailsPulse::Summary.overall_requests.where(period_type: "day").delete_all
    create_day_summary(Time.utc(2024, 3, 4))

    Time.use_zone("Asia/Tokyo") do
      assert report
    end
    assert_match(/Suggestions:.*Set config.time_zone in config\/initializers\/rails_pulse.rb/m, @output.string)
  end

  test "no summaries at all is a suggestion, not an action" do
    assume_clean_install
    RailsPulse::Summary.stubs(:maximum).returns(nil)

    assert report
    assert_includes @output.string, "Summaries:  none generated yet"
    assert_match(/Suggestions:.*Schedule RailsPulse::SummaryJob hourly/m, @output.string)
  end

  # Suggestion Tests

  test "hourly summaries with no gaps are counted" do
    assume_clean_install
    overall_hours(3.hours.ago, 2.hours.ago, 1.hour.ago)

    assert report
    assert_includes @output.string, "hourly: 3 consecutive hour(s) summarized"
    assert_not_includes @output.string, "SummaryJob skipped"
  end

  test "hours SummaryJob skipped are a suggestion to backfill" do
    assume_clean_install
    # 4 hours from oldest to newest, 1 of them missing
    overall_hours(4.hours.ago, 3.hours.ago, 1.hour.ago)

    assert report
    assert_includes @output.string, "hourly: 3 of the last 4 hours summarized, 1 missing"
    assert_match(/Suggestions:.*SummaryJob skipped 1 hour\(s\) in the last 4.*backfill_summaries/m, @output.string)
  end

  test "hourly summaries past retention are not counted as gaps" do
    assume_clean_install
    overall_hours(10.days.ago, 2.hours.ago, 1.hour.ago)

    assert report
    assert_includes @output.string, "hourly: 2 consecutive hour(s) summarized"
  end

  test "hourly summary retention under a week is a suggestion" do
    assume_clean_install

    with_config(hourly_summary_retention: 2.days) do
      assert report
    end
    assert_includes @output.string, "Retention:  raw data 14 days, hourly summaries 2 days"
    assert_match(/Suggestions:.*config.hourly_summary_retention = 7.days/m, @output.string)
  end

  test "hourly summary retention of a week is not a suggestion" do
    assume_clean_install

    with_config(hourly_summary_retention: 7.days) do
      report
    end

    assert_not_includes @output.string, "hourly_summary_retention"
  end

  test "a recent cleanup run is reported with what it deleted" do
    assume_clean_install
    cleanup_run(3.hours.ago, deleted: 120)

    report

    assert_includes @output.string, "Cleanup:    last ran 3h ago, 120 row(s) deleted"
  end

  test "a cleanup run older than two days is a suggestion" do
    assume_clean_install
    cleanup_run(72.hours.ago)

    assert report
    assert_includes @output.string, "Cleanup:    last ran 3d ago — stale"
    assert_match(/Suggestions:.*schedule RailsPulse::CleanupJob daily/m, @output.string)
  end

  test "a failed cleanup run names the stages" do
    assume_clean_install
    cleanup_run(1.hour.ago, failed_stages: [ "requests (time_based)" ])

    assert report
    assert_includes @output.string, "Cleanup:    last ran 1h ago and failed (requests (time_based))"
    assert_match(/Suggestions:.*The last cleanup failed in requests \(time_based\)/m, @output.string)
  end

  test "no cleanup run with nothing past retention is not a suggestion" do
    assume_clean_install
    RailsPulse::CleanupRun.events.delete_all
    RailsPulse::Request.where(occurred_at: ...15.days.ago).delete_all

    report

    assert_includes @output.string, "Cleanup:    no run recorded yet"
    assert_not_includes @output.string, "data past retention is not being pruned"
  end

  test "no cleanup run while requests past retention are held is a suggestion" do
    assume_clean_install
    route = RailsPulse::Route.create!(http_methods: '["GET"]', path: "/status-old", controller_action: "status#old")
    RailsPulse::Request.create!(route: route, duration: 10, status: 200, request_uuid: SecureRandom.uuid, occurred_at: 20.days.ago)

    assert report
    assert_includes @output.string, "requests older than 14 days are still held"
    assert_match(/Suggestions:.*data past retention is not being pruned/m, @output.string)
  end

  test "cleanup turned off says nothing is pruned" do
    assume_clean_install

    with_config(archiving_enabled: false) do
      report
    end

    assert_includes @output.string, "Cleanup:    off (config.archiving_enabled = false)"
  end

  test "untracked jobs are a suggestion" do
    assume_clean_install

    with_config(track_jobs: false) do
      assert report
    end
    assert_includes @output.string, "Jobs:       not tracked"
    assert_match(/Suggestions:.*config.track_jobs = true/m, @output.string)
  end

  test "tracked jobs are counted" do
    assume_clean_install
    RailsPulse::Job.create!(name: "StatusCountedJob", queue_name: "default")

    with_config(track_jobs: true) do
      report
    end

    assert_match(/Jobs:       tracked, \d+ job class\(es\) recorded/, @output.string)
  end

  test "detail capture under :all prints no Details line" do
    assume_clean_install

    with_config(store_full_details: :all) { report }

    assert_not_includes @output.string, "Details:"
  end

  test "detail capture under :auto says what it keeps and the most it can store a day" do
    assume_clean_install
    routes = RailsPulse::Route.count

    with_config(store_full_details: :auto, full_details_per_hour: 10) { assert report }

    assert_includes @output.string, "Details:    keeping up to 10 requests per route an hour, errors and slow ones first; " \
                                    "at most #{(routes * 240).to_fs(:delimited)} a day per process across #{routes} route(s), plus errors"
  end

  test "suggestions follow the OK line and do not fail the report" do
    assume_clean_install

    with_config(track_jobs: false) do
      assert report
    end
    assert_operator @output.string.index("OK — nothing to do."), :<, @output.string.index("Suggestions:")
  end

  test "automatic thresholds report how many subjects have lines of their own" do
    assume_clean_install
    rails_pulse_routes(:api_users).update_columns(baseline_p95_duration: 120.0, baseline_periods: 5, baseline_sample_count: 500)

    with_config(route_thresholds: :auto, query_thresholds: { slow: 50 }) { assert report }

    assert_includes @output.string,
                    "Thresholds: routes automatic (1 of #{RailsPulse::Route.count} with their own lines), queries fixed"
  end

  test "thresholds left at the old defaults are suggested for removal and do not fail the report" do
    assume_clean_install

    with_config(route_thresholds: { slow: 500, very_slow: 1500, critical: 3000 },
                job_thresholds: { slow: 5_000, very_slow: 30_000, critical: 60_000 }) { assert report }

    assert_match(/Suggestions:.*config\.route_thresholds and config\.job_thresholds in config\/initializers\/rails_pulse\.rb match the old fixed defaults, so Rails Pulse reads them as :auto/m,
                 @output.string)
    assert_includes @output.string, "OK — nothing to do."
  end

  test "a deprecated request_thresholds is suggested for removal" do
    assume_clean_install

    with_config(request_thresholds: { slow: 800, very_slow: 2000, critical: 4000 }) { assert report }

    assert_match(/Suggestions:.*config\.request_thresholds is deprecated/m, @output.string)
  end

  test "Cloud is reported off until the key and application are set" do
    assume_clean_install

    assert report
    assert_includes @output.string, "Cloud:      off"
  end

  test "Cloud reports the last accepted sync and the buffer" do
    assume_clean_install
    RailsPulse::Cloud::Installation.delete_all
    RailsPulse::Cloud::BufferedBatch.delete_all
    RailsPulse::Cloud::Installation.current.update!(last_success_at: 3.minutes.ago, last_health_at: 1.minute.ago)

    with_cloud { assert report }

    assert_match(/Cloud:      shop \(test\) to https:\/\/ingest\.railspulse\.com: connected, last accepted 3m ago; 0 batch\(es\) buffered/, @output.string)
    assert_not_includes @output.string, "CloudHealthJob"
  end

  test "a paused Cloud sync is a suggestion, not an action" do
    assume_clean_install
    RailsPulse::Cloud::Installation.delete_all
    installation = RailsPulse::Cloud::Installation.current
    installation.pause!(1.hour.from_now, "Rails Pulse Cloud refused config.cloud.api_key: That key has been revoked.")
    installation.update!(last_health_at: 1.minute.ago, contract_deprecated_on: "2027-10-01")

    with_cloud { assert report }

    assert_includes @output.string, "paused until"
    assert_match(/Suggestions:.*That key has been revoked\./m, @output.string)
    assert_includes @output.string, "stops accepting this gem's sync contract on 2027-10-01"
  end

  test "Cloud configured without its tables suggests install_cloud" do
    assume_clean_install
    RailsPulse::Cloud::Installation.stubs(:table_exists?).returns(false)

    with_cloud { assert report }

    assert_includes @output.string, "its tables are not installed"
    assert_match(/Suggestions:.*rails generate rails_pulse:install_cloud/m, @output.string)
  end

  test "Cloud without recent health updates suggests scheduling CloudHealthJob" do
    assume_clean_install
    RailsPulse::Cloud::Installation.delete_all

    with_cloud { assert report }

    assert_includes @output.string, "not synced yet"
    assert_match(/Suggestions:.*RailsPulse::CloudHealthJob every minute/m, @output.string)
  end

  private

  def create_day_summary(period_start)
    RailsPulse::Summary.create!(
      summarizable_type: "RailsPulse::Request", summarizable_id: 0, period_type: "day",
      period_start: period_start, period_end: period_start + 1.day - 1.second, count: 0
    )
  end

  def with_cloud
    cloud = RailsPulse.configuration.cloud
    saved = cloud.to_h
    cloud.api_key = "rpc_4f9Kx2mQ8vTzL1nB7wYc3HdR6sJe5PaU"
    cloud.application = "shop"
    cloud.environment = "test"
    yield
  ensure
    saved.each { |key, value| cloud.public_send(:"#{key}=", value) }
  end

  def with_config(settings)
    original = settings.keys.to_h { |key| [ key, RailsPulse.configuration.public_send(key) ] }
    settings.each { |key, value| RailsPulse.configuration.public_send("#{key}=", value) }
    yield
  ensure
    original.each { |key, value| RailsPulse.configuration.public_send("#{key}=", value) }
  end

  def overall_hours(*times)
    RailsPulse::Summary.overall_requests.where(period_type: "hour").delete_all
    times.each do |time|
      start = time.beginning_of_hour
      RailsPulse::Summary.create!(
        summarizable_type: "RailsPulse::Request", summarizable_id: 0, period_type: "hour",
        period_start: start, period_end: start.end_of_hour, count: 0
      )
    end
  end

  # One summarized hour in which detail capture folded `folded` of `total`
  # requests, all on `route`
  def cleanup_run(at, deleted: 0, failed_stages: [])
    RailsPulse::CleanupRun.events.delete_all
    RailsPulse::CleanupRun.record!(
      stats: { time_based: {}, count_based: {}, total_deleted: deleted }, failed_stages: failed_stages, ran_at: at
    )
  end

  def report
    RailsPulse::Tasks::StatusReporter.report(output: @output)
  end

  # The dummy app is not a host app: it has no config/initializers/rails_pulse.rb
  # at Rails.root's expected place in every worker, its migrations live in
  # test/dummy/db/migrate, and fixtures may leave routes without actions.
  # Pin those so each test controls exactly one variable.
  def assume_separate_database(name: "rails_pulse", install_migration: true, schema_dump: false, schema_dump_disabled: false, migrations_paths_missing: false)
    RailsPulse.configuration.stubs(:connects_to).returns(database: { writing: name.to_sym })
    setup = RailsPulse::Installers::DatabaseSetup
    setup.any_instance.stubs(:name).returns(name)
    setup.any_instance.stubs(:migrations_dir).returns("db/rails_pulse_migrate")
    setup.any_instance.stubs(:install_migration?).returns(install_migration)
    setup.any_instance.stubs(:schema_dump?).returns(schema_dump)
    setup.any_instance.stubs(:schema_dump_disabled?).returns(schema_dump_disabled)
    setup.any_instance.stubs(:migrations_paths_missing?).returns(migrations_paths_missing)
  end

  def assume_no_connection(error)
    RailsPulse::ApplicationRecord.connection.stubs(:select_value).raises(error)
  end

  def assume_clean_install
    RailsPulse::Tasks::StatusReporter.any_instance.stubs(:gem_migrations_not_in_host).returns([])
    RailsPulse::Tasks::StatusReporter.any_instance.stubs(:pending_migrations).returns([])
    RailsPulse::Route.stubs(:needs_action_backfill?).returns(false)
    RailsPulse::RouteIndexes.stubs(:exists?).returns(true)
    RailsPulse::Installers::ConfigUpdater.stubs(:missing).returns(keys: [], hash_keys: [])
    RailsPulse::Summary.stubs(:maximum).returns(5.minutes.ago)
  end
end
