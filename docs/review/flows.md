# Review flow map — SQL-Server-Row-Version-Demo

The thorough code review (`claude-sessions/standards/code-review.md`) uses this map. A **file pass** reads every file. A **flow pass** traces each flow below end to end, through every file it crosses, and checks the invariants listed against it. When a reviewer finds a flow that is missing, they add it here in the ledger PR.

The repo is a T-SQL demo, not a library: numbered scripts run in order against `AdventureWorks2022`, a bash test that runs them against a throwaway SQL Server container, and the repository's CI and maintenance tooling. There is no package and no release, so there is no packaging flow.

## Areas

A file belongs to the first area whose pattern it matches.

| # | Area | Paths | Files | Lines (approx.) |
|---|---|---|---|---|
| 1 | all | everything: `example/`, `tests/`, `docs/`, `changelog/`, root `*.md`, `LICENSE`, `.github/`, `.githooks/`, `scripts/`, `.gitattributes`, `.gitignore` | 45 | 2.9k |

## Invariants

| Id | Name | Meaning |
|---|---|---|
| I1 | no-missed-change | After `2 - Update Table.sql`, every committed insert, update and delete in `Demo.Source` is in `Demo.Destination`. Rows at or above `MIN_ACTIVE_ROWVERSION()` (`@UpperBound`) are left for the next run, never skipped for good; a change committed between the run's reads makes a row at most stale, never missing. |
| I2 | atomic-update | Step 2 runs under `SET XACT_ABORT ON` in one transaction; a failure part-way leaves `Demo.Destination` exactly as it was. |
| I3 | repeatable | Steps 2 and 3 can be run any number of times: step 3 adds a distinct person each run (next free `BusinessEntityID`, new `rowguid`) and makes a real update, and step 2 is idempotent when nothing changed. |
| I4 | self-contained | Setup creates and teardown drops only the `Demo` schema and its objects (keys on `rowguid`, `Version` / `SourceVersion` indexes); nothing else in `AdventureWorks2022` is touched. |
| I5 | test-faithful | `tests/run-example-01.sh` fails on any mismatch it checks (counts, content diff, stale `SourceVersion`, open-transaction and concurrent-write cases) and on any `sqlcmd` error (`-b`, `set -euo pipefail`); the stub database covers the columns the scripts use. |
| I6 | docs-truth | The root README and the example ReadMe describe exactly what the scripts do and what the test checks. |
| I7 | fail-closed | A CI or maintenance workflow that cannot evaluate fails instead of passing; actions are SHA-pinned with least-privilege permissions, and secrets in workflows belong to throwaway containers only. |

## Flows

| Id | Flow | Path | Invariants |
|---|---|---|---|
| F1 | Setup | `1 - Setup.sql` → `Demo.Source` (copy of `Person.Person`, PK on `rowguid`, `Version rowversion`, index) → empty `Demo.Destination` (`SourceVersion BINARY(8)`, PK, index) | I4 I6 |
| F2 | Incremental update | `2 - Update Table.sql` → `@CurrentMaxVersion` from `Demo.Destination` → `@UpperBound = MIN_ACTIVE_ROWVERSION()` → single read into `#Changes` → delete old copies → insert from `#Changes` → delete rows gone from source → commit | I1 I2 I3 |
| F3 | Modify and re-run | `3 - Modify Data.sql` (insert next person, retitle the Crystal rows) → `4 - Run Update Table Again.sql` (pointer back to step 2) → step 2 | I3 I1 |
| F4 | Teardown | `5 - Teardown.sql` → drop indexes, tables, schema | I4 |
| F5 | SSMS project | `SQL-Server-Row-Version-Demo.ssmssqlproj` → lists the numbered scripts in Solution Explorer | I6 |
| F6 | Example test | `tests.yaml` (SQL Server 2022 service container, pinned digest) → `docker cp` → `tests/run-example-01.sh` → `tests/stub-adventureworks.sql` → steps 1-5 with checks after each, re-run, delete, open-transaction (`READ_COMMITTED_SNAPSHOT ON`), forced-failure rollback and concurrent-write cases | I5 I1 I2 I3 |
| F7 | Repo CI and maintenance | `codeql.yaml`, `scorecard.yaml`, `secrets-scan.yaml`, `changelog.yaml` + `scripts/changelog.ps1` + `changelog/unreleased/`, `security-alerts.yml` + `scripts/security-alerts.ps1`, `dependabot.yml`, `.githooks/pre-commit` | I7 |
