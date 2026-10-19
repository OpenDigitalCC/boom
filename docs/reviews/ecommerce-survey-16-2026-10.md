---
title: "E-commerce survey on Odoo 16"
subtitle: "shop-1: what a shop-shaped Odoo 16 does when OOM drives it, before any shop pack is written (shop16.localhost, 2026-10-19)"
brand: plain
---

# 1. What was run

- **Instance.** `shop16.localhost`, Odoo 16.0 (`base` 16.0.1.3, `website_sale` 16.0.1.1), database `shop16`, fresh, no demo data, with `website_sale`, `website_sale_stock`, `website_sale_delivery`, `sale_management`, `sale_stock`, `stock`, `delivery`, `account`, `account_payment`, `payment`, `product_expiry`, `stock_account`, `contacts`, `portal`, `auth_signup`, and `l10n_uk` (installed with `scripts/cluster.sh install`; the UK chart loads with it). No payment provider is installed or probed.
- **Seed.** `scripts/shop16-seed.pl`, stamp `SHP`, every record made by OOM operations (`core.configure`, `core.make`, `core.set`, `core.import`, `core.user`), re-run until it planned nothing.
- **Callers.** The administrator (`credential = password`, JSON-RPC through the cluster proxy) for the seed, the probes of the service-login path and the ground-truth reads; the consumer's portal login `alice.shp@consumer.example` and the business contact's portal login `ben.shp@bramble.example` for probe 1. Their configs and password files are 0600 files named `ops-shop16-*.conf` in the main checkout's `tmp/`.
- **Grades.** As `docs/MAPPER-SPEC.md` section 9: **live** is something the run saw on shop16 on 2026-10-19; **source** is read in the 16.0 source (`scripts/cluster.sh src 16`) and not run; a fact in both is graded live. Every fact here is for series 16 only; 17, 18 and 19 were not probed.
- **Scripts and outputs.** The probe scripts and the outputs that hold no secret are in `docs/reviews/ecommerce-survey-16-2026-10-data/` (`shoplib.pl` is the shared helper; `probe*.pl` are the probes). The run folders are under `tmp/runs-shop16/` of the main checkout.

# 2. Summary

- **A portal login cannot run the basket.** It reads the catalogue, its own partner, orders and invoices, and Odoo refuses every write the basket needs (create an order, add or change a line, set a delivery method, confirm, write an address) and the reads that price and stock need (taxes, delivery methods, any quantity field). The shop needs a service login that acts for the person (section 5, option B or C).
- **There is no public "price for this partner" on 16** apart from `get_contextual_price`, which takes a pricelist and a quantity but no partner, no fiscal position and no tax. The price Odoo charges a customer with a tax-mapping fiscal position is on the draft order line, and differs from it (business: 10.80 against 12.96 for 3.5 kg of almonds).
- **Availability is exact and live**, in decimals (15.125 kg), per warehouse through the context `warehouse` or `location`. `core.read` has no context parameter, so it gives the figure across every warehouse of the company: 137.75 against 37.75 for the shop.
- **Confirming an order never refuses for stock.** Odoo reserves what is free and confirms the rest as waiting; nothing in its answer or in `sale.confirm`'s says so. The caller reads the moves afterwards. `allow_out_of_stock_order = false` stops nothing at confirm.
- **FEFO is not Odoo's default.** Reservation is by receipt date until a location or category names the FEFO removal strategy; with it, reserved lots follow expiry and the bin follows the lot.
- **A credit limit only warns.** `partner_credit_warning` is text on a draft order and goes when the order is confirmed; nothing is blocked.
- **Invoice, post, pay, reconcile work through OOM** with two behaviour entries added for the wizards (`sale.advance.payment.inv`, `account.payment.register`); the invoice reads `paid` and the payment `is_reconciled` with the invoice, `is_matched` (bank) false.
- **OOM lacks** a read context, a price-for-partner read, a stock receipt, a generic delete and a report of what the confirm reserved (section 7).

# 3. S-1: what was seeded and what Odoo 16 refused

Each line is one `step` of `scripts/shop16-seed.pl`. Ids are the ones on shop16.

