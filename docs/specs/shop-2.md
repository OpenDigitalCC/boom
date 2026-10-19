---
title: "shop-2: the shop pack on Odoo 16, catalogue and basket"
subtitle: "The pack the e-commerce site's pages call, built on core-36; payment is not in it (Stripe on hold)"
brand: plain
---

Read first: everything core-36 says to read, `docs/specs/core-36.md` (built before this), `packs/README.md`, `packs/crm_page/` (the shape of a pack), and the survey's sections 4.1 to 4.10.

# The pack

`packs/shop/`, operations `shop.*`, version 1.0.0, Odoo 16 first (`behaviours` and series checks so it refuses another series with `not-applicable` until it is proved there). The site holds no business data and no price: every price and availability is Odoo's, read at the moment.

Configuration the pack reads from Odoo, not from the site: the shop's warehouse (a system parameter `oom_shop.warehouse_id`, or the website's warehouse on 16 if `website_sale_stock` gives one; choose and document), the low level (`available_threshold`), the good level (the reorder rule maximum for the shop warehouse).

# Reads (as the customer where Odoo lets them, else through the service credential with nothing outside the catalogue)

| Op | Gives |
|---|---|
| `shop.catalogue` | published, saleable products (templates) with name, price for the customer, ribbon (`website_ribbon_id` or a tag's ribbon), band, category; filters category, search text, page; works for a signed-in customer and, with the service credential, for an anonymous visitor at the public pricelist |
| `shop.product` | one template: variants and attributes, price per variant for the customer and quantity, band per variant, ribbon, alternatives and accessories (ids and names, bands), whether it can be ordered |
| `shop.availability` | for a list of variants: the band (`good`, `available`, `low`, `none`) from `free_qty` in the shop warehouse against the levels; `none` also means it cannot be ordered unless `allow_out_of_stock_order`. Always live (never cached), as ruled |
| `shop.orders`, `shop.order` | the customer's own orders and one order, with lines, state, delivery state, invoices (as the customer, through Odoo's rules) |

Price for a customer: the exact answer Odoo would charge, tax included or excluded as the customer's pricelist and fiscal position say. Find the way that matches an order line exactly (survey 4.2: `get_contextual_price` differs for a business customer); if only an order line is exact, say so and use the customer's own draft order. Prove the shown price equals the line price for both seeded customers.

# Basket writes (`acts_for`, through core-36)

| Op | Does |
|---|---|
| `shop.basket` | the customer's current basket: their newest draft website quotation, or none |
| `shop.basket_from` | at sign-in, turn the browser's basket (rows of variant and quantity) into the customer's draft quotation, adding to an existing basket; prices are Odoo's; rows that cannot be ordered come back named, with the reason |
| `shop.line` | set a variant's quantity on the basket (0 removes the line); refuses what cannot be ordered (the out-of-stock rule as `website_sale_stock` applies it), and a quantity off the product's precision |
| `shop.address` | set the order's invoice and delivery address from the customer's own addresses; add an address to the customer (a child contact) |
| `shop.delivery` | the delivery methods available for the basket with their prices, and set one in one call (the wizard's steps inside the pack) |
| `shop.confirm` | check free stock for every line, confirm, read what was reserved (core-36 C-3); if any line is not fully reserved, cancel the order (releasing the reservation) and answer `short` with the lines; else answer `confirmed`. The site voids or captures the card itself (not in this pack) |

Every write first checks with `own` that the order is the customer's. The customer follows their own quotation (`message_subscribe`) so they see it in Odoo's portal too. Every write names what Odoo made (`made:`). Credit limit: report the warning Odoo computes on a draft order (survey 4.8), decide nothing.

# Tests

- Offline against the fake, every op, including: another customer's order refused; a person never from a parameter; prices and bands from fixtures; short stock cancels.
- Live on shop16 with the seeded customers and a service login made under a stamp: a full basket through to confirm for each customer (one confirms, one short-stock cancel after a competing order takes the stock), prices equal to line prices, bands right against the levels, the audit naming the person with `via`. Remove what the run made where Odoo allows; leave the seed.
- The latency of `shop.line` through `oomd` recorded (perf-2's method) in `docs/TEST-RESULTS.md`.

# Documentation

`packs/shop/README` (each op's parameters, report fields with portable types, refusals and codes, the plan line text) for the sites agent; `docs/OPS.md` a short paragraph pointing to it; `debian/changelog` bullets under the open entry. State behaviour as it stands.
