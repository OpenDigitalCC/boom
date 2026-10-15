---
title: "After the second try-out: the ten items, the seven sentences"
subtitle: "What an agent with the guide alone still met on 2026-10-15 (docs/use-cases/mailshot.md, section 'Second try-out, with the guide only')"
brand: plain
---

# Where this comes from

The second try-out ran the whole mailshot on demo16 with the installed 0.13 tools and `docs/AGENT-GUIDE.md` and nothing else, and found it enough, with one stop and ten smaller items, and seven guide sentences that were wrong or incomplete. The owner: "fix the remaining items." The ruling of the day still holds: OOM stays contained; a rule lives in the tool. Read first: `docs/specs/README.md`; the try-out section in `docs/use-cases/mailshot.md` (every item, verbatim); `docs/AGENT-GUIDE.md`; `bin/oom-ops` (doctor, the error printer, reads); `lib/Odoo/Ops/Core/Doctor.pm`; `lib/Odoo/Tools/Mailshot.pm`; `lib/Odoo/Ops/Mailing/Create.pm`, `Status.pm`, `Delete.pm`; `lib/Odoo/Ops/Runner.pm` (the inbound-reference effect wording); `t/37-doctor.t`, `t/44-cli-ergonomics.t`, `t/46-mailshot-tool.t`, `t/47-agent-guide.t`.

# The stop: the catcher key (item 1)

`oom-ops doctor` gains a check `config.mailcatcher`: `ok` with the URL when the key is present and the catcher answers `/api/v1/info` (HTTP::Tiny, two-second timeout), `warn` when present and not answering, and `info` (not a warning, exit code unchanged) when absent: "no mailcatcher key: oom-mailshot test shows mailing.preview's rendering instead; on a development cluster add `mailcatcher = http://127.0.0.1:8025`". The guide's rule "do not build a config from another" stays; the guide adds, where it names the catcher, that adding the one key to the config you were given is allowed and that `test` may be run again after it. `oom-mailshot test` without a catcher says the same sentence.

# Errors and fixes (item 2)

A usage error carries `code => 'usage'` in `--json` and on stderr, never null. `oom-mailshot status --mailing <bad id>` (and every `no mailing N` refusal in the tool) gets the fix `oom-ops run mailing.status --conf <conf> lists the mailings`, and a test proves every fix line the tool prints names a command that runs (parse them in `t/46`: the first word is `oom-ops` or `oom-mailshot`, the subcommand exists, required options are present).

# prepare after a send (items 3, 8)

`mailing.create` adds a plan note when a mailing in any state other than draft carries the same subject and lists: "sent before: mailing N (done, 2026-10-15 13:12) has this subject and these lists; this plan makes a new draft". `oom-mailshot prepare` prints that note under `ids:` and its `then:` line stays. `oom-mailshot audience` on a list that a mailing already uses ends with `then:` naming `status --mailing N` for the newest such mailing instead of `prepare`, and says a new `prepare` makes a new draft.

# After cleanup (items 5, 6)

The effect wording for an unlinked contact that traces point at becomes "N traces of mailing M keep its id and email; the contact is gone" (the id stays on the trace: Odoo does not clear a `many2one_reference`). `mailing.status` rows gain `recipients_now` beside `recipients`, with the `fields` meaning "contacts of the lists today, after any deletes" and `recipients` keeping Odoo's `total`; the guide explains that a done mailing's `recipients` falls to 0 when its contacts are gone while `sent` keeps the count. `oom-mailshot cleanup` prints counts for reverts as it does for deletes (`applied <run>: ok, undone 6` with the buckets).

# Reads and run folders (items 9, 10)

`oom-ops run` of a read accepts `--check` (no folder) and the registry gains a config key `record_reads = 0|1` (default 1, today's behaviour); the two stderr hint lines about `fields` print once per invocation, not per report. `oom-ops approve` prints "approved. Apply with:" on stdout when not `--json` and nothing but the JSON on stdout with `--json`; the guide says which stream carries what for every command (one table).

# The catcher API and shared instances (items 4, 7)

The guide names the keys of the catcher's search answer (`messages_count` is the matches; `total` is the whole box) and, in section 2's run registry paragraph, says to filter `runs` by `--actor` or `--record` on a shared instance from the start.

# The seven sentences

Each sentence the try-out quoted is corrected in `docs/AGENT-GUIDE.md` to say what is true after this piece (the `prepare` sentence covers the sent case; `doctor`'s list includes the catcher; the config rule names the one allowed addition; the error JSON's `code` is never null; `recipients` and `recipients_now`; the catcher's count key; the `no mailing` fix). `t/47` keeps passing; add a check that every `fix:` line quoted in the guide names a command that exists.

# Tests and documentation

`t/37` (the catcher check, three outcomes, with a fake HTTP answer), `t/44` (usage code, read `--check`, hints once), `t/46` (the fix lines run, prepare's sent note, audience's then, cleanup counts), `t/42` (the create note, `recipients_now`), `t/47`. Live: `t/83` and `t/85` on 16 unchanged in gating; run both and record. Docs: OPS.md, the guide, the run-book's items marked "done in 0.14" in place (a line under each), MAPPER-SPEC 9 (the `many2one_reference` not cleared, graded from the try-out's read), TEST-RESULTS, `debian/changelog` with `0.14 UNRELEASED` at the top.

# Out of scope

Reading the catcher from inside a primitive (the tool does it), deleting sent mailings, 17 to 19.
