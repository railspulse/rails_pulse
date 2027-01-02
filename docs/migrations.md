# Migrations

Read before any schema change. The short checklist is in `CLAUDE.md`; this file is the how and the why. Decision 0011 records the choice.

## The two paths

| Path | Used by | Rule |
|---|---|---|
| `db/rails_pulse_schema.rb` | `rails generate rails_pulse:install` | source of truth; `table_exists?` guard on every table; never alters an existing table. The generator writes its statements into the app's install migration (`lib/generators/rails_pulse/templates/migrations/install_rails_pulse_tables.rb`), in `db/migrate` or `db/rails_pulse_migrate` |
| `db/rails_pulse_migrate/TIMESTAMP_name.rb` | `rails generate rails_pulse:upgrade` | one guarded migration per change; copied into the app's `db/migrate` (single DB) or `db/rails_pulse_migrate` (separate DB) under a fresh timestamp — the gem's timestamps only order the files relative to each other |

Nothing else of ours goes into the app's `db/` folder. Rails migrates, dumps and loads the schema itself, on either database setup.

The table script must keep the form `RailsPulse::Schema = lambda do |connection|` … `end unless defined?(RailsPulse::Schema)`, use only `connection.` calls, and log with `puts "[RailsPulse::Schema] …"`: `table_definitions` in `lib/generators/rails_pulse/base_methods.rb` lifts the lambda's body into the migration's `up` and turns those lines into `say`.

## Adding a column or table

1. Add it to `db/rails_pulse_schema.rb`. `rake sync_test_schema` copies the file to `test/dummy/db/rails_pulse_schema.rb` and runs before tests.
2. Write the incremental migration in `db/rails_pulse_migrate/` with `column_exists?` / `table_exists?` guards. It runs on every app, including ones whose install migration already created the change, so it must do nothing there. Filenames use full words only: `add_actual_query_to_operations`, never `add_actual_sql_to_operations`, because a host with `inflect.acronym "SQL"` camelizes the class name differently and raises `NameError`.
3. New table: add its name to `RAILS_PULSE_TABLES` in `lib/generators/rails_pulse/base_methods.rb`, and to the `down` of the install migration template.
4. New column on an existing table: add it to `SENTINEL_COLUMNS` in `lib/rails_pulse/schema_check.rb`, or the schema check will not protect hosts that run the new gem before migrating. `test/lib/rails_pulse/schema_check_test.rb` checks every listed column exists in the table script.
5. Add the migration class to `MIGRATION_CLASSES` in `test/migrations/upgrade_migration_test.rb` (filename sort order) and an assertion that the column or table exists after upgrading from the v0.2.7 baseline. Run `rake test_migrations`.
6. Add a dummy-app copy under `test/dummy/db/migrate/`. `rake verify_dummy_migrations` fails when the two sets differ.

## What a new install already includes

The install migration creates the tables as this version defines them, so every incremental migration shipped so far is already applied. `rails generate rails_pulse:install` records that as one `# rails_pulse:includes NAME` comment line per migration in the install migration, and `RailsPulse::Installers::MigrationFiles` counts those names as present. Both `rails_pulse:status` and the upgrade generator use it, so a new install reports nothing to copy. `rails generate rails_pulse:convert_to_migrations` writes the same list when the app has none of the tables.

The list is written once. A migration shipped later is not in it and is reported and copied whatever its timestamp, which matters for data-only and index-only changes that a column check would miss. `bin/test_database_prepare` removes the list, lets the upgrade copy every migration and checks the schema is unchanged: that is what keeps the list true, and it fails when a new incremental migration does something `db/rails_pulse_schema.rb` does not.

Only `rails_pulse:install` writes the list. The install migrations the upgrade generator adds or rewrites for an app installed before 0.5.1 carry none, because that app's tables may be behind.

## Rails Pulse Cloud tables

The Cloud tables (`rails_pulse_cloud_installations`, `rails_pulse_cloud_batches`) are opt-in, so they are not in `db/rails_pulse_schema.rb`. `db/rails_pulse_cloud_schema.rb` is their source of truth, in the same form with `RailsPulse::CloudSchema`, and `rails generate rails_pulse:install_cloud` writes its statements into one migration in `db/migrate` or `db/rails_pulse_migrate`.

To change a Cloud table: edit the table script, then write the incremental migration in `db/rails_pulse_migrate/` as usual, with a `table_exists?(:rails_pulse_cloud_…)` guard so it is a no-op where Cloud was never installed. Do not add Cloud tables to `RAILS_PULSE_TABLES` or `SENTINEL_COLUMNS`: the schema check would pause tracking on installs that do not use Cloud. The dummy app carries both table scripts (`rake sync_test_schema`) and an install migration for each.

