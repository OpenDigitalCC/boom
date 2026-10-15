---
title: "After the fourth try-out, the OOM side: kinds and fixes, a failed apply says why, test and send notes, names with email=, the draft's stored copy, lines by composite key"
subtitle: "Items 1, 2 (the key half), 4, 7, 8, 10, 17 of the fourth try-out (docs/use-cases/mailshot.md, 'Fourth try-out, with the guide only (0.16)')"
brand: plain
---

# Where this comes from

The fourth try-out ran the mailshot clean both ways and met its friction on the documents side. Seven of its items sit in OOM's existing operations and `oom-ops`: this piece. Two other pieces run in parallel: `docs/specs/documents-pack.md` (new operations that confirm, cancel and post, the state holds on revert and import: do not touch `lib/Odoo/Ops/Runner.pm`'s revert holds, `behaviours/`, `profiles/`, or anything under a new `Sale`, `Purchase` or `Account` namespace) and `docs/specs/guide-5.md` (the guide, the tool, packaging: do not touch `docs/AGENT-GUIDE.md`, `lib/Odoo/Tools/`, `bin/oom-mailshot`, `debian/`, `t/46`, `t/47`, `t/83`). Containment holds: a rule lives in the tool; a note is information and belongs with the plan. Read first: `docs/specs/README.md`; the try-out section (every item, verbatim); `docs/specs/primitives-3.md` (the last piece on this ground); `lib/Odoo/Ops/Core/Import.pm` (`key` is already a list: find out whether a composite key works end to end, in the plan's existence search and the runner's `unique_by`); `lib/Odoo/Ops/Runner.pm` (`unique_by`, the apply summary); `bin/oom-ops` (`apply`, `resume`, the error printer); `lib/Odoo/Ops/Mailing/Test.pm`, `Send.pm`, `Subscribe.pm`; `lib/Odoo/Ops/Core/Report.pm`; `lib/Odoo/Ops/Runs.pm` (`find`, used by the tool to see applied tests); `t/17-core-import.t`, `t/42-mailing.t`, `t/44-cli-ergonomics.t`, `t/45-runner-fixes.t`, `t/48-core-report.t`, `t/85`, `t/48-core-report-live.t`.

# Kinds and fixes (item 1)

`core.import`'s refusals of a one2many field in a row, a text key field, and an output file that exists (`cannot write ...: it exists; overwrite=1 replaces it`, wherever it is thrown: `core.fetch`, `core.report`, `core.import`'s outputs) are `usage`, not `config`, each with a fix that matches the message (`load <model> with its own import: oom-ops describe core.import`, `use a char, integer or many2one field as key`, `pass overwrite=1`). Sweep every `kind => 'config'` thrown from inside an operation's plan or apply across `lib/Odoo/Ops/` and move the ones that are about the parameters or the data, not the config file, to `usage` with a fix. `config` stays for the config file, the credential files and the transport setup. OPS.md's error section says so in one sentence.

# A failed apply says why (item 4, the BUG)

`oom-ops apply` and `resume` print, under the summary, one line per failed change: `failed: <model> <id or key>: <Odoo's message, first line>`, and a `fix:` line naming `oom-ops resume --run <id> --conf <conf>` once the cause is removed (and, when the message is Odoo's state rule on a delete, the sentence that the record must be cancelled first). The journal entry already carries the message; the screen now does too, and `--json` carries `failed_changes` with model, id and message. `t/44` provokes a failed change on the fake and checks the line and the fix.

# Plan notes on the mailing primitives (items 7, 8)

`mailing.test` without `to` plans with the note `to <address>: the connected user's own mailbox, a real one on a real instance; pass to= for a test address`. `mailing.send` reads this registry's runs (`Odoo::Ops::Runs->find`, as the tool does) and when no applied `mailing.test` of that mailing is newer than the mailing's `write_date` adds the note `no applied mailing.test of mailing N since it was last written is in this registry (oom-mailshot send refuses to send untested; this primitive does not)`. A note, not a hold: the rule stays in the tool.

# Names beside email= (item 10)

`mailing.subscribe` takes `names=` beside `email=`: a comma-separated list in the same order as `email=`, one name per address, refused as usage when the counts differ; without it the name stays the address's local part, and `describe` says so.

# The draft's stored copy (item 17)

`core.report` of a report that stores a copy, on a record whose `state` is `draft` (read the field when the model has it), adds the note `the stored copy is this draft's; Odoo keeps the first stored copy and does not refresh it after posting (MAPPER-SPEC section 9)` and `fields` says so for `stored`. `source=auto` and `source=attachment` on a record that is not in draft but whose stored copy was created while the record was in draft cannot know that from Odoo: say in `fields` that the stored copy's `create_date` is on the row (`stored_at`), so a caller can compare it with the record's `write_date`.

# Lines by composite key (item 2, the key half)

Make `core.import`'s `key` work as a composite (`key=order_id,product_id`): the existence search is one domain over all key fields, the runner's `unique_by` carries the composite (so a re-run recognises the line), the plan's `existing records considered` counts only rows matching the first key field's values when that field is a many2one (so a line import of one order considers that order's lines, not every line on the instance), and the hold `no-key` names the empty field. Prove it offline on the fake with two lines of one order, and live on 16 in `t/48-core-report-live.t`'s own seeding if it can use `core.import` for its lines without changing what it proves; otherwise a small block in `t/96-core-import-live.t` under its gate.

# Tests and documentation

`t/17` (composite key, the usage kinds), `t/44` (failed-change lines, the fix), `t/42` (the two notes, `names=`), `t/48` (the draft note, `stored_at`), the live files named above on 16 (and 19 where the gate already runs there). Docs: OPS.md (import's key, the notes, `names=`, the apply output, the error kinds), MAPPER-SPEC where a fact is learned, TEST-RESULTS, the run-book's items 1, 2 (the key sentence), 4, 7, 8, 10, 17 marked "Done in 0.17" in place (a line under each), `debian/changelog` under `0.17 UNRELEASED` (open: append). Buckets and holds declared (t/99).

# Out of scope

The guide (the other piece carries every guide sentence); confirm, cancel and post; the state holds on revert and import; 17.
