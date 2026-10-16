---
title: "Scope review of 0.18 to 0.22 against docs/PURPOSE.md"
subtitle: "Read-only review, 2026-10-16, and the owner's decisions on it. Not shipped: a record for the 0.23 specs"
brand: plain
---

# The owner's decisions (2026-10-16)

- Every REMOVE and SIMPLIFY row is accepted, with two changes:
  - **Row 7** and the older header holds: the revert no longer holds on a record's state. The plan states the fact as a note, and Odoo refuses at apply if it must.
  - **Row 45**, `tag-not-allowed`: kept, because it asks Odoo (`check_access_rights`). It drops the hard-coded group names.
- `runs close` is added as proposed.
- The ninth try-out's six facts are fixed, and its guide sentences are written.
- The documentation states the behaviour as it stands after the changes. It does not say what OOM used to do, does not mark a version a behaviour came in, and keeps no changelog in the guide, OPS.md or the use cases. History belongs in `debian/changelog` and the try-out record.

# OOM 0.18 to 0.22 against docs/PURPOSE.md

Read-only review. Nothing in the repository was edited and no test was run. Line counts are approximate and come from `wc -l` and the line ranges read. "Tests" and "docs" name the files the specs' own test and documentation lists say would change; they were not diffed.

## Summary

- 50 behaviours listed: 33 KEEP, 9 SIMPLIFY, 8 REMOVE.
- Change 1: shrink `oom-mailshot cleanup` to "revert the runs that touched the stamp, delete the rest, report what Odoo and the runner said". This removes the cross-login prediction, `force_for` and the "let go" logic (rows 47, 48) and trims the touched-record search (row 37).
- Change 2: remove OOM's own copies of Odoo's rules and its guesses: the line parent-state revert hold (7), `_has_access_rules` (33), `stores_copy` and the first-bound `note` (28 to 30), and the `then:` line that picks `--now` (44). Drop the hard-coded group tables (17, 18, 38, 45).
- Change 3: add `oom-ops runs close` (last section). It replaces the withdrawn runner-5 and gives the caller the way to end a run OOM cannot finish.
- The rest is facts read from the server or the journal, or a refusal of something unsafe. Runner-4's admin rule matches the ruling and is KEEP.

## Behaviours

Sizes are "lines of the addition / lines of the file".

### 0.18