## Rules inside a migration

- **Never use model classes in `up` for data changes.** `Model.where(…).update_all` checks out a connection from the model's pool; on a separate-database SQLite host that pool cannot see DDL from the migration's own transaction and the migration rolls back. Use `execute(<<~SQL)`.
- Guards on every DDL statement. Hosts run migrations twice more often than you expect (branch switches, restored databases, a retried release phase).
- Irreversible data migrations say so in `down` and in the changelog, and the changelog tells users to back up first.
- A migration that needs a post-migrate task (like `rails_pulse:migrate_routes`) must be safe to run without it, and the dashboard must tell the user the task is outstanding. `Route` action backfill is the existing example: the migration adds columns, the task fills them, `rails_pulse:status` and a dashboard banner report until it is done.
- Adapter-specific DDL lives in `lib/rails_pulse/route_indexes.rb`, not inline. MySQL older than 8.0.13 and MariaDB older than 10.11 are refused there; the table script makes that check before it creates anything, since MySQL cannot roll back the tables a later failure would leave behind.
- MariaDB has no functional indexes, so `rails_pulse_routes` has one more column there, `path_without_action`, which the database computes. It is not in the table script, and no query may list a column set that assumes it is present or absent.
## What the upgrade generator does

`lib/generators/rails_pulse/upgrade_generator.rb`, run by users after `bundle update`:

1. Reads single vs separate database from `RailsPulse::Installers::DatabaseSetup` (`--database=` overrides). An app counts as installed when `rails_pulse_routes` and `rails_pulse_requests` exist. It stops with instructions, and exit status 1, when `config/database.yml` has a `rails_pulse` database that `config.connects_to` does not point at and the primary has no tables, or when the separate database's entry has no `migrations_paths`.
2. Moves an app installed before 0.5.1 to the current layout (next section).
3. Copies migrations from `db/rails_pulse_migrate/` that the host does not have, matched by name with timestamps ignored. Each copy gets a fresh timestamp so it sorts after everything already in the host's migrate folder — in particular after an install migration that a fresh database (production replay, review app) has not run yet; the gem's own timestamps predate any host's install migration.
4. If none are missing, compares the host's tables to the gem's table script (`detect_missing_columns`) and writes a migration for any gap. This is the safety net for hosts whose migration history is inconsistent.
5. Reports migration files present but not run, and an outstanding route backfill.
6. Syncs new settings into `config/initializers/rails_pulse.rb` (`ConfigUpdater` parses the generator template, so a new option must appear in the template, commented or not, to reach upgraders).
7. Prints next steps, ending with "restart all processes together".

`rails rails_pulse:status` (`lib/rails_pulse/tasks/status_reporter.rb`) reports the same state read-only and exits 1 when something needs action.

## Apps installed before 0.5.1

Before 0.5.1 the install generator copied `db/rails_pulse_schema.rb` into the app. A single database got an install migration that loaded it. A separate database got no migration: rake hooks on `db:prepare`, `db:setup` and `db:test:prepare` loaded the script, and `schema_dump: false` kept Rails from dumping over it. The upgrade generator converts both:

- **Install migrations that load a table script are rewritten in place**, under the same version, to create the tables themselves, and the scripts are removed. A database that already ran the migration is unaffected. The rewrite is required on a separate database: the script creates tables through the models' connection while the migration holds a transaction on its own, which locks SQLite.
- **An app with tables and no install migration gets one**, numbered just before the earliest Rails Pulse migration in its folder, because those alter the tables it creates. Every separate database installed before 0.5.1 is such an app. Rails runs it on the next migrate and it does nothing. Its `down` raises instead of dropping tables, since they and their data were there before it.
- **An install migration that sorts after a copied migration is renumbered to just before it.** Upgrade generators before 0.5.1 copied migrations under the gem's own timestamps, which can predate the app's install migration; a database built from the migrations alone then ran them against tables that did not exist. Existing databases run the renumbered migration once more, where it does nothing.
- **`schema_dump: false` is removed from the Rails Pulse entry in `config/database.yml`.** With it, Rails has no dump for the database, and `db:schema:load`, `db:setup` and `db:test:prepare` leave it empty; on Rails 7.2 `db:prepare` raises on a new database. After the next migrate Rails writes its own dump to `db/rails_pulse_schema.rb` (or `db/rails_pulse_structure.sql`) and builds new environments from it. When the generator cannot find the line (an entry built with ERB or a YAML alias), it says so, and `rails_pulse:status` reports it as an action.

