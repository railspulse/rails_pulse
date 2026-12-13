# Thresholds are relative to each subject's own baseline

_Recorded 2026-12, before 1.0._

`route_thresholds`, `query_thresholds` and `job_thresholds` default to `:auto`. Each route, query and job is then slow above its own baseline P95 (decision 0023), very slow at twice that and critical at four times (`RailsPulse::Thresholds`). One set of fixed lines cannot fit an application whose API calls take 40ms and whose reports take 8 seconds: lines that suit the reports never flag the API, and lines that suit the API flag every report. Asking each host to tune three hashes, which most never do, leaves the defaults judging everything.

The P95 is first raised to a noise floor (50ms for routes, 5ms for queries, 100ms for jobs), so a query that usually takes 1ms is not very slow at 2ms. A baseline counts only once it rests on three days and 100 observations; before that, and for a subject with no baseline at all, the old fixed defaults apply. A threshold hash still applies one set of lines to every subject of its kind, filled from the defaults where it leaves a key out. Under a route hash, individual requests keep using `request_thresholds`.

Critical is a multiple, not a fixed number. A fixed critical line would bring back the problem for the worst cases: what is critical for an API response is normal for a report.

The lines are applied in SQL as well as in Ruby, because the duration filters and the requests table's status sort cover rows from many subjects at once. `Thresholds.status_sql` returns a correlated subquery against the subject's row that yields the performance status (0 healthy to 3 critical) from its baseline, and falls back to the fixed defaults when the subject has no trusted baseline. The subquery reads one row by primary key, uses only `CASE` and arithmetic so it is the same on SQLite, PostgreSQL and MySQL, and needs no change to the joins of the queries it is added to. The filters therefore pick a line ("slow", "very slow", "critical"), not milliseconds; a show page labels them with its subject's own milliseconds.

Rejected: lines from a percentile other than P95. P90 flags one request in ten as slow, which is noise in a list of requests; P99 is too unsteady on a quiet route to anchor three lines.

Rejected: keeping the threshold suggestions (`ConfigRecommendations`) that proposed better fixed hashes from a period's traffic. They tuned one set of lines for every subject, which is the problem automatic lines remove, and they shipped advice to paste into an initializer that the defaults now make unnecessary.

The costs: a subject that is always slow is never slow against itself, so automatic lines surface what got worse, not what was always bad (the Total time ranking answers the second question); lines are up to a day old, since baselines are rebuilt daily; and a new route, query or job is judged by the fixed defaults for its first three days.
