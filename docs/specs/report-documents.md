---
title: "Documents, proved on the three that matter: an invoice, a sale order, a purchase order"
subtitle: "The live test of core.report prints each and brings it to a local file; the run-book shows how"
brand: plain
---

# Where this comes from

`docs/specs/report-fetch.md` (built 2026-10-15, merged `b4bab34`) proved `core.report` on a partner report of the test's own making and a draft sale order. The owner, the same day: "test to include printing an invoice and sale order, purchase order, and retrieving the document locally". This piece is that test and the worked example it leaves behind. Read first: `docs/specs/README.md`; `docs/specs/report-fetch.md`; `lib/Odoo/Ops/Core/Report.pm`, `Reports.pm`; `t/48-core-report.t`, `t/48-core-report-live.t` (the seeding and the stamp, to be extended, not replaced); `docs/OPS.md` where `core.report` is documented; `docs/AGENT-GUIDE.md` section 4; the `purchase` module's report (`purchase.report_purchaseorder`, `purchase.action_report_purchase_order`), `account`'s (`account.report_invoice`, `account.report_invoice_with_payments`, `account.account_invoices`) and `sale`'s (`sale.report_saleorder`, `sale.action_report_saleorder`) in the 16 source in the container `odoo-cluster-odoo16-a-1` under `/opt/odoo/custom/src/odoo/addons`, and 18's and 19's where the README names the containers.

# The three documents

`t/48-core-report-live.t` grows three blocks, each under the test's stamp, each removed at the end:

- **Sale order**: a confirmed `sale.order` for a stamped partner with one stamped product line (confirm it through the model's action so the document is an order, not a quotation: say which action and what the printed title is on each series), printed with `sale.report_saleorder` through `core.report`, `source=render`, to the test's directory; then `source=attachment` or `auto` where the report stores a copy on that series (read `ir.actions.report.attachment` through `core.reports` and assert on what it says rather than assuming).
- **Invoice**: a customer invoice (`account.move`, `move_type=out_invoice`) for the same partner with one line, posted (`action_post`) so it carries a number, printed with `account.report_invoice_with_payments` (the one the Print menu binds; confirm through `core.reports` with `binding`), and the stored copy after the render (the invoice report has `attachment` set and `attachment_use` on 16; assert what `core.reports` says, and that `stored` names the attachment the render left). Posting needs a journal and an account: take the defaults the company has (the demo's chart is installed since `account` is), and hold with a clear skip if the company has no sales journal.
- **Purchase order**: a `purchase.order` for a stamped vendor with one line, confirmed (`button_confirm`), printed with `purchase.report_purchaseorder` (and the RFQ report `purchase.report_purchasequotation` for the draft, before confirming, so both appear). When the `purchase` module is not installed on the series the block skips, saying `purchase not installed on <series>: module-install purchase` as a diag, and the rest of the file still runs; `core.reports` is what tells the test (search by `report_name`), not a hard-coded assumption.

For each document the test asserts: the file exists under the directory, mode 0600, starts with `%PDF-`, `pages` is at least 1, `sha1` equals the SHA-1 of the file on disk, the row's `id` and `display_name` are the record's, and a second `core.report` of the same record without `overwrite` refuses as `core.fetch` does while with `overwrite` it rewrites the file and the two SHA-1s differ or not (say which: a rendered PDF carries a creation date, so they differ; a stored copy does not change). Clean-up: the posted invoice cannot be deleted while posted; cancel it (`button_draft`, then `button_cancel`, or whatever the series allows) and delete, or leave it cancelled under the stamp and say so in TEST-RESULTS, naming the ids; the sale and purchase orders cancel and delete; the partner, product and the files go.

The offline `t/48-core-report.t` gets one block mirroring the invoice case on the fake (a report with `attachment` set and the stored copy found by name), so the behaviour is covered without the instance.

# The worked example

`docs/OPS.md` under `core.report` and the agent guide section 4 gain the three commands as a reader would run them (`core.reports --set model=account.move`, then `core.report` for each of the three), with the `source` to use for each and what the row says; the guide stays within t/47's rules (every fenced command exists, every option known). `docs/use-cases/documents.md` (new, house style, short): the question a service asks ("print this invoice and give me the file"), the two routes, the multi-host caveat, the three commands, what to expect on disk. The use-cases README lists it.

# Series and records

Run on 16, 18 and 19 (the README's configs plus the `tmp/ops-session<S>.conf` password configs that exist for 16, 18 and 19; `./scripts/live-proof.sh <S> t/48-core-report-live.t` sets the gates). On 16 the `purchase` module may not yet be installed when you run: the block skips as specified, and TEST-RESULTS says so for that series; do not install modules yourself. 17 not probed. `matrix.yaml` unchanged unless a new operation appears (none is expected). TEST-RESULTS records the three documents per series with their sizes and page counts; MAPPER-SPEC section 9 gets a row per fact learned (which invoice report the menu binds per series, whether the sale and purchase reports store copies, what the confirmed order's printed title is), graded live. `debian/changelog` bullet under `0.16 UNRELEASED` (open: append).

# Out of scope

Any local action on the file; a new operation; wizard-driven reports; 17.
