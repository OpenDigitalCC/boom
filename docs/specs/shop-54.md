---
title: "shop-54: the shop's categories and the customer's own addresses"
subtitle: "Two reads the BOOM Lab demo shop found missing (its findings SH-1 and SH-2, /srv/projects/odoo/boomlab/docs/notes/FINDINGS.md). The shop pack becomes 1.3.0"
brand: plain
---

Read first:
- `docs/specs/README.md`;
- `packs/shop/README.md`, all of it: above all "Who each call runs as", `shop.catalogue` (it already filters by `category` with `child_of` on `public_categ_ids`) and `shop.address` (it sets the basket's addresses from the customer's own and adds one);
- `packs/shop/lib/Odoo/Pack/Shop/*.pm`;
- `/srv/projects/odoo/boomlab/docs/notes/FINDINGS.md`, the shop-1 section;
- `/srv/projects/odoo/boomlab/apps/oom-shop/`, to see how the demo shop works around both today: categories derived from the products, and a session `core.read` on `res.partner`.

# Why

- **Categories.** A shop page needs the list of categories to offer as a filter. Today it derives them from the products it happens to have read, so a category with no product on the current page never shows, and the order and the tree are lost.
- **Addresses.** The checkout needs the signed-in customer's own addresses, to choose an invoice and a delivery address. Today the demo shop reads `res.partner` with a raw `core.read` binding. That leaves the field list in the page's request, and lets the page decide which partners are "own"; the pack already knows that rule (`own` in `shop.address`).

Both belong in the pack, with its rules.

# shop.categories (read)

The website's public product categories (`product.public.category`), as Odoo's own shop shows them:
- the tree: `id`, `name`, `parent` (id or null), `sequence`, and `depth`;
- optionally, with `counts` (boolean), the number of published, saleable products in each category and its children, as `shop.catalogue` would find them for this customer;
- in Odoo's order (`sequence`, then `name`).

Parameters: `website`, `counts`.

Like every `shop.*` operation it declares `acts_for`, and reads as the person (the visitor login for anonymous browsing), through the service login only where Odoo's rules need it, as the other reads do. Check what a portal user may read of `product.public.category` on 16 and 18.

Answers `live` 1, caches nothing (the pack's rule for reads).

# shop.addresses (read)

The signed-in customer's own addresses: their partner, their company's commercial partner, and the children of either that are of type `invoice`, `delivery` or `other` and are active. That is exactly the set `shop.address` accepts as `own`; reuse its rule, do not restate it.

Per address:
- `id`, `type`, `name`, `street`, `street2`, `city`, `zip`, `country` (code and name), `state` (name), `email`, `phone`;
- `is_company`;
- `default_invoice` and `default_delivery`: what Odoo would choose for a new order of this customer, read from Odoo, never decided here.

No parameters except `website`. The person comes from the session, never from a parameter, as in the rest of the pack.

# Proof

- **Offline:** both operations on the 16 and the 18 fake.
  - `shop.categories`: the tree and its order, and counts that agree with `shop.catalogue`.
  - `shop.addresses`: the own rule, including that another customer's addresses never appear, and that the set equals what `shop.address` accepts.
  - The lint, and the pack test's operation list (now fourteen).
- **Live:** on shop16 and shop18, extending `packs/shop/t/20-shop-live.t`. The seed has no categories, so the test makes two (a parent and a child) under its own stamp, puts a product in the child, and cleans them up as it does its other records. Then lab18: `ODOO_OOM_SHOP_NAME=lab18`, `ODOO_OOM_OPS_CONF=/srv/projects/odoo/boomlab/tmp/odoo-lab18/admin.conf`, `ODOO_OOM_SHOP_DIR=/srv/projects/odoo/boomlab/tmp/odoo-lab18/shop`, as the earlier runs did.
- The full offline suite passes with each JSON encoder.

# Documentation

- `packs/shop/README.md`: both operations and their reports.
- `packs/shop/pack.yaml`: version 1.3.0.
- `debian/changelog`: a new 0.54 UNRELEASED entry on top.
- `docs/MAPPER-SPEC.md`: any series fact found.