| Ref | Behaviour | Spec | Files and size | Class | Reason |
|---|---|---|---|---|---|
| 1 | `core.user` action `reset-take` | take-reset | `Ops/ResetForm.pm` 200; `Ops/Core/User.pm` ~170 / 915 | KEEP | Drives Odoo's own public reset route, reads the identity back, consumes the token. Holds name the page's own error. |
| 2 | `oom-accounts take-reset` | take-reset | `Tools/Accounts.pm` ~170 / 1054; `bin/oom-accounts` ~60 | KEEP | Thin: primitive, then complete a config, refuse a differing value (`conf-differs`), run doctor. |
| 3 | Run states `failed`, `partly-applied` | runner-3 | `Ops/Runs.pm` ~40 / 620 | KEEP | Read from the journal's outcomes. |
| 4 | `resume` that finishes a revert marks the original `reverted` | runner-3 | `Runs.pm`, `Runner.pm` ~25 | KEEP | Records what happened. |
| 5 | State `nothing` for a plan with nothing to apply | runner-3 | `Runs.pm` ~15 | KEEP | A fact about the plan. |
| 6 | `volatile` fields left out of `changed-since` | runner-3 | `Behaviour.pm` ~8; `Runner.pm` ~12; `behaviours/res.partner/*.yaml` | KEEP | Data only (`customer_rank`, `supplier_rank`, `message_*`), read from Odoo's source. It stops a wrong refusal, so it makes a fact right. Note: 3 to 5 fields per model. |
| 7 | A created line's revert holds `state` while its parent is confirmed or posted (`unlink_requires: { parent: ... }`) | runner-3 | `Runner.pm` `_states_of`, `_state_hold` ~65 / 1183; `Behaviour.pm` ~25; 9 behaviour files (3 line models x 16, 18, 19) | REMOVE | OOM keeps its own copy of Odoo's delete rule per series and refuses first. See change below. |
| 8 | `withdraw` of several runs, and `--planned-by X --since T` | runner-3 | `bin/oom-ops` ~30 / 913 | SIMPLIFY | Several `--run` ids is fine. The actor and time selector is a bulk policy. |
| 9 | `core.archive`, `core.unarchive` | primitives-5 | `Core/Archive.pm` 233; `Unarchive.pm` 45 | KEEP | Odoo's own `action_archive`; holds `already`, `no-active-field` are read facts. |
| 10 | `core.read` | primitives-5 | `Core/Read.pm` 146 | KEEP | Plain read. |
| 11 | The transition line in the state plan | primitives-5 | `Documents/Common.pm` ~25 / 267 | KEEP | Before and after state read from the record. |
| 12 | `core.skeleton out=` (mode 0600, text on stdout) | primitives-5 | `Core/Skeleton.pm` ~40 / 174 | KEEP | Output form only. |
| 13 | `core.report` `stored_name` | primitives-5 | `Core/Report.pm` ~5 | KEEP | A field read from the attachment. |
| 14 | `matrix` with `--conf` and `--series`; listing by pack | primitives-5 | `Ops/Matrix.pm`, `bin/oom-ops` ~25 | KEEP | Display. |
| 15 | A reprint onto an existing file is `refused/exists` | primitives-5 | `Report.pm`, `Fetch.pm`, `Skeleton.pm` ~10 | KEEP | Refuses a write over a file OOM did not make. |

### 0.19

| Ref | Behaviour | Spec | Files and size | Class | Reason |
|---|---|---|---|---|---|
| 16 | Every mailing read names its fields; t/51 fails a field-less call | mailing-4 | `Mailing/*.pm` ~60 across files | KEEP | Asks only for what it reports. Prevents a fault from a module Odoo adds. |
| 17 | `queue_due`, `sent_from`, `tracking` and similar degrade to null plus a note | mailing-4 | `Mailing/Common.pm` `denied`, `%NEEDS` ~25 / 469; `Status.pm`, `Preview.pm` ~40 | SIMPLIFY | The null and the note are facts. The `%NEEDS` table of group names ("read from the 16.0 ir.model.access rows") is a guess for other series. |
| 18 | `doctor` `probe.rights:<model>` lines | mailing-4 | `Core/Doctor.pm` `_rights_checks` ~22 / 927 | SIMPLIFY | A fixed list of four models, each with a hand-written group and effect text, and the judgement "a mailing operator needs neither". |
| 19 | `mailing.preview` decodes HTML entities | mailing-4 | `Preview.pm` ~6 | KEEP | A wrong character was a wrong fact. |
| 20 | Every `--json` is one strict UTF-8 document | mailing-4 | `Ops.pm`, `bin/oom-ops` ~10 | KEEP | A wrong output. |
| 21 | One `--set` takes one `key=value`, and says so | mailing-4 | `bin/oom-ops` ~8 | KEEP | A clear refusal. |

### 0.20

| Ref | Behaviour | Spec | Files and size | Class | Reason |
|---|---|---|---|---|---|
| 22 | `read_named` and `search_read_named`: on an access refusal, find the ids, read computed fields one at a time, read again without the refused ones, then each refused field per row | mailing-5 | `Mailing/Common.pm` lines 282 to 423, ~140 / 469 | SIMPLIFY | Reports facts, but it is a retry ladder: up to (fields + rows x refused) reads per call. |
| 23 | Audit lines carry `fields` and `refused_fields` | mailing-5 | `Ops/Guard.pm` ~30 / 223 | KEEP | Journal fact. |
| 24 | An access fault always has a `fix:` that names model, groups and the call | mailing-5 | `Error.pm` `access_fix` ~25 / 183 | KEEP | Built only from Odoo's own text. |
| 25 | A hold's article follows the noun ("a move", "an order") | primitives-6 | `Runner.pm` `_with_article` 3 | KEEP | Wording. |
| 26 | `core.report` attachment row carries `stored`, `stored_name`, and a `note` that OOM took the newest PDF | primitives-6 | `Report.pm` ~15 | KEEP | The row says what OOM did. The newest-PDF choice is older (0.16) and is itself a guess. See the ninth try-out. |

