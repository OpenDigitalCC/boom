---
title: "stock-65: lot-totals-internal on a receipt or a delivery"
subtitle: "From a client session on Odoo 16 with boom 0.64 (14/12/2026). stock.validate reports a violated invariant where there is none"
brand: plain
---

Read first:

- `docs/specs/README.md`, all of it;
- `behaviours/stock.quant/16.yaml` (and 17, 18, 19), the `lot-totals-internal` invariant;
- `lib/Odoo/Ops/Invariant.pm`, `for_plan`, `measure` and `judge`;
- `lib/Odoo/Ops/Stock/` for `stock.validate`;
- the note this answers: `inbox/2026-12-14-from-client-development-note-on-any-record-and-receipt-invariant.md` (F2).

# What happens

- `stock.validate` on one incoming picking (a receipt from a supplier location), 24 units of a lot-tracked product.
- The picking reaches `done` and the stock is in the destination: `returned {"state":"done"}`.
- Then the run prints `INVARIANT VIOLATED lot-totals-internal (stock.quant)`, `before 552628.43, after 552652.43`, and exits 3.

The invariant says the total of each product and lot over internal locations is unchanged by an apply. That holds for a move between internal locations. A receipt brings stock in from outside (supplier, inventory adjustment, production), and a delivery sends it out (customer, scrap), so the internal total changes by design. `for_plan` attaches the invariant to every plan that touches `stock.quant`, so every receipt and every delivery reports a fault.

# 1. The invariant expects the boundary moves

- `lot-totals-internal` expects the internal total of each product and lot to change by exactly what the apply's done moves carried across the internal boundary: plus the quantity of each move line from a non-internal location into an internal one, minus each from an internal location to a non-internal one.
- A move between two internal locations counts for nothing, so an internal transfer still expects "unchanged", as now.
- Anything else is still a violation: a receipt of 24 that leaves the internal total 48 higher, or a delivery that changes a lot it did not carry.
- How the expected change is written in the behaviour file is the builder's choice (an `expect` that names the boundary, or a computed expectation in `Invariant.pm`), as long as the four series' files read the same way.

# 2. The report says what was expected

On a violation, the line names the expected change beside before and after, for example `before 552628.43, after 552700.43, expected +24.00 (receipts 24.00, deliveries 0.00)`, so a reader sees which part is wrong.

# Tests

- FakeOdoo: a receipt of 24 (supplier to internal) passes; a delivery of 10 (internal to customer) passes; an internal transfer passes; a receipt whose quant rises by 48 fails, with the expected change in the message.
- One picking with lines on two lots, one received and one moved internally, passes.
- Live on 16 and 19 (t/94-t/99 style): validate a seeded receipt and a seeded delivery; both exit 0.
