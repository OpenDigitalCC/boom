---
title: "After the third try-out, the OOM side: error kinds, run filters, the preview's sender and shape, the read hint"
subtitle: "Items 2, 7, 8, 9, 10, 12 and 16 of the third try-out (docs/use-cases/mailshot.md, 'Third try-out, with the guide only')"
brand: plain
---

# Where this comes from

The third try-out ran the mailshot on demo16 with the installed 0.14 tools and the guide alone, found nothing broken, and listed seventeen awkward things. Seven of them sit in OOM itself (the primitives, `oom-ops`, the run registry) and are this piece; the rest are the tool's and the guide's (`docs/specs/mailshot-4.md`, built in parallel by another agent: do not touch `lib/Odoo/Tools/`, `bin/oom-mailshot`, `docs/AGENT-GUIDE.md`, `t/46`, `t/47`, `t/83`). The ruling holds: OOM is the mapper, the primitives and `oom-ops`; a rule lives in the tool. Read first: `docs/specs/README.md`; the try-out section (every item, verbatim); `docs/specs/second-try-out.md` (the last piece on the same ground); `lib/Odoo/Error.pm`; `bin/oom-ops` (the error printer, the exit codes, the read hint, `runs`); `lib/Odoo/Ops/Runs.pm`; `lib/Odoo/Ops/Mailing/Common.pm`, `Status.pm`, `Preview.pm`, `Subscribe.pm`; `docs/MAPPER-SPEC.md` section 9; `t/42-mailing.t`, `t/44-cli-ergonomics.t`, `t/85-mailing-live.t`.

# A record that does not exist is a refusal, not a usage error (items 2, 16)

Today every mailing operation that is given an id with no row behind it dies `usage` ("no mailing N"), exit 2, and an archived mailing named without `archived=1` dies `usage` too. Both become kind `refused`: code `unknown-mailing` ("no mailing N"; the same for `unknown-list`, `unknown-contact` where an operation names one by id outside a hold) and code `archived` ("mailing N is archived; pass archived=1 to read it"), exit 1, each with its fix (`oom-ops run mailing.status --conf <conf> lists the mailings`; `pass --set archived=1`). `usage` stays for the command line and the parameters themselves (a missing parameter, two that exclude each other, a value of the wrong shape). Find every such death across `lib/Odoo/Ops/` (not only mailing) and move each to its kind; OPS.md's error section says which kind means what. The exit code table in `bin/oom-ops` is unchanged: `refused` is 1.

# A fix on every usage error (item 8)

`give exactly one of rows, records, mapping, email (got rows email)` and every other parameter usage error carry `fix => "oom-ops describe <op> lists the parameters"` (the describe output is the fix, not a sentence). A test walks the registry and provokes one parameter usage error per operation that has a required or exclusive parameter and checks `fix` is set; where an operation has none, the test says so.

# Run filters by role (item 7)

`runs --actor X` matches a run whose planner or approver is X; the applier is the OS user and says nothing about who, so it no longer counts. New filters `--planned-by`, `--approved-by`, `--applied-by` match one role each; `--actor` is the union of the first two. `Odoo::Ops::Runs->list` takes the same keys. OPS.md says so under `runs`.

# The preview says where mail leaves from (item 9)

On 16 the caught mail came from `notifications@example.com` while the mailing's `email_from` was `"Administrator" <admin@example.com>`: Odoo rewrites the From header when the outgoing server's `from_filter` does not cover the author and `mail.default.from` (with `mail.catchall.domain`) is set; the author's name is kept and the author goes to Reply-To. Read the 16 source (`ir.mail_server._get_email_from` and friends, `mail.mail._prepare_outgoing_list`) and the demo's `ir.mail_server` rows and `ir.config_parameter` to pin the rule, then `mailing.preview` carries `from` (unchanged: the mailing's `email_from`), `sent_from` (what the header will read after the rewrite, computed from the servers' `from_filter` values and the two parameters, or equal to `from` when no rewrite applies) and `from_note` (one sentence naming which case applied and why). Prove it live in `t/85`: the catcher's copy of a test shows the `From` that `sent_from` predicted. MAPPER-SPEC section 9 gets the rule as a row graded live on 16.

# The preview's shape (item 10)

`mailing.preview` prints `text` before `html`, and takes `html=0` (omit the html string; `tracked_links` and the rest stay) and `html=inner` (the mailing's `body_html` after link rewriting, without the layout wrapper; say in `fields` what it is and that the mail Odoo sends carries the wrapper). Default unchanged (`html=1`, the full rendering).

# The read hint (item 12)

The two stderr lines after a read name a run folder the reader is told not to open. They become one line: `fields (what each row key means): oom-ops run <op> --schema --conf <conf>`; the run folder is not mentioned. OPS.md's sentence on reads says a read is registered like a write unless `record_reads = 0` or `--check`.

# Tests and documentation

`t/42` (refused kinds and codes for unknown and archived; preview `sent_from`, `from_note`, `html=0`, `html=inner`, `text` first), `t/44` (usage fix lines across the registry; runs role filters; the one hint line), a new offline test for the kind sweep if `t/42` is not the place, `t/85` live on 16 (the predicted `From` against the catcher; do not touch records of other stamps: mailing 24, `tryout-1015`, `live-test`, `OOMT`, `OOMM`, `g1015`, `ag1015`, `t2-1309`, `t2b1015`, `t3-1705`). Docs: OPS.md (errors, runs, preview, reads), MAPPER-SPEC 9 (the From rewrite; the unknown-record kind), TEST-RESULTS, the run-book's items 2, 7, 8, 9, 10, 12 and 16 marked "Done in 0.15" in place (a line under each, as the second try-out's items are), `debian/changelog` bullets under `0.15 UNRELEASED` (already open: append, do not open another). The matrix needs no new row.

# Out of scope

Anything in `lib/Odoo/Tools/`, `bin/oom-mailshot`, the guide (the other piece covers them and the guide's error table will name the new codes `unknown-mailing` and `archived`); 17 to 19.
