---
title: "The run registry and approval"
subtitle: "Runs as first-class records: listed, approved, applied, resumed, found by state"
brand: plain
---

# Where this comes from

The workflow a user interface will sit on needs to know what runs exist and where each stands. Today a run is a directory `<runs_dir>/<UTC stamp>-<op>/` holding `plan.json`, `audit.jsonl`, then after apply `journal.jsonl` and `result.json` (`Odoo::Ops::Context::run_dir`, `bin/oom-ops` `cmd_run`/`cmd_apply`, `Odoo::Ops::Runner::apply`). Nothing lists them, nothing records who approved a plan, and `apply` is open to whoever can run it. Read those three files, `Odoo::Ops::Plan` (fingerprint, `to_hash`), `Odoo::Ops::Result`, `Odoo::Ops::Journal`, `docs/OPS.md` "The cycle", and `t/11-ops-framework.t`.

# The registry

`Odoo::Ops::Runs` reads a `runs_dir` and answers runs as records, without a database: each run directory is the record and a small `run.json` written beside the plan is its index entry (created by `run`, updated at each step; the registry rebuilds a missing `run.json` from the files present, so older runs still list).

A run record:

```json
{ "id": "20261013154501-core.import", "op": "core.import", "instance": {"url":"…","db":"…","login":"…"},
  "params": {...}, "planned": {"at": "2026-10-13T15:45:01Z", "by": "sjm"},
  "fingerprint": "…", "buckets": {"create": 3, "held-rule": 1}, "changes": 4,
  "state": "planned",
  "approval": null,
  "applied": null,
  "result": null,
  "expires": "2026-10-14T15:45:01Z" }
```

States, in order: `planned` → `approved` → `applied` (with `result.ok` true or false; `failed` is `applied` with `ok` false and `stopped_by`) → optionally `reverted` (a revert run names the run it undoes in `reverts`). Also `expired` (a planned or approved run past `expires`, default 24 hours from planning, configurable `plan_ttl` in the config) and `superseded` (a later plan of the same op, instance and params exists). `by` is the config's `actor` (the OS user when unset), as the audit already records.

API: `Odoo::Ops::Runs->new(dir => $runs_dir)`; `list(%filter)` (by `op`, `state`, `instance`, `since`, newest first), `get($id)`, `record($id)` → the hash above plus `paths` (plan, journal, result, audit), `approve($id, by => ..., note => ...)`, `mark_applied($id, $result)`, `mark_reverted($id, $by_run)`. `oom-ops runs [--state S] [--op O] [--since D]` prints a table (id, op, state, buckets summary, planned by/at, approved by/at) and `--json` the records; `oom-ops show <run-id>` prints the record with its paths and the plan's notes and held rows.

# Approval

`oom-ops approve --conf C --plan <plan.json> [--note "..."]` records `approval: { at, by, note, fingerprint }` in `run.json` after checking the plan's fingerprint and instance match the config. `oom-ops apply` then refuses a plan that is not approved (`refused`, code `unapproved`, naming the run) unless the config says `approval = none` (the default stays `required`; existing tests set `approval = none` in their config or call the approve API first - choose the smaller change and apply it to every test and to `docs/examples`). Apply also refuses an `expired` plan (`refused`, code `expired`) and records `applied: { at, by }`. A plan whose fingerprint differs from the approved one is refused `approval-stale`. The Runner's own refusals (read-only, instance, already applied, stale) stay as they are.

In-process callers (`Odoo::Ops::Runner->apply`) get the same gate: `apply` consults the run record for the plan's directory when one exists; a plan applied from a directory with no `run.json` and `approval = required` is refused the same way, so a program approves through the API first.

# Resume

A run whose apply stopped (`stopped_by` set) can be resumed: `oom-ops resume --conf C --run <id>` plans a new run holding only the changes the journal did not complete (`not_attempted`, and the `failed` one first), with the before-images re-read so staleness is checked; it records `resumes: <id>` and the original records `resumed_by`. Re-planning from the original plan file keeps its change keys, so the new journal lines can be matched to the old. Holds and skips are not carried.

# Documentation and tests

`t/31-runs.t`: the registry over a temp runs dir with planned, approved, applied, failed and expired runs (clock injected), filters, `approve`/`apply` gate refusals by code, resume producing the right subset, `run.json` rebuilt when missing. `bin/oom-ops` subcommands tested through `t/11` or a new `t/32-cli-runs.t` by invoking the script. `docs/OPS.md` "The cycle" gains approve, runs, show, resume and the states; `docs/use-cases/lazysite.md` one paragraph (the registry is what a page lists); the 0.09 changelog bullet (open the entry as `0.09 UNRELEASED` at the top if absent, same shape as 0.08).

# Out of scope

A database, roles (who may approve - a later grants piece), scheduling, any UI.
