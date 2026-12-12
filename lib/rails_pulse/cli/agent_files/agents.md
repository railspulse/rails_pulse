# Rails Pulse — Agent Integration

Rails Pulse gives AI coding agents read access to a Rails application's performance data: requests, SQL queries, background jobs, exceptions and deployments, all from the application's own database. Two interfaces, one token.

## MCP server

```
rails-pulse mcp
```

The server needs the `mcp` gem, which Rails Pulse does not depend on: add `gem "mcp", "~> 1.0"` to the application's Gemfile (a development group is enough), or `gem install mcp` when running `rails-pulse` outside Bundler.

**Claude Code** (`~/.claude.json`):
```json
{
  "mcpServers": {
    "rails-pulse": {
      "command": "rails-pulse",
      "args": ["mcp"],
      "env": {
        "RAILS_PULSE_URL": "https://myapp.com",
        "RAILS_PULSE_TOKEN": "your-token"
      }
    }
  }
}
```

**Cursor** (`.cursor/mcp.json`):
```json
{
  "mcpServers": {
    "rails-pulse": { "command": "rails-pulse", "args": ["mcp"] }
  }
}
```

**More than one environment.** Save each with `rails-pulse configure --profile NAME`, then register one server per environment so the server's name says which app a tool call reached:
```json
{
  "mcpServers": {
    "rails-pulse-production": { "command": "rails-pulse", "args": ["mcp", "--profile", "production"] },
    "rails-pulse-staging": { "command": "rails-pulse", "args": ["mcp", "--profile", "staging"] }
  }
}
```
`rails_pulse_coverage` names the application and environment that answered, and carries a `warning` when a profile named after one environment reached another.

### Tools

All tools are read-only. Each returns a `summary` and `next_steps`.

| Tool | Purpose |
|------|---------|
| `rails_pulse_routes` | Discover endpoints with request volume, latency and errors |
| `rails_pulse_slow_requests` | Slowest endpoints for a period |
| `rails_pulse_coverage` | What has been recorded, how recently, and any collection gaps |
| `rails_pulse_errors` | Recent errors grouped by endpoint |
| `rails_pulse_exceptions` | Exception groups with status, count, location and latest message |
| `rails_pulse_exception` | One group's recent occurrences with backtraces, request and params |
| `rails_pulse_endpoint` | Deep performance profile of one endpoint |
| `rails_pulse_queries` | Most expensive SQL queries with N+1 detection |
| `rails_pulse_jobs` | Background job health and recent failures |
| `rails_pulse_deployments` | Recent deployments with timing, metadata and a before/after comparison |
| `rails_pulse_insights` | What needs attention over one hour, day, week or month, and threshold suggestions |

Every tool that takes a `period` also takes `since` and `until` as ISO 8601 timestamps, read as UTC when no zone is given, and echoes the bounds it measured back as `window`. `period` itself is only `last_hour`, `last_24_hours` or `last_7_days` (plus `all` on `rails_pulse_exceptions`); any other window is `since`/`until`. `rails_pulse_insights` instead reads one whole summary period (`period`: `hour`, `day`, `week` or `month`, and `at` for a time inside it), so its P95s are exact. Use them to compare two fixed windows — the 24 hours before a release against the 24 hours after — rather than a relative period that moves between calls.

## Rails Pulse Cloud MCP

With Rails Pulse Cloud, a hosted MCP server at `https://mcp.railspulse.com` adds a year of history, deployments and their regression checks, alerts and uptime. Connect it with an MCP key from Profile → API keys, sent as `Authorization: Bearer rpc_…`. Its tools are `rails_pulse_cloud_applications`, `_health`, `_trends`, `_deployments`, `_compare`, `_alerts` and `_uptime`. Each answer's `local` entry names the `rails_pulse_*` tool and arguments that find the same detail locally. If no `rails_pulse_cloud_*` tools are available, ignore this section and the Cloud step below.

## CLI

The `rails-pulse` CLI works without MCP. Append `--json` for structured output.

| Command | Description |
|---------|-------------|
| `rails-pulse routes list` | Tracked routes (`--since` adds request stats) |
| `rails-pulse requests list` | Recorded requests with status and time filters |
| `rails-pulse queries list` | SQL queries (`--since` adds timing stats) |
| `rails-pulse jobs list` | Background jobs: lifetime stats, or one window's with `--since` / `--until` |
| `rails-pulse job_runs list` | Individual job runs with errors |
| `rails-pulse exceptions list` | Exception groups with status and occurrence counts |
| `rails-pulse exceptions show ID` | One group with backtraces and recent occurrences |
| `rails-pulse deployments list` | Recorded deployments, most recent first, with each one's comparison |
| `rails-pulse coverage show` | What has been recorded, how recently, and any collection gaps |
| `rails-pulse insights show` | What needs attention over one period, and threshold suggestions |

Common flags on every list command: `--limit N` (1 to 500, default 25), `--offset N`, `--json`, `--since TIME` / `--until TIME` (ISO 8601; no zone means UTC).

## Authentication

Set `RAILS_PULSE_URL` and `RAILS_PULSE_TOKEN` (the application's `config.api_token`), or run `rails-pulse configure` to write `~/.rails-pulse`. That token is read-only; recording a deployment needs `config.deployment_token`, which these tools do not carry.

For more than one environment, `rails-pulse configure --profile staging` saves a named profile to `~/.rails-pulse.staging`, and any command takes `--profile staging` (or `RAILS_PULSE_PROFILE=staging`). `rails-pulse configure --list` shows the saved profiles. A profile named `production`, `staging`, `development` or `test` warns on stderr when the app it reaches reports an environment other than its name or the one it reported when the profile was saved.

## Investigation pattern

1. Pin the time window to a deployment (`rails_pulse_deployments`); its `comparison` says whether response time or error rate got worse in the hour after it
2. Identify slow or failing endpoints (`rails_pulse_insights` for the last day or week, `rails_pulse_slow_requests` for any window); resolve names with `rails_pulse_routes`
3. Profile the suspect endpoint (`rails_pulse_endpoint`)
4. Check errors (`rails_pulse_errors`)
5. Inspect SQL and jobs (`rails_pulse_queries`, `rails_pulse_jobs`)
6. Correlate with source code: pass the endpoint's `route_id` to `rails_pulse_queries` for the SQL inside it and the file and line each query came from
7. Fix, deploy, and re-check the same endpoint

With Rails Pulse Cloud connected: detect with `rails_pulse_cloud_health`, understand with `rails_pulse_cloud_deployments` and `rails_pulse_cloud_trends`, investigate with the `local` lookup each one returns, fix, then verify with `rails_pulse_cloud_compare` on the fix's revision. It answers `better`, `worse` or `unchanged` for each metric.