### 0.21

| Ref | Behaviour | Spec | Files and size | Class | Reason |
|---|---|---|---|---|---|
| 27 | `doctor` reports a pack the series refuses as `info`; `%EXACT_SERIES = (mailing => 1)` | primitives-7 | `Doctor.pm` ~15 / 927 | SIMPLIFY | A hard-coded pack table that must agree with `Mailing::Common::ready`. |
| 28 | `core.reports` row `stores_copy` (true when `attachment` is set) | primitives-7 | `Core/Reports.pm` ~12 / 119 | REMOVE | An inference ("a render stores a copy"). Wrong on 18 in the ninth try-out. The row already carries `attachment`. |
| 29 | `core.reports` `note` on the first bound report ("lowest action id, the order Odoo lists bindings in") | primitives-7 | `Reports.pm` ~8 | REMOVE | OOM's belief about Odoo's menu order, not a read. |
| 30 | `core.report` `no-stored-copy` fix names other reports that store a copy | primitives-7 | `Report.pm` `_others_that_store` ~10 | REMOVE | Built on 28. The fix was circular in the ninth try-out. |
| 31 | The plan prints each standing side effect | primitives-7 | `Ops/PlanPrint.pm` 86 (shared) | KEEP | Prints facts already in the behaviour file. |
| 32 | The inbound-reference walk skips transient and abstract models using `ir.model` `transient` / `abstract` | primitives-7 | `Runner.pm` `_unstored_models` ~20 | KEEP | Reads the flag from the server. Empty answer when unreadable. |
| 33 | The walk's guess: an access refusal on a model with no `ir.model.access` row is "abstract"; a "does not exist" message is skipped | primitives-7 | `Runner.pm` `_has_access_rules` 14, and 2 lines in `_inbound` | REMOVE | PURPOSE names this guess. See below. |
| 34 | `oom-ops run --quiet` drops the fields hint | primitives-7 | `bin/oom-ops` ~5 | KEEP | Output. |
| 35 | `prepare` prints a `held:` line per kind (count, addresses, advice) and `held` in `--json` | mailing-6 | `Tools/Mailshot.pm` `_held_groups`, `%HELD_WAY` ~25 / 1379 | SIMPLIFY | The held rows are facts. The `%HELD_WAY` advice table carries hard-coded group names. |
| 36 | `mailing.blacklist` reports `created:` or `written:` | mailing-6 | `Mailing/Blacklist.pm` ~15 / 198 | KEEP | Reports what Odoo made. |
| 37 | `cleanup` finds a subscribe run by stamp in its parameters and by records it touched, in `applied`, `partly-applied` and `failed` with something written | mailing-6, mailing-7 | `Mailshot.pm` `_subscribe_runs` ~22 | SIMPLIFY | Touched is a journal fact. The parameter match and state filter are extra. |

### 0.22

