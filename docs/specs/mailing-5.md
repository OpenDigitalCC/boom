---
title: "A read refused on a field's compute: name the field, read the rest, and say what to do"
subtitle: "From the marketing filing of 2026-10-16 (inbox/2026-10-16-mailing-status-still-faults-on-0-19.md): mailing.status still faults on account.move with 0.19 on office.example.com"
brand: plain
---

# Where this comes from

0.19 made every read of the mailing pack name its fields (docs/specs/mailing-4.md). On office.example.com (Odoo 16.0-20250909; user `auto@portal.example.com`, internal user, mass-mailing user group, no accounting group) `oom-ops run mailing.status --json` with no filter still faults:

    code 200, kind fault, fix null:
    Odoo Server Error: You are not allowed to access 'Journal Entry' (account.move) records. ...

and the audit's last line is `"method":"search_read","model":"mailing.mailing","fault_category":"access","outcome":"fault"`, with no field list. `mailing.preview`, `mailing.create` and `mailing.test` (one mailing each) work for this user. On demo16 the fault does not reproduce: `mass_mailing_sale`'s `sale_invoiced_amount` is computed with `sudo()` there, and it is not read any more.

So one of the fields mailing.status does name reaches `account.move` without sudo, on some mailing of the latest 20. The likeliest one, to prove or rule out first: `total` (`_compute_total` calls `_get_recipients()`, which searches the mailing's target model with its `mailing_domain`). A mailing on `res.partner` whose domain filters on invoices, for example `[('invoice_ids.state', '=', 'posted')]`, makes that search join `account.move`, and Odoo checks the user's access to it. The read faults only when such a mailing is among the rows, which is why the reads of one mailing work. Other candidates, if that is not it: a counter field, or a record rule on `mailing.mailing`. Read first: `docs/specs/README.md`; the filing (every line); `docs/specs/mailing-4.md`; `lib/Odoo/Ops/Mailing/Status.pm` and `Common.pm` (`denied`); the Odoo 16 source of `mass_mailing/models/mailing.py` (`_compute_total`, `_get_recipients`, `_compute_statistics`) through `./scripts/cluster.sh src 16 <path>`; `lib/Odoo/Error.pm` (`is_access_denied`, `fix`); where the audit line is written (`lib/Odoo/Ops/Audit*` or wherever `fault_category` is set); `t/42`, `t/51`, `t/85`.

# Reproduce first, on demo16

Before writing a fix, reproduce on demo16 as a user with only the mass-mailing group, the way t/85's mailing-operator block makes one. Make a draft mailing stamped `m5r-1016` on `res.partner` with a domain over invoices, and run `mailing.status` with no filter and with `mailing=<id>` as that user. Record which field faults by reading the fields one at a time. If `total` does not fault, try the other candidates and record what was tried. Write what was found in the report and in MAPPER-SPEC section 9 (the rights each mailing field's compute needs). Remove the mailing and the user afterwards.

# A refused read names the field and reads the rest

In `Odoo::Ops::Mailing::Common`, add one helper used by every multi-field read of the pack (`status` first; then `lists`, `contacts` and the reads inside `preview`, `send`, `test` where a computed field is named). When a `search_read` or `read` is refused with Odoo's access text:

1. Find the refused fields. Read the same ids (for a `search_read`, search the ids first with the same domain, order and limit, which needs no fields) with one field at a time, only for the computed fields among those asked (stored fields cannot be refused on their compute; the profile or `fields_get` says which are computed). Bound it: at most the fields asked, once per call.
2. Read the rows again without the refused fields.
3. For each refused field, read it per row. A field that faults on some rows only (the case above: `total` on the one partner-domain mailing) is null on those rows and present on the others.
4. Each row with a null from this carries `unreadable: { <field>: "<field> not readable by this user: its compute reads <model> (needs <group>)" }`, the model and group taken from Odoo's text as `denied` does. The report carries `unreadable_fields`, the list.

In `mailing.status` a refused `total` makes `recipients` null with that note. `recipients_now`, which OOM counts from the subscriptions, is still given. A refused counter is null with the note, never 0. When a field the operation cannot do without is refused (`id`, `subject`, `state`), the fault stands, with the fix line below.

# The audit names the fields; a fault has a fix

Every audit line of a `read` or `search_read` carries `fields`, the list asked. When the helper ran, the line of the first, refused read carries `refused_fields`, and the retry lines are written as usual. An access fault (`fault_category: access`) never has `fix: null`. Its fix names the model, the groups from Odoo's text and what was being read, for example `this user may not read account.move (needs Accounting/Billing or Sales/User: Own Documents Only); the read was mailing.mailing fields subject,state,total,...; ask the administrator for the group, or name a mailing with --set mailing=<id>`. Put that wording in one place in `Odoo::Error` or the operation layer, so every pack's access fault gets it. Add the row to the guide's section 5 error table if the code or kind is new (t/47 checks it).

# Tests and documentation

Offline:
- `t/42`: the fake refuses `total` on one mailing of three, with Odoo's text naming `account.move`. `mailing.status` returns three rows, that one with `recipients: null` and `unreadable`, and no fault. A refused `subject` still faults, with the fix.
- `t/51` or the audit test: `fields` on every read line; `refused_fields` on the refused one.
- An access fault from any op carries a fix.

Live: run `./scripts/live-proof.sh 16 t/85-mailing-live.t t/83-mailshot-tool-live.t`. Extend t/85's mailing-operator block with the reproduction above: the stamped partner-domain mailing, `mailing.status` with no filter as that user, and the row's `unreadable`. If the reproduction did not fault on demo16, say so in the test's diag and in the report, and prove the helper with the fake only.

Never touch other stamps on demo16: mailing 24, tryout-1015, live-test, OOMT, OOMM, g1015, ag1015, t2-1309, t2b1015, t3-1705, t4-2017, t5-0510, t6-1016 (a try-out is running under it now), m4guide, oomR*, oomA*, r3p*, HR Demo.

Docs:
- OPS.md: what a refused field does.
- The guide: section 4's sentence that the pack works for a mailing operator, now with "a field this user may not compute is null with `unreadable` saying why"; and section 5 for the fix line.
- MAPPER-SPEC section 9: what the reproduction found.
- TEST-RESULTS.
- `debian/changelog` under `0.20 UNRELEASED` (open: append to the entry, keep its first bullet).

The filing is answered in place with a section "Answered 2026-10-16 (0.20)" and moved to `inbox/archive/2026-10-16-answered/` in the MAIN checkout. `inbox/` is git-ignored and absent in a worktree: do the move with `mv` in the main checkout for that one file only, and say so in the report. Buckets and holds declared (t/99).

# Out of scope

office.example.com and the marketing session's config: the build never touches them. The reply note to marketing is the owner's session's to write.
