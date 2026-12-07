---
title: "shop-61: fewer Odoo round trips per shop call"
subtitle: "From the BOOM Lab shop measurements of 07/12/2026. Answers inbox/2026-12-07-from-odoo-boomlab-shop-call-latency.md, items 2, 4 and 5"
brand: plain
---

Read first:

- `docs/specs/README.md`, all of it;
- `docs/specs/shop-2.md` and `packs/shop/t/30-shop-latency-live.t` (how the shop's latency is measured: HTTP requests counted per call);
- `packs/shop/README.md`; `packs/shop/lib/Odoo/Pack/Shop/Common.pm` (`need`, `website`, `price`, `ribbons`, `stock`, `public_pricelist`), `Catalogue.pm`, `Line.pm`, `Basket.pm`;
- the note this answers: `inbox/2026-12-07-from-odoo-boomlab-shop-call-latency.md`;
- the measurements: `/srv/projects/odoo/boomlab/docs/notes/rig-1/SPLIT-2026-12-07.md`.

# The problem

Every shop call is a chain of Odoo round trips, one after another, each 25 to 160 ms. A warm `shop.catalogue` (page 1, 12 a page, 8 products) makes 13: `website.search_read`, `product.template.search_count`, `product.template.search_read`, `product.product.read`, `stock.warehouse.orderpoint.search_read`, `uom.uom.read`, `product.ribbon.read`, `product.public.category.read`, `sale.order.onchange` twice (`Common::price`), `account.tax.read`, `product.pricelist.read`, `res.currency.read`. Several read rows that change only when a person edits the shop's settings, and they are read again on every call. A basket change (`shop.line`) is a plan then an apply, each re-reading the website.

# What to build

Each item is measured: count the HTTP requests of the call before and after (the counting helper `30-shop-latency-live.t` uses), and keep an item only where it removes requests and every answer is the same as before, field for field, on shop16 and shop18.

1. **The website row, kept a short while.** `Common::website` keeps its answer in the worker's memory for a short time, keyed by url, db, the `website` parameter (or none) and the login, so the next call in that time makes no `website.search_read`. The time is 60 s by default. A pack has no config of its own; the pack's README states the figure and the trade (a website's warehouse or pricelist changed in Odoo is seen within it). If the nearest existing pattern for kept pack data (shop-59 keeps a mail throttle in the pack's cache directory) shows a better home, use it and say why. Keep it in memory only: nothing about a customer is kept.
2. **Pricelist, currency and tax facts, kept the same way.** In `Common::price`: the `product.pricelist` name and currency, the `res.currency` row, and each `account.tax`'s `price_include`, kept by their ids for the same time. They are settings rows, not a customer's data.
3. **No count when the first page is short.** In `Catalogue::report`: read the page first; when the page is the first and holds fewer rows than `page_size`, the total is that number and `search_count` is not called. Otherwise count as today. The answer (`count`, `pages`) is the same either way.
4. **One price onchange instead of two, if Odoo gives the same prices.** `Common::price` asks `sale.order.onchange` for the partner first (to learn the pricelist and fiscal position), then again with the lines. Prove on shop16 and shop18, for a consumer, a business customer and the public user's partner, whether one onchange with the partner and the lines together gives the same `price_unit`, `price_subtotal`, `price_total`, `discount`, `tax_id`, `pricelist_id` and `fiscal_position_id`. Build it only where it is the same on both series; where it differs, keep two calls and record the fact in `docs/MAPPER-SPEC.md` section 9 with the evidence.
5. **The readiness gate.** `Common::need` re-asks `fields_get` of the models the pack stands on when its 300 s gate expires, per process. The `fields_get` answers themselves are cached by OOM (`Odoo::Client::fields_cached`), so measure what the gate costs after 300 s with the field cache warm and with it expired. If the gate's own cost (beyond the field cache) is more than one request, make it cheaper without weakening it (for example, answer from the cached field definitions while they are valid). Report the numbers either way.

Out of these, item 4 is the only one that may change an answer if done wrong: its test compares field for field.

# Tests

- Offline, in `packs/shop/t/18-shop-61.t` (and the fake where it needs it): the website, pricelist, currency and tax reads are made once within the time and again after it (drive the clock the way other kept-data tests do); a first page shorter than `page_size` makes no `search_count` and answers the same `count` and `pages`; a full first page still counts; whatever item 4 builds.
- Live, gated (`ODOO_OOM_LIVE_SHOP=1` with `ODOO_OOM_SHOP_NAME`, `ODOO_OOM_OPS_CONF`, `ODOO_OOM_SHOP_DIR`, as `20-shop-live.t`), on shop16 and shop18: the request count of a warm `shop.catalogue` and of a `shop.line` plan before and after (from the main checkout at 0.61 base and from your branch), and the answers equal. Record in `docs/TEST-RESULTS.md`. Extend `30-shop-latency-live.t` if that is the natural place.

# Documents

- `packs/shop/README.md`: what is kept, for how long, and what a person changing the shop's settings in Odoo sees.
- `packs/shop/CHANGES`: a new entry; the shop pack goes up one minor step (1.9.0).
- `docs/MAPPER-SPEC.md` section 9: the onchange fact of item 4, either way.
- `debian/changelog`: a bullet under the open `0.61 UNRELEASED` entry.

# Out of scope

- oomd and `lib/Odoo/Ops/Daemon.pm`, `Service.pm` (`docs/specs/perf-61.md`, built in parallel).
- `Odoo::Transport` (changed on main for 0.61).
- The Runner's stale-plan check (the plan's before-image compared at apply): it stays.
- Answering the basket in `shop.line`'s result: report whether the Runner lets an operation add to its apply result, and what it would take; do not build it.

# Done

- One branch, `build/shop61`, in its own worktree (`scripts/worktree-add.sh shop61`).
- Commits end with `Assisted-by: Claude Sonnet 5.5`; messages through `tmp/commit-msg.txt` in the worktree.
- Do not merge, release or push. Report the commits, the offline and live totals, the request counts before and after, and the doc places changed.
