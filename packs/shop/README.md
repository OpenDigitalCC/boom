# The shop pack

`shop` is the online shop as a web page needs it, on Odoo 16 and on Odoo 18.0 community: the catalogue and its categories, a product, the availability bands, the signed-in customer's basket, their own addresses, address, delivery method and confirm, and their own orders. Its operations are `shop.<op>`, the same on both series: the parameters, report fields and refusals do not differ, and where 18.0 cannot give a field 16 gave, the report says null (see "Odoo 16 and Odoo 18.0"). The site holds no business data and no price: every price, every quantity and every rule is Odoo's, read at the moment it is asked. Payment is not in the pack: the site authorises, voids or captures the card itself and asks the pack to confirm.

It is for the sites agent. Each operation lists its parameters, what its report holds (with portable types), what it refuses and why, and the plan lines it writes.

```text
packs/shop/
  pack.yaml        name shop, version 1.12.0, series [16, 18]
  lib/Odoo/Pack/Shop/*.pm
  t/               10-shop.t, 12-shop-3.t, 14-shop-59.t, 16-shop-60.t, 18-shop-61.t and 22-shop-62.t (offline, once for each series), 20-shop-live.t,
                   30-shop-latency-live.t and 32-shop-61-live.t
                   (shop16, and shop18 with ODOO_OOM_SHOP_NAME=shop18)
```

A server that is not Odoo 16 or 18, or that lacks the models of `website_sale`, `website_sale_stock`, `delivery` and `sale_stock` (and on 16 `website_sale_delivery`), is refused `refused/not-applicable` by every operation, naming the series or the module. 17 and 19 are not probed.

# Odoo 16 and Odoo 18.0

The pack stands on the same modules on both series, except that Odoo 18.0 has no `website_sale_delivery` (its parts are in `website_sale` and `delivery`): the gate asks 16 for the carrier's `website_published` of `website_sale_delivery` and 18.0 for the carrier's `is_published` of `website_sale`. Each difference below was found in the Odoo source of its series and on the instance (`docs/MAPPER-SPEC.md` section 9, the shop18-48 rows); the pack asks Odoo the series' own question and reports the same shape.

```datatable
columns: What | Odoo 16 | Odoo 18.0 | What a caller sees
widths: 3cm | 4cm | 4cm | X
bold: 1
---
A stocked product | `detailed_type` `product` | `type` `consu` with `is_storable` | nothing: `tracked` is the same
The warehouse of a stock figure | context `warehouse` | context `warehouse_id` (the key `warehouse` narrows nothing) | nothing: `free_qty` is the shop's warehouse
A line's quantity in the product's unit | `sale.order.line` `product_qty` | no such field; `shop.confirm` takes the quantity of the line's own moves | nothing: `demand` is the same
A reserved move line | `reserved_qty` | `quantity` | nothing: `reserved` is the same
The fields of `onchange` | a flat spec | a nested spec (`fields` under each x2many); a many2one is answered as its id alone | nothing; the pricelist's name is read from the pricelist
A ribbon | `html`, `html_class`; a tag may carry a ribbon | `name`, `position`; a tag carries none; read by internal users only | `ribbon.text` is the ribbon's text; `class` is null on 18.0 and `position` null on 16; an 18.0 product has only its own ribbon, read through the service login
A price-included tax | `price_include` | `price_include` is computed from `price_include_override` | the seed makes it; `tax_included` is Odoo's answer on both
The public pricelist | "Public Pricelist (GBP)" | "Default", in the currency it was made with | `pricelist.name` is the pricelist's own name
```