```datatable
columns: Step | Operation | What it made
widths: 4.2cm | 3cm | X
bold: 1
---
Company, currency, settings | `core.configure` | company "Corner Provisions Ltd", country GB, currency GBP; settings: multi-locations, lots and serial numbers, expiry dates and lots on the delivery slip, units of measure, variants, delivery addresses, advanced pricelists, tax-included line subtotals (company-wide on 16), credit limit, API keys for portal users, the website's warehouse
Quantities to the gram | `core.import` | `decimal.precision` "Product Unit of Measure" 2 -> 3 digits; `uom.uom` kg rounding 0.01 -> 0.001
Taxes | `core.make` | `account.tax` 12 "Standard rate sales (20%, VAT included)" (price-included) beside the chart's 10 "Standard rate sales (20%)" (price-excluded)
Fiscal position | `core.make` | `account.fiscal.position` 1 "Business (VAT shown separately)", mapping tax 12 to tax 10
Warehouse | `core.import` | `stock.warehouse` 2 "Retail Shop" (SHOP, stock location 18 `SHOP/Stock`), sequence 1 so an order's default warehouse is SHOP; WH sequence 20
Removal strategy | `core.set` | `SHOP/Stock` reserves first expiry first out (`product.removal` fefo)
Bins | `core.import` | `stock.location` 23-28, `SHOP/Stock/A1 A2 B1 B2 C1 C2`
Attributes | `core.import` | `product.attribute` Size and Colour, values S M L and Natural Black
Products | `core.import` | `product.template` 2-8: almonds, cashews, rice, saffron (kg, lot tracked, expiry), tea tin, infuser, grinder; 10 the tote bag (six variants, ids 23-28); kg products weigh 1, quantities to three decimals; each has `available_threshold` and `show_availability`
Alternatives, accessories | `core.import` | almonds and cashews are each other's alternatives; the grinder is the almonds' accessory, the infuser the tea's
Lots | `core.import` | `stock.lot` 1-7 with expiry dates (`SHP-AL-A` 2027-03-01, `SHP-AL-B` 2027-01-15, `SHP-CS-A`, `SHP-RC-A`, `SHP-SF-A`, `SHP-TE-A`, `SHP-TE-B`)
Stock on hand | `core.make` | `stock.quant` 1-16: almonds 25.500 kg (A1) and 12.250 (A2), cashews 8.750 (A1), rice 40.000 (B1) and 15.125 (B2) in one lot, saffron 0.250 (C1), tea 30 (C2) and 10 (C1), infuser 50, grinder 15, tote bag 20 of each variant (C2)
Pricelists | `core.import`, `core.make` | `product.pricelist` 2 "Consumer (GBP)" and 3 "Business (GBP)" beside 1 "Public Pricelist" (GBP); `product.pricelist.item` 1 (consumer: tea tin fixed 5.90), 2 (business: almonds 10% off), 3 (business: rice 20% off from 10 kg)
Delivery methods | `core.make` | `delivery.carrier` 2 "Standard courier" (fixed 4.95), 3 "Parcel by weight" (`base_on_rule`, rules 1-3: up to 2 kg 3.95, up to 10 kg 5.95, over 10 kg 5.95 plus 0.40 a kg)
Customers | `core.import`, `core.set` | `res.partner` 7 Alice Consumer (children 9 invoice, 10 delivery; pricelist 2); 8 Bramble Bakery Ltd (children 11 invoice, 12 delivery, 13 Ben Baker; pricelist 3, fiscal position 1, credit limit 1,500)
Portal users | `core.user` | `res.users` 7 (Alice, on partner 7) and 6 (Ben, on contact 13), each with a password from a 0600 file and a 0600 config
```

What Odoo 16 or OOM refused on the way:

- `core.make` of a `stock.warehouse` is refused at plan: `needs lot_stock_id, view_location_id (required, and Odoo gives no default)`. Odoo fills both in its own `create`, so `core.import` keyed on `code` made it.
- `core.import` refuses `min_quantity` as a key (a float): pricelist rules are looked up by the seed and made with `core.make`.
- `core.set` refuses `model=website` ("must be a physical model name (with a dot)"): the website's warehouse is set through `core.configure` `settings.website_warehouse_id`.
- A product template that has variants has no `default_code` of its own, so an import keyed on it made a second tote bag template on a re-run (ids 9, archived and renamed, and 10). The seed keys that template on its name.
- A template's `weight` written before its variants exist reaches none of them (all six read 0). The seed sets it on each variant.
- Making a `stock.quant` with `core.make` applies and reads back, and the run still reports `failed`: the `stock.quant` invariant (`lot-totals-internal`) says an apply leaves the totals unchanged, and a receipt changes them. The seed accepts that one invariant for the quant steps only. OOM has no receipt or inventory-adjustment operation (section 7).
- Odoo 16 reserved first in, first out until the location named the FEFO strategy (probe 7).
- The chart's standard sales tax repartition lines carry no account: the tax line of an invoice posts to the sales account (`400000`), not to a VAT account. The owner's postings change that.
- The delivery product ("Free delivery charges") carries no customer tax, so a delivery line is untaxed.

# 4. S-2: the probes

## 4.1 What a portal user may do over the external API

Signed in as Alice (consumer) and as Ben (business contact), through `core.read`, `core.set`, `core.make`, `core.wizard` and `sale.confirm`, password credential. Business and consumer gave the same answers except where marked. **Grade: live.** The reads are in `probe1a`, `probe1b`, `probe1e`, the writes in `probe1c`, `probe1d`.

