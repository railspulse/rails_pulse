# Migrations

Read before any schema change. The short checklist is in `CLAUDE.md`; this file is the how and the why. Decision 0011 records the choice.

## The three paths

| Path | Used by | Rule |
|---|---|---|
| `db/rails_pulse_schema.rb` | fresh installs | source of truth; `table_exists?` guard on every table; never alters an existing table |
| `lib/generators/rails_pulse/templates/db/rails_pulse_schema.rb` | `rails generate rails_pulse:install` | byte-identical copy of the above; the install generator copies it into the host and writes one migration that executes it |
| `db/rails_pulse_migrate/TIMESTAMP_name.rb` | `rails generate rails_pulse:upgrade` | one guarded migration per change; copied into the host's `db/migrate` (single DB) or `db/rails_pulse_migrate` (separate DB) under a fresh timestamp — the gem's timestamps only order the files relative to each other |

## Adding a column or table

1. Add it to `db/rails_pulse_schema.rb`.
2. Copy the schema file over the generator template. `rake sync_test_schema` also copies it to `test/dummy/db/rails_pulse_schema.rb` and runs before tests.
3. Write the incremental migration in `db/rails_pulse_migrate/` with `column_exists?` / `table_exists?` guards. Filenames use full words only: `add_actual_query_to_operations`, never `add_actual_sql_to_operations`, because a host with `inflect.acronym "SQL"` camelizes the class name differently and raises `NameError`.
4. New table: add its name to `RAILS_PULSE_TABLES` in `lib/generators/rails_pulse/base_methods.rb`, the fallback list when the host's schema file cannot be parsed.
5. New column on an existing table: add it to `SENTINEL_COLUMNS` in `lib/rails_pulse/schema_check.rb`, or the schema check will not protect hosts that run the new gem before migrating. `test/lib/rails_pulse/schema_check_test.rb` checks every listed column exists in the schema file.
6. Add the migration class to `MIGRATION_CLASSES` in `test/migrations/upgrade_migration_test.rb` (filename sort order) and an assertion that the column or table exists after upgrading from the v0.2.7 baseline. Run `rake test_migrations`.
7. Add a dummy-app copy under `test/dummy/db/migrate/`. `rake verify_dummy_migrations` fails when the two sets differ.

## Rails Pulse Cloud tables

The Cloud tables (`rails_pulse_cloud_installations`, `rails_pulse_cloud_batches`) are opt-in, so they are not in `db/rails_pulse_schema.rb`:

| Path | Used by | Rule |
|---|---|---|
| `db/rails_pulse_cloud_schema.rb` | `rails generate rails_pulse:install_cloud` | source of truth for the Cloud tables; `table_exists?` guard on every table |
| `lib/generators/rails_pulse/templates/db/rails_pulse_cloud_schema.rb` | the same generator | byte-identical copy; the generator copies it into the host with one migration that executes it, into `db/migrate` or `db/rails_pulse_migrate` |

The upgrade generator refreshes the host's copy when it has one and never adds it. A separate-database `db:prepare` loads it after the main schema when it is present. To change a Cloud table: edit both schema files, then write the incremental migration in `db/rails_pulse_migrate/` as usual, with a `table_exists?(:rails_pulse_cloud_…)` guard so it is a no-op where Cloud was never installed. Do not add Cloud tables to `RAILS_PULSE_TABLES` or `SENTINEL_COLUMNS`: the schema check would pause tracking on installs that do not use Cloud. The dummy app carries both schema files (`rake sync_test_schema`) and an install migration for each.

## Rules inside a migration

- **Never use model classes in `up` for data changes.** `Model.where(…).update_all` checks out a connection from the model's pool; on a separate-database SQLite host that pool cannot see DDL from the migration's own transaction and the migration rolls back. Use `execute(<<~SQL)`.
- Guards on every DDL statement. Hosts run migrations twice more often than you expect (branch switches, restored databases, a retried release phase).
- Irreversible data migrations say so in `down` and in the changelog, and the changelog tells users to back up first.
- A migration that needs a post-migrate task (like `rails_pulse:migrate_routes`) must be safe to run without it, and the dashboard must tell the user the task is outstanding. `Route` action backfill is the existing example: the migration adds columns, the task fills them, `rails_pulse:status` and a dashboard banner report until it is done.
- Adapter-specific DDL lives in `lib/rails_pulse/route_indexes.rb`, not inline. MariaDB is refused there because it lacks functional indexes.

