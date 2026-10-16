---
title: "Print this invoice and give me the file"
subtitle: "An invoice, a sale order and a purchase order brought to the calling service as files - core.reports and core.report"
brand: plain
---

# The question

A service is asked to "print this invoice and give me the file". Odoo renders the document; OOM brings it from the remote end to the service, as a file with its size, SHA-1 and page count. What the service does with the file (printing, a command) is a later tool's. `docs/OPS.md` ("Documents") has every parameter.

# Two routes

- Render: Odoo makes the PDF in the answer to a request on a web session. The config needs `credential = password` with `login` and a `password_file`; an API key cannot open a web session. This is `source=render`, the default.
- Stored copy: a report whose `attachment` is set leaves a PDF on the record, and `source=attachment` (or `auto`) reads it with any credential. Only the invoice on Odoo 16 does it among these three.

Where Odoo runs several hosts without a shared session directory or a sticky session cookie, a request can land on a host that does not know the session; the tool reopens it once and then refuses `transport/session-lost`, and the fix is on the server.

# From nothing to three files

`C` is the ops config. A draft prints as a quotation, a draft invoice or a request for quotation, so the order is: make the data, bring each document to the state its print needs, print.

Make the data with `core.import`, one model at a time and each a plan that is approved and applied: a partner (`key=ref`), a product (`key=default_code`), the three headers (`sale.order` by `client_order_ref`, `purchase.order` by `partner_ref`, `account.move` by `ref`, the partner named by `lookup`) and then the lines, each of its own model (`sale.order.line`, `purchase.order.line`, `account.move.line`) with a composite key, `key=order_id,product_id` (`key=move_id,product_id` for the invoice). A many2one key alone suits one line per order. A header that carries its lines in an `order_line` column is refused `usage`: the lines are loaded with their own import. `oom-ops guide` prints the guide; its section 4 has the commands with their files.

Bring the documents to their states with the state operations, each planned, approved and applied: `sale.confirm`, `purchase.confirm` and `account.post`, each naming the record as `order=` or `move=` (an id, or `name=<number>`), for example `oom-ops run sale.confirm --conf C --set order=name=S00042`. They hold on `already` (nothing to do), `state` (Odoo does not allow it from here: the hold names the operation that gets there), `ambiguous` (the name matches more than one) and `unknown-sale.order`, `unknown-purchase.order` or `unknown-account.move`. `sale.cancel`, `purchase.cancel`, `account.cancel` and `account.draft` go back. A state is changed through its operation and never written: `core.import` holds a row that sets `state`.

Print them:

```bash
oom-ops run core.reports --conf C --set model=account.move
oom-ops run core.report  --conf C --set report=account.report_invoice_with_payments --set model=account.move --set record=name=INV/2026/00005 --set dir=out/
oom-ops run core.report  --conf C --set report=sale.report_saleorder --set model=sale.order --set record=name=S00042 --set dir=out/
oom-ops run core.report  --conf C --set report=purchase.report_purchaseorder --set model=purchase.order --set record=name=P00007 --set dir=out/
```

`core.reports` names the reports of a model, and the one the Print menu uses is a bound one (from 0.21 the bound row the menu offers first carries a `note`, and each row says `stores_copy`). The commands above name the 16 invoice report. On 16 and 19 `account.report_invoice_with_payments` is bound, and it is the first `account.move` report the Print menu lists (the `note` marks it); on 18 it exists but is not bound, and the first is the vendor-bill report. `account.report_invoice` prints a customer invoice on all three series. `stock.move` has no `name` on 19: read `reference` there. The sale order is `sale.report_saleorder` and the purchase order `purchase.report_purchaseorder` on all three series. Print an invoice after `account.post`: Odoo stores the invoice's copy at the first print and does not refresh it after posting, so a copy stored while the invoice was a draft stays the draft's (the row says so for a draft, and its `stored_at` is the copy's creation date).

# Taking the trial data away

`revert` of each import run, in the reverse of the order they were made, each a plan that is approved and applied:

1. The lines. A line of a posted invoice, a confirmed sale order or a confirmed purchase order is held `state`, the reason naming its header and the operation to run first: `account.draft` for the invoice, `sale.cancel` or `purchase.cancel` for the orders (the states Odoo deletes a line from differ by model: an invoice line from draft or cancel, a sale order line from draft, sent or cancel, a purchase order line from draft, sent, to approve or cancel; the hold names them). Run it, apply it, plan the revert of the lines again.
2. The headers, held `state` in the same way when they are still confirmed or posted.
3. The product and the partner: delete what plans clean, archive what stays held. A partner is held `referenced` only while a document points at it, so once the documents are reverted its import revert plans clean and deletes it. A product that a confirmed order moved stock for stays held for good (the stock moves a confirm leaves, which a cancel does not remove): archive it with `core.archive` (`--set model=product.product --set ids=<id>`). A once-posted invoice put back with `account.draft` is deleted by its revert, and its number stays consumed. A cancelled order goes back to draft with `sale.cancel` or `purchase.cancel` and `--set draft=1`. Odoo's own counters (`customer_rank`, `supplier_rank`, bumped when an invoice or a bill is posted) no longer make the partner `changed-since`.

```bash
oom-ops run core.archive --conf C --set model=product.product --set ids=99,100
oom-ops run core.archive --conf C --set model=res.partner --set record=ref=t5-0510-cust
oom-ops run core.read --conf C --set model=res.partner --set domain='[["ref","=","t5-0510-cust"]]' --set fields=name,active --set archived=1
```

The end of a trial that confirmed or posted anything is: what plans clean is deleted, and what is left is the archived products, the cancelled stock moves and pickings, and the consumed sequence numbers. That is expected. A trial that never confirms reverts to nothing. A revert that failed leaves its run `failed` or `partly-applied`; `resume` finishes it and the original run then reads `reverted`. `oom-ops runs --since T` lists the runs. There is no stamp cleanup for imported data yet (`oom-mailshot cleanup` finds mailing data only).

# What to expect on disk

One file per record under `out/` (made 0700), mode 0600, named `<report_name>-<id>.pdf` because these three reports' file names are Python expressions. A second print of the same record is refused (`refused/exists`) unless `overwrite=1`. Each row carries `id` and `display_name` (the invoice's number), `size`, `sha1` (of the file) and `pages`. A PDF is about 25 to 32 KB and one page for a one-line document. A render carries its creation date, so printing again changes the SHA-1; a stored copy does not change.

On Odoo 16 the invoice report stores its copy under the number with `/` turned to `_` (`INV_2026_00005.pdf`); the row's `stored` is its id and `stored_name` its name, Odoo makes no second copy while that one exists, and `source=attachment` returns the first print with `stored`, `stored_name`, `stored_at`, `checksum_ok` and a `note`: the report names its stored file with an expression OOM does not evaluate, so OOM took the newest PDF on the record. Printed after posting, the stored copy is the print, so comparing them shows equality and nothing more. On 18 and 19 none of the three reports stores a copy, so `source=attachment` of the invoice is `refused/no-stored-copy` there and this comparison is for 16 only; only `account.report_original_vendor_bill` has `attachment` set on those series, and it stores a copy for vendor bills.

# Proof

`t/48-core-report-live.t` on 16, 18 and 19 on 15 October 2026, recorded in `docs/TEST-RESULTS.md`; 17 is not probed.