```datatable
columns: What | May | Odoo's answer
widths: 5.2cm | 1.4cm | X
bold: 1
---
Products, variants | yes | `product.template`: name, list_price, uom_id, weight, tracking, categ_id, description_sale, product_variant_ids, attribute_line_ids, product_tag_ids, is_published and website_published, alternative_product_ids, accessory_product_ids, available_threshold, show_availability, allow_out_of_stock_order, out_of_stock_message. `product.product`: display_name, lst_price, default_code, barcode, product_template_attribute_value_ids, weight, volume
Attributes | yes | `product.attribute`, `.value`, `product.template.attribute.line`, `.value`
Pricelists and their rules | yes, all of them | `product.pricelist` 3 rows and `product.pricelist.item` 3 rows, the business pricelist's rules included
Fiscal positions, tags, categories, company | yes | rows read
Taxes | no | `You are not allowed to access 'Tax' (account.tax) records.` Reading `taxes_id` of a product fails the same way
Delivery methods and rules | no | `You are not allowed to access 'Shipping Methods' (delivery.carrier) records.` and `'Delivery Price Rules'`
`free_qty`, `qty_available`, `virtual_available`, `incoming_qty`, `outgoing_qty` | no | `You are not allowed to access 'Warehouse' (stock.warehouse) records.` (also stock.quant, stock.lot, stock.location, stock.move, uom.uom, product.packaging)
Own partner and addresses | yes | the partner and its children; the business contact reads the company and its children (4 rows); another customer's partner reads 0 rows. The partner's pricelist and fiscal position read; `credit_limit` is not a field the portal login has (`has no field 'credit_limit'`)
Own orders and lines | yes, once followed | a quotation made through the API is not visible to its customer until the partner follows it: `message_subscribe` on the order made it visible (a confirm subscribes too, so confirmed orders are visible). Another customer's order reads 0 rows
Own invoices and lines | yes | posted invoices, with `payment_state`
Own deliveries | consumer yes, business contact no | the rule was not read; the result fits a picking being visible when its partner is a child of the login's partner. Alice's login is on the parent partner (she sees her pickings, which are for her delivery address 10); Ben's is on a sibling contact (13) of the delivery address 12, so he sees none
Payments | no | `You are not allowed to access 'Payments' (account.payment) records.`
Write own address or partner | no | `You are not allowed to modify 'Contact' (res.partner) records. This operation is allowed for ... Extra Rights/Contact Creation, Inventory/Administrator, Sales/Administrator`
Add an address | no | `You are not allowed to create 'Contact' (res.partner) records.`
Create a draft order | no | `You are not allowed to access 'Sequence' (ir.sequence) records.` (the create reads the order number first)
Add a line | no | `You are not allowed to create 'Sales Order Line' (sale.order.line) records. ... Sales/User: Own Documents Only`
Change an order or a line | no | `You are not allowed to modify 'Sales Order' (sale.order) records.` and `'Sales Order Line'`
Set a delivery method | no | `You are not allowed to create 'Delivery Carrier Selection Wizard' (choose.delivery.carrier) records.`
Confirm its own draft order | no | `sale.confirm`: `You do not have enough rights to access the fields "message_follower_ids" on Sales Order (sale.order).` The order stayed in draft
Write an invoice | no | `You are not allowed to modify 'Journal Entry' (account.move) records.`
An API key for the portal login | no | `core.user` holds the row `not-internal`: Odoo gives API keys to internal users only (the company setting `portal_allow_api_keys` is on)
```

So a portal login is a reading login. Odoo's own shop does these writes in its controllers with elevated rights, not with the portal user's. Which identity the shop uses is for the owner (section 5, S-2.1).

## 4.2 Price for a customer

**The public ways on 16.** `product.product` and `product.template` `get_contextual_price` are public (source, and live): called with the context `{pricelist, quantity}` they answer the price from the pricelist's rules in its currency; with no pricelist in the context they answer 0.0. Everything else is closed: `product.pricelist.get_product_price`, `get_products_price` and `get_product_price_rule` do not exist on 16 (`The method 'product.pricelist.get_product_price' does not exist`; the 16 methods are `_get_product_price` and the like, private); `product.template._get_combination_info` is private (`Private methods ... cannot be called remotely.`); there is no `price` field on `product.product` (`fields_get` has no `price`; `core.read` says `has no field 'price'`). `account.tax.compute_all` and `account.fiscal.position.map_tax` are public but take records; over RPC an id fails (`'int' object has no attribute 'rounding'`, `'int' object has no attribute '_origin'`), so a caller cannot ask Odoo for the tax-adjusted price. **Grade: live (the calls), source (the method list).**

**Compared with the draft order line** (OOM `core.action method=get_contextual_price context={pricelist, quantity}`, then `core.make sale.order` with `lines.order_line` for the same partner and quantity; `probe2.pl`). Products are tax-included at 20%; the business fiscal position maps that tax to the price-excluded one:

```datatable
columns: Customer | Product, quantity | get_contextual_price | Line price_unit | Line subtotal | Line total
widths: 3cm | 3.6cm | 2.4cm | 2.4cm | 2.4cm | X
bold: 1
---
Alice, pricelist 2 | tea tin, 1 | 5.90 | 5.90 | 4.92 | 5.90
Alice | almonds, 1 kg | 14.40 | 14.40 | 12.00 | 14.40
Alice | rice, 1 kg | 4.80 | 4.80 | 4.00 | 4.80
Bramble, pricelist 3 | tea tin, 12 | 6.50 | 5.42 | 65.04 | 78.05
Bramble | almonds, 12 kg | 12.96 | 10.80 | 129.60 | 155.52
Bramble | rice, 12 kg | 3.84 | 3.20 | 38.40 | 46.08
```

