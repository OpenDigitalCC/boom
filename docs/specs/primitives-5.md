---
title: "After the fifth try-out, the operations: core.archive, core.read, the skeleton as a file, the transition in the plan, the stored copy's name, the matrix with both flags, a reprint as a refusal"
subtitle: "Items 5, 6, 7, 9, 10, 11, 15 of the fifth try-out (docs/use-cases/mailshot.md, 'Fifth try-out, with the guide only (0.17)')"
brand: plain
---

# Where this comes from

The fifth try-out ended with a partner and two products it could not revert (Odoo's counters and the stock moves a confirm leaves) and no named operation to archive them; it read records back only through an import's `--check`; the state operations' plans did not print the transition; `core.skeleton` printed JSON where the guide promised a file; `stored` was an id where the guide said a name; `matrix` refused `--conf` beside `--series`; a reprint onto an existing file was a usage error though the call was right. This piece is the operations' share. Two other pieces run in parallel: `docs/specs/runner-3.md` (the runner and the registry: do not touch `Runner.pm`, `Runs.pm`, `Behaviour.pm`, `behaviours/`, `bin/oom-ops`'s `runs`, `withdraw`, `resume`) and `docs/specs/guide-6.md` (do not touch `docs/AGENT-GUIDE.md`, `docs/use-cases/documents.md`, `t/47`); a fourth, `docs/specs/take-reset.md`, is in build on `core.user` and `oom-accounts` (do not touch them). Read first: `docs/specs/README.md`; the try-out section (the items, verbatim); `lib/Odoo/Ops/Core/Skeleton.pm`, `Fetch.pm`, `Report.pm`, `Import.pm` (how a record is named: `record=` id or `field=value`); `lib/Odoo/Ops/Documents/Common.pm` (the plan's change and summary); `lib/Odoo/Ops/Matrix.pm`, `matrix.yaml`; `bin/oom-ops` (`matrix`, `skeleton`/`mapping-skeleton`, the plan summary printer); `lib/Odoo/Ops/Mailing/Archive.pm` (an archive that exists, for one model); `t/23-core-skeleton.t`, `t/43-matrix.t`, `t/44-cli-ergonomics.t`, `t/48-core-report.t`, `t/49-documents-pack.t`.

# core.archive and core.unarchive (item 5)

`core.archive`: `model` (required), `record` (as `core.fetch`: an id or `field=value`) or `ids` (comma-separated); one change per record in bucket `archive`, through Odoo's own `action_archive` (the ruling: never a write of `active`), holds `already` (inactive), `unknown-record`, `no-active-field` (the model has no `active`); undo is `action_unarchive`; apply reads `active` back. `core.unarchive` the mirror (`archived=1` on the read so an inactive record is found). `mailing.archive` stays as it is (its own holds) and OPS.md says `core.archive` is the general one. The revert's `referenced` and `changed-since` fix lines, where the record is a create being undone, end with `or archive it: oom-ops run core.archive --conf <conf> --set model=<m> --set ids=<id>` (that string lives in the runner's reason: coordinate by writing it exactly so, the runner piece will not touch the fix wording).

# core.read (item 9)

`core.read`: `model` (required), `domain` (a JSON domain, default `[]`), `fields` (comma-separated; default `id,display_name` plus the model's `state` when it has one), `ids`, `limit` (default 80), `order`, `archived` (include inactive). Rows as Odoo returns them, with many2one as `[id, name]` folded to `id` and `<field>_name`; a `fields` block from `fields_get` for the fields asked (the `--schema` form). Refusals: an unknown model or field by name (`usage`, with the fix naming `oom-ops describe core.read` or `fields_get`). Read scope: the model's `search_read` and `fields_get` only. `describe` says it is the plain read and that an import's `--check` is not. The matrix gets its row (live on 16, 18, 19).

# The transition in the plan (item 7)

The state operations' change carries `before` and `after` states and the record's display name, and the plan summary and `oom-ops show` print `sale.order 135 (S00134): draft -> sale` (one line per change under the summary, as the created ids are printed after an apply). `Documents/Common.pm` builds it; `bin/oom-ops`'s summary printer prints a change's `transition` line when present (a generic hook: a change may carry `line => '...'` that the summary prints verbatim).

# The skeleton as a file (item 6)

`core.skeleton` takes `out=` (a path; written mode 0600, refused when it exists unless `overwrite=1`) and prints the mapping as plain text on stdout when `out=` is absent and the output is a terminal, JSON only with `--json`. `oom-ops --help` lists one name: keep `skeleton` as the command (and `mapping-skeleton` as a hidden alias that still works, not listed), or the reverse; say which in OPS.md.

# The stored copy's name (item 10)

`core.report`'s row carries `stored_name` (the attachment's `name`) beside `stored` (the id) and `stored_at`, and `fields` says which is which.

# The matrix (item 11)

`oom-ops matrix --conf C --series 16` is accepted when the config's series is 16, refused by name when they differ (`--series 16 and --conf's series 19 differ`). The listing is ordered by pack as the registry groups them (core, comms, crm, stock, mailing, sale, purchase, account, transport, accounts, mailshot), the state operations with their packs and `core.reports`/`core.report` among the core reads; `matrix.yaml`'s order is the listing's order, or `Matrix.pm` sorts by pack then name: say which.

# A reprint is a refusal (item 15)

`cannot write <path>: it exists; overwrite=1 replaces it` (`core.report`, `core.fetch`, `core.skeleton`) is `refused/exists` (exit 1) with the fix `pass --set overwrite=1`; `usage` stays for a wrong call.

# Tests and documentation

Offline: a new `t/50-core-archive-read.t` (archive, unarchive, read on the fake), `t/23` (the skeleton file and text), `t/43` (both flags; the order), `t/44` (the summary line; the refusal kind), `t/48` (`stored_name`), `t/49` (the transition line). Live: `t/50-core-archive-read-live.t` gated by `ODOO_OOM_OPS_CONF` plus `ODOO_OOM_LIVE_ARCHIVE=1` on 16, 18, 19 (add the gate to `scripts/live-proof.sh`): a stamped partner archived, read with `archived=1`, unarchived, deleted; a `core.read` of the stamped records; never touch other stamps (mailing 24, tryout-1015, live-test, OOMT, OOMM, g1015, ag1015, t2-1309, t2b1015, t3-1705, t4-2017, t5-0510, m4guide, oomR*). Docs: OPS.md (the three operations, the skeleton, the matrix, the kinds), `matrix.yaml`, TEST-RESULTS, the run-book's items 5, 6, 7, 9, 10, 11, 15 marked "Done in 0.18" in place, `debian/changelog` under `0.18 UNRELEASED` (open: append). Buckets and holds declared (t/99); `describe` lists them.

# Out of scope

The runner (the other piece writes the fix wording as given above); the guide; deleting the cancelled stock moves a confirm leaves (an archived product is the end state; the guide says so); 17.
