# A named CLI profile is its own file beside `~/.rails-pulse`, and one MCP server speaks for one profile

A team running Rails Pulse in more than one environment needs the CLI and MCP server to hold credentials for each. `rails-pulse configure --profile staging` writes `~/.rails-pulse.staging`; `--profile staging` or `RAILS_PULSE_PROFILE=staging` reads it. The default file is never rewritten and keeps its flat `url` / `token` / `mount_path` shape, so an install with one environment sees no change, and every file still holds exactly one token at mode 0600. `RAILS_PULSE_CONFIG` moves the default file and the profiles follow it. `rails-pulse configure --list` finds profiles by listing that directory (`CLI::Config.profiles`).

One file with named sections, as the AWS and Stripe CLIs keep, was rejected. It changes the shape of a file people already have, which means reading both shapes for good or migrating on first write, and it puts every environment's token behind one read.

Storing the name of an environment variable in place of a token was rejected for now. It protects a token at rest only when something else already supplies the variable, and a setup that has that can export `RAILS_PULSE_URL` and `RAILS_PULSE_TOKEN` directly.

Credentials are chosen by the first of these that applies (`CLI::Config.load`):

1. `--profile NAME`. It is used alone: a URL, token or mount path in the environment is ignored, because mixing them would point a named profile at a different app.
2. `RAILS_PULSE_URL` and `RAILS_PULSE_TOKEN` together, so a CI job that exports them is unaffected by a profile variable left in the shell.
3. `RAILS_PULSE_PROFILE`, which chooses the file that fills in whatever the environment leaves unset.
4. `~/.rails-pulse`.

A profile that has no file is an error naming the file and the command that creates it, never a fall back to the default: a mistyped `--profile prodution` must not quietly query whatever the default file points at.

The MCP server takes its profile when it starts (`rails-pulse mcp --profile staging`) and has no per-call profile argument. An agent working across environments registers one server per environment, so the server's name on each tool call says which app answered. A per-call argument would let a single omitted parameter send a production question to staging.

A profile named `production`, `staging`, `development` or `test` claims an environment, and the capabilities endpoint says which one answered, so a disagreement is reported (`CLI::Config.environment_mismatch`): on stderr after a CLI command, before saving in `configure`, and as a `warning` at the top of `rails_pulse_coverage`, the tool an agent is told to call first. Any other profile name claims nothing and costs no extra request. The CLI checks after the command so that an unreachable app fails once.

The app reports `Rails.env`, and a staging copy commonly runs with `RAILS_ENV=production`, so a `staging` profile would disagree on every command. `configure` therefore records the environment the app reported in the profile's file (`environment:`), warning at that moment when it differs from the name. Saving is the acknowledgement: afterwards the name and the recorded environment are both accepted, and a command warns only when the app reports something else, which is the case worth interrupting for (the URL now reaches a different app). Running `configure` for the profile again repeats the check from the name alone. It stays a warning and the command still runs. The default file never carries the key.

Dropping the per-command check and warning only in `configure` and the coverage tool was rejected: it would miss a profile whose URL is later repointed. A flag to silence the warning was rejected as a second thing to remember.
