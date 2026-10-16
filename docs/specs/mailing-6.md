---
title: "The seventh try-out's mailing items: prepare says what it held, the blacklist row is created, cleanup finds its runs by what they touched"
subtitle: "From the seventh try-out (docs/use-cases/mailshot.md, 'Seventh try-out', items 12, 13 and 14), 0.20 on demo16"
brand: plain
---

# Where this comes from

The seventh try-out ran a mailshot on 16 with one address blacklisted. It worked, with three items that need code. The core items are in docs/specs/primitives-7.md and the wording in docs/specs/guide-8.md, both built beside this one: do not edit `docs/AGENT-GUIDE.md` here, nor `lib/Odoo/Ops/Core/`.

Read first:
- `docs/specs/README.md`;
- the seventh try-out section of `docs/use-cases/mailshot.md` (items 12 to 17);
- `lib/Odoo/Tools/Mailshot.pm` (`prepare`, `cleanup`);
- `lib/Odoo/Ops/Mailing/Subscribe.pm` and `Blacklist.pm`;
- how an apply prints `created:` and `custom:` (`lib/Odoo/Ops/Runner.pm`, `bin/oom-ops`);
- `lib/Odoo/Ops/Runs.pm` (`touched`, `list record=`);
- `t/42`, `t/46`, `t/83`, `t/85`.

# 1. prepare says what it held

`oom-mailshot prepare` with a contacts file whose -c address is on the blacklist holds that row (`blacklisted`), makes the list with two contacts and the mailing, and exits 0. Its last lines say `ids: list 171, contacts 478 479` and nothing about the held row. The hold itself is right.

Make `prepare` print, before `ids:`, one line for each kind of row held, with the count and the addresses, for example `held: 1 blacklisted (t7-1016-c@example.com): Odoo never mails it; mailing.blacklist mode=remove first if it should be on the list`. Put the same in `--json` as `held`. Keep exit 0: a held row is not a failure. Tests: `t/46`.

# 2. The blacklist row is in `created`

`mailing.blacklist` (add) printed `custom: row:email (blacklist-add): returned 110` and no `created:` block. Report the row under `created: mail.blacklist 110` when Odoo made it, and under `written:` (or `unarchived:`, whichever the code's buckets already name) when an archived row was made active again. Keep the `custom` line if the runner needs it, but the id must be where the guide says ids are. Make `remove` symmetric: name the row it archived. Tests: `t/42`. Live: `t/85`.

# 3. cleanup finds a subscribe run by what it touched

`cleanup --stamp t7-1016 --check` printed `would delete contact t7-1016-c@example.com outright (no mailing.subscribe run of this registry made them)`. Run `...-mailing.subscribe` of the same registry did make that contact. It named the list by id (`list=171`), so the stamp match on the run's parameters missed it.

Make cleanup find a subscribe run that touched a stamped list or contact, using the run registry's `touched` record (`runs --record`), as well as by stamp in the parameters. Revert it like the others. When a contact really was made by no run, keep the outright delete, and word the reason `no mailing.subscribe run in this registry touched it`. Tests: `t/46`. Live: `t/83`.

# Documentation and checks

- OPS.md and the mailshot use case's "With the tool" section: the three.
- TEST-RESULTS.
- `debian/changelog` under `0.21 UNRELEASED`: append a bullet, keep the others.
- Live: `./scripts/live-proof.sh 16 t/85-mailing-live.t t/83-mailshot-tool-live.t`.
- The offline suite: `./scripts/run-tests.sh --summary`.

Never touch other stamps on demo16: mailing 24, tryout-1015, live-test, OOMT, OOMM, g1015, ag1015, t2-1309, t2b1015, t3-1705, t4-2017, t5-0510, t6-1016, t7-1016, m5r-1016, m4guide, oomR*, oomA*, r3p*, HR Demo. Buckets and holds declared (t/99).
