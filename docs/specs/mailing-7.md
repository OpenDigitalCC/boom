---
title: "The eighth try-out's mailing items: a mailing operator's send --now, tags, a failed prepare, cleanup after it"
subtitle: "From the eighth try-out (docs/use-cases/mailshot.md, 'Eighth try-out', items 6 to 9), 0.21 on demo16 as a user with only the mass-mailing group"
brand: plain
---

# Where this comes from

The eighth try-out made a user with only the mass-mailing group, following the guide, and ran the mailshot as that user. That is the marketing session's real case on office.example.com. Four things went wrong.

The core items are in docs/specs/primitives-8.md and the wording in docs/specs/guide-9.md, both built beside this one: do not edit `docs/AGENT-GUIDE.md` or `lib/Odoo/Ops/Core/` here.

Read first:
- `docs/specs/README.md`;
- the eighth try-out section of `docs/use-cases/mailshot.md`, every item;
- `lib/Odoo/Ops/Mailing/Send.pm`, `Subscribe.pm`, `Common.pm` (`denied`, `read_named`);
- `lib/Odoo/Tools/Mailshot.pm` (`prepare`, `send`, `cleanup`, the `then:` lines, how a plan is printed);
- `lib/Odoo/Ops/Runner.pm` (how a failed change is recorded, `verified`);
- `t/lib/Odoo/Test/MailOperator.pm`;
- `t/42`, `t/46`, `t/83`, `t/85`.

# 1. send --now as a mailing operator (BUG)

`oom-mailshot send --mailing 429 --now --yes` as the operator printed `FAILED send send:mailing 429: Odoo Server Error: You are not allowed to access 'Outgoing Mails' (mail.mail) records ... Administration/Settings` and exit 3. The mail did go: the catcher had it, and the mailing was `done`. The run reads `failed`, with TOUCHED `-`. Without `--now` the same user's send is clean.

Find which call reads `mail.mail`. It could be the `--now` path's push of the mail queue (`process_email_queue` or reading the mails to push them), or the read-back. Then:
- A part of `--now` that only pushes or reads back, and is refused with Odoo's access text, does not fail the change. The send is applied. The read-back is `not verified` with a note naming `mail.mail` and its group. The `--now` push degrades to "queued; Odoo's cron sends it", as a send without `--now` does.
- The change fails only when Odoo refused the send itself, `action_send_mail` or `action_put_in_queue`.
- The `then:` line printed after a `test` recommends `send ... --now` only when this user can read `mail.mail`. Otherwise it recommends `send` alone.

Offline: `t/42` and `t/46`, with the fake refusing `mail.mail` to the test user. Live: `t/85`'s and `t/83`'s mailing-operator block sends with `--now` as the operator, and the run reads `applied`.

# 2. A tags column for a user who may not create tags

`prepare` with a contacts file whose tags column names a tag that does not exist failed on `tag-create`: `You are not allowed to create 'Partner Tags' (res.partner.category) records`. It failed after the list was made, leaving an empty list and a `partly-applied` run.

At plan time, when a tag would have to be made, ask Odoo whether this user may create `res.partner.category` (`check_access_rights('create', raise_exception=False)`). If not, hold the rows that need a new tag, `tag-not-allowed`, with the reason `this user may not create partner tags (needs Extra Rights/Contact Creation or Sales/User): make the tag with an administrator's config first, or leave the tags column empty`. Existing tags are still linked. Declare the hold (t/99), and add its row to the guide's section 5 table (t/47).

# 3. A FAILED apply in the tool says what to do

`prepare` and `send` printed a `FAILED ...` line and no `fix:` and no `resume` hint, unlike `oom-ops apply`. Make the tool print the same `fix:` and `then: oom-ops resume --conf ... --run <id>` lines, or the tool's own way on, when a change fails.

# 4. cleanup after a failed prepare

`cleanup --check` printed `would delete list 186 (t8-1016 List) outright (no mailing.subscribe run in this registry touched it)`. The `partly-applied` run `...170511-mailing.subscribe` touched list 186. The apply then held the delete as `in-use`, because two mailings name the list.

- Find runs by what they touched in any state that wrote something (`applied`, `partly-applied`, `failed` with something applied), and revert what they applied.
- `--check` predicts `in-use`. It reads which mailings name the list and says `would hold list 186: named by mailing 429, 430 (archived by this cleanup); ...`.
- When every mailing that names the list is one this cleanup archives (stamped), say what the owner can do. Decide whether a list named only by archived stamped mailings may be deleted. If Odoo allows it (check what `ondelete` the mailing's list relation has), delete it. Otherwise keep the hold and name the mailings.

Live: after the fix, run `oom-mailshot cleanup --stamp t8-1016 --check` and then `--yes` with the admin config `/srv/projects/odoo/oom/tmp/ops-local16.conf` on demo16. This takes away list 186 and the partly-applied run, which the try-out left. You may touch records stamped `t8-1016` for this, and only for this. Report what it did.

# 5. The tool's plans print their standing effects

`prepare` and `mailing.archive` print `side effects: 6 standing ... (oom-ops show lists them)` with no `standing:` lines. `oom-ops run` prints them since 0.21. Make the tool's plan print use the same printer, so the lines follow. The printer is in `bin/oom-ops`; move it into a library module both can call.

# Documentation and checks

- OPS.md and the mailshot use case's "With the tool" section: each of the five.
- TEST-RESULTS.
- `debian/changelog` under `0.22 UNRELEASED`: append a bullet, keep the others.
- Live: `./scripts/live-proof.sh 16 t/85-mailing-live.t t/83-mailshot-tool-live.t`.
- The offline suite: `./scripts/run-tests.sh --summary`.

Never touch other stamps on demo16: mailing 24, tryout-1015, live-test, OOMT, OOMM, g1015, ag1015, t2-1309, t2b1015, t3-1705, t4-2017, t5-0510, t6-1016, t7-1016, m5r-1016, m4guide, oomR*, oomA*, r3p*, HR Demo. `t8-1016` only as item 4 says.
