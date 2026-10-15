---
title: "After the third try-out, the tool and the guide: a named test address, a checked cleanup, click-check, the catcher, the error table"
subtitle: "Items 1, 3, 4, 5, 6, 11, 13, 14, 15, 16, 17 and the seven sentences of the third try-out (docs/use-cases/mailshot.md, 'Third try-out, with the guide only')"
brand: plain
---

# Where this comes from

The third try-out ran the mailshot on demo16 with the installed 0.14 tools and the guide alone, found nothing broken, and listed seventeen awkward things. Ten of them and the seven guide sentences are the tool's and the guide's: this piece. The other seven sit in OOM (`docs/specs/primitives-3.md`, built in parallel by another agent: do not touch `lib/Odoo/Ops/`, `bin/oom-ops`, `t/42`, `t/44`, `t/85`; where this piece needs one of its outcomes, the paragraph says so and what to do meanwhile). The ruling holds: a rule lives in the tool. Read first: `docs/specs/README.md`; the try-out section (every item, verbatim); `docs/specs/tools-package.md`, `second-try-out.md`; `lib/Odoo/Tools/Mailshot.pm`; `bin/oom-mailshot`; `docs/AGENT-GUIDE.md`; `t/46-mailshot-tool.t`, `t/47-agent-guide.t`, `t/83-mailshot-tool-live.t`; `docs/specs/README.md`'s note on `scripts/` (`./scripts/run-tests.sh --summary`, `./scripts/live-proof.sh 16 t/83-mailshot-tool-live.t`).

# The test address is always named (item 1)

`oom-mailshot test` refuses without `--to` (`usage`, exit 2, fix naming `--to <address>` and `--to me`). `--to me` sends to the connected user's address on purpose and the line printed says `to <address> (the connected user)`. No silent default.

# One line for a bad option value (item 3)

Getopt's `Value "abc" invalid for option mailing (number expected)` followed by the synopsis becomes one line: `oom-mailshot: usage: test: mailing must be a number, got abc`, exit 2, fix `oom-mailshot test --help`. The same for every numeric option of every command (catch Getopt's warning, do not print the synopsis in an error).

# A checked cleanup (items 4, 5, 15)

