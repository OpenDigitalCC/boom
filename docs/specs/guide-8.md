---
title: "The seventh try-out's guide items: what differs on 18, and the mailshot's order"
subtitle: "From the seventh try-out (docs/use-cases/mailshot.md, 'Seventh try-out'), 0.20 on demo18 and demo16"
brand: plain
---

# Where this comes from

The seventh try-out was the first to run the documents walk on Odoo 18. What it found wrong or missing in the guide is wording. This spec covers it in `docs/AGENT-GUIDE.md`, and in `docs/use-cases/documents.md` where the same sentence stands. Code items are built beside this one in docs/specs/primitives-7.md and mailing-6.md: do not edit lib/ here.

Where a sentence depends on what those two specs add, write it as shipped in 0.21, and name the spec in your report. Check every other statement against the code or a read on demo16 and demo18 before writing it. A sentence the code does not bear out is not written: report it instead.

Read first:
- `docs/specs/README.md`;
- the seventh try-out section of `docs/use-cases/mailshot.md` (every item and the guide sentences);
- `docs/specs/primitives-7.md` and `mailing-6.md`;
- `docs/AGENT-GUIDE.md`;
- `docs/use-cases/documents.md`;
- `t/47`.

# What to say

1. **Which report to print, by series.** The guide's print examples use `account.report_invoice_with_payments`, which is not bound on 18. Say that `core.reports` names the reports of a model, and that the one the Print menu uses is the bound one (primitives-7 marks it). Give the 16 and the 18 names side by side for the invoice, the sale order and the purchase order. Read them on demo16, demo18 and demo19 with `core.reports`.
2. **The stored copy on 18.** On 18, and 19 if it is the same (read it), the invoice report stores no copy, so `source=attachment` is `refused/no-stored-copy`. Say which series store a copy of which report, and that the stored-copy comparison applies only there.
3. **The line holds.** Replace "Odoo deletes a line only from draft or cancel" with: the hold names the states Odoo deletes a line from, which differ by model and series, and the operation to run. Give one example.
4. **doctor on 18.** A pack that is not covered on a series is reported as `info` and does not fail `doctor` (primitives-7). Say which packs are 16 only (mailing). Say that `warn profile.stock ... using 17` on 18 is a real warning, and what it means for a walk that confirms orders.
5. **The side effects in the plan.** The plan now prints each standing effect (primitives-7). Correct "and the plan says so" if needed, so that it matches.
6. **The mailshot order with a blacklisted address.** `prepare` holds a blacklisted row and says so in a `held:` line (mailing-6). To have a blacklisted address on the list, subscribe it first and blacklist it after. Put this in section 7.1.
7. **The blacklist row's id** is in `created` (mailing-6).
8. **cleanup** finds the subscribe runs that touched the stamp's list or contacts, not only those that name the stamp (mailing-6).
9. **`runs --actor`** leaves out the closed `nothing` runs. `--state nothing` (or `--all`) shows them. One clause.
10. **The approval fingerprint** is of the plan's content, so two plans with the same content share it. It is not a run id. One clause.
11. **The fields hint**, as primitives-7 ships it (`--quiet` or once only). One clause where the guide describes the hint.
12. **A mailing-operator user.** The guide says what `unreadable` shows for a user with only the mass-mailing group. Check that it says how such a user's config is made (`core.user` and a password credential copy). Add it if it is missing.

# Checks

- The guide stays under 920 lines. Fold text into existing paragraphs where you can.
- `t/47` passes.
- The offline suite passes: `./scripts/run-tests.sh --summary`.

Add a `debian/changelog` bullet under `0.21 UNRELEASED`: append it, keep the others.