| Ref | Behaviour | Spec | Files and size | Class | Reason |
|---|---|---|---|---|---|
| 38 | `doctor`: unreadable probes (`probe.module:*`, `modules`, `write.base_url`, `write.mail_server`) become `info` with a group name | primitives-8 | `Doctor.pm` ~35 | SIMPLIFY | The info status is a fact about this user. The text "Administration/Settings would read it" is hard-coded. |
| 39 | `core.user` create and password rows in one plan, joined by `id_ref` | primitives-8 | `Core/User.pm` `_plan_password_after_create` ~40; `Plan.pm` 3; `Runner.pm` 3 | KEEP | One dependency in one plan, as a line depends on its header in `core.import`. No decision. |
| 40 | `core.report` looks at report, record, source and session before the target file | primitives-8 | `Report.pm` ~10 | KEEP | Correct cause first. |
| 41 | The doubled word in `referenced:` hold lines; t/99 prints every hold | primitives-8 | `Runner.pm`, `t/99` | KEEP | Wording. |
| 42 | `matrix` shows `mailshot.*` as `ref` where the mailing pack is refused | primitives-8 | `Matrix.pm`, `matrix.yaml` | KEEP | Display of a fact. |
| 43 | `mailing.send now=1`: a refused push of leftover mails is applied, not verified, with a note | mailing-7 | `Mailing/Send.pm` ~15 / 238 | KEEP | The send happened and Odoo's refusal is reported. Uses 17's `denied`, so it shrinks with 17. |
| 44 | `oom-mailshot test` recommends `send --now` only when this user can read `mail.mail` | mailing-7 | `Mailshot.pm` lines 609 to 616 ~8 | REMOVE | The tool chooses for the caller. Ninth try-out: the choice contradicted the guide. |
| 45 | `mailing.subscribe` holds `tag-not-allowed` when `check_access_rights('create')` on `res.partner.category` says no | mailing-7 | `Mailing/Subscribe.pm` ~15 / 379; `Mailshot.pm` `%HELD_WAY` | SIMPLIFY | The check reads Odoo's answer. The reason text hard-codes "Extra Rights/Contact Creation or Sales/User". |
| 46 | The tool prints `fix:` and `then: oom-ops resume` for a failed apply | mailing-7 | `PlanPrint.pm` `failed_lines`, `fix_lines` ~25 | KEEP | Same lines `oom-ops apply` prints. |
| 47 | `cleanup` across logins: `_is_admin`, `_foreign_login`, `_foreign_why`, keep a foreign run "with the owner's name", delete what it made outright | mailing-7, runner-4 | `Mailshot.pm` ~35 plus the `%foreign` branches in `_cleanup_listing`, `cleanup`, `_list_delete` | REMOVE | The runner already decides (runner-4) and refuses with a fix. The tool predicts that decision. |
| 48 | `cleanup` `force_for` and "let go" logic; `--check` predicts `in-use` | mailing-7 | `Mailing/Delete.pm` ~30 / 383; `Mailshot.pm` `_mailings_let_go`, `_list_delete` ~25 | REMOVE | The tool decides which mailings may lose a list. `mailing.delete` already has `force=1`. |
| 49 | Plan printer shared by `oom-ops` and the tool | mailing-7 | `Ops/PlanPrint.pm` 86 | KEEP | Refactor. |
| 50 | Admin may revert another login's run; resume of a revert follows; plan note, `reverted_for`, `for_login` in audit | runner-4 | `Runner.pm` `_journal_owner`, `is_admin` ~50; `Runs.pm` 3; `Guard.pm` ~5 | KEEP | Owner ruling, asked of Odoo with `has_group` at plan time, fails closed. The code stays inside the ruling: another db or url refused, `resume` of an ordinary apply stays bound. |

## The eight REMOVE rows and the SIMPLIFY rows: change and cost

### REMOVE