`oom-mailshot cleanup --check` lists what it would do and records nothing: each revert with the records it would undo (lists, contacts, tags, by id and name, from the run's journal), each delete and archive with the record, the blacklist rows, and the catcher mails that match the stamp (count and subjects) when the config names a catcher. The plan-only mode without `--yes` prints that same listing and then stops with the needs-approval refusal, so a person sees what is at stake before passing `--yes`. The applied run's `removed:` block names records the same way (`list 59 "T3-1705 List"`, `contacts 172 173`, `tags 46 "t3-1705" 47 "trade"`), not only runs. A tag the run made that carries no stamp (`trade`) is listed like the rest, with `(made by this run)`. With a catcher in the config, cleanup also deletes the catcher's mails that match the stamp (Mailpit `DELETE /api/v1/search?query=...` or `DELETE /api/v1/messages` with the ids; read the API) and reports `catcher: removed N`; `--keep-mail` leaves them and says `catcher: kept N`. Without a catcher it says nothing of the catcher.

# A repeat prepare after a send (item 6)

When the create plan carries the sent-before note, `prepare --yes` does not apply the mailing step: it stops with `refused/sent-before` (exit 1), prints the note and the fix `pass --new-draft to make another mailing under this subject, or oom-mailshot status --mailing N`; `--new-draft` applies. Without `--yes` the plan is shown as today with the note. The contacts and list steps are unaffected.

# click-check (item 11)

`oom-mailshot click-check --mailing N --email A [--link URL]` does for a click what `open-check` does for an open: finds the trace, reads the tracked links from `mailing.preview` (the first, or the one `--link` names), GETs `<short_url>/m/<trace id>` through the config's CA (as `open-check` fetches the tracking image), then reads the status and prints `clicked: 0 -> 1` and the trace. Refusals: not a recipient (below), no tracked link, the GET failing (name the status and that the CA comes from the config). Prove it live in `t/83` on 16 (a click also marks opened: say so in the output when it does).

# open-check and click-check say why there is no mail (item 14)

Before looking in the catcher, both read the traces: an address with no trace is `refused/not-recipient` ("A is not a recipient of mailing N: no trace"), one whose trace is `cancel` says opted out or blacklisted, and only a traced address with no caught mail is `no-mail`.

# watch on a done mailing (item 13)

`watch` reads once before waiting; when the condition already holds it prints `mailing N: done; ... (already)` and `reached: done` with no `[+Ns]` prefix.

# status of an archived mailing (item 16)

`oom-mailshot status --archived` passes `archived=1` to `mailing.status`; the tool's refusal when the mailing is archived and the flag absent is `refused/archived` with the fix `--archived`. Until the other piece lands, `mailing.status` dies `usage` for that case: the tool catches that message and re-raises it as `refused/archived` now, so the behaviour is the same before and after the merge.

# Errors name the tool's command, and the table names every code (items 2, 17)

A refusal the tool raises or passes on says `oom-mailshot <command>: ...`, never the primitive's name (`mailing.status: no mailing 999999` becomes `oom-mailshot test: no mailing 999999`), and a missing record is `refused/unknown-mailing`, exit 1 (the other piece makes the primitive say the same; until then the tool maps the primitive's `usage` "no mailing N" to it). The guide's error table in section 5 names every `kind/code` that `oom-ops`, `oom-mailshot` and `oom-accounts` can print, one row each with one line of meaning: add `refused/state`, `needs-approval`, `untested`, `no-mail`, `not-recipient`, `sent-before`, `unknown-mailing`, `archived`, `no-tracking-image` and any other found. A test (`t/47`) collects every code literal from `lib/Odoo/Ops/`, `lib/Odoo/Tools/`, `bin/` (the `code => '...'` and `code => q(...)` forms) and fails naming any code the table lacks; it will fail again after the merge if the other piece adds a code, which is the point.

# The seven sentences

Each sentence the try-out quoted is corrected in the guide: cleanup refuses rather than plans without `--yes` (now: it lists, then refuses); `--to` is required; the `ids:` line names the contacts even when they were applied earlier (`contacts 172 173 (already subscribed)`: make the tool print it so, then the sentence); `--actor` matches planner or approver, the applier is the OS user, prefer `--record` (the other piece changes `runs`; write the sentence for the new behaviour); the error table complete; "append ... on its own line" for the catcher key; cleanup reports the catcher and the unstamped records it removed. The guide stays under t/47's line cap; raise it with a comment if the table needs it.

# Tests and documentation

`t/46` (every item offline against the fake: `--to` refusal and `--to me`, the Getopt line, `cleanup --check` and the `removed:` block, `sent-before` and `--new-draft`, `click-check`, `not-recipient`, `watch` already, `--archived`, the command-named errors), `t/47` (the code inventory against the table; the ten sections), `t/83` live on 16 (`click-check` moving clicked 0 to 1, `cleanup --check` then `cleanup` with the catcher count; a fresh stamp; never touch mailing 24, `tryout-1015`, `live-test`, `OOMT`, `OOMM`, `g1015`, `ag1015`, `t2-1309`, `t2b1015`, `t3-1705`). Docs: the guide, `perldoc oom-mailshot` (bin/oom-mailshot POD: the new flags and command), the run-book's items 1, 3, 4, 5, 6, 11, 13, 14, 15, 16, 17 marked "Done in 0.15" in place (a line under each, as the second try-out's items are), the run-book's "With the tool" section where it names `test`, `cleanup` and the catcher, TEST-RESULTS, `debian/changelog` bullets under `0.15 UNRELEASED` (already open: append, do not open another).

# Out of scope

Anything in `lib/Odoo/Ops/` or `bin/oom-ops` (the other piece); deleting sent mailings; 17 to 19.