- For the consumer the two agree: the price is tax-included and so is the line. For the business customer the line is the pricelist price with the tax taken out (12.96 / 1.2 = 10.80), because the fiscal position swaps the included tax for the excluded one; `get_contextual_price` takes no partner and applies no fiscal position.
- The line price is rounded to the `Product Price` precision (2 digits) before it is multiplied: 12 tea tins at 5.42 are 65.04 net and 78.05 gross, where 12 at 6.50 is 78.00.
- A quantity break is found by the quantity: rice at 5 kg is 4.00 net for the business pricelist, at 12 kg 3.20; the line re-prices when its quantity is changed (probe 4.6).
- **What the `pricelist` parameter of `core.read` gives.** It adds `pricelist` to the read's context, and on 16 no field reads differently for it (`lst_price` is 4.80 for rice with pricelist 3, 2 and none). It matters to the data cache only: a read with `max_age` is kept per pricelist (second call `cached: 1`, `age: 1`), and a `free_qty` read stays live (`live: required`). **Grade: live.**
- The ways to a customer's price without an order are therefore: a draft order line (exact, costs a create, about 0.2 s warm, and a revert or unlink), or `get_contextual_price` for the pricelist price and the caller applying the tax and fiscal position itself, which needs the tax rates (the portal login cannot read them; a service login can). The choice is the shop pack's, section 7.

## 4.3 Availability

Read on shop16 with the stock of section 3 (and 100 kg of almonds put in the other warehouse WH, to tell the contexts apart). **Grade: live.**

```datatable
columns: Context | Almonds free_qty | Rice free_qty | Saffron free_qty
widths: 5.4cm | 3cm | 3cm | X
bold: 1
---
none (every warehouse) | 137.75 | 55.125 | 0.25
`warehouse` 2 (SHOP) | 37.75 | 55.125 | 0.25
`warehouse` 1 (WH) | 100 | 0 | 0
`location` SHOP/Stock | 37.75 | 55.125 | 0.25
`location` SHOP/Stock/A1 | 25.5 | 0 | 0
`location` SHOP/Stock/A2 | 12.25 | 0 | 0
`lot_id` SHP-AL-B | 12.25 | 0 | 0
```

