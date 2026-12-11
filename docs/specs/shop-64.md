---
title: "shop-64: free_qty on the catalogue, max_age on the shop's reads, one registry per oomd worker, fewer Odoo trips"
subtitle: "lazysite's ask for the catalogue's number, and items B4 and B5 of the shop-latency work list of 10/12/2026"
brand: plain
---

Read first:

- `docs/specs/README.md`, `docs/specs/agent-guide.md`, `docs/specs/shop-63.md` (the form);
- `docs/OPS.md`, "Data cache (`data_cache`, `max_age`)", "oomd" ("What a request costs", "Reloading") and the shop bullet under "Packs";
- `packs/shop/README.md` ("What Odoo is asked", "What is kept", the reads);
- `lib/Odoo/Cache/Data.pm`, `lib/Odoo/Ops/Core/Read.pm`, `lib/Odoo/Ops/Pack.pm` (`read`, `service_read`), `lib/Odoo/Ops/Service.pm` (`_refresh_packs`), `lib/Odoo/Ops/Registry.pm`;
- `packs/shop/lib/Odoo/Pack/Shop/{Catalogue,Product,Categories,Common}.pm` and `packs/shop/t/18-shop-61.t` (how the offline tests count calls).

# 1. `free_qty` on `shop.catalogue` rows

Each row of `shop.catalogue` carries `free_qty`: the `free_qty` of the row's variant (`variant`, the first, which the price is for) read with the website's warehouse in the context, exactly as `shop.product` and `shop.availability` read it (the shared stock read of `Shop::Common`: the context key `warehouse` on 16, `warehouse_id` on 18.0). It is the number Odoo answers whether or not the product shows its availability (lazysite turns it into its own status and never shows it); a template with no variant has `free_qty` null. `orderable`, `reason` (`no-longer-available`, `out-of-stock`) and `band` stay as they are.

Tests: offline, a row's `free_qty` equals `shop.availability`'s for the same variant on 16 and 18, null for a template with no variant. Live (`20-shop-live.t`, shop16 and shop18): `free_qty` of a catalogue row equals `shop.product`'s free stock for the same variant (the variant's, read through `shop.availability` where the product hides it).

# 2. `max_age` on `shop.catalogue`, `shop.product` and `shop.categories`

An optional integer parameter, seconds, passed to the existing data cache (`Odoo::Cache::Data`) the way `core.read` uses it. Absent or 0: the read is live, as now, with the same calls as without the parameter. With `max_age` and `data_cache = 1`:

