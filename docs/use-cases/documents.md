---
title: "Print this invoice and give me the file"
subtitle: "An invoice, a sale order and a purchase order brought to the calling service as files - core.reports and core.report"
brand: plain
---

# The question

A service is asked to "print this invoice and give me the file". Odoo renders the document; OOM brings it from the remote end to the service, as a file with its size, SHA-1 and page count. What the service does with the file (printing, a command) is a later tool's. `docs/OPS.md` ("Documents") has every parameter.

# Two routes

- Render: Odoo makes the PDF in the answer to a request on a web session. The config needs `credential = password` with `login` and a `password_file`; an API key cannot open a web session. This is `source=render`, the default.
- Stored copy: a report with an `attachment` expression may leave a PDF on the record, and `source=attachment` (or `auto`) reads it with any credential. Printing a record once and reading `stored` on the row shows whether the report left one; `source=attachment` answers `refused/no-stored-copy` when the record holds none. Of these three documents only the invoice reports on Odoo 16 have an `attachment` expression.

Where Odoo runs several hosts without a shared session directory or a sticky session cookie, a request can land on a host that does not know the session; the tool reopens it once and then refuses `transport/session-lost`, and the fix is on the server.

# From nothing to three files

`C` is the ops config. A draft prints as a quotation, a draft invoice or a request for quotation, so the order is: make the data, bring each document to the state its print needs, print.

Make the data with `core.import`, one model at a time and each a plan that is approved and applied: a partner (`key=ref`), a product (`key=default_code`), the three headers (`sale.order` by `client_order_ref`, `purchase.order` by `partner_ref`, `account.move` by `ref`, the partner named by `lookup`) and then the lines, each of its own model (`sale.order.line`, `purchase.order.line`, `account.move.line`) with a composite key, `key=order_id,product_id` (`key=move_id,product_id` for the invoice). Lines that repeat a product on one document are keyed by `move_id,name` (or `order_id,name`). A many2one key alone suits one line per order. A header that carries its lines in an `order_line` column is refused `usage`: the lines are loaded with their own import. `oom-ops guide` prints the guide; its section 4 has the commands with their files.

Bring the documents to their states with the state operations, each planned, approved and applied: `sale.confirm`, `purchase.confirm` and `account.post`, each naming the record as `order=` or `move=` (an id, or `name=<number>`), for example `oom-ops run sale.confirm --conf C --set order=name=S00042`. They hold on `already` (nothing to do), `state` (Odoo does not allow it from here: the hold names the operation that gets there), `ambiguous` (the name matches more than one) and `unknown-sale.order`, `unknown-purchase.order` or `unknown-account.move`. `sale.cancel`, `purchase.cancel`, `account.cancel` and `account.draft` go back. A state is changed through its operation and never written: `core.import` holds a row that sets `state`.

Print them:

```bash
oom-ops run core.reports --conf C --set model=account.move
oom-ops run core.report  --conf C --set report=account.report_invoice_with_payments --set model=account.move --set record=name=INV/2026/00005 --set dir=out/
oom-ops run core.report  --conf C --set report=sale.report_saleorder --set model=sale.order --set record=name=S00042 --set dir=out/
oom-ops run core.report  --conf C --set report=purchase.report_purchaseorder --set model=purchase.order --set record=name=P00007 --set dir=out/
```

`core.reports` names the reports of a model with each report's `binding` (bound to the model's Print menu) and `attachment` expression as Odoo holds them. The commands above name the 16 invoice report. On 16 and 19 `account.report_invoice_with_payments` is bound; on 18 it exists but is not bound. `account.report_invoice` prints a customer invoice on all three series. `stock.move` has no `name` on 19: read `reference` there. The sale order is `sale.report_saleorder` and the purchase order `purchase.report_purchaseorder` on all three series. Print an invoice after `account.post`: on 16 Odoo stores the invoice's copy at the first print and does not refresh it after posting, so a copy stored while the invoice was a draft stays the draft's (the row says so for a draft, and its `stored_at` is the copy's creation date).

# Taking the trial data away

`revert` of each import run, in the reverse of the order they were made, each a plan that is approved and applied:

1. The lines. The plan states a line's parent when Odoo will not delete the line from where it is, and names the state operations the pack has, for example `account.move.line 150: its move INV/2026/00005 (54) is posted; Odoo deletes a line only from draft or cancel; state operations for account.move: account.post, account.cancel, account.draft`. The delete is planned. Odoo refuses it at apply, the run reads `failed` with Odoo's words, and the caller runs the state operation (`account.draft` for the invoice, `sale.cancel` or `purchase.cancel` for the orders), applies it and runs `resume`.
2. The headers, with the same note when they are confirmed or posted.
3. The product and the partner: delete what plans clean, archive what stays held. A partner is held `referenced` only while a document points at it, so once the documents are reverted its import revert plans clean and deletes it. A product that a confirmed order moved stock for stays held for good (the stock moves a confirm leaves, which a cancel does not remove): archive it with `core.archive` (`--set model=product.product --set ids=<id>`). A once-posted invoice put back with `account.draft` is deleted by its revert, and its number stays consumed. A cancelled order goes back to draft with `sale.cancel` or `purchase.cancel` and `--set draft=1`. Odoo's own counters (`customer_rank`, `supplier_rank`, bumped when an invoice or a bill is posted) never make the partner `changed-since`.

```bash
oom-ops run core.archive --conf C --set model=product.product --set ids=99,100
oom-ops run core.archive --conf C --set model=res.partner --set record=ref=t5-0510-cust
oom-ops run core.read --conf C --set model=res.partner --set domain='[["ref","=","t5-0510-cust"]]' --set fields=name,active --set archived=1
```

The end of a trial that confirmed or posted anything is: what plans clean is deleted, and what is left is the archived products, the cancelled stock moves and pickings, and the consumed sequence numbers. A trial that never confirms reverts to nothing. A revert that failed leaves its run `failed` or `partly-applied`; `resume` finishes it and the original run then reads `reverted`; `runs close` ends a run the caller will not finish. `oom-ops runs --since T` lists the runs. `oom-mailshot cleanup` finds mailing data only: imported data is removed by these reverts, one run at a time.

# What to expect on disk

One file per record under `out/` (made 0700), mode 0600, named `<report_name>-<id>.pdf` because these three reports' file names are Python expressions. A second print of the same record is refused (`refused/exists`) unless `overwrite=1`. Each row carries `id` and `display_name` (the invoice's number), `size`, `sha1` (of the file) and `pages`. A PDF is about 25 to 32 KB and one page for a one-line document. A render carries its creation date, so printing again changes the SHA-1; a stored copy does not change.

On Odoo 16 the invoice report stores its copy under the number with `/` turned to `_` (`INV_2026_00005.pdf`); the row's `stored` is its id and `stored_name` its name, Odoo makes no second copy while that one exists, and `source=attachment` returns the first print with `stored`, `stored_name`, `stored_at`, `checksum_ok` and a `note`: the report names its stored file with an expression OOM does not evaluate, so OOM took the newest PDF on the record. Printed after posting, the stored copy is the print, so comparing them shows equality and nothing more. On 18 and 19 the invoice, sale order and purchase order reports have no `attachment` expression, so `source=attachment` of the invoice is `refused/no-stored-copy` there and this comparison is for 16 only.

# Proof

`t/48-core-report-live.t` on 16, 18 and 19, recorded in `docs/TEST-RESULTS.md`; 17 is not probed.