- Decimals are exact (25.500, 12.250, 15.125 and 0.250 kg read back as written). `qty_available`, `virtual_available`, `incoming_qty` and `outgoing_qty` take the same contexts.
- `core.read` takes no context (only `pricelist` and `archived`), so it answers the first row: 137.75 for the shop's almonds. A caller that needs the shop's figure while another warehouse holds stock cannot get it from `core.read`; the portal login cannot read these fields at all (probe 1).
- **A confirmed order changes it at once**, as the reservation: S00001 (tea 2, almonds 1.250, tote 1) took free_qty of almonds from 37.75 to 36.5 and of tea from 40 to 38 in the same call; `qty_available` stayed 37.75 (a reservation is not a move) and `virtual_available` followed free_qty. A cancel gave it back (saffron 0 -> 0.25 on `sale.cancel` of S00003).
- **Fields for thresholds that 16 already has** (`website_sale_stock`, on `product.template`): `show_availability` (boolean), `available_threshold` (float, in the product's unit of measure), `allow_out_of_stock_order` (boolean), `out_of_stock_message`. They were set per product by the seed and read back by `core.read`. Reorder rules (`stock.warehouse.orderpoint`, core in `stock`) give a per-product, per-warehouse `product_min_qty` and `product_max_qty` in decimals (almonds in SHOP: 10 and 40; the rule reads `qty_on_hand` 37.75 and `qty_forecast` -7).
- **Recommendation (not built).** The bands from one live read of `free_qty` for the shop (the context `warehouse`), per product: **none** at or below 0; **low** above 0 and up to `available_threshold`; **available** above that and below a good level; **good** at or above it. The low level is the product's `available_threshold`, which Odoo already has. The good level has no field on 16; where it lives is for the owner: (a) the same product's `product_max_qty` from a reorder rule, (b) a multiple of `available_threshold` held in one system parameter (`shop.band_good_factor` was set to 4 with `core.configure` `params` to show that it can be written without a module), (c) a second threshold held in a product tag or category name (no field, and the caller parses it). In every case the thresholds are in Odoo and the site holds none.

## 4.4 End of line

Five probe products (`SHP-EOL1` to `5`) were given one marker each and read with `core.read` (`probe4.pl`, `probe4b.pl`). **Grade: live.**

```datatable
columns: Marker | How set | Effect on a plain read | Effect on a featured-list domain
widths: 4cm | 4.4cm | 3.6cm | X
bold: 1
---
A product tag "End of line" (`product.tag`, `product_tag_ids`) | `core.import` of the tag, then of the product with the tag name | the product is still returned | `['product_tag_ids','not in',[tag]]` leaves it out
`sale_ok = false` | `core.set` | still returned | `['sale_ok','=',1]` leaves it out
`is_published = false` (the website flag) | `core.set` of `website_published` | still returned | `['is_published','=',1]` leaves it out. A domain on `website_published` itself faults (`Odoo Server Error: tuple index out of range`); use `is_published`
Archived (`active = false`) | `core.archive` | not returned | gone unless `archived=1`
```

- The featured list used `[['is_published','=',1],['sale_ok','=',1],['product_tag_ids','not in',[tag]]]` and returned only the unmarked product (`SHP-EOL5`).
- **None of them stops an order.** An order line was made through the API for each of the five, the archived one included. A marker takes a product out of a list; it does not take it out of an order.
- `allow_out_of_stock_order = false` does not stop a confirm either (probe 4.7).
- The tag has a `ribbon_id` (`product.ribbon`, text and colours) for the shop front; a tag with `visible_to_customers` is not a field on 16.
- **Options for the owner** (section 5, S-2.4): the tag; `sale_ok = false` (the product is also barred from Odoo's own order entry for staff); `is_published = false` (hidden from Odoo's website, and the shop's list reads the same flag); archiving (a variant that still sits in an old order stays readable with `archived=1`).

## 4.5 Alternatives and accessories

- `product.template.alternative_product_ids` (many2many to `product.template`), `product.template.accessory_product_ids` (many2many to `product.product`) and `optional_product_ids` (many2many to `product.template`, from `sale_product_configurator`); `product.product` shows the same three through the template, so a read of a variant returns them too. **Grade: live.**
- A read: `core.read model=product.template fields=default_code,alternative_product_ids,accessory_product_ids domain=[["default_code","in",[...]]]` returned almonds `alternative_product_ids [3]` (the cashews' template) and `accessory_product_ids [8]` (the grinder's variant), cashews alternatives `[2]`, tea accessories `[7]`. The portal login reads them. A many2many comes back as ids; names need a second read.
- Odoo's website filters them by publication when it shows them (`_get_website_alternative_product` and `_get_website_accessory_product`, private); a read through OOM returns every id, published or not, so the shop reads the ids and then reads `is_published` and the end-of-line marker of those.

## 4.6 The basket as a quotation

Per customer, on an empty draft (S00014 for Alice, S00008 for Bramble), as the administrator through OOM, one shared context, `probe6c.pl`. **Grade: live.**

```datatable
columns: Change | OOM | Odoo's effect
widths: 3.6cm | 4.8cm | X
bold: 1
---
Make the draft | `core.make model=sale.order set.partner_id=P lines.order_line=[...]` | one create; pricelist, fiscal position, invoice and delivery addresses and warehouse are filled from the partner (Alice: pricelist 2, addresses 9 and 10; Bramble: 3, fiscal position 1, 11 and 12; warehouse SHOP)
Add a line | `core.make model=sale.order.line set.order_id set.product_id set.product_uom_qty=5.000` | priced at once; a second line of the same product is a second line (no merge)
Change the quantity, decimal | `core.set model=sale.order.line id=L set.product_uom_qty=2.345` | the price is recomputed: Bramble rice 5 kg is 4.00, at 12 kg 3.20; the order's totals follow
Remove a line | `core.action model=sale.order.line record=L method=unlink` (the behaviour file now lists `unlink`) | the line goes, totals follow. Without the listing the call is `refused/unlisted-action`. Reverting the run that made the line (`oom-ops revert --journal`) also removed it (the apply reported `unlinked` and line 42 was gone)
Set the delivery method | `core.wizard model=choose.delivery.carrier for=sale.order method=update_price values={carrier_id}`, `core.read` of the wizard's `delivery_price`, then `core.wizard ... method=button_confirm values={carrier_id, delivery_price}` | the delivery line is added at that price and replaces an earlier one. A wizard made through the API is not given `delivery_price` (the form's onchange does that), so `button_confirm` without it added the line at 0.00 and Odoo said nothing. `update_price` answers with the wizard's own window (`res_id`); its `delivery_price` reads 4.95 for the fixed carrier and 3.95 (1.85 kg), 11.49 (13.85 kg) and 16.53 (26.45 kg) for the weight carrier
Empty the basket | `core.action ... unlink` on each line, the delivery line included | totals 0
Prices applied | the order's `pricelist_id` is the partner's; each line is priced under it | section 4.2
```

Timing, wall clock, Odoo 16 behind the cluster proxy, the administrator's password credential (a web session), 2026-10-19:

```datatable
columns: How | One line change (plan and apply) | A read
widths: 6cm | 4cm | X
bold: 1
---
`oom-ops`, a new process each for the plan and the apply, empty cache | 1.39 s + 1.20 s | 1.2 s
`oom-ops`, new processes, cache filled | 1.25 s + 1.23 s; 1.42 s + 1.08 s | 1.2 s
In process, a new context for each call (a sign-in each) | 1.3 to 2.0 s | 0.6 to 0.9 s
In process, one shared context, first call | 1.1 to 1.25 s | 0.05 s
In process, one shared context, warm | add a line 0.22 to 0.27 s, change a quantity 0.19 to 0.25 s, unlink 0.23 to 0.26 s | 0.05 to 0.06 s (the whole basket)
Delivery method, shared context, warm | `update_price` 0.36 s, read 0.05 s, `button_confirm` 0.41 to 0.47 s: 0.85 s | 
Through `oomd` (`oom-ops --daemon`, one daemon, four workers), first request | plan 1.41 s, apply 0.53 s | 
Through `oomd`, warm | plan 0.27 to 0.32 s, apply 0.42 to 0.53 s: 0.7 to 0.85 s | 0.33 s
```

The credential here is a password, whose web session costs about 0.7 s to open; the figures for an API key (an RPC call with no session) were not taken. A page that starts a process for each change pays the first rows; a long-running caller or `oomd` pays the last.

## 4.7 Confirm

`sale.confirm` (OOM) = `action_confirm`; reads as the administrator. **Grade: live.**

- **Reservation in SHOP at once.** S00001 (Alice) made picking `SHOP/OUT/00001`, state `assigned`, type "Retail Shop: Delivery Orders", from `SHOP/Stock` to Partners/Customers, one move per goods line, all `assigned` with the demand reserved. With `ship_only` delivery there is one picking.
- **FIFO until FEFO is named.** Before the location named a removal strategy, S00001 reserved the almonds from `SHP-AL-A` (bin A1, expiry 2027-03-01) and the tea from `SHP-TE-A` (C2, 2027-09-01), the lots received first, not the ones that expire first. After `SHOP/Stock` was set to FEFO, S00002 reserved almonds 3.500 from `SHP-AL-B` (A2, 2027-01-15), rice 12.500 from `SHP-RC-A` in B1 and the tea 4 from `SHP-TE-B` (C1, 2027-04-01): the earliest expiry first, the bin following the lot. The fix is data (the location's `removal_strategy_id`, in the seed); it needs `product_expiry`. A line that cannot be filled from one lot is split across lots and bins: S00004 (almonds 20 kg) reserved 8.750 from `SHP-AL-B` in A2 and 11.250 from `SHP-AL-A` in A1.
- **When stock has gone.** Odoo does not refuse. S00005 asked 20 kg of almonds when 13 were free (S00004 had taken 20 of the 33): confirm answered normally (OOM: `state: sale`), the picking was `assigned` (the policy is "as soon as possible"), the move `partially_available` with 13 reserved; free_qty read 0 and `virtual_available` -7. S00003 asked 0.5 kg of saffron with 0.25 on hand: the move was `partially_available`, 0.25 reserved. S00006 asked 1 kg when none was free: picking and move `confirmed` (waiting), nothing reserved. There are no Odoo words to relay, because Odoo says nothing; the facts are in the moves.
- **`allow_out_of_stock_order = false` does not stop it.** Saffron was set to disallow out-of-stock orders and S00006 was still confirmed. That flag works in Odoo's website cart, not at confirm.
- **Taking it back.** `sale.cancel` cancelled S00006 and S00003, their pickings and moves went to `cancel`, and the reserved quantity came back to free_qty.
- The consequence for "authorise, confirm, capture" is that the caller, after `sale.confirm`, reads the order's moves (`stock.move` `product_uom_qty`, `reserved_availability`, `state`) and decides: cancel with `sale.cancel`, or keep a partly filled order. OOM's `sale.confirm` reports `state sale` and not the reservation.

## 4.8 Credit limit

- **Where.** The partner: `credit_limit` (float, company-dependent) with `use_partner_credit_limit`, shown when the company setting `account_use_credit_limit` is on (the seed turned it on); the commercial partner's value counts. Bramble: 1,500. **Grade: live.**
- **At confirm, nothing.** S00007 for Bramble (saffron 0.6 kg and rice 5 kg, 1,944.00 gross) read, as a draft, `partner_credit_warning` = "Bramble Bakery Ltd has reached its Credit Limit of : £1,500.00 / Total amount due (including this document) : £1,944.00"; `sale.confirm` confirmed it without a word, and after the confirm the warning reads empty (it is computed for draft and sent orders only, source `sale_order._compute_partner_credit_warning`). It is a text, not a block.
- **What counts as due** is the posted receivable, not orders: Bramble's `credit` was 0 until the invoice of S00002 was posted, then 119.38; a confirmed, uninvoiced order such as S00007 did not move it.
- **How OOM sees it.** `core.read` of `sale.order.partner_credit_warning` and `res.partner.credit` and `credit_limit` (a service login; the portal login has neither partner field). OOM does not interpret it. A shop that must refuse on account reads the warning before it confirms and decides; Odoo will not.

## 4.9 Invoice and payment

Through OOM, as the administrator, on S00001 (Alice): **Grade: live** (`probe9.pl`, `probe9b.pl`, `probe9c.pl`).

1. `core.wizard model=sale.advance.payment.inv for=sale.order records=1 method=create_invoices values={"advance_payment_method":"delivered"}` made `sale.advance.payment.inv` 1 and **`account.move` 1** (draft, "Draft Invoice INV/2026/00001"), with four invoice lines (three goods and the delivery) and, in the entry, move lines 1 to 6: four revenue, one tax and one receivable. Odoo answered with `ir.actions.act_window_close`. The order's `invoice_status` went to `invoiced`. The goods products invoice on ordered quantity, so nothing had to be delivered first.
2. `account.post move=1` (action_post): `INV/2026/00001` posted, 41.75, `payment_state` `not_paid`.
3. `core.wizard model=account.payment.register for=account.move records=1 method=action_create_payments values={"journal_id": <bank journal 8>}` made `account.payment.register` 1, **`account.payment` 1** `PBNK1/2026/00001` (inbound, 41.75, Manual method, outstanding account `120002 Outstanding Receipts`, posted) and **`account.move` 2**, the payment's entry `PBNK1/2026/00001 (INV/2026/00001)` with lines 7 (outstanding receipts, debit 41.75) and 8 (debtors control, credit 41.75).
4. Reconciled: `account.partial.reconcile` 1 joins move line 6 (the invoice's receivable) and 8 (the payment's), amount 41.75, matching number A1; the invoice reads `payment_state` **paid**, `amount_residual` 0; the payment reads `is_reconciled` 1 and `is_matched` 0 (matched against the invoice, not yet against a bank statement line, which is the later payout step).

For Bramble (S00002, on account): the same wizard made **`account.move` 3** (`INV/2026/00002`, fiscal position 1, 99.48 net, 19.90 VAT, 119.38), posted with `account.post`, `payment_state` `not_paid`, due 2026-10-19 (no payment term), and Bramble's `credit` became 119.38. The invoice partner is the invoice address (11), the credit counts on the commercial partner. The behaviour entries for the two wizards are in `behaviours/sale.order/16.yaml` and `behaviours/account.move/16.yaml`.

## 4.10 Registration

- **A new customer.** `core.user` `{"action":"create","login":"nina.shp@customer.example","kind":"portal","name":"Nina New","email":"nina.shp@customer.example"}` (plan buckets `create` and `new-partner`) made `res.partner` 14 and `res.users` 8 (portal, `share` 1, `signup_type` `signup`, state `new`), through Odoo's portal wizard. **Grade: live.**
- **The partner's defaults.** Pricelist "Public Pricelist (GBP)" (id 1, the default), fiscal position none, credit limit 0, `customer_rank` 0, language `en_US`. The operator then set the pricelist with `core.set model=res.partner set.property_product_pricelist=2` and the partner read it back; the fiscal position and credit limit are set the same way.
- **The mail.** The portal wizard queued one `mail.mail` ("Your account at Corner Provisions Ltd", `model` `portal.wizard.user`); this instance's outgoing mail server does not resolve (`-2 Name or service not known`), so it sits in state `exception` and nothing left the host. The same is true of the two seeded portal users. `core.user action=reset` on the same login faults at apply: `Unable to connect to SMTP Server / -2 / Name or service not known` (OOM's documented behaviour on 16 with no working mail server). The signup link is on the partner (`signup_url`, `signup_valid`); the shop can take it from there instead of the mail, as `core.user reset-take` takes a reset link.
- `auth_signup.invitation_scope` is `b2c` (anyone may sign up on the site), `auth_signup.reset_password` is `True`. The brief has the account required to buy; whether sign-up is open to the public or only by invitation is the owner's.

# 5. The options the owner decides

**S-2.1 Which identity runs the shop's calls.**

- **A. As the person (the portal login).** Reads of the catalogue, the person's own partner, orders and invoices work and Odoo's record rules keep them to the person. The basket, the address changes, the delivery method and the confirm are all refused (section 4.1). It cannot run the shop alone.
- **B. A service login acting for the person.** One internal login (a user of group Sales/User and Contact Creation, plus Invoicing where the shop invoices) does every call; the site authenticates the person with the portal login (lazysite L3) and passes the person's partner id. Everything works (sections 4.2 to 4.9). Odoo's rules then protect nothing between customers: the service login reads every order, so the site and the shop pack must scope every call by the partner, and an error there shows one customer another's data.
- **C. Both.** The person's portal login for what it may read (own orders, invoices, deliveries), where Odoo's record rules are the scope; the service login for the writes and for taxes, delivery methods and stock. The reads are safe by Odoo's rules; the writes need the same scoping as B.
- **D. Give a role the rights.** `core.access` can bring a role's groups, model access and record rules to a file with no custom module, so a "shop customer" group could be given create and write on its own orders and lines (own-partner rules). It keeps Odoo's scope and needs the owner's ruling on permissions; not tried here.

The facts that bear on it: a portal login cannot read taxes, delivery methods or stock; a business contact's login on a sibling contact sees no deliveries; the portal login has no API key (`not-internal`), so it signs in with a password and a web session, about 0.7 s.

**S-2.3 Where the availability thresholds live** (section 4.3): (a) the low level in `available_threshold` per product and the good level in the reorder rule's `product_max_qty`; (b) the low level in `available_threshold` and the good level a multiple of it from one system parameter; (c) one rule for all products in system parameters; (d) a category or tag naming the level. A threshold per product in Odoo, none in the site, is common to all four.

**S-2.4 How an end-of-line product is marked** (section 4.4): a tag; `sale_ok = false`; `is_published = false`; archiving. Only archiving and the flags change what Odoo itself offers; a tag changes nothing in Odoo but is the one that says why. None stops an order.

# 6. The answers in one place

```datatable
columns: Probe | Answer | Grade
widths: 1.4cm | X | 2.4cm
bold: 1
---
1 | A portal login reads catalogue, own partner, orders and invoices; every write the basket needs is refused; taxes, delivery methods and stock are unreadable | live
2 | `get_contextual_price` (public) gives the pricelist price for a pricelist and quantity; no partner, fiscal position or tax; the line price differs for a business customer with a mapping fiscal position; `core.read`'s `pricelist` changes no field on 16 | live; source for the method list
3 | `free_qty` is exact in decimals and takes `warehouse` and `location`; `core.read` cannot pass them; a confirm changes it in the same call; thresholds exist as `available_threshold` and reorder rules | live
4 | tag, `sale_ok`, `is_published`, archive; each leaves the product out of a read with the right domain; none stops an order | live
5 | `alternative_product_ids`, `accessory_product_ids`, `optional_product_ids`, on template and variant; a read returns ids | live
6 | make, add, change (decimal), remove (`unlink` listed), delivery (two wizard calls and a read), pricelist applied; 0.2 to 0.5 s warm, 2.3 to 2.6 s a new `oom-ops` process, 0.7 to 0.85 s through `oomd` | live
7 | confirm reserves in SHOP at once; FEFO needs the removal strategy; a confirm with no stock does not refuse (picking `assigned` or `confirmed`, move `partially_available`), with no words | live
8 | partner `credit_limit`; confirm warns on the draft and never blocks; `credit` moves on a posted invoice | live; source for the warning rule
9 | invoice (wizard), post, register payment (wizard): `account.move` 1, `account.payment` 1, `account.move` 2, partial reconcile 1; invoice paid, payment reconciled, not bank-matched | live
10 | `core.user` portal creates the partner and user; the partner gets the default pricelist and no fiscal position; the operator sets both; the mail is queued and fails here with no mail server | live
```

# 7. What a shop pack would need from OOM that OOM lacks today

Each is a missing fact or primitive, not a decision for the caller.

- **A context on reads.** `core.read` takes only `pricelist` and `archived`. Availability for one warehouse or location needs `warehouse`, `location` or `lot_id` in the context (probe 4.3).
- **A price for a partner and a quantity.** Nothing returns the price Odoo would charge without making an order; `get_contextual_price` is listed now in `behaviours/product.product/16.yaml` and gives the pricelist price without tax or fiscal position. The order line is the exact answer.
- **A delete.** `core.action` can call `unlink` only where a behaviour file lists it (done for `sale.order.line`); the only other way out is `revert` of the run that made the record. There is no general delete operation.
- **A stock receipt.** Bringing stock on hand takes a `core.make` of a `stock.quant`, which has no move and trips the `stock.quant` invariant; `stock.transfer` only moves stock between locations. A shop's goods-in needs an operation that receives or adjusts through Odoo's own actions.
- **What the confirm reserved.** `sale.confirm` answers `state sale`. The reservation (reserved against demand, the lots and bins) is a fact the caller has to read from `stock.move` and `stock.move.line` itself, and the portal login cannot.
- **A way to set a delivery method in one call.** It is two wizard calls and a read, because OOM does not run onchange (documented) and the wizard's price comes from one.
- **Followers.** `message_subscribe` is listed for `sale.order` now; without it a customer cannot see its own quotation.
- **API keys for portal users.** `core.user api-key` is for internal users only; a portal user's session needs the password.
- **Single-word models.** `core.set` and `core.make` refuse a model without a dot (`website`).
- **`product.pricelist.item` as an import key.** A float cannot be a key, so a rule has no natural key; the seed looks each up by hand.

# 8. Not done, and not probed

- Stripe and every payment provider (on hold); `payment.transaction` and the provider model.
- The bank statement step: payment `is_matched` against a statement line, and the payout net of fees.
- Returns and credit notes.
- Series 17, 18 and 19.
- An API-key credential's timings; every timing here is a password (web session) credential.
- Anonymous reads (a public user) of the catalogue.
- `core.access` as a way to give a role the rights (option D).
- `sale_cart` from the brief: no 16.0 version was looked for on the cluster; the survey did not install any module beyond `l10n_uk`.
- The warehouse WH holds 100 kg of almonds from probe 4.3, and the draft, confirmed and cancelled orders of the probes are left on shop16: it is disposable.