What does not differ, proved on shop18 by the same live files as on shop16: the price (Odoo's `onchange` of a new order), the bands against the levels, the delivery wizard's rate and its `button_confirm`, `action_confirm` reserving without refusing, `action_cancel` with `disable_cancel_warning`, the out-of-stock rule (stocked, out-of-stock orders off, no free stock), the record rules for the customer's own orders, and what the service login may do.

# Who each call runs as

Every operation but three declares `acts_for` (`docs/OPS.md`, "Acting for a person"), so a daemon or a config needs a service credential (`act_as` in an `oomd` config, `act_as_conf` in an ops config) and every request carries the credential of the person it is for. `shop.abandoned`, `shop.guest_match` and `shop.confirm_paid` declare `service_only` instead ("Acting for no person", below).

- **The person is Odoo's answer.** The request's own credential (a customer's web session) is asked who it is. No operation takes a person, a partner, a login or a uid as a parameter, and a call that names one is refused as an unknown parameter.
- **Reads as the customer where Odoo lets them.** The catalogue records (`product.template`, `product.public.category`, a customer's own `res.partner` rows, ribbons, orders and order lines) are read through the customer's own login, so Odoo's record rules apply: a customer reads their own orders and a published product. What a customer's login cannot read (stock, the reorder rules, taxes, the delivery methods and their prices, the other half of a price) is read through the service credential, and only for the question the operation answers.
- **Writes through the service credential, scoped to the customer.** A basket is a draft `sale.order` of the website for the person's own partner (the partner of a business contact is the contact's own, as Odoo's shop makes it). An operation that names an order or an address calls `own` first: the order's `partner_id` must be the customer's partner or their company, and an address's commercial partner likewise, else `refused/not-yours`, naming the model and the id and nothing about whose it is. A record that is not there is refused in the same words.
- **The person is remembered, not assumed.** `oomd` keeps who a session is, with the commercial partner Odoo gave for their partner, for `cache_ttl_session` seconds (default 60; 0 asks every time), under a digest of the session id and in the worker's memory only. It is Odoo's answer for that very session; a session Odoo refuses is forgotten at once, and a partner other than the one the answer was read for is asked again.
- **The audit** names the person (`login`, `uid`) and the service login (`via`) on every line of such a run.
- **An anonymous visitor** is a request signed in as a visitor login: a portal user whose partner carries the public pricelist (the seed makes `visitor.shp@shop.example`). An operation that acts for a person refuses a request that runs as the service login itself (`refused/no-person`), so a visitor is a person with the public pricelist, and the pack prices them at it. (Odoo's own public user was not probed as a request credential.)

## Acting for no person

`shop.abandoned` (audit reason `abandoned-basket`), `shop.guest_match` (`guest-email-confirmed`), `shop.confirm_paid` (`payment-handoff`) and, in the pay pack, `pay.link` (`staff-pay-link`) are on the framework's `service_only` path, as `pay.settle` is: they declare `service_only`, never `acts_for`, so they ask for no person. Every call to Odoo goes through the service credential (`act_as` through `oomd`, `act_as_conf` in process), and every audit line says `person: none` and the reason. The request's own credential, a portal login's included, is accepted and not used: a call made with a visitor's session runs as the service login all the same, so the site's server may make it with whatever session it holds. The config's `service_only_allow` (a comma list) must name the operation, else it is `refused/not-permitted` at the run and again at the apply, the revert and the resume: an instance chooses which person-less writes it allows (`pay.settle` alone is allowed by default). Without a service credential it is `refused/no-service-credential`. Before 1.11.0 these checked the calling login themselves and refused a portal login with `refused/service-only`; that refusal is gone, and a caller that ran them with a service login's own credential now needs `act_as` (or `act_as_conf`) and `service_only_allow`.

# The service login's rights

The service login holds Sales User **with all documents** (`sales_team.group_sale_salesman_all_leads`), not "own documents only" (`sales_team.group_sale_salesman`): the pack reads another customer's order to refuse it `not-yours` itself, and a login limited to its own documents is refused that read by Odoo, so the call fails with Odoo's access error instead of the pack's refusal (seen on an Odoo 18 lab instance, 01/12/2026; nothing of the order was shown either way). It never deletes an order. Odoo allows the group `sales_team.group_sale_salesman_all_leads` (Sales: User, all documents) to create and write a quotation and to create, write and unlink the lines of a draft one, and allows only Sales Administrator (`sales_team.group_sale_manager`) to delete a quotation. The login holds no Sales Administrator, and nothing in the pack asks Odoo to delete an order:

- a basket that `shop.basket_from` or `shop.line` made is reverted by cancelling it (`action_cancel`, with the context that stops Odoo asking for confirmation), and the revert plan says `cancel the basket sale.order N (draft -> cancel); a quotation is cancelled, never deleted`;
- a line removed (quantity 0) is an `unlink` of the line on the draft order, which Sales User may do (proved on shop16: the line is gone, the order stays a draft);
- an emptied basket is not touched by the pack: the caller cancels it with `sale.cancel`, and a cancelled order is no longer a basket. A basket nobody has touched for a while is cancelled by `shop.abandoned`, which the site's scheduler runs (below).
- `shop.abandoned`, `shop.guest_match`, `shop.confirm_paid` and (in the pay pack) `pay.link` act for no person: they run as the service credential alone (`service_only`, "Acting for no person" below). `shop.abandoned` asks Odoo for the order's `payment.transaction` rows (read), `shop.confirm` with `paid` and `shop.confirm_paid` read the sales team and schedule the activity, and `shop.guest_match` writes the order's partners and the guest partner's parent and type; each of these the login may do.

What the pack asks of Odoo through the login, and the right each needs (checked on shop16 with `check_access_rights` and by `packs/shop/t/20-shop-live.t` with the login as Sales User only):

```text
sale.order                        read, create, write, and the action_cancel and action_confirm methods
sale.order.line                   read, create, write, unlink
res.partner                       read, create, write (a new address is a child contact)
product.product, product.template read (free_qty is read with the website's warehouse in the context)
uom.uom, account.tax, product.pricelist, res.currency, product.ribbon, product.tag, website, delivery.carrier   read
product.public.category           read
(with max_age) read_group of the models whose signal a cached answer stands on: product.template, product.product,
  stock.warehouse.orderpoint, product.template.attribute.value, product.public.category, res.partner, product.pricelist,
  product.pricelist.item, account.fiscal.position, account.tax
stock.warehouse.orderpoint, stock.move, stock.move.line   read
choose.delivery.carrier           read, create, write (Odoo's delivery wizard)
```

The login the pack was proved with holds `sales_team.group_sale_salesman`, `sales_team.group_sale_salesman_all_leads`, `base.group_user`, `base.group_partner_manager` (Contact Creation), the stock and product technical groups of the seeded shop (`stock.group_stock_multi_warehouses`, `stock.group_stock_multi_locations`, `stock.group_production_lot`, `stock.group_lot_on_delivery_slip`, `product.group_product_variant`, `product.group_product_pricelist`, `uom.group_uom`, `base.group_multi_currency`, `account.group_delivery_invoice_address`, `account.group_show_line_subtotals_tax_excluded`, `product_expiry.group_expiry_date_on_delivery_slip`, `mail.group_mail_template_editor`, `base.group_no_one`) and `website.group_website_restricted_editor`. Each of the technical groups was left as seeded and was not probed one by one; the rights in the table are the ones the pack uses. It cannot read `ir.module.module`, which the pack does not need.

On Odoo 18.0 the login (`svc.shop18@shop.example` on shop18) holds Sales User (`sales_team.group_sale_salesman_all_leads`), Contact Creation (`base.group_partner_manager`) and Billing (`account.group_account_invoice`, the owner's ruling of 30/11/2026: one login for the shop and for payment); no other group was needed (`packs/shop/t/20-shop-live.t` passes with these three). Checked on shop18 with `check_access_rights` (read, create, write, unlink): `sale.order` read, create and write, no unlink; `sale.order.line` all four; `res.partner` all four; `stock.move` read, create, write; `stock.move.line` all four; `choose.delivery.carrier` read, create, write; `product.product`, `product.template`, `uom.uom`, `account.tax`, `product.pricelist`, `res.currency`, `product.ribbon`, `product.tag`, `website`, `delivery.carrier`, `stock.warehouse`, `stock.warehouse.orderpoint` and `product.public.category` read only; `ir.module.module` nothing. Billing adds `payment.transaction` (read, create, write, no unlink), `payment.method` and `payment.token` (read), `account.payment` and `account.move` (all four) and `account.journal` (read), and does not give `payment.provider`: it is read by `base.group_system` only. `product.ribbon` is read by internal users only on 18.0, so the pack reads it through this login, never as the customer.

# What Odoo is asked, and what the pack decides

The pack decides nothing about the shop beyond the owner's rulings; each is read from Odoo.

- **The warehouse** is the website's own `warehouse_id` (the field `website_sale_stock` reads). The website is the `website` parameter, else the first by sequence. A website with no warehouse is `refused/no-warehouse`.
- **Free stock** is `free_qty` read with that warehouse in the context (the key `warehouse` on 16, `warehouse_id` on 18.0). It is read for each question and never kept, also when a read names `max_age` (below).
- **The bands.** `none` at or below 0; `low` above 0 and up to the product's `available_threshold`; `good` at or above the greatest `product_max_qty` of the product's reorder rules in the shop's warehouse (a product with no rule there is never `good`); else `available`. A product Odoo keeps no stock of (not `detailed_type` `product`) is `available` and `tracked` 0.
- **What can be ordered** (`orderable`, with `reason`): a variant or template that is archived, not for sale (`sale_ok`) or not published is `no-longer-available`; a stocked product with no free stock whose `allow_out_of_stock_order` is off is `out-of-stock`. Everything else can be ordered, up to the free quantity when out-of-stock orders are off (`insufficient-stock` beyond it), in multiples of the unit of measure's rounding (`quantity`).
- **End of line** is the product's own flags and its ribbon. A product the owner no longer sells is unpublished or not for sale; its ribbon (`website_ribbon_id`; on 16 else the ribbon of its first tag that has one, on 18.0 a tag carries none) carries a per-product message.
- **A customer reordering an unavailable product** is told so (`no-longer-available`) and offered its alternatives: Odoo's record rule hides an unpublished product from the customer, so `shop.product` answers for it with its name, `orderable` 0, the reason and the alternatives that are still published, and nothing else.

## The price

A price is what Odoo would charge: its own `onchange` of a new `sale.order` for the customer's partner with those lines, asked in memory through the service credential (`sale.order.onchange`, a public method of Odoo's ORM; nothing is written). It is asked twice, because Odoo prices the lines under the pricelist the order carries: first for the partner alone (which answers the pricelist and fiscal position the partner gives), then with the lines and those values. The answer is the order line the order would hold: `price_unit`, `price_subtotal`, `price_total`, the taxes (`tax_included` is 1 when one of them is tax-included).

- For a consumer the price is the pricelist's, tax included. For a business customer whose fiscal position swaps a tax-included tax for a tax-excluded one it is the price with the tax taken out (10.80 for almonds whose pricelist price is 12.96), as the order line is. `price_total` carries the tax.
- It is for a quantity (`quantity`, default 1): a quantity break is found by it (rice at 12 kg is 3.20 for the business pricelist, at 5 kg 4.00).
- `get_contextual_price` was not used: it takes no partner, fiscal position or tax and differs from the line for a business customer (survey, `docs/reviews/ecommerce-survey-16-2026-10.md` section 4.2).
- Proof: on shop16, for both seeded customers, `shop.product` and `shop.catalogue` give the `price_unit` and `price_total` of the order line `shop.basket_from` and `shop.line` made, at every quantity tried (`packs/shop/t/20-shop-live.t`).

# What is kept

The pack keeps a few rows of the shop's settings in the worker's memory, so a call does not ask Odoo again for what only a person editing the shop's settings changes (1.9.0, `docs/specs/shop-61.md`). They are kept for 60 seconds, then asked again; the figure is `$Odoo::Pack::Shop::Common::KEEP` (a pack has no config of its own). They are kept in memory only: nothing is written to a file, and nothing about a customer is kept; each row is a setting of the shop, read through the service login.

- **The website** (its name, warehouse, pricelist and sales team), for each website the `website` parameter names (or the first by sequence).
- **A pricelist** (its name and currency), **a currency** (its code, symbol, position and places) and **a tax's `price_include`**, each by its id, the rows the price needs to say what it is for.
- **A unit of measure** (its name and rounding), **a ribbon** (its text and colours), **a tag's ribbon** (16) and **a public category's name**, each by its id (1.12.0, `docs/specs/shop-64.md`). Which ribbon, tags and categories a product carries is read with the product each time; only the rows they point at are kept. A unit's name is the label Odoo gives the variant's `uom_id`, and its rounding is read only by a call that makes or checks an order line.

A row is kept for the server (its URL and database) and the service login it was read as, so two servers or two logins never share one. A refusal (no website, no warehouse) is not kept. What a person sees: a website's warehouse or pricelist, a pricelist's currency or a tax's price-include flag changed in Odoo is seen by the shop within a minute (in the worker that kept it, each worker has its own memory), and a product's price, its stock and its publishing are never kept, so they are seen at once. The price itself is asked of Odoo on every call (unless the read names `max_age`, below): only the rows around it are kept.

Why memory: the nearest pattern, the sign-up's 10-minute bound, is kept in the pack's cache directory because it must be shared between workers and outlive them; these rows are cheap to ask again and a stale one is harmless for a minute, so a file would only add a read and a lock.

## max_age: the data cache

`shop.catalogue`, `shop.product` and `shop.categories` take `max_age` (integer, seconds; 1.12.0, `docs/specs/shop-64.md`). Absent or 0 the read is live, as before. Above 0, and with `data_cache = 1` in the config, the product, price and category data may come from OOM's data cache (`docs/OPS.md`, Data cache), as `core.read` with `max_age` does: an answer is served while Odoo's signal (the newest `write_date` and the record count) of every model it depends on is the one it was read under, the signal being looked at again once it is `max_age` old; a write to a product, a price rule, a pricelist, a tax, a fiscal position or the customer's partner moves it and the next read is fresh.

- **The stock is always live**: `free_qty` is read from Odoo on every call in a read of its own, with the website's warehouse, so the band, the stock part of `orderable` and `reason: out-of-stock` are always the present figure. The reorder rules a band is measured against are product data and may be cached.
- **A price** (the two `onchange` answers) is kept for the person's login, their partner, the pricelist and fiscal position Odoo gave and the lines: one customer is never given another's price. It is kept in the service credential's cache files, keyed by the person's login.
- The product rows are read as the customer and kept in the customer's own cache files; the variant rows, the reorder rules and the attribute values are read as the service login and kept in its files. The `count` of `shop.catalogue` (when asked) is live.
- Each answer read with `max_age` says what was cached, in `core.read`'s words: `cached` (1 when a part came from the cache), `age` (seconds, the oldest part) and `checked` (`signal`) when it did, and `parts`: `products`, `prices` (catalogue and product) and `categories` (categories), each `{ cached, age, checked }`, and `stock`, always `{ cached: 0, live: "required" }` (not in `shop.categories`). Without `max_age` none of these keys is in the answer.
- Without `data_cache = 1` in the config `max_age` is accepted and every part is read live, `cached` 0.

`shop.catalogue` also saves its count: a first page that holds fewer rows than `page_size` is every row there is, so `count` is its length and Odoo's `search_count` is not asked; a full first page and any later page are counted as before.

The price is still two `onchange` calls (the partner, then the lines): one call with both prices lines differently (the business customer's without his fiscal position, on 16 the total without tax even for a consumer; on 18.0 a consumer's pricelist rule is lost) (`docs/MAPPER-SPEC.md` section 9).

# Reads

All reads answer `live` 1. What a read keeps of the shop's settings in the worker's memory is in "What is kept" below; nothing of a customer is kept. Types are portable: `text`, `integer`, `decimal`, `boolean` (1 or 0), `list`, `map`; an empty text is the empty string and an absent id is null.

## shop.catalogue

Published, saleable products (templates), a page at a time. Parameters: `category` (integer, a website category and its children), `search` (text found in the name, the code or the description), `page` (integer, from 1), `page_size` (integer, 1 to 100, default 20), `quantity` (text, a positive number, default `1`), `website` (integer), `max_age` (integer, above).

Report: `count` (all matches), `page`, `page_size`, `pages`, `currency` (`code`, `symbol`, `position`, `places`), `pricelist` (`id`, `name`), `warehouse` (`id`, `name`), `live`, and `rows`, one per template in the website's order: `template` (integer), `name`, `code`, `description` (text), `variant` (the first variant, which the price is for), `free_qty` (decimal: the first variant's free stock in the website's warehouse, read live, given whether or not the product shows its availability, so a page makes its own status of it; null for a template with no variant; 1.12.0), `variants` (integer), `price` (the line's `price_unit`), `price_subtotal`, `price_total` (decimals, for the quantity), `tax_included` (boolean), `quantity`, `ribbon` (`id`, `text`, `bg_color`, `text_color`, `class`, `position`, or null; `class` is null on 18.0 and `position` null on 16), `band`, `orderable`, `reason`, `categories` (list of `id`, `name`). The band of a template is the best band of its variants that can be ordered.

## shop.categories

The website's public product categories (`product.public.category`) as Odoo's own shop shows them, so a page can offer them as a filter whatever products it has read. Parameters: `website` (integer), `counts` (boolean, default 0), `max_age` (integer, "max_age: the data cache").

Report: `count`, `website` (`id`, `name`), `live`, and `rows`, one per category, a parent before its children and siblings in Odoo's order (`sequence`, then `name`, then `id`): `id`, `name`, `parent` (the parent's id, null for a top category), `sequence` (integer), `depth` (0 for a top category) and `products`. `products` is null; with `counts` it is the number of published, saleable products of the category and of its children, found by the same domain as `shop.catalogue` with `category` (a product in two children counts once), so the number agrees with `shop.catalogue`'s `count` for that category. A category of another website is not listed, nor is one whose parent is not.

With `counts` the report also holds two totals for the whole shop, so a page can show "All (n)" without reading `shop.catalogue` a second time: `products_all`, the published, saleable products of the website, which is the `count` `shop.catalogue` gives with no `category`, and `products_uncategorised`, those of them with no public category. They are in the report with `counts` on, even when the website has no category, and in no report without it. Both are counted with the domain `shop.catalogue` builds (one shared function), so they cannot disagree with its `count`.

Read as the person: Odoo lets a customer and the visitor login read `product.public.category` and the products (checked on shop16 and shop18, 02/12/2026), so the service credential is not used beyond naming the person. Counts cost one read of the published products' categories, however many categories there are.

## shop.addresses

The signed-in customer's own addresses: their partner, their company's commercial partner, and the active children of either of type `invoice`, `delivery` or `other`. They are the addresses `shop.address` accepts as `own`: the candidates are found by that description and each is passed through the check `shop.address` itself makes (`own` on `commercial_partner_id`, `Odoo::Pack::Shop::Common`), so a partner the rule refuses is not listed. A colleague of a business contact (a child of type `contact`) passes the rule and is not an address, so `shop.address` takes them and this does not list them. Parameter: `website` (integer); the person is the session's.

Report: `count`, `website`, `live`, and `rows`, the customer first, then their company, then the rest by id: `id`, `type` (`contact`, `invoice`, `delivery` or `other`), `name`, `street`, `street2`, `city`, `zip`, `country` (`code` and `name`, or null), `state` (its name), `email`, `phone`, `is_company` (boolean), `default_invoice` and `default_delivery` (boolean). The default ones are what Odoo gives a new order of this customer, read from Odoo's own `onchange` of a new `sale.order` (the `partner_invoice_id` and `partner_shipping_id` it answers, as a basket made by `shop.line` gets; Odoo's `address_get` gives the same), never decided here. At most one row has each. The rows are read as the customer; the defaults are asked through the service credential.

## shop.product

One template. Parameters: `template` (integer, required), `quantity`, `website`, `max_age` (integer, "max_age: the data cache"). A template that is not there is `count` 0. Report: `count`, `currency`, `pricelist`, `warehouse`, `live`, `rows` of one: `template`, `name`, `code`, `description`, `orderable`, `reason`, `ribbon`, `variants`, `alternatives` and `accessories`.

- `variants`: `variant`, `name`, `code`, `attributes` (list of `attribute`, `value`), `price`, `price_subtotal`, `price_total`, `tax_included`, `quantity`, `band`, `orderable`, `reason`, `free_qty` (decimal, only where the product shows its availability, else null), `message` (the product's out-of-stock message), `uom`.
- `alternatives`: `template`, `variant`, `name`, `band`, `orderable`; `accessories`: `variant`, `template`, `name`, `band`, `orderable`. Only products that are still published and for sale are listed.

## shop.availability

The band of each variant. Parameters: `variants` (text: ids, comma separated, at most 200, required; plain text so a page's request can fill it), `website`. Report: `count`, `warehouse`, `live`, `rows`: `variant`, `found` (boolean), `template`, `name`, `band`, `orderable`, `reason`, `tracked` (boolean), `low_level` (decimal), `good_level` (decimal or null), `free_qty` (decimal, only where the product shows its availability), `allow_out_of_stock_order`, `message`. A variant that is not there is `found` 0, `none`, not orderable, `no-longer-available`.

## shop.basket

The customer's newest draft quotation of the website for their own partner, or none (`count` 0). Parameters: `website`. Report: `count`, `live`, `rows` of one: `order`, `name`, `state`, `quantity` (the goods), `invoice_address` and `delivery_address` (`id`, `name`, `type`, `street`, `street2`, `city`, `zip`, `country`, `phone`), `pricelist` (text), `carrier` (`id`, `name`, or null), `amount_untaxed`, `amount_tax`, `amount_delivery`, `amount_total`, `credit_warning` (the text Odoo computes on a draft order; reported, never acted on), `currency`, `version` (`v1:` and 64 hex digits, 1.11.0), `lines`: `id`, `variant`, `name`, `quantity`, `uom`, `price_unit`, `price_subtotal`, `price_total`, `discount`, `is_delivery`, `band`, `orderable`, `reason` (the stock fields are null or empty on a delivery line).

`version` is the quotation's version, the very value `pay.payable` gives for the same order: the shop pack calls the code the pay pack calls (`Odoo::Ops::OrderVersion`: the order's currency, pricelist, fiscal position, carrier and three amounts, and each line's product, quantity, unit, price, discount, taxes, subtotal, total, type and delivery flag, hashed; it costs one more read, of the order's lines with their taxes and unit). A page that shows the basket and then asks the site to pay compares the two before it takes the money.

## shop.price_lines

What rows would cost, with no order made (1.11.0). Parameters: `lines` (rows of `variant` and `quantity`, as `shop.basket_from`; a variant given twice is one row of the summed quantity), `website`. Runs as the visitor login (or any person): the rows are priced by Odoo's own `onchange` of a new order for that person's partner, in memory, exactly as `shop.basket_from` prices them (the same pricelist, fiscal position and taxes); no order, partner or line is made and nothing is written. Report: `count`, `live`, `rows` (`variant`, `quantity`, `name`, `unit_price`, `subtotal` (untaxed), `tax`, `total`, `discount`, `tax_included`) and `totals` (`untaxed`, `tax`, `total`, `currency`, `pricelist`). A row `shop.basket_from` would hold (a variant the website does not sell, out of stock, or a quantity the unit does not allow) is a row with `error` (`code`, `message`: the very words of `basket_from`'s hold) and no price, and is not in the totals; the others are priced, so the priced rows and the totals are the ones `basket_from` would make into lines. The check is as for an empty basket: a variant the customer's own basket already holds is not counted.

## shop.delivery_methods

The delivery methods Odoo offers for the basket (its delivery address and weight decide) that are published on the website, each with the price Odoo's delivery wizard (`choose.delivery.carrier`) reads for it, asked through the wizard's own `onchange` with nothing written. Parameters: `order` (the basket; default the current one), `website`. Report: `count`, `order`, `currency`, `live`, `rows`: `carrier`, `name`, `type`, `price`, `message` (Odoo's, empty when the rate is quoted), `selected` (boolean). No basket is `count` 0.

## shop.orders, shop.order

The customer's own orders, as the customer: Odoo's record rules say which (a customer sees an order of theirs while they follow it, which a confirmed order and every basket of this pack are). Parameters of `shop.orders`: `page`, `page_size`. Draft baskets are not orders. Report: `count`, `page`, `page_size`, `pages`, `live`, `rows`: `order`, `name`, `state`, `date`, `amount_total`, `currency` (text), `delivery_status`, `invoice_status`.

`shop.order` takes `order` (integer, required). An order that is not the customer's, or not there, is `count` 0 and says nothing of whose it is. Report: `count`, `live`, `rows` of one: `order`, `name`, `state`, `date`, `amount_untaxed`, `amount_tax`, `amount_total`, `currency`, `delivery_status`, `invoice_status`, `carrier`, `lines` (`id`, `variant`, `name`, `quantity`, `delivered`, `uom`, `price_unit`, `price_subtotal`, `price_total`, `is_delivery`) and `invoices` (`id`, `name`, `state`, `payment_state`, `amount_total`, `date`).

# Writes

Each is planned (`run`) and applied (`apply`) like any OOM write, by the person who planned it and no one else, and writes through the service credential. The `order` parameter, where an operation takes one, names a basket of the customer's own (a draft quotation, `own` checked); without it the operation acts on their current basket. Every write names what Odoo made in its result (`created`, and `made:` in the plan's printed lines).

## shop.basket_from

A basket made by this operation or by `shop.line` holds a fresh `access_token` (a random UUID, as Odoo's portal makes), made when the plan is applied and so in no plan, journal or note. `pay.payable` gives it to the basket's owner for `pay.settle`; the shop report never carries it. A basket made before pack 1.4.0 has none and is not backfilled.

At sign-in, the browser's basket becomes the customer's quotation. Parameters: `lines` (rows of `variant` (integer) and `quantity` (a number, as text or a number), at most 50: a rows parameter, so a page's request can fill it; the same variant twice is summed), `website`. A new basket is made if there is none (a `custom` change of the operation, which the customer follows; its revert cancels the order); with one, a line of a variant the basket holds has its quantity raised by the quantity given, and other variants are added. Each line is priced by Odoo when it is made. A row that cannot be ordered is held and named, with the reason, and the other rows are made.

- Buckets: `basket` (the quotation is made; a support change), `add`, `increase` (`raise <name> from 1 to 3`); hold `unavailable`, whose reason is `<code>: <message>` with the code one of `no-longer-available`, `out-of-stock`, `insufficient-stock` (counting what the basket already holds) or `quantity`.
- Plan lines: `make the basket of <login> on <website>, in <warehouse>; the customer follows it`; `add 1.25 x <name> at the price Odoo gives the customer`.

## shop.line

Set a variant's quantity on the basket: `variant` (integer, required), `quantity` (text, a number; `0` removes the line), `order`, `website`. With no basket a new one is made. The shop's rules are refused as errors, because a customer's one request is one answer: `refused/no-longer-available`, `refused/out-of-stock`, `refused/insufficient-stock` (`<name>: 5 asked, 4 free`) and `refused/quantity` (`<name> is sold in multiples of 0.001 kg, not 2.3456`). Removing a line is never refused. The line is unlinked from the draft order (Sales User may); the order is not deleted, and a basket with no line left stays the customer's basket.

- A basket the change makes is reverted by cancelling it, not deleting it ("The service login's rights"). A change of the quantity of a line on a basket that exists is 7 requests to Odoo (8 until 1.9.0, when the website's own row was read for each plan; it is kept now): for the plan the basket, its lines, the variant (read with its template's fields) and its unit; for the apply the line read for the stale check, written and read back. A removal needs no stock: its plan is three requests. The customer's own verification is remembered by `oomd` with the session. With `order` named, one read proves the order the customer's and gives its rows.
- Buckets: `basket` (support), `add`, `change` (`set <name> from 1.25 to 2.5`), `remove` (a second line of the same variant, which Odoo's own shop never makes, is removed with it), `unchanged` (a skip: the basket already holds that quantity or has no line to remove).

## shop.address

Set the basket's invoice (`invoice`) and delivery (`delivery`) address from the customer's own, and add an address. Parameters: `order`, `invoice`, `delivery` (res.partner ids; `own` says each belongs to the customer or their company), `add` (`invoice`, `delivery` or `other`), `name`, `street`, `street2`, `city`, `zip`, `country` (the ISO code, `GB`), `phone`, `website`. `add` makes a child contact of the customer's commercial partner, as Odoo's own shop does, and a new `invoice` or `delivery` address becomes the basket's. With no basket an address is still added; setting one on no basket is `refused/no-basket`. Odoo works the fiscal position out again from the delivery address when the order is written.

- Buckets: `new-address` (`add the delivery address <name>, <street>, GB, to the customer`), `set` (`set the basket's invoice address and delivery address`), `unchanged`.
- Errors: `usage` for a missing field of an add, an unknown country code, or an add and the same kind named together.

## shop.delivery

Set one of the methods `shop.delivery_methods` lists, in one call: `carrier` (integer, required), `order`, `website`. The wizard's steps are inside the operation: its price is read, the wizard is made with that price and its `button_confirm` adds the delivery line at that price, replacing an earlier one. The price is read again when the change is applied and the line is made at the price Odoo then gives; the result's custom entry says `carrier`, `price`, `price_planned` and the lines. A method Odoo does not offer for the basket (or does not publish) is `refused/carrier-unavailable`; no basket is `refused/no-basket`. There is no revert (the plan line ends `revert: none`).

- Bucket `delivery`; plan line `set delivery <name> on the basket at <price> (Odoo's wizard)`.

## shop.confirm

Confirm the basket, and answer short when stock is. Parameters: `order` (required: the basket the card was authorised for), `website`. When the change is applied, in one run: the free stock of every goods line is read for the order's warehouse; Odoo's own `action_confirm` runs and reserves what is free (it never refuses for stock); what it reserved is read per line from the order's moves and move lines; and if any line of a stocked product is not fully reserved the order is cancelled by Odoo's own `action_cancel` (with the context that stops Odoo asking for confirmation, which releases the reservation) and the answer is `short`. Otherwise it is `confirmed`.

The answer is the custom entry of the result (`custom[0].returned`): `outcome` (`confirmed` or `short`), `order`, `name`, `state` (Odoo's, read after), `cancelled` (boolean), `fully_reserved` (boolean) and `lines`: `line`, `variant`, `name`, `tracked`, `demand` (the product's unit), `free_before`, `reserved`, `short` (how much), `state` (of its moves), `lines` (`location`, `lot`, `quantity` of the move lines). A line of a product Odoo keeps no stock of is never short. A short order that Odoo did not cancel is a failed change (`fault`, "is short and Odoo did not cancel it"): the caller cancels it before any card is captured.

With `paid` (boolean, off by default; 1.10.0, `docs/specs/shop-62.md`) the site says the customer has paid: it calls `shop.confirm` after its payment provider says so. Off, nothing changes (a short order is cancelled, as above). On, `action_confirm` runs and reserves what is free as before, and a short order is **not** cancelled: the outcome is `oversold`, the lines are the ones `short` gives, `cancelled` is false, `state` is Odoo's (`sale`) and `fully_reserved` is false. The pack never refunds, voids or cancels on this path. Staff are told by one `mail.activity` on the order, made by Odoo's own `activity_schedule`: type To Do (`mail.mail_activity_data_todo`), summary `Oversold: paid order short of stock`, a note naming each short line and by how much, assigned to `assign_to` (the login of an active internal user, optional; an unknown, archived or portal or public login is `usage`, refused when the plan is made), else the order's salesperson, else the leader of its sales team, else not assigned by the pack: Odoo requires an assignee, so it gives the activity to the login that makes it, the service login. The answer carries `flagged`: 1, or 0 when Odoo refused the activity (the order stays confirmed and paid), with `flag_note` holding Odoo's words. `notify` and `invite` apply to `oversold` as to `confirmed`: the customer paid and the order is confirmed. A paid order with enough stock answers `confirmed` as before, with no `flagged`.

The plan holds `empty` for a basket with no lines, carries a note for each line that is short at planning (a fact, not a decision), and a note with the credit warning Odoo computed on the draft (`credit warning (Odoo's, not a block): ...`); the confirm is planned in either case. The bucket is `confirm`. The confirm is not undone by a revert (`revert: none`). The site voids the card on `short`, captures it on `confirmed`, and treats a failed apply as neither.

## shop.confirm_paid

The site's payment hand-off, for no person (1.11.0, `docs/specs/shop-63.md`). It runs after the payment provider says paid, and may run after Odoo's post-processing cron has already confirmed the order, so it takes the order by name and never confirms twice. Parameters: `order` (the order's name, `S00042`, required), `access_token` (required: the order's token, compared in constant time as `pay.settle` compares it; a missing order, an order with no token and a wrong token are one answer, `refused/not-yours`; an empty one is `usage`), `website`, `assign_to` and `notify`, as `shop.confirm`'s. The order must be of the website and in state `draft`, `sent` or `sale`; any other state, or another website, is `refused/not-a-basket`. It runs as the service credential alone (`service_only`, reason `payment-handoff`; `service_only_allow` must name it).

- `draft` or `sent`: Odoo's own `action_confirm`, once, then what Odoo reserved is read and the answer is `shop.confirm` with `paid`'s: `confirmed`, or `oversold` (the short lines, the To Do activity assigned in `shop.confirm`'s order, `flagged`). `confirmed_now` is 1.
- `sale` (Odoo's cron confirmed it): `action_confirm` is never run again; what the reservations are now is read as they stand, and the answer is the same shape with `confirmed_now` 0 and `was` `sale`.
- A repeat call on an order already flagged makes no second activity: an open `mail.activity` on the order with the summary this operation makes (`Oversold: paid order short of stock`) is looked for first, and the answer says `flagged` 1 and `already_flagged` 1. A repeat is otherwise the same answer, with `confirmed_now` 0.
- `notify` sends Odoo's own confirmation mail (as `shop.confirm` does) only when this call confirmed the order. An order the cron confirmed has had its mail from Odoo: Odoo 16 and 18.0 confirm a paid order in post-processing with `send_email` in the context, and `action_confirm` then sends the confirmation mail itself when the site has a confirmation template (source reading; not probed live here). The answer has no `notified` then.
- It never refunds, voids or cancels. The answer's `cancelled` is always 0. Its plan has one change, bucket `confirm`, and no `before` image: the state is read at the apply, so a cron that confirms between the plan and the apply is not a stale plan. The confirm is not undone by a revert.

Which to call: `shop.confirm` with `paid` is for a visitor still on the page, signed in as themselves (or holding the guest's token as the visitor login), when the page itself takes the payment answer. `shop.confirm_paid` is for the site's server acting on the provider's word, with no visitor present, where Odoo's cron may have been first.

## shop.abandoned

Cancel the quotations of the website that nobody has touched or paid for in a while (1.10.0, `docs/specs/shop-62.md`). The site's scheduler runs it; the pack never runs a job of its own. Parameters: `website` (integer; default the first), `days` (integer, at least 1, default 30), `limit` (integer, 1 to 1000, default 200).

It runs as the service credential alone, for no person (`service_only`, reason `abandoned-basket`; `service_only_allow` must name it, checked again at the apply, the revert and the resume).

- **Which orders.** The website's `sale.order` rows in state `draft` or `sent` whose `write_date` is older than `days` days (read against the clock of the machine that runs the pack, in UTC), oldest first, at most `limit`. An order **carries a payment**, and is left out, when it has a `payment.transaction` in state `pending`, `authorized` or `done`, or a `draft` one that already holds the provider's reference (what `pay.settle` leaves when the answer to its write was lost and the retry has yet to finish it: `pay.record` writes the reference on the draft). A `draft` transaction with no reference (a checkout started and left), a cancelled one and one in error do not count. When some of the oldest orders carry a payment the pack reads on until it has `limit` orders or none are left.
- **Plan.** One `custom` change for each order, bucket `cancel`: the order, its name, the partner's display name, the total and the last change are in the line and in the change's `vals` (`order`, `name`, `partner`, `amount_total`, `write_date`). No order is a hold. With none, the plan has a note and no change.
- **Apply.** Odoo's own `action_cancel` for each, with the context that stops Odoo asking for confirmation (as `shop.confirm` does), then the state is read back. Never an `unlink`: the login holds Sales User, which Odoo does not allow to delete a quotation. An order that changed between the plan and the apply is **skipped** with a note and not cancelled: its `write_date` moved, its state left `draft` or `sent`, or it gained a payment. A skipped order's entry in the result reads `cancelled` 0 and `skipped` with the reason; the others read `cancelled` 1, `state` and `was` (`draft` or `sent`).
- **Revert.** Odoo's own `action_draft` on each order the apply cancelled (a quotation that was `sent` is a `draft` again: Odoo does not give back the state). A skipped order has nothing to undo, and the revert's plan says so.
- **Plan line.** `cancel the quotation S00042 (order 42, Alice Example, 12.50 GBP, last changed 2026-10-01 09:00:00); a quotation is cancelled, never deleted`.

## shop.guest_match

Move a guest's order to the existing customer who holds the same email address (1.10.0, `docs/specs/shop-62.md`). The site calls it **only after it has confirmed the guest's email address itself** (a code mailed to it, say): OOM takes that on the site's word and does not check it. Parameters: `order` (integer, required), `access_token` (required: the token `shop.guest_basket` gave, compared in constant time with the order's own; a wrong token, an order that is not there and an order with no token are one answer, `refused/not-yours`; an empty one is `usage`), `website`.

It runs as the service credential alone, for no person (`service_only`, reason `guest-email-confirmed`; `service_only_allow` must name it), as for `shop.abandoned`.

- **The customer.** The active `res.partner` records other than the guest's own whose `email`, trimmed and compared without case, equals the guest partner's, each taken to its `commercial_partner_id`. Exactly one distinct commercial partner is a match; none is `none` and more than one is `ambiguous`, and in both nothing is written. (A **guest partner** is not a customer and is left out of the count: an active partner with `website_id` set, no parent and no `res.users` row, active or not, linked to it, which is the shape `shop.guest_basket` makes. So a returning guest whose earlier unmatched orders left guest partners with the same address is `matched` to the one real customer, and `none` when there is none. A partner made by `shop.signup` has a user and still counts, a customer staff made in Odoo has no website and still counts, and a matched guest partner, now a delivery address with a parent, counts as the customer it belongs to.) The match is read at the apply, as the plan's note said at the plan.
- **A match.** The order's `partner_id` and `partner_invoice_id` become the customer, and the customer follows the order (as a basket's customer does). The guest's partner becomes a delivery address of the customer (`parent_id` the customer, `type` `delivery`) and stays the order's `partner_shipping_id`, so the address the guest typed is kept and nothing is archived: the pack names it in the same write, because Odoo works the delivery address out again from the new partner otherwise. Odoo itself works the pricelist and the fiscal position out again from the new partner when the order is written; the pack decides neither.
- **Which orders.** A draft or sent quotation, or a confirmed (`sale`) order, of the website (a guest may have paid already); another state, or another website, is `refused/not-a-basket`. The order's partner must be a guest's: one that has a parent or holds a login belongs to an account holder and is `refused/not-a-guest` (a signed-in customer's basket is not matched, and a matched order, whose partner is the customer, is not matched again).
- **The answer** is the custom entry's `returned`: `outcome` (`matched`, `none` or `ambiguous`), `order`, and `partner` (the customer's id) when matched, with `previous` (the ids the order and the guest partner held, for the revert). It never holds the customer's name or email, nor does the plan, the journal or the result: a guest must not learn who holds an address.
- **Revert.** The order's partners and the guest partner's `parent_id` and `type` as they were. A match that wrote nothing has nothing to undo.
- **Plan line.** `match the guest of order 42 to the one existing customer who holds the guest's email address, if there is exactly one (the guest's address stays the delivery address; nothing is archived)`; its note says what planning found (`matched`, `none`, `ambiguous`).

# Sign-up, the password and the guest's basket (shop 1.7.0; the website, the link's validity and an order mail, 1.8.0)

Three operations let a visitor who has no account sign up, set a password, and check out as a guest, and five operations take the guest's order by its access token.

## shop.signup

Make a portal customer through Odoo's own flow and have Odoo mail the link. Parameters: `name`, `email`, `return_url` (all required), `website`. The request runs as the visitor login: the visitor is portal and `share`, and the service login does the writing. For an address with no account the apply makes a `res.partner` (its own, no parent, the public pricelist, no fiscal position) and grants it portal access through Odoo's portal wizard (`portal.wizard`, `action_grant_access`), which makes the user whose login is the address and sends Odoo's own invitation. For an address that already has a portal account it asks the portal wizard to invite it again (`action_invite_again`), so Odoo mails its own invitation link, to set a password, and makes nothing; an internal user is sent nothing, and a failure of the mail (as with no outgoing mail server) is not allowed to tell a known address from a new one. The service login cannot run `res.users` `action_reset_password`: it writes the partner's `signup_token`, a field only Access Rights may write (`MAPPER-SPEC` section 9), so the wizard, which writes it as Odoo, is the way. The partner is made with `website_id` set (the website the request names, else the first), so Odoo builds the mailed link from that website's `domain`, else `web.base.url`; a site no longer needs an `ir.default` of `res.partner.website_id` for it (1.8.0, spec shop-60). The answer is one fixed line for both, `accepted` true with the same words, the same plan lines and the same counts, so the request cannot tell a known address from a new one. The answer also carries `valid_hours`: how long the mailed link lives, the shorter of Odoo's `auth_signup.reset_password.validity.hours` and `auth_signup.signup.validity.hours`, the same for a new and a known address. The pack reads them as the service login through `ir.config_parameter` `get_param`; that login holds no Settings rights, so Odoo refuses the read (shop16 and shop18) and the series' defaults are taken, 4 and 144 hours, so `valid_hours` is 4. A site that has changed either setting is therefore not reflected unless the service login is allowed to read them. At most one mail goes to an address in 10 minutes; the bound is kept in the pack's cache directory (where the pack keeps per-person state), never in Odoo, and a request inside it gets the same answer and sends nothing.

The public pricelist is the one Odoo gives the public user's partner (login `public`: Odoo's own `onchange` of a new order for that partner answers it), not the website's `pricelist_id`, which on Odoo 18.0 is the site's consumer list (shop18: public is "Default", the website's is "Consumer (GBP)"; on shop16 both are "Public Pricelist"). `shop.signup` and `shop.guest_basket` make their partner with it, and a request is the visitor login when it is a portal user whose own pricelist is that one.

Refusals: `usage` for a name that is empty, longer than 128 characters or holds control characters or `<` `>`, and for an email that is not one address (at most 254 characters); `refused/return-url` for a `return_url` whose host is not the website's own domain (the config's base URL for a site with no domain, as on the lab instances).

What the instance needs for the mail. Odoo sends from an outgoing mail server, as the sender its template names: the service login's address. An instance with no mail server, or a service login whose partner has no email, leaves the mail in Odoo's own queue in the `exception` state and the visitor gets none (the pack's answer is the same either way, by design). The lab instances have neither; the live test adds an `ir.mail_server` named `oom-test-<stamp>` and an address on the service login's partner for its run and puts both back.

The mailed link and `return_url`. Odoo builds the link in the mail template from the partner's `signup_url`, which is `/web/signup` (an invitation) or `/web/reset_password` (a reset) on Odoo's own host with a token. `res.partner._get_signup_url_for_action` adds a `redirect` only when it is given a `url` argument, and the stock templates give none. So the link opens Odoo's page, not the shop's, and the pack does not carry `return_url` into the mail: it validates it and keeps it out of the plan's effect. To make the link open the shop page the mail template (or a small Odoo module that passes a `url` to the signup URL) must change. The pack does not change a template.

## shop.password

Set the password from a mailed token. It is `immediate`, in the way of `core.credential`: parameters `token`; the `password` is a secret of the request (`secret_names`), read from it, and is in no plan, journal, run folder, note or report. It takes the token the way Odoo's own page does: it reads `/web/reset_password?token=...` for the form, submits it with the password (`Odoo::Ops::Pack->take_reset`) and proves the result by signing in with the new password. The report is `ok` and `verified`. A token that is expired, used or not a token is `refused/token-invalid` and the message is the one line `the link is not valid or has expired`; a password Odoo's own form refuses is `refused/password-refused` with Odoo's words.

## shop.guest_basket

A basket for a visitor who has no account. Parameters: `lines` (rows of `variant` and `quantity`, as `shop.basket_from`), `email`, `phone`, `name`, `street`, `street2`, `city`, `zip`, `country`, `access_token`, `website`. Since 1.11.0 only `lines` is required, and at least one of `email` and `phone` (`usage` otherwise): a guest can ask for a quotation from an email address or a phone number alone and give the address later (`shop.guest_address`). The partner is made with what is given; a missing `name` is the email, else the phone (Odoo has no partner without one). A new `res.partner` is made for each guest order, carrying the website as a sign-up's partner does (so one guest's address never reaches another's) and the quotation is priced as `shop.basket_from` prices it for the visitor. The answer is the custom entry of the result: `order`, `name`, `partner` and `access_token`. The token OOM makes is in that entry only: it is never in the plan, the journal, a note or the report, and the answer is returned to the caller and kept out of `result.json` (the secret rule of the runner: an entry's `secret` keys). A repeat of the same request (the same idempotency key) makes the same order and answers no token. A revert cancels the quotation and archives its partner.

**The caller's own token.** `access_token` is optional: at least 32 and at most 128 characters of `A-Za-z0-9_-` (`usage` otherwise). With it the quotation carries that token, so a page can hold the token before it asks and recover from a lost answer. The two ways a repeat is recognised are both honoured and do not depend on each other: an idempotency key replays the stored result of that run (the same order, no token, as before); a token alone is checked in Odoo when the plan is made. A repeat with the same token finds the quotation that already carries it, provided it is this guest's (an order of the website whose partner is a guest's, with the same email address, compared without case, or, when no email is given, the same phone number), and answers it with `existing` 1, `order`, `name` and `partner` and no token; the plan has one change in the bucket `existing`, nothing is made, and a revert of it undoes nothing. A token that is on any other order (another guest's, a customer's, another website's) is `refused/token-in-use`, in words that name no order. The first call answers the token as before. A token the caller chose is the caller's own value, and Odoo must be given it, so it is in the plan and the journal of the run that made the quotation; a token OOM makes is in no file. The plan is the service's own run folder, not the answer.

## shop.guest_address

The guest's name and address, once they are given (1.11.0). Parameters: `order` and `access_token` (the token rule below: a request as the visitor login, a constant-time compare, `refused/not-yours` otherwise), `website`, and the fields to set: `name`, `street`, `street2`, `city`, `zip`, `country` (the ISO code), `phone`, `email`. At least one is required and none may be empty (`usage`); a field left out is left as it is. They are written on the order's own partner, which must be a guest's (no parent, no login: `refused/not-a-guest` otherwise, so the customer's partner that `shop.guest_match` leaves on the order is never written), and only while the order is a draft quotation (`refused/not-a-basket`). Odoo then works the order out again: the order is written with its own partner as invoice and delivery address, which makes Odoo recompute the fiscal position and the pricelist as a changed address does, and the answer carries the `fiscal_position`, `pricelist` and totals Odoo now holds (the pack decides none of them). Revert: the fields as they were. Bucket `set`.

## The access token on the basket operations

`shop.basket`, `shop.line`, `shop.delivery_methods`, `shop.delivery`, `shop.confirm` take an optional `access_token` (and `shop.guest_address` requires it) (and `shop.basket` an `order`, which must come with it). With it, and only for a request as the visitor login, the order must be a draft quotation of the website that carries the token (a constant-time compare); it then stands in for the customer's own order for that call. A wrong token, the token of another order, an order that is not there and a request that is not the visitor login are all `refused/not-yours`, in the words of an order that is not the customer's. A token with no order, or an empty token, is `usage`. `shop.address` and `shop.addresses` are for account holders only and take none. The token is taken out of every plan's params (`Common->plan_args`).

`shop.confirm` also takes `invite` (off by default). With it, an order whose partner's email has no account is invited through Odoo's own invitation (the portal wizard); the answer's `invited` is 1, or 0 for an address that has an account. Without it nothing is made.

`shop.confirm` also takes `notify` (boolean, off by default; 1.8.0). With it and the outcome `confirmed`, Odoo's own order confirmation mail is sent to the order's partner, a guest or a customer: the template Odoo picks for a confirmed order (`action_quotation_send`'s `default_template_id`: the site's default confirmation template, else `sale.mail_template_sale_confirmation`) posted on the order with Odoo's notification layout and `force_send`, as Odoo's own `_send_order_notification_mail` does (that method is private and cannot be called remotely, so the series' public call is used: `message_post_with_template` on 16; on 18.0 `message_post_with_source` takes a record, which a remote call cannot give, so `mail.template` `send_mail` with the same layout and `force_send`). The answer then has `notified` (1, or 0 when Odoo has no template or refuses the mail: the order stays confirmed). A short order sends nothing and has no `notified`; without `notify` nothing changes. The mail needs an outgoing mail server and a sender, as the sign-up's does.

`pay.payable` and `pay.settle` take a guest's order unchanged: both find the order by its name and prove the same `access_token` in constant time, with no regard for who the order's partner is (checked live on shop16 and shop18 in `docs/TEST-RESULTS.md`).

# Refusals

```text
refused/not-applicable          the server is not Odoo 16, or lacks a module the pack stands on (names it)
refused/no-service-credential   the config names no act_as_conf or act_as (OOM, before any call)
refused/no-person               no person: the credential is not accepted, or the request runs as the service login
refused/not-yours               the order or address named is not the customer's, or is not there (names the model and id only)
refused/return-url              the return_url's host is not the website's own (shop.signup)
refused/token-invalid           the reset token is expired, used or not one (shop.password)
refused/password-refused        Odoo's own form refused the password (shop.password)
refused/not-a-basket            the order named is not a draft quotation (shop.guest_match, shop.confirm_paid: not a draft, sent or confirmed order of the website)
refused/not-permitted           a service_only operation the config's service_only_allow does not name (shop.abandoned, shop.guest_match, shop.confirm_paid, pay.link)
refused/token-in-use            the access token the caller chose is on another order (shop.guest_basket)
refused/not-a-guest             the partner of the order is not a guest's: it has a parent or holds a login (shop.guest_match, shop.guest_address)
refused/no-basket               the customer has no basket to set an address or a delivery method on
refused/no-website, no-warehouse   the website, or its warehouse, is not there
refused/no-longer-available     archived, not for sale or not published (shop.line)
refused/out-of-stock            stocked, none free, out-of-stock orders off (shop.line)
refused/insufficient-stock      more than is free (shop.line)
refused/quantity                not a multiple of the unit's rounding (shop.line)
refused/carrier-unavailable     a delivery method Odoo does not offer for the basket (shop.delivery)
usage                           a parameter is missing, mistyped or unknown; a person is never a parameter
```

A held row of `shop.basket_from` carries the same four product codes as its reason.

# What the site does

At sign-in: `shop.basket_from` with the browser's rows, read the plan's holds (named rows with reasons, for the page to tell the customer) and apply the rest. The page then draws `shop.basket` and, as the customer changes it, `shop.line` (a plan, then its apply; each is a quick request through `oomd`, see `docs/TEST-RESULTS.md`). An emptied basket is cancelled by the caller with `sale.cancel`, and a basket nobody has touched or paid for in a while by `shop.abandoned`, which the site's scheduler runs on the days it chooses (the pack deletes nothing). A category filter is `shop.categories` (with `counts` for the numbers), whose `id` is `shop.catalogue`'s `category`. Checkout: `shop.addresses` lists the customer's own addresses and the ones Odoo would choose, `shop.address` sets or adds one, then `shop.delivery_methods` and `shop.delivery`; the site authorises the card, then `shop.confirm` for the basket's `order`: `confirmed` means capture, `short` means void and tell the customer (a site that takes the payment first calls it with `paid`: `oversold` then means the order stays confirmed and staff have an activity to deal with, and nothing is refunded by the pack), a failed apply means neither and the office is told. A guest who proves their email address to the site is moved to the customer who holds it with `shop.guest_match`. A site that takes the payment first and acts on the provider's word, with no visitor present, calls `shop.confirm_paid` (the order's name and token), which is safe after Odoo's cron has confirmed the order. A quote before any basket is `shop.price_lines`; the guest's quotation can begin from an email or a phone (`shop.guest_basket`, with a token the site chose) and take its address later (`shop.guest_address`); the basket's `version` is the one `pay.payable` gives, to compare before paying. Availability on a product page is `shop.availability` or the bands of `shop.product`, asked again each time. A product the customer reorders that is no longer available is `no-longer-available` in `shop.product`, with its alternatives, and `refused/no-longer-available` in `shop.line`.
