---
title: "stock.dispatch and stock.link-stranded"
subtitle: "Recording dispatches that happened without being recorded, and repairing the stranded stock they leave"
brand: plain
---

# Where this comes from

`inbox/archive/2026-10-13-answered/2026-10-13-a-stock-ops-pack-for-dispatch-reconciliation.md` (the operations) and `…/2026-10-13-stock-model-behaviour-from-the-dispatch-catch-up.md` (rows SA1-SE4, the behaviour each rule rests on). Read both first. The working reference is Python in `/srv/projects/odoo/dispatch-reconciliation/lib/dispatch-so.py` and `lib/link-stranded.py` - read them for the exact Odoo calls and the order of steps; do not copy code, and do not run them (they are a production pipeline against an instance you cannot reach). `Odoo::Ops::Stock::Net` and `Odoo::Ops::Stock::Transfer` show how a stock write is planned and applied here; `profiles/stock/16.yaml`, `17.yaml`, `19.yaml` carry the field names per series.

# stock.dispatch

## Input

OOM does not read the office's portal; that is a Source's job (another specification). `stock.dispatch` takes rows already in its own shape, from a `.jsonl` file (`rows=`) or in-process (`records=`, a list), one row per sale order:

```json
{"key": "S00123", "values": {
  "order": "S00123",
  "date": "2026-09-07",
  "lines": [
    {"product": "C40", "qty": 120, "lots": {"L1": 70, "L2": 50}},
    {"product": "P30", "qty": 10, "lots": {"L3": 10}}
  ],
  "note": "Loading sheet 2026-09-07, answered by J.S.",
  "allow": ["expired", "stage-out"]
}}
```

`product` is `default_code`, `lots` maps lot names to quantities (their sum is what the paper says left; a line without lots is the full `qty` of whatever the pick holds, lot-free products only), `date` is the paper's dispatch date, `allow` lists the holds the owner has ruled through for this order (`expired`, `stage-out`, `reserved`), `note` is what goes on the transfers' chatter. A row may carry `held` and a reason, as Source rows do; it is carried into the plan.

## What the plan does per order

