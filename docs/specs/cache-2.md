---
title: "cache-2: the opt-in data cache, as the owner ruled on 2026-10-18"
subtitle: "From docs/reviews/caching-options-2026-10.md and its rulings, plus S-2 of inbox/2026-10-18-where-a-scan-request-spends-its-time.md"
brand: plain
---

Read first:
- the paper, with its rulings at the end;
- the inbox filings `2026-10-17-explore-caching-common-data.md` and `2026-10-18-where-a-scan-request-spends-its-time.md`;
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- `scripts/cache-bench.pl` (the prototype);
- `lib/Odoo/Cache.pm`;
- `lib/Odoo/Client.pm` (`fields_cached`, the stamp);
- `lib/Odoo/Ops/Core/Read.pm` and `Get.pm`;
- `lib/Odoo/Ops/Daemon.pm` (`stamp_memory`).

# The rulings, which bind this piece

- **Opt-in.** The cache is off unless the config says `data_cache = 1`.
- **The caller sets staleness per read.** `max_age` (seconds) on the read; `0` means it must be live. OOM sets no default: a read without `max_age` is live even with the cache on.
- **Kept true by the shared signal.** Per model, the latest `write_date` and the record count, read once and shared between processes for the caller's `max_age`. A cached answer is served only if the signal it was filled under still holds.
- **No push.**
- **Held in files, per login,** owner-only (0600 files in a 0700 directory) in OOM's cache directory. They are keyed by (instance, db, login, model, the read's domain, fields, order, limit, context language and pricelist).
- **Customer prices** are cached per login and per the pricelist the read resolves to, never shared across logins. Checkout reads are the caller's to make live (`max_age=0`).
- **Never cached:** stock and availability (`stock.quant`, `stock.move`, `stock.move.line`, `stock.picking`, `product.product`'s quantity fields), reservations, and order state (`sale.order`, `account.move` state fields). A read of those models or fields is always live, whatever `max_age` says, and says `cached: 0, live: required`.
- **Every answer says what it is:** `cached` (1 or 0), `age` (seconds, when cached) and `checked` (`signal`).

# What to build

1. **`max_age`** on `core.read` and `core.get`, and on any pack read that opts in through a documented helper, `Odoo::Ops::Pack->read` passing it on. It is a parameter of type int.
2. **The cache store**, in `Odoo::Cache` or a new `Odoo::Cache::Data`, using `Odoo::Ops::json()` for encoding (a sibling makes that fast; do not choose a JSON module here). Writes are atomic (temp file and rename). It has a size cap per login (config `data_cache_max_mb`, default 200), oldest out first.
3. **The signal:** per (instance, db, model), shared through one small file per model, refreshed when older than the read's `max_age`.
4. **The never-cached list**, as data, in one place, with a test that lists it.
5. **S-2:** the `ir.model.fields` stamp that `fields_cached` checks gets a short shared life too (config `cache_ttl_fields_stamp`, default 5 s, `0` = every process). A burst of scans then pays the three stamp reads once. A daemon keeps its `stamp_memory`.
6. **The audit** records `cached` and `age` on a read line, never the data.
7. **`doctor`** reports the data cache's directory, size and file count, never contents.

# Tests

- **Offline:**
  - `max_age` absent, 0 and positive;
  - a hit;
  - a miss after the signal moves (write, create, unlink, archive);
  - per-login isolation;
  - per-pricelist keying;
  - the never-cached list refusing to cache;
  - atomic writes under two processes;
  - the size cap;
  - the stamp's shared life;
  - the answer fields;
  - nothing cached with `data_cache` off.
- **Live on 16, 18 and 19:**
  - a stamped product category read twice with `max_age=30` (the second is a hit);
  - a write to one of its records, then the third read (a miss, fresh);
  - two logins kept apart;
  - a `stock.quant` read with `max_age=30` (live).

  Remove the records. Do not use `lzs16`.
- **Measure with `scripts/cache-bench.pl`** against the shop workload, cache off against on, and record it in `docs/TEST-RESULTS.md`.

# Documentation

- `docs/OPS.md`: "Data cache".
- `docs/AGENT-GUIDE.md`: no new line (join).
- `debian/changelog`: bullets under the open 0.34 entry.
- State the behaviour as it stands.