## What the upgrade generator does

`lib/generators/rails_pulse/upgrade_generator.rb`, run by users after `bundle update`:

1. Detects single vs separate database (`--database=` overrides).
2. Copies migrations from `db/rails_pulse_migrate/` that the host does not have, matched by name with timestamps ignored. Each copy gets a fresh timestamp so it sorts after everything already in the host's migrate folder — in particular after an install migration that a fresh database (production replay, review app) has not run yet; the gem's own timestamps predate any host's install migration.
3. If none are missing, compares the host's tables to its schema file (`detect_missing_columns`) and writes a migration for any gap. This is the safety net for hosts whose migration history is inconsistent.
4. Reports migration files present but not run, and an outstanding route backfill.
5. Syncs new settings into `config/initializers/rails_pulse.rb` (`ConfigUpdater` parses the generator template, so a new option must appear in the template, commented or not, to reach upgraders).
6. Prints next steps, ending with "restart all processes together".

`rails rails_pulse:status` (`lib/rails_pulse/tasks/status_reporter.rb`) reports the same state read-only and exits 1 when something needs action.

## Separate database hosts

`config.connects_to` reroutes every model; without it the separate database is created and stays empty. `schema_dump: false` on the `rails_pulse` entry is required or Rails dumps `db/rails_pulse_structure.sql` and `db:migrate` fails on reload. `database_tasks` must stay enabled for `db:migrate:rails_pulse`. `lib/tasks/rails_pulse.rake` hooks `db:prepare` and `db:setup` to load the schema file on that connection (`db:schema:load_rails_pulse`). `SummaryService` opens its transaction on the Rails Pulse connection, not the primary; anything else that writes in a transaction must do the same.

`db:prepare` has a second hook, a prerequisite that runs before Rails migrates. `db/rails_pulse_migrate` cannot build an empty database, because its first migrations alter tables only the schema file creates, and with `schema_dump: false` Rails has no dump to load instead. The prerequisite finds each empty Rails Pulse database `db:prepare` is about to migrate (in development that includes test), creates it if needed, loads the schema file and records the migrations.

That load records the migrations in `db/rails_pulse_migrate` as applied only on a fresh database, which is one where `rails_pulse_routes` did not exist before the load: the schema file has just built every table complete, so the migrations have nothing left to do. On an existing database the schema file still runs, creating any table that is missing (and the Cloud tables when their schema file is present), but it never alters a table and records nothing. The migrations stay pending, `db:migrate` applies them, and the ones whose tables the schema file just created are no-ops because of their guards.

## Testing migrations

- `rake test` excludes `test/migrations/` and runs it afterwards in its own process, because the upgrade test rebuilds the database from a v0.2.7 snapshot and destroys fixtures for anything that follows. Never run a bare `rails test` across the repo.
- `test/migrations/schema_load_migration_recording_test.rb` covers the recording rule above from a fresh database and from the v0.3.3 baseline.
- Baselines live in `test/support/schemas/` (`v0_2_7`, `v0_3_1`, `v0_3_2`, `v0_3_3`). Add one when a release has a schema no existing baseline covers.
- `bin/test_separate_database_upgrade` boots the dummy app with `config.connects_to`, loads a baseline into the separate database and runs upgrade generator, `db:migrate:rails_pulse`, `rails_pulse:migrate_routes` and `rails_pulse:status` end to end. CI runs it on SQLite and PostgreSQL; run it locally before any release that adds a migration.
- `bin/test_separate_database_prepare` writes a temporary host app and runs `db:prepare` against missing, empty and already prepared separate databases with every migration file present. CI runs it on SQLite and PostgreSQL.