1. Find the order (`sale.order` by name); hold `no-order` if absent, `invoiced` if it has any invoice (SA4 - a user without accounting rights cannot have `qty_delivered` recomputed; draft or posted alike), `multi-out` if it has more than one outgoing picking not cancelled.
2. Find the chain: the pick (an internal picking of the order whose destination is an output location, or the warehouse's pick type) and the delivery (outgoing). When the pick is done or there is no pick, the facts are staged on the delivery (`stage-out` is then a hold unless allowed: stock drawn from output).
3. For each paper line, find the move for the product on the picking that receives the facts; hold `quantity-differs` when the paper quantity exceeds the ordered quantity on the sale line (the delivery would over-deliver), `no-move` when the product is not on the order.
4. Choose portions - which quants each lot quantity is drawn from - exactly as `choose_portions` does: one pool per lot drawn down across the pairs; tiers in order: stock the move already reserves, free stock, stock another move has reserved; within a tier loose before packages, largest first; output locations never count as available (SE4). A take from another move's reservation is `reserved` (held unless allowed, then reported as `reservation_released` in the change); what the pool cannot supply is `shortfall` (held). A partial take from a package arrives loose (`result_package` false) so the package is never split (SA8, SE2); a lot whose `expiration_date` is in the past is `expired` (held unless allowed); a lot whose expiration equals its `create_date` was never given one and is not expired (SC4).
5. Pre-checks that turn Odoo's refusals into holds: the acting user has an email address (SA1; probe `res.users` email, hold `blocker` naming it), `date` present and a date (`paper-date`), the picking not already done when it is the one to stage on, no move line of the picking changed by a user other than its creator since the paper date (`staff-edit`, a hold for a person).
6. One `custom` change per order, kind `dispatch`, carrying the whole staged plan: picking ids, per move the lines to write (lot, package, result package, location, quantity), the date, the note, the sale lines with their expected `qty_delivered` after (the delta is exactly the paper quantity per line - SC1), and the reservations the plan will release. The reason text is one line a person reads: the order, the date, the lines and lots.

Buckets: `dispatch`, and the holds `no-order`, `invoiced`, `multi-out`, `stage-out`, `quantity-differs`, `no-move`, `reserved`, `shortfall`, `expired`, `paper-date`, `staff-edit`, `blocker`, `held-*` from the row. Buckets sum to the row count.

## What apply does

In `apply_custom`, for one order, in this order, stopping at the first failure (the Runner journals it; nothing is rolled back - say in the result what was done):

1. Stage on the pick: remove the pick's reserved move lines for the moves in the plan (16: lines with `reserved_uom_qty`; 17+: unpicked lines), create the plan's lines with the done quantity (16 `qty_done`; 17+ `quantity` + `picked`), lot, package, result package, locations.
2. Validate the pick with the loop SD3: `button_validate` returns true or a wizard action; `stock.backorder.confirmation` → `process_cancel_backorder` (the remainder is closed with no backorder, as the paper is the whole truth); `expiry.picking.confirmation` → `process` only when the row allowed `expired`; `stock.immediate.transfer` → a fault (the plan always stages quantities - SA9); any other wizard → a fault; more than four rounds → a fault. Wizard creates return a list on XML-RPC: unwrap (SD2).
3. On the delivery: confirm/assign if needed, then stage the same lots and quantities (from the output location to the customer), validate with the same loop.
4. Backdate: `date_done` on both pickings, `date` on their moves and move lines, to the paper date (SC6).
5. Post an internal note (`message_post`, `mail.mt_note`) on each transfer: what the paper said, what the system held before, what changed, the note from the row.
6. Read back: both pickings `done`; each sale line's `qty_delivered` equals the expected value; the reservations released are listed. `after` is the read-back when every check holds, else undef (not verified).

A dispatch is irreversible (a validated picking is undone by a return, a separate write); say so on the change (`irreversible`).

## Series

16 and 19 differ as `profiles/stock/*.yaml` say (move line quantities, the immediate-transfer wizard); 19 names packages `stock.package`. Sale and stock on 19: check `sale.order.line.qty_delivered` still recomputes from done moves (SC1) and that a two-step warehouse (`delivery_steps` = `pick_ship`) yields a pick and a delivery on confirmation, as on 16.

## Tests

Offline: extend `t/lib/Odoo/Test/StockFixture.pm` with a sale order, its sale lines, a pick (internal, to output) and a delivery (outgoing), reserved move lines, quants in the stock bay and in output, an expired lot; make `button_validate` set `qty_delivered` on sale lines from done outgoing moves linked by `sale_line_id`, and return a backorder wizard action when done is below demand. `t/23-stock-dispatch.t`: every bucket at least once; the plan's portions; apply through the fixture with the wizard loop; read-back of `qty_delivered`; a row `allow`ing `expired`.

Live (`t/93-stock-dispatch-live.t`, gated like `t/94`): on 16 and 19, seed a two-step warehouse (write `delivery_steps` on the warehouse), lot-tracked products with stock in the bay (inventory through direct quant creates as `t/94` does), a confirmed sale order (so Odoo makes the pick and the delivery), then a paper row with lots that differ from what Odoo reserved; dispatch; assert pickings done, `qty_delivered` equals the paper, dates backdated, a note on each; a second row with a shortfall is held. Record counts and findings in TEST-RESULTS and MAPPER-SPEC section 9.

# stock.link-stranded

The shape it repairs (SA3): a line added to a pick already done becomes a stand-alone done move into the output location with no sale line and no onward move; the goods sit in output, `qty_delivered` never moves, nothing reaches the invoice.

Input: `orders=` (list) or `rows=`; per order: find stranded moves (done, no `sale_line_id`, no `move_dest_ids`, on a non-outgoing transfer of the order, destination equal to the delivery's source). Holds: `invoiced` (SA4), `no-sale-line` (the product has no single sale line on the order), `delivery-not-done` (validate it normally instead), `not-free` (the stock is no longer free in output), `over-delivery` (the delivery would exceed the ordered quantity; `allow_over=1` permits), `already-linked` (the delivery already carries an unlinked extra move for the product). Change per stranded move: kind `link`, vals: the delivery, the product, the lots and quantities from the stranded move's lines, the sale line, the stranded move id, the expected `qty_delivered` after. Apply: create a move on the done delivery with `sale_line_id` and `move_orig_ids` set, its lines with the lots, validate it the way `link-stranded.py` does (read the Python for the exact sequence Odoo 16 accepted), backdate to the delivery's `date_done` (or `date=`), post the note, read back `qty_delivered`. Irreversible.

Tests: offline `t/24-stock-link-stranded.t` on the extended fixture (a stranded move planted by adding a done line to a done pick); live in `t/93` after a dispatch: add a line to the done pick by hand through the mapper (reproducing SA3), then link it and assert `qty_delivered` rose by the stranded quantity.

# Out of scope

Reading the portal's tables (a Source), returns as the undo of a dispatch, the queue around several orders (the caller loops), any write to the portal.