| Ref | Change | Guide sentence | Tests | Docs |
|---|---|---|---|---|
| 7 | Delete `unlink_requires.parent` and the line `state` hold. Revert plans the delete and Odoo refuses with its own words. The 0.17 header hold uses the same `_state_hold`; decide both together. Keep the behaviour files' `state_rule` only if something else reads it. | "To revert a line of a posted or confirmed document, run `account.draft`, `sale.cancel` or `purchase.cancel` on its header first, then plan the revert again; if Odoo refuses the delete, the run reads `failed` and its message is Odoo's." | `t/45`, `t/49`, `t/50-runner-3.t`, live `t/49-documents-pack-live.t` | `docs/specs/runner-3.md`, primitives-6; OPS.md; MAPPER-SPEC 9; guide 4 and 6; `documents.md` "Taking the trial data away"; `t/47` hold table |
| 28, 29, 30 | Drop `stores_copy`, the first-bound `note`, and `_others_that_store`. Keep `binding` and `attachment`. Optionally read the menu order from `ir.actions.actions` `get_bindings`, which is Odoo's own answer. | "`core.reports` lists each report with `binding` and its `attachment` expression; a report stores a copy only if a render leaves a new attachment, so print once and read `stored`." | `t/48`, `t/48-core-report-live.t` | primitives-7; OPS.md; guide report table (section 4) |
| 33 | Delete `_has_access_rules` and the "does not exist" skip. An unreadable referencing model is reported under `inbound references not counted` with `access refused`, as for any model. | "A model the note names is one this user may not read; the references it holds are not counted." | `t/45` (the fake with a refused model) | primitives-7 item 4; OPS.md |
| 44 | `then:` after `test` always names `send`; the note keeps the fact that `--now` reads `mail.mail`. | "`--now` pushes the queue and needs the right to read `mail.mail`; without it, send without `--now` and Odoo's cron sends it." | `t/46`, `t/83`, `t/85` | mailing-7 item 1; guide 7.1 and 7.3; `mailshot.md` |
| 47 | Delete `_is_admin`, `_foreign_login`, `_foreign_why`. `cleanup` plans the revert; if the runner refuses (`refused/instance`), print its message and `fix:` under "stayed". | "A run made by another login is reverted with that login's config or an administrator's." | `t/46` (foreign-login cases), live `t/83` | mailing-7 item 4; runner-4 cleanup section; guide 7.1; changelog 0.22 |
| 48 | Remove `force_for`. `cleanup --check` shows the `in-use` hold from `mailing.delete`'s own plan. For a list named only by archived stamped mailings the caller passes `force=1` to `mailing.delete list=N`. | "A list that archived mailings still name is held `in-use`; delete it with `mailing.delete list=N force=1` if you mean them to lose it." | `t/42`, `t/46`, `t/99` (declared params) | mailing-7 item 4; OPS.md; guide 7.1; `mailshot.md`; changelog 0.22 |

### SIMPLIFY

| Ref | Simple version | Tests | Docs |
|---|---|---|---|
| 8 | Keep `--run` repeated or a comma list. Drop `--planned-by` and `--since`; the caller lists with `runs --state planned --actor X --since T` and passes the ids. | `t/31`, `t/32` | runner-3; OPS.md; guide 6 |
| 17 | Keep null plus note. Take model and groups from Odoo's own text (`access_model`, `access_groups`). Delete `%NEEDS`. | `t/42`, `t/46` | mailing-4; OPS.md; MAPPER-SPEC 9 |
| 18 | One generic probe: try a `search_count` on the models a pack's operations read; `info` with Odoo's text when refused. No hand-written effects or group names. | `t/37` | mailing-4; guide 3 |
| 22 | On an access refusal, read each computed field once for the whole id set. A refused field is null on every row with Odoo's text. Drop the per-row loop. A reader who needs the other rows asks for `mailing=<id>`, as the fix already says. | `t/42` (the three-mailing case now gives null for all three), `t/51` | mailing-5; OPS.md; guide 4 and 5 |
| 27 | `doctor` calls the pack's own readiness test (`Mailing::Common::ready`) instead of a table. | `t/37`, live doctor on 18 | primitives-7 item 1; guide 3 |
| 35 | Print each held row's reason as Odoo or the primitive wrote it, grouped by code. Drop `%HELD_WAY`. | `t/46` | mailing-6 item 1; guide 7.1 |
| 37 | Find runs by `runs --record` on the stamped records only. A run that touched nothing has nothing to revert, so the state filter and the parameter match go. | `t/46`, `t/83` | mailing-6 item 3, mailing-7 item 4; guide 7.1 |
| 38 | Keep `info` when Odoo refuses. Print Odoo's own refusal text instead of "Administration/Settings would read it". | `t/37` | primitives-8 item 1; guide 3, 7.3 |
| 45 | Keep the `check_access_rights` read and the hold. Reason: "Odoo says this user may not create res.partner.category". Drop the group names. If the owner rules that even this predicts a refusal, delete it and let `tag-create` fail; `runs close` then covers the `partly-applied` run. | `t/42`, `t/46`, `t/99`, `t/47` | mailing-7 item 2; guide 5, 7.1, 7.3 |

