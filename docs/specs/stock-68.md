---
title: "stock-68: every picking a dispatch validates is seen by lot-totals-internal"
subtitle: "Follow-up to stock-65 (15/12/2026). A dispatch names one picking; the crossings miss the others it validates"
brand: plain
---

Read first:

- `docs/specs/README.md`, all of it;
- `docs/specs/stock-65.md`, and `lib/Odoo/Ops/Invariant.pm` (the `crossings` expectation and `touched`);
- `lib/Odoo/Ops/Runner.pm`: how `%touched` is filled during an apply and handed to `measure_all`;
- `lib/Odoo/Ops/Stock/Dispatch.pm`: the change it plans (one `picking` id, `$pending ? pick : delivery`) and what its apply validates.

# What happens

stock-65 made `lot-totals-internal` expect what the done move lines of the touched pickings carried across the internal boundary. The touched pickings are the ones the plan names and the ones the apply reports. `stock.dispatch` names one picking, and when it validates a pick that makes the delivery (or validates a pick and then its delivery), only that one id reaches `touched`. A delivery validated in the same apply is not counted, so its stock leaving internal locations is reported as a violation: the false alarm stock-65 removed, back for this one operation.

The same gap applies to any custom handler that validates pickings it does not name (`stock.validate_pickings` with backorders, `stock.relocate` if it chains): check each.

# 1. A handler reports every picking it validated

- A custom handler's apply reports every picking it validated or created, in the shape `Runner` already collects (the `created` or `custom` rows the runner reads ids from), and `Runner` adds them to `touched` before the after-measure.
- `stock.dispatch`: the pick, the delivery it makes, the delivery it validates, and a backorder if Odoo makes one.
- Handlers that already report all their pickings need no change; the piece lists which were checked.

# 2. A picking the after-measure finds but the before-measure did not

The before-measure reads the move lines of the pickings known before the apply. A picking made during the apply has no before row: its done lines all count as crossings in the after-measure, and lines already done before the apply cannot exist on it. Keep that rule, and test it.

# Tests

- FakeOdoo: a dispatch that validates the pick and then the delivery passes, expecting minus the delivered quantity; the same dispatch with the delivery's id withheld from `touched` fails as today, proving the test sees the gap.
- A pick-only dispatch (internal to internal) expects unchanged.
- Live on 16 and 19 if the dispatch fixture is reachable on the series (the stock-6 seeded chain); otherwise offline only, and say so.
