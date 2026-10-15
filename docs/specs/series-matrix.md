---
title: "Series matrix: what OOM offers on which Odoo series, and how that is known"
subtitle: "One file of record, one command that renders it, one test that keeps it honest"
brand: plain
---

# Where this comes from

The owner, 2026-10-15: "somewhere there should be a helper that shows a matrix of what is available for what version."

Today the answer is spread over `docs/TEST-RESULTS.md` (every live run), the `Series` blocks in module documentation (`lib/Odoo/Ops/Comms/Send.pm`), the profile and behaviour directories (a pack exists for a series when `profiles/<pack>/<series>.yaml` does) and `docs/MAPPER-SPEC.md` section 9 (facts). A person, and more so an agent choosing what to call, needs it in one place and in one shape.

Read first: `docs/specs/README.md`; `lib/Odoo/Ops/Registry.pm` (what an operation declares); `lib/Odoo/Ops/Profile.pm` and `lib/Odoo/Ops/Behaviour.pm` (how the installed tree finds `profiles/` and `behaviours/`: source tree, then `/usr/share/odoo-oom`); `bin/oom-ops` (subcommand shape, `--json` where it exists); `docs/TEST-RESULTS.md` in full, because it is the only admissible evidence for a `live` grade.

# The file of record

`matrix.yaml` at the repository root, shipped to `/usr/share/odoo-oom/matrix.yaml` (`debian/libodoo-oom-perl.install`), found the way profiles are found. Its shape:

```yaml
series: [16, 17, 18, 19, 20]
grades:
  live:       proved on that series by a named live test or run, on a date
  source:     written from that series' source, not run against it
  not-probed: nothing known; the operation does not refuse, it has not been tried
  refused:    the operation refuses that series by name
  n/a:        the series does not have the feature at all
rows:
  - name: mailing.send
    kind: operation            # operation | transport | tool | feature
    16: { grade: live, evidence: "t/85-mailing-live.t 2026-10-15" }
    17: { grade: refused, evidence: "no profiles/mailing/17.yaml" }
    18: { grade: refused, evidence: "no profiles/mailing/18.yaml" }
    19: { grade: refused, evidence: "no profiles/mailing/19.yaml" }
    20: { grade: not-probed }
  - name: transport.json2
    kind: transport
    16: { grade: n/a, evidence: "/json/2 exists from 19 (MAPPER-SPEC 9, V5)" }
    ...
```

Rows: every registered operation (`Odoo::Ops::Registry->names`), the four transports (`jsonrpc`, `xmlrpc`, `session`, `json2`), the `oom-accounts` subcommands as `tool` rows (`accounts.provision`, `accounts.probe`, `accounts.rotate`, `accounts.handover`, `accounts.list`, `accounts.upgrade`), and the cross-cutting features as `feature` rows (`behaviours` per model is too fine: one row `behaviours` whose evidence names the models with a file for that series; `approval-gate`, `revert`, `totp`, `api-key-as-user`, `portal-user`). A series absent from a row is `not-probed`.

The first fill is derived, not invented: `live` only where `docs/TEST-RESULTS.md` records a run on that series naming the test or the run and the date (quote it in `evidence`); `source` only where a module's own documentation says it was written from source and not probed (today: 17 in `Comms::Send`, and the behaviour files for 17 and 18 marked inherited); `refused` where the code refuses by name (a pack with no profile for the series, `transport.json2` below 19, `core.user totp` where the module says so); `n/a` where the feature does not exist on the series (MAPPER-SPEC 9 is the source: `/json/2`, `stock.package` rename does not change availability, 90-day key cap is a fact not a grade); everything else `not-probed`, including all of 20 and most of 17. Where the agent is unsure the grade is `not-probed`: an unknown written as known is the one failure this piece must not have.

# The command

`oom-ops matrix` (no config needed) renders the file:

```
operation          16    17    18    19    20
core.check         live  src   live  live  -
mailing.send       live  ref   ref   ref   -
transport.json2    n/a   n/a   n/a   live  -
```

Legend under the table (`live`, `src` = source, `ref` = refused, `n/a`, `-` = not probed). Options: `--series 16` lists only the rows and their grade for that series (what an agent asks before planning: "what can I do on this instance?"); `--kind operation|transport|tool|feature`; `--pack mailing`; `--name mailing.send` prints the row with its evidence lines; `--verbose` adds evidence to every cell; `--json` prints the rows as a list (the shape an agent reads). With `--conf <ops conf>` the command reads the instance's series through the client (as `oom-ops doctor` does) and prints that series' column with a first line `series 16 (demo16)`, so the question "what works here" has a one-command answer.

# The test that keeps it honest

`t/43-matrix.t`: the file parses; every registered operation has a row and every `operation` row names a registered operation (so a new operation without a row fails the suite, which is the point); every row has every series from `series:` with a known grade; a `live` cell has an `evidence` string that names a test file that exists or a `docs/TEST-RESULTS.md` heading date; a pack operation's cell is not `live` or `source` on a series without `profiles/<pack>/<series>.yaml`; a `refused` cell has evidence; `oom-ops matrix --json` round-trips. The two `docs/specs/README.md` live instances are not touched: this piece is offline.

# Documentation

`docs/OPS.md`: a section "What runs where" pointing at the command, the file, and the rule for adding a row (a new operation's spec says which series it was proved on; the merge adds the row; a live run on a new series upgrades the cell with the test and date). `docs/USAGE.md`: the one-line answer for an agent (`oom-ops matrix --conf <conf> --json`). `debian/changelog`: a line under `0.12 UNRELEASED` (open it at the top if absent; another piece is being built at the same time and will also add lines there: write yours as its own bullet). `t/00-load.t` for any new module (`Odoo::Ops::Matrix`). The man page of `oom-ops` if it lists subcommands.

# Out of scope

Grading per field or per behaviour row, automatic upgrade of a cell by a live test run (a later piece may have live tests write their evidence), and any probe of a live instance beyond reading its series for `--conf`.