## Notes on the items the brief asked about

- **Runner-4's admin rule (50)** is a permission under the ruling and the code stays inside it. `is_admin` answers no when Odoo cannot be asked. The one extra is the tool's own pre-check (47), which is separate.
- **Rows 6 and 39** were pressed hard. Both stay: `volatile` is a short declared list that makes a refusal accurate, and `id_ref` is the same dependency `core.import` already has.
- **Row 43** is KEEP because it reports Odoo's refusal in Odoo's words and does not retry. Row 44, in the same release, is the one that chooses.
- **Row 26** note: `_stored_copy` picks the newest PDF on the record when the report's file name is an expression. That is an older guess (0.16). It is reported in the row, but it is the root of ninth try-out item 3. It is outside 0.18 to 0.22 and not scored.

## The ninth try-out's findings

Test: is a fact missing or wrong, or is OOM being asked to decide?

| No | Finding | Sort | Line |
|---|---|---|---|
| 1 | Original-bill report fails as `transport`, fix says "check the url" | Missing or wrong fact (fix) | An HTTP 4xx from a report route is `refused` with Odoo's message verbatim, not `transport`. Do not add a main-attachment pre-check. The guide says the report needs a main-attachment PDF. |
| 2 | `core.attach` does not set the main attachment | Decision (guide sentence) | "`core.attach` makes an `ir.attachment`; to make it the record's main attachment, `core.import` the record with `message_main_attachment_id` and `lookup`." Decline `main=1`. |
| 3 | `stores_copy: true` but a render stores nothing on 18; the `no-stored-copy` fix is circular | Missing or wrong fact (fix) | Remove `stores_copy` (row 28) and the "render once" fix (row 30). The refusal says "no attachment of this report on the record" and shows the report's `attachment` expression. |
| 4 | A customer invoice and a missing attachment give the same HTTP 400 | Decision (decline) | Once item 1 is fixed, Odoo's own message is the answer. OOM does not check `move_type` first. The guide says the report is for vendor bills. |
| 5 | `refused/exists` as the guide says | None | Works. |
| 6 | The original-bill print differs in size from the attached PDF | Decision (guide sentence) | "The original-bill report returns Odoo's rewrite of the attached PDF, not the attached bytes." |
| 7 | Two lines of one product meet `duplicate-in-source` | Decision (guide sentence) | "When a product repeats on one document, key the lines by `move_id,name`." |
| 8 | Revert of `core.attach` says "no inverse (e.g. a sent email)" | Missing or wrong fact (fix) | The journal knows the attachment id it made. Either make the undo an unlink, like any created record, or word the hold "an attachment is removed with its record; revert the record." The wrong cause is the defect. |
| 9 | No way to make only a partner tag | Decision (guide sentence) | "An administrator's `core.import` of `res.partner.category` makes a tag." Decline a tag operation. |
| 10 | `of which 1 support rows ... outside the 2 input row(s)` for a one-row file | Missing or wrong fact (fix) | `mailing.subscribe` sets `input_count` to rows plus one for `list-create` (`Subscribe.pm` line 225). Count the list as support, not input. |
| 11 | A held tag row makes no contact at all | Decision (guide sentence) | "A held row is not subscribed and no contact is made; drop its tags column and run `prepare` again to subscribe it." |
| 12 | `not verified 1` beside exit 0 on `send --now` | Decision (guide sentence) | "A script reads the run state and the counters; `not verified` with a note means the send was made and a read was refused." Decline printing `verified 1`. |
| 13 | A cancel trace carries a `mail_id` | Decision (guide sentence) | Correct the sentence: the trace has the id of the cancelled mail; the operator cannot read the row. The data is right. |
| 14 | An unfiltered `mailing.status` returns another agent's mailing | Decision (guide sentence) | Already advised: filter by `subject=` or `mailing=` on a shared instance. |
| 15 | Revert of a subscribe run unlinked a list a sent mailing names, with no note | Missing or wrong fact (fix), then decline the hold | Check the plan's `effects` name the many2many link from the mailing (the walk should report it). A hold is a decision; decline it. Guide: "revert follows Odoo's delete; read the effects." |
| 16 | The operator's partner stays active after `deactivate` | Decision (guide sentence) | "Deactivating a user leaves its partner; archive it with `core.archive`." Cleanup does not touch users. |
| 17 | `doctor` printed no `probe.rights` line for `ir.mail_server` though the guide lists it | Missing or wrong fact (fix) | Check that `doctor` prints one line for every model it asks (`ok`, `info` or `warn`). If it does, fix the guide to name the `write.mail_server` line. |
| 18 | A config copy with both `api_key_file` and `password_file` | Decision (guide sentence) | Config is read line by line into one key map (`Config.pm` line 77). Say the later line wins; confirm in the loader before writing it. |

