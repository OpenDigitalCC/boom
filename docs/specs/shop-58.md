---
title: "shop-58: counts for All and for no category in shop.categories"
subtitle: "Follow-up to shop-54 (04/12/2026). Accepted by the boom maintainer on 03/12/2026 from the BOOM Lab demo shop"
brand: plain
---

Read first:

- `docs/specs/README.md`, all of it;
- `docs/specs/shop-54.md`;
- `packs/shop/README.md`, the sections on `shop.categories` and `shop.catalogue`;
- `packs/shop/lib/Odoo/Pack/Shop/Categories.pm` and `Catalogue.pm`;
- the note this answers, and its ruling: `inbox/2026-12-03-categories-no-all-count.md`.

# What changes

With `counts` on, the report of `shop.categories` gains two numbers beside the rows:

- `products_all`: the published, saleable products of the website. It is the same count `shop.catalogue` gives for this customer with no `category`, found by the same rules (the same domain, the same login).
- `products_uncategorised`: those of them with no public category at all.

With `counts` off, neither key is present, and the report is exactly what it is today.

Take both counts from the domain `shop.catalogue` already builds, so the two operations cannot disagree. If that domain is built inside `Catalogue.pm`, move it to `Common.pm` and have both call it; do not copy it.

Document both keys where `counts` is documented in `packs/shop/README.md`, and in `docs/OPS.md` if it lists the report's keys. The shop pack's version goes up by one minor step; record it in its changelog and in `CHANGELOG.md`.

# Versions

16, 17, 18 and 19, as for shop-54.

# Tests

- Offline:
  - `counts` on: both keys present, and `products_all` equals what the catalogue's domain counts;
  - `counts` off: neither key present;
  - a product in no category is counted in `products_uncategorised` and in `products_all`, and in no row.
- Live, on each version the test cluster has: read `shop.categories` with `counts`, then `shop.catalogue` with no `category`; `products_all` equals the catalogue's `count`. Check `products_uncategorised` against the catalogue's products that have no category.
- Run the whole offline suite before the merge. Report the totals.

# Done

- One branch, `build/shop58`, in its own worktree (`scripts/worktree-add.sh shop58`).
- Commits end with `Assisted-by: Claude Sonnet 5.5`.
- Do not merge, release or push. Report the commits, the offline and live totals, and the doc places changed.