Until an app has run the upgrade, the hooks in `lib/tasks/rails_pulse.rake` keep working for it. They act only when `db/rails_pulse_migrate` has no install migration and `db/rails_pulse_schema.rb` is our table script (`rails_pulse_table_script_builds_database?`). Both conditions matter: with the migration present Rails builds the database, and once Rails has dumped to that path, loading the file from a hook would create the tables in whichever database is connected. The hooks and `db:schema:load_rails_pulse` are to be removed in 1.0.

`db:prepare` has a second prerequisite that stays useful after the upgrade, `db:schema:keep_rails_pulse_data`. The hooks before 0.4.2 built the separate database without a `schema_migrations` table, and Rails' `db:prepare` takes a database without one for a new database and loads the schema dump over it, dropping every table in the dump first. A server that receives the upgraded app's files still has such a database, so the prerequisite creates the empty `schema_migrations` table wherever the Rails Pulse tables exist without it, and Rails migrates instead.

For an app that has not run the upgrade `db:prepare` has a prerequisite that runs before Rails migrates. It finds each empty Rails Pulse database `db:prepare` is about to migrate (in development that includes test), creates it if needed, loads the table script and records the migrations in `db/rails_pulse_migrate` as applied. The load records them only on a fresh database, which is one where `rails_pulse_routes` did not exist before the load. On an existing database the script still creates any table that is missing but records nothing, and `db:migrate` applies the pending migrations.

## Separate database hosts

`RailsPulse::Installers::DatabaseSetup` (`lib/rails_pulse/installers/database_setup.rb`) is the one place that answers which database Rails Pulse uses, its name, its migrations folder and the commands that migrate and prepare it. It reads `config.connects_to` and the models' connection, never `config/database.yml` by hand. The generators, `rails_pulse:status`, the schema check and the rake tasks all ask it, so they cannot disagree; use it for anything new.

A database counts as separate when the models' database is not the app's primary one. `config.connects_to` alone does not decide it: an app with a read replica may point it at its own primary, and its migrations stay in `db/migrate`.

`config.connects_to` reroutes every model; without it the separate database is created and stays empty. `rails generate rails_pulse:install --database=separate` sets it in the initializer. An app that has the database entry and not the setting is reported by `rails_pulse:status`, the upgrade generator and the dashboard's schema page, each naming the setting instead of suggesting an upgrade. `database_tasks` must stay enabled on the `rails_pulse` entry so Rails migrates and prepares it. `SummaryService` opens its transaction on the Rails Pulse connection, not the primary; anything else that writes in a transaction must do the same.

## Testing migrations

- `rake test` excludes `test/migrations/` and runs it afterwards in its own process, because the upgrade test rebuilds the database from a v0.2.7 snapshot and destroys fixtures for anything that follows. Never run a bare `rails test` across the repo.
- `test/migrations/schema_load_migration_recording_test.rb` covers the pre-0.5.1 hooks' recording rule from a fresh database and from the v0.3.3 baseline.
- Baselines live in `test/support/schemas/` (`v0_2_7`, `v0_3_1`, `v0_3_2`, `v0_3_3`). Add one when a release has a schema no existing baseline covers.
- `bin/test_separate_database_upgrade` boots the dummy app with `config.connects_to`, loads a baseline into the separate database and runs upgrade generator (which must add the install migration), `db:migrate:rails_pulse`, `rails_pulse:migrate_routes` and `rails_pulse:status` end to end. CI runs it on SQLite and PostgreSQL when install or upgrade code changes and on every push to `main`; run it locally before any release that adds a migration.
- `bin/test_upgrade_from_releases` installs released versions of the gem from RubyGems into a temporary app, the way each release's instructions said to, stores a route, switches the app to this checkout and follows the steps the upgrade generator prints. It checks the data survives in development and on a production database that only receives the committed files, that the upgraded tables match a new install's (columns, indexes, foreign keys), that a second upgrade changes nothing, and that new databases build from Rails' dump and from the migrations. Layouts: single, separate, `unconnected` (a `rails_pulse` database entry with no `config.connects_to`, which the instructions before 0.4.0 produced), and `replica` (`config.connects_to` naming the app's own primary database and its read replica). `VERSIONS` takes releases, or a chain such as `0.4.0>0.5.0` to pass through an intermediate release's own generator. Needs network access for the first run. Add the release just published to `DEFAULT_VERSIONS` when cutting a release.
- `bin/test_database_prepare` writes a temporary host app, installs with the real generators and runs `db:prepare` against missing, empty and already prepared databases. It covers a new separate-database install, one installed before 0.5.1 (with its hooks, then after the upgrade, which must remove `schema_dump: false`) and a single database, each with the Cloud tables, and checks that a database built from Rails' dump matches one built from the migrations. CI runs it on SQLite and PostgreSQL when install or upgrade code changes and on every push to `main`.