Count: 6 facts to fix (1, 3, 8, 10, 15, 17), 11 guide sentences or declines (2, 4, 6, 7, 9, 11, 12, 13, 14, 16, 18), 1 no action (5).

## A plain way to close a run

Today a caller has `withdraw` (never applied), `resume` (finish it) and `revert` (undo it). Nothing ends a `failed`, `partly-applied` or `partly-reverted` run that OOM cannot finish. Runner-5 tried to do it by deciding that a gone record counts as undone. That is withdrawn. The caller decides instead.

Smallest form:

```
oom-ops runs close --run <id> --reason <text> [--conf C] [--json]
```

- `--run` may repeat, as `withdraw --run` does. `--reason` is required and must hold text.
- **State recorded.** `state: closed`, plus `closed: { by, at, reason, was }` in `run.json`. `was` keeps the earlier state (`failed`, `partly-applied` or `partly-reverted`). The folder, journal and `TOUCHED` column stay as they are. Nothing is sent to Odoo and no login is asked for.
- **Not live.** A closed run is left out of the default `runs` list like `nothing`; `--state closed` or `--all` shows it.
- **Allowed from:** `failed`, `partly-applied`, `partly-reverted`.
- **Refused, code `state`, with a fix:**
  - `planned` or `approved`: fix `oom-ops withdraw --run <id>`.
  - `applied`: nothing is outstanding; fix names `oom-ops revert` if the caller wants it undone.
  - `nothing`, `withdrawn`, `reverted`, `closed`: already closed.
  - an unknown id: `usage`.
  - an empty or missing `--reason`: `usage`.
- **No reopen.** `apply`, `resume` and `revert` of a closed run are refused by name (`closed`), as `withdrawn` is today (`Runs.pm` line 414).
- **What it does not do.** It does not undo anything, check whether `resume` could finish the run, or change the original run of a revert. The caller decides, and the reason is the record.

Code size: one method beside `withdraw` in `Runs.pm` (about 20 lines), one command in `bin/oom-ops` (about 25 lines), one state in the states list. Tests: `t/31`, `t/32`. Docs: OPS.md states table, guide section 6, `oom-ops --help`, `t/47` code row for `closed`. It also covers the state left by row 45 if that hold is removed, and the eighth try-out's leftover run.
