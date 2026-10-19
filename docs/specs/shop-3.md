---
title: "shop-3: a basket change in fewer round trips"
subtitle: "From the shop-2 build: shop.line through oomd is 12 HTTP requests and 658 ms a change (plan 441, apply 220) against 46 ms for one raw call"
brand: plain
---

Read first: `docs/PURPOSE.md`; `docs/specs/README.md`; `docs/specs/perf-2.md` and `shop-2.md`; `packs/shop/` (all of it, `README.md` first); `packs/shop/t/30-shop-latency-live.t`; `docs/TEST-RESULTS.md` (the shop latency entry); `lib/Odoo/Ops/Acting.pm`, `lib/Odoo/Ops/Runner.pm`, `lib/Odoo/Ops/Service.pm`.

# Why

A shop page changes the basket on every click. Each change now costs 12 requests to Odoo through `oomd`. perf-2's target holds for a basket change too: OOM adds at most about 20 ms to the requests the change needs, and the change needs as few as Odoo allows.

# What to do

1. **Measure first.** With `t/30` (and the transaction-level audit or `Odoo::Test::HttpCount`), list every request of one `shop.line` change, plan and apply, in order, with who makes it (person or service) and why. Put the list in `docs/TEST-RESULTS.md`.
2. **Cut what is repeated or not needed**, each with a test that holds it. Candidates (prove each before relying on it):
   - the person verified twice (plan and apply) where the session's remembered identity (perf-2) can serve within one request or within `cache_ttl_session`;
   - the service client's own sign-in and `fields_get` per request where the worker can keep them (perf-2's kept connection and definitions, for the `act_as` credential);
   - the price asked by two `onchange` calls where the order already exists (a line on an existing order is priced by Odoo when written; read it back);
   - `own` and the plan's reads of the same order merged into one read;
   - plan and apply as one request for an operation the binding applies at once (lazysite's `apply: immediate`), where the plan's reads serve the apply's stale check without reading again.
3. **Change nothing that a person sees** except the time: the same answers, refusals, journal and audit (every line still names the person and `via`). The not-yours rule, the plan bound to its person and the out-of-stock rule hold exactly as before; their tests must still pass unchanged.

# Target and tests

- `t/30` asserts the request count of one change (a number this work sets, recorded with what each request is) and a median through `oomd` within 40 ms of the sum of the same requests' raw times, as perf-2's test does.
- The whole shop live test (`packs/shop/t/20-shop-live.t`) and the offline suite unchanged and green.
- `docs/TEST-RESULTS.md` before and after, with the host load; `debian/changelog` bullets under the open entry; `packs/shop/CHANGES`. State behaviour as it stands.

# The service login never deletes (owner ruling 2026-10-20)

The shop service login holds Sales User, not Sales Administrator, which cannot delete a quotation. So nothing in the shop pack deletes an order:
- an abandoned or emptied basket is cancelled (`sale.cancel`, with the context shop-2 found it needs), not deleted;
- the undo of a basket that `shop.basket_from` made cancels it, and the revert of that run says so;
- removing a line (quantity 0) stays a line `unlink` on a draft order only if Sales User may do it on 16 (prove it live); if not, the line's quantity is set to 0 and the line is hidden from `shop.basket`, and the README says which.

Take `sales_team.group_sale_manager` off the live service login on shop16 (with `core.user` or Odoo's own action, as an administrator) and prove the whole shop live test passes as Sales User only. The README states the rights the service login needs, exactly.