- **What may come from the cache.** The product data (the templates as the person reads them, the variants' names, codes, flags, levels and units, the reorder rules), the price, and the categories (the category rows, and the counts' template read). Each comes through `Odoo::Ops::Pack->read` / `service_read` of `core.read` with `max_age`, so its key, its signal (the model's newest `write_date` and record count), the per-login files, the size cap and the never-cached list are core's.
- **What is always live.** `free_qty` (and the rest of `never_list`) is never cached: with `max_age` the variants are read twice, the cacheable fields through the cache and `free_qty` alone, live, in a separate read with the warehouse. The stock part of `orderable` and `reason: out-of-stock`, and the band, are worked out from that live figure on every call. A full first page's or a later page's count (`search_count`) is live, as `core.read`'s `total` is.
- **The price.** A priced answer (Odoo's two `onchange` calls) is kept for the person's login and the pricelist only: the key holds the login the request runs as (its files are that login's), the pricelist and fiscal position Odoo gave, the lines and their quantities, and it depends on the signals of `product.template`, `product.product`, `product.pricelist`, `product.pricelist.item` and `account.tax`. The partner's own head (its pricelist and fiscal position) is kept for the login under the signal of `res.partner`, `product.pricelist` and `account.fiscal.position`. A new core helper gives a pack that answer cache without a read operation to wrap (`Odoo::Ops::Pack->keep($op, key => [...], models => [...], max_age => N, fetch => sub {...})`, through `Odoo::Cache::Data`); the lint allows it.
- **What each answer says.** `cached` (1 when any part came from the cache, else 0), with `age` (the greatest) and `checked` (`signal`) when 1, the words `core.read` uses; and `parts`, one entry per part (`products`, `prices`, `categories`; `stock` is `{ cached: 0, live: "required" }`), each with `cached` and, when cached, `age` and `checked`. Without `max_age` the answer is as in 1.11.0 (no `cached` key). The audit line carries `cached` and `age`, as for a composed read.
- **Scope.** The three operations declare `read_group` of every model whose signal they may read.

Tests: offline, a read twice with `max_age` answers `cached: 1` the second time with `free_qty` read live (the second call makes the `free_qty` read and no template or price read); a write to a product moves the signal so the next read is fresh; without `max_age` nothing is cached and the calls are those of 1.11.0 less B5's. Live (`20-shop-live.t`, shop16 and shop18, a config with `data_cache = 1` in a run directory of the test's own): the same three facts on the instance.

# 3. One registry per oomd worker (WORKLIST B4)

Today every request of a worker builds an operation registry for `_refresh_packs` (and with it every pack file's SHA-1), another in `_run`, and one more for each composed read (`Odoo::Ops::Pack->read`): about 40 ms a request, about 120 ms on a write.

- A worker keeps one registry (`Odoo::Ops::Registry->keep`), handed to every `Odoo::Ops::Registry->new` made without arguments in that process while the config and the environment it was built for are the same.
- The pack check moves off the per-request path: it runs when the worker serves its first request and then at most once every `pack_check` seconds (a new config key of oomd, default 60; `0` checks on every request, the 0.63 behaviour). When the check finds a pack whose version or files changed, or a pack added or removed, that pack is unloaded as now and the kept registry is replaced by the one the check built; otherwise nothing is rebuilt. A request between two checks scans no pack file and builds no registry.
- `reload` (the verb and SIGHUP) starts new workers, which build their registry afresh, so it takes effect at once as before.
- Measured offline in `t/202-oomd-registry.t` (in-process, a daemon-mode service with the repository's packs configured, a few hundred requests at most, under the heavy lock): registries built per request (0 between checks), and the median per-request time with `pack_check = 0` and the default, printed.

Tests: offline, the counts above; a pack changed on disk is served from its new code after `pack_check` seconds (and at once with `pack_check = 0`, which `t/72-oomd.t`'s pack-reload case now sets), never before; a reload is served at once. Live: `t/70-latency-live.t` and `t/74-oomd-live.t` on series 18, and the shop latency test `packs/shop/t/30-shop-latency-live.t`; the OOM share before (0.63 on ctr-1: t/30 72 to 80 ms, t/70 47 ms over raw) and after is reported in `docs/TEST-RESULTS.md`.

# 4. Fewer Odoo trips in the shop pack (WORKLIST B5)

- **The catalogue.** The unit of measure's name is the variant read's own `uom_id` label; the rounding, which only the order-making operations need, is read for them and kept as a settings row (by id, `$KEEP` seconds). The ribbons, the tags' ribbons (16) and the category names are settings rows of the shop and are kept the same way (by id), so a worker that has served the shop asks for them once a minute at most. The reorder rules stay live (they decide `good`).
- **The product.** The three `product.product` reads (the variants, the accessories, the stock) are one read (`search_read` of the variants, the accessories and the alternatives' variants, with the warehouse, archived ones included), and the two `product.template` `search_read` calls (the alternatives, the accessories' templates) are one.
- The calls are counted before and after by the offline tests (the fake counts each call) on both series, warm and cold, and the figures go in `packs/shop/CHANGES` and `docs/TEST-RESULTS.md`.

# 5. `scripts/test-leftovers.sh` reports an open website quotation

For each test customer login in the shop role configs the given config names (`consumer`, `business`, `visitor`, as the live tests read them), every website quotation of that login's partner in state `draft` or `sent` is reported as a leftover with its name and create date. Report only; it deletes nothing.

# 6. The live checks that failed on aidev-ctr-1 (docs/notes/ctr1-differences-2026-12-11.md)

- **t/30's 40 ms check.** The cost it measures is the per-ask registry rebuilds (`Odoo::Ops::Registry->new` in `Odoo::Ops::Pack`, `Odoo::Ops::Operation` and `Odoo::Ops::Invariant`, about five pack scans per ask). All three call `Registry->new` without arguments, so piece 3 serves them the worker's kept registry; the pack look (stamps of every pack file, which stand for the pack directories' modification times and contents) runs at most every `pack_check` seconds. `t/202-oomd-registry.t` checks that those callers get the kept registry. t/30's OOM share after is reported.
- **t/70 and t/30's raw side.** The raw JSON-RPC client becomes `Odoo::Transport::HTTP` (OOM's own HTTP::Tiny with `TCP_NODELAY`), so neither side carries a plain HTTP::Tiny's ~40 ms delayed-ACK stall per POST and the gap is OOM's own cost. The 40 ms margin stays unless the figures after piece 3 say otherwise.
- **t/143 test 50.** The drip's sleep count is no longer asserted (it depends on how long the status reads take); the next test's chunk spacing check stays.
- **t/74.** The revert ask (an inbound-reference walk of ~100 requests) has its own 120 s timeout.
- **t/60.** The final sweep searches by `"$stamp $tail"` (the run's own records); before the test starts, records of an earlier run under the stamps (and public holidays of the years the test makes) are named and the test is skipped with that message. The 16 stale records on oomhr18 are the owner's to remove.

# Versions

Shop to 1.12.0 (`pack.yaml`, `CHANGES`, README). Core changes in the 0.64 entry of `debian/changelog`, UNRELEASED, `$VERSION` untouched. `docs/OPS.md` (data cache, oomd, shop), `docs/MAPPER-SPEC.md` section 9 and the READMEs kept true.

# Tests

As above, then the whole offline suite (`./scripts/run-tests.sh --summary`). Live: `packs/shop/t/20-shop-live.t` and `packs/shop/t/30-shop-latency-live.t` on shop16 and shop18, `t/70-latency-live.t` and `t/74-oomd-live.t` on 18, then `scripts/test-leftovers.sh` on the shop16 and shop18 configs. Every test command under `flock -o /srv/projects/odoo/boom/tmp/heavy.lock nice -n 19 taskset -c 0,1 timeout <secs>`.

# Done

- One branch, `build/shop64`. Commits end with `Assisted-by: Claude Opus 5.5 <noreply@anthropic.com>`.
- Do not merge, release or push.
