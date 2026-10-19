---
title: "shop-1: the e-commerce survey on Odoo 16"
subtitle: "Step 1 of /srv/projects/odoo/headless-projects/ecommerce-brief.md section 5: facts on a shop-shaped Odoo 16 before any shop pack is written"
brand: plain
---

Read first: `docs/PURPOSE.md`, `docs/specs/README.md`, `/srv/projects/odoo/headless-projects/ecommerce-brief.md` (all of it, with both rounds of answers), `docs/MAPPER-SPEC.md` section 9, `docs/OPS.md` (core operations, `core.action`, `core.wizard`, `core.user`, the data cache), and the sale, account and stock packs.

# What this is

A survey, not a build. It answers, with evidence on a real Odoo 16, the questions the shop pack depends on. It writes no pack, no new operation and no Odoo module. Where a probe shows OOM lacks a primitive, say so in the findings; do not build it.

The instance is `shop16.localhost` (Odoo 16, database `shop16`, its own 127 address), made for this project with `website_sale`, `website_sale_stock`, `sale_management`, `sale_stock`, `stock`, `delivery`, `account`, `payment`, `product_expiry`, `stock_account`, `contacts`, `portal` and `auth_signup`, without demo data. Its ops config is `/srv/projects/odoo/oom/tmp/ops-shop16.conf` (the administrator; never print it). It is disposable: anything may be written, installed or removed on it. Use no other instance, and never `lzs16`.

Stripe is on hold (owner, 2026-10-18): probe no payment provider. Payments are probed with a plain bank journal only.

# S-1: seed a shop-shaped instance

Through OOM operations (`core.make`, `core.set`, `core.import`, `core.action`, `core.wizard`), not by hand and not by SQL, under one stamp, with a script under `tmp/` that can be run again on a fresh database:
- a company in GBP with UK VAT 20%: one tax price-included, one price-excluded;
- a retail warehouse `SHOP` with bin locations (at least 6 bins under its stock location);
- products:
  - lot-tracked products with expiry, sold by the kg (decimal quantities, at least 3 decimals) and by the unit;
  - a product with variants (two attributes);
  - alternative and accessory products set between them;
- stock on hand in lots across bins, including one product split across two bins and one product with very little left;
- pricelists: a consumer one (tax-inclusive display) and a business one (tax-exclusive), with at least one rule each; fiscal positions if Odoo needs them for the inclusive/exclusive split;
- customers: a consumer and a business, each with a portal user (`core.user`), invoice and delivery addresses; the business with a credit limit;
- delivery methods: one fixed price, one based on rules (weight or order total).

Record what each step made and anything Odoo 16 refused.

# S-2: the probes

Each answer is a fact with its evidence (the call, what Odoo returned, the series and date) and its grade, as `docs/MAPPER-SPEC.md` section 9 grades facts.

1. **What a portal user may do over the external API.** The brief has customers sign in with their own Odoo portal logins. Signed in as the consumer's portal user (a password config or an API key for that user, made with `oom-accounts` or `core.user`, in a 0600 file under the main checkout's `tmp/`), try, each through OOM:
   - read products, variants, attributes, alternatives and accessories, pricelist items, taxes, delivery methods;
   - read their own partner, addresses, orders and invoices; write their own addresses; add an address;
   - create a draft `sale.order` for themselves, add, change and remove lines, set the delivery method, confirm it;
   - read `free_qty` of a product in the shop warehouse.

   Record exactly which succeed and which Odoo refuses, with Odoo's words. This decides whether the shop runs calls as the person or through a service login acting for them; the survey states the facts and the options, the owner decides.
2. **Price for a customer.** The public way on 16 to get the price Odoo would charge a given partner for a product and quantity under their pricelist, tax included or not, without making an order (a public method, a computed field with a `pricelist` context, or only through an order line). Compare with the price on a draft order line for the same partner. Note what OOM's `pricelist` read parameter (the data cache) gives.
3. **Availability.** `free_qty` (and `qty_available`, `virtual_available`) of a product for the shop warehouse only (context `warehouse` or `location`), in decimal units, with lots across bins. How a confirmed order changes it at once. Propose (do not build) how bands (good, available, low, none) map from it, and where in Odoo the owner's thresholds could live without a custom module (a product or category field, a system parameter).
4. **End of line.** What on 16 can mark a product end-of-line without a custom module (a product tag, `sale_ok`, `website_published`, an archived variant, a field `website_sale` has), and how a read leaves it out of a featured list. State the options; the owner chooses.
5. **Alternatives and accessories.** The fields on 16 (`alternative_product_ids`, `accessory_product_ids` or their names on 16), on template or variant, and a read that returns them for a product.
6. **The basket as a quotation.** Make, change and empty a draft order through OOM for each customer: line add, quantity change (decimal), line remove, delivery method set (the public path on 16: the `choose.delivery.carrier` wizard or a public method), price lists applied. Time each change (wall clock per OOM call, cold and warm process, and through `oomd` if running one is simple; say which).
7. **Confirm.** `action_confirm` reserves stock at once in `SHOP`: the picking, its state, the reserved lots and bins (FEFO with expiry). A confirm when stock has gone (a second order took it first): what Odoo does (confirm anyway with the picking waiting, or refuse) and in what words.
8. **Credit limit on 16.** Where it is set (partner, company setting), what happens at confirm when an on-account order passes it (a warning, a block, nothing), and how OOM sees that.
9. **Invoice and payment.** Invoice the order through Odoo's public path (`sale.advance.payment.inv` wizard), post it, register a payment through `account.payment.register` on a bank journal, and check the invoice is paid and reconciled. Name every record each step made.
10. **Registration.** A new customer through `core.user` (portal), the signup or reset mail, and the partner's pricelist and fiscal position set by the operator.

# Output

- `docs/reviews/ecommerce-survey-16-2026-10.md`: each probe, its facts and evidence, a table of what a portal user may and may not do, the options where the owner must choose (S-2.1, 3, 4), and a list of what a shop pack would need from OOM that OOM lacks today. State facts; the recommendations are marked as recommendations.
- `docs/MAPPER-SPEC.md` section 9: a row per new series fact.
- Behaviour files for 16 where a probe shows a model's behaviour (`sale.order`, `sale.order.line`, `choose.delivery.carrier`, `sale.advance.payment.inv`, `account.payment.register` if missing or incomplete).
- The seed script under `scripts/` if it is reusable (`scripts/shop16-seed.pl` or similar), else under `tmp/`.
- `docs/TEST-RESULTS.md`: an entry for the survey runs.
- `debian/changelog`: a bullet under the open entry only if shipped files changed (behaviour files).

No new operation, no pack. Offline suite green if anything shipped changed.
