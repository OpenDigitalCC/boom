---
title: "The sixth try-out's code items: a hold's article, the stored copy's row"
subtitle: "From the sixth try-out (docs/use-cases/mailshot.md, 'Sixth try-out', items 3 and 9), 0.19 on demo16"
brand: plain
---

# Where this comes from

The sixth try-out took three documents from nothing to print and back, and ran a mailshot, with the guide alone. It found no blocking bug. This spec has the two items that need code. The wording items are in docs/specs/guide-7.md, built beside this one: do not edit `docs/AGENT-GUIDE.md` here. Read first: `docs/specs/README.md`; the sixth try-out section of `docs/use-cases/mailshot.md` (items 3, 9 and the guide sentences); `lib/Odoo/Ops/Runner.pm` around `unlink_requires` (lines 760-830); `lib/Odoo/Ops/Behaviour.pm`; the behaviour files for 16, 18 and 19; `lib/Odoo/Ops/Core/Report.pm`; `t/48`, `t/49`, `t/50`.

# A hold reads as English (item 9)

The header revert's hold read `account.move 74 is in state posted; Odoo deletes an move only from draft or cancel`. The text builds `"an $noun"`. Choose the article from the noun (`a move`, `an order`, `an invoice`), or give the behaviour file the noun with its article. Check every `noun` in every behaviour file of 16, 18 and 19 reads right in both texts, the header one and the line one.

The try-out also noted that the sale-order header says "draft or cancel" while its lines say "draft or sent or cancel". Check both lists against the Odoo source of each series (`./scripts/cluster.sh src <series> addons/sale/models/sale_order.py` and `sale_order_line.py`; the same for purchase and account), and correct any that differ. Record what the source says in MAPPER-SPEC beside the behaviour files.

A test (`t/50` or the behaviour test) renders the hold text for every noun and checks there is no `an ` before a consonant or `a ` before a vowel.

# The stored copy's row says what it is (item 3)

`core.report --set source=attachment` on the invoice returned `"source": "attachment 279"`, `stored_at`, `checksum_ok` and a `note`, but no `stored` and no `stored_name`. A render row carries all three. Make the attachment row carry `stored` (the id) and `stored_name` (its file name) as the render row does. Keep `source`.

Reword the `note` so a reader can act on it. Today it reads `the newest PDF on the record: the report's attachment expression is not a plain string`. Say that the report names its stored file with an expression OOM does not evaluate, so OOM took the newest PDF attached to the record, and that `stored_name` is the file it took. Update the `fields` meaning to match.

Tests: `t/48` for the row shape of both sources. Live on 16, 18 and 19: `./scripts/live-proof.sh <S> t/49-documents-pack-live.t` (t/49 or the report live test already prints the invoice; add the checks of `stored` and `stored_name` on the attachment row).

# Documentation

- OPS.md: the attachment row's keys and the note.
- MAPPER-SPEC: the unlink states from the source.
- TEST-RESULTS.
- `debian/changelog` under `0.20 UNRELEASED`: append a bullet to the entry, keep the others.

Never touch other stamps on the demo instances: mailing 24, tryout-1015, live-test, OOMT, OOMM, g1015, ag1015, t2-1309, t2b1015, t3-1705, t4-2017, t5-0510, t6-1016, m5r-1016, m4guide, oomR*, oomA*, r3p*, HR Demo. Buckets and holds declared (t/99).
