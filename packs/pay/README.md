# The pay pack

`pay` carries the facts a card payment taken outside Odoo needs from Odoo 18.0 community: whether an order can be paid and for how much (`pay.payable`), and what a site may select its postings from (`pay.choices`). It decides no posting. OOM is a transport and interface layer: a journal, a payment method line or an account is never held, defaulted or guessed here, and an operation that needs one takes it in the call and refuses (`usage`) the call that lacks it. Nothing is defaulted.

It is for the sites agent (spec: `docs/specs/pay-48.md`). Each operation lists its parameters, what its report holds (with portable types) and what it refuses.

```text
packs/pay/
  pack.yaml        name pay, version 1.0.0, series [18]
  lib/Odoo/Pack/Pay/*.pm
  t/               10-pay.t (offline, on an Odoo 18.0 shaped fake), 20-pay-live.t (shop18)
```

A server that is not Odoo 18, or whose `payment`, `sale`, `account_payment` or `website_sale` models are missing, is refused `refused/not-applicable` by every operation, naming the series or the module. 16, 17 and 19 are not probed (the owner's ruling of 30/11/2026).

# What is built, and what is held

`pay.payable` and `pay.choices` are built and proved. **`pay.record` is not built.** The spec's first step (S-0) found that it cannot be done with the shop's service login and public methods, and says to stop and report. What was found, and the choices, are under "Why pay.record is held" below.

# Who each call runs as

`pay.payable` declares `acts_for` as the shop pack does (`packs/shop/README.md`, "Who each call runs as"): the request carries the credential of the signed-in customer, Odoo says who that is, and the reads go through the service login (`act_as_conf`). A request that runs as the service login itself is `refused/no-person`; a configuration without a service credential is `refused/no-service-credential`. The audit names the person (`login`, `uid`) and the service login (`via`). No parameter names a person.

`pay.choices` acts for no one: it runs as the login of the configuration, for a site's settings screen.

# Reads

Types are portable: `text`, `integer`, `decimal` (a text of digits, `14.40`), `boolean` (1 or 0), `list`, `map`; an empty text is the empty string and an absent id is null. Both answer `live` 1 and cache nothing.

## pay.payable

Whether an order can be paid now. Parameters:

- `order` (text): the quotation's name, `S00042`. Omit it for the signed-in customer's current basket.
- `access_token` (text): the portal token the customer holds. Required with `order`; refused (`usage`) without it.
- `website` (integer): the website a basket is of, default the first by sequence. A basket call only.

A basket is the person's newest draft quotation of the website for their own partner (the shop pack's rule).

Report:

- `payable` (boolean), and `refusal` (text) only when it is 0.
- `order` (text): the order's name, present whenever an order was found, so a basket call names the one it found.
- `state` (text), `validity_date` (text, `YYYY-MM-DD`, or empty), `transactions` (list of `{ id, state }`): the facts the refusal is read from.
- `amount` (decimal text, the order's `amount_total` to its currency's decimal places), `currency` (the ISO code), `partner_name` (the order's partner, for the Checkout description).
- `version` (text): the quotation's version, below.

`refusal`, first one that holds, each a fact read from Odoo:

```text
cancelled        the order's state is cancel
already-paid     a transaction of the order is in state done or authorized (a draft, pending, error or cancelled transaction is not a payment)
not-a-quotation  any state other than draft and sent (a paid order is already-paid first, so this is a done order with no payment)
expired          validity_date is before today (UTC)
nothing-to-pay   the total is zero
not-found        a basket call, and the customer has no basket (the report holds no order)
```

Errors:

- `refused/not-found`: a named order that is not there, an order that holds no token, and a wrong token are one answer, the same message and fields, so the token cannot be used to find which orders exist. The token is compared in constant time (`Odoo::Util::const_eq`). This is a refusal and not a `payable` 0 with a refusal: it differs from a "token wrong" kind of answer, which this pack does not give.
- `usage`: an `order` with no `access_token` or an empty one, an `access_token` with no `order`, an empty `order`.
- `refused/no-website`: the website named is not there, or the server has none.

The order of the reasons is fixed as above, so an order paid and then confirmed answers `already-paid`, never `not-a-quotation`, and a cancelled order answers `cancelled` even if it once had a payment.

## The version

`version` is `v1:` and the hex SHA-256 of a canonical JSON document (keys sorted, UTF-8) of what the customer is asked to pay for, which the caller compares for equality only and never opens. The order's `write_date` cannot stand for it: a line written on its own does not move the order's (`docs/MAPPER-SPEC.md` section 9).

```text
the order   currency (id), pricelist (id), fiscal_position (id), carrier (id, null where there is none), amount_untaxed, amount_tax, amount_total
its lines   sorted by id, each: product (id), quantity, uom (id), price_unit, discount, taxes (ids, sorted), subtotal, total, display_type (empty for a product line), delivery (1 or 0)
```

A number is written as Odoo returned it with no trailing zeros (`2.0` is `2`). Nothing else is in it: not the order's name, state, validity date, token, client reference, a line's name or sequence, the transactions, nor the order the line ids are read in. Changing this list changes every version, and so the `v1`.

## pay.choices

What a site may select its postings from: ids and names only. Nothing is chosen, ranked or defaulted, and OOM stores no choice: the site keeps its selection in its own config and gives it in each call that needs it. No parameters.

Report:

- `journals`: list of `{ id, name, type }`: the payment journals (`bank` and `cash`), in Odoo's order.
- `method_lines`: list of `{ id, name, journal_id, payment_provider_id }`: the inbound payment method lines of those journals. `payment_provider_id` is the provider's id or null (`account_payment`, `account.payment.method.line.payment_provider_id`); it is the id only, so it does not depend on reading the provider.
- `providers`: list of `{ id, name, code, state, journal_id }` when the login may read `payment.provider`. Otherwise it is null and `providers_reason` holds Odoo's refusal. On Odoo 18.0 only `base.group_system` has that right; Sales User and Billing do not, and OOM does not add it: an access row in Odoo is the owner's call. Until then `providers` is null and the site picks a method line, which names its provider by id.

A fault that is not an access refusal is raised, not reported as a missing right.

# Why pay.record is held

`pay.record` was to create a `payment.transaction` for the provider, bring it to done and read back the payment it made. On shop18 as the service login `svc.shop18@shop.example` (Sales User, Contact Creation, Billing), with `docs/MAPPER-SPEC.md` section 9 holding the evidence of each:

1. **Reading a provider (S-0.1): refused.** Creating a `payment.transaction` reads `payment.provider` (`provider.code`) for every row, and only `base.group_system` may. Live: `create` answered "You are not allowed to access 'Payment Provider' (payment.provider) records ... Administration/Settings". The transaction cannot be made by this login at all.
2. **Bringing it to done (S-0.2): no public path.** `_set_done` and `_post_process` are private. Writing `state` is allowed but does nothing else. Post-processing (the order confirmed, the payment made and posted, `is_post_processed` true) runs from the cron `payment.cron_post_process_payment_tx` (run by Odoo, active only while a provider is enabled; on shop18 it is inactive and Stripe is disabled), from the website's status route for a visitor's own session, or from `account.payment.action_post` for a payment made with a token (which first sends the provider a payment request).
3. **The postings a caller gives (S-0.3): not applicable by that path.** Odoo's payment takes the provider's own journal and the inbound method line of that journal that names the provider. A caller's journal and method line could be checked against the provider's but not applied, and the provider's `journal_id` is not readable by this login. On shop18 Stripe has no journal and no method line names it.
4. **Refund (S-0.4): proved in source only.** Odoo offers Refund on the `account.payment` that holds the transaction; the refund transaction points back by `source_transaction_id`; Stripe's refund sends the transaction's `provider_reference` as `payment_intent`; a disabled provider stops it before anything is sent. Not run: there is no transaction, and no Stripe test key.

Choices for the owner (none is taken here; OOM adds no right, group, sudo or private call):

- Give the login a read-only access row on `payment.provider` in Odoo. That makes the create work and still leaves the post-processing to Odoo's cron, which needs a provider enabled (in test mode, with keys) and a journal and method line configured on it: the payment would appear within ten minutes, on the provider's journal, and `pay.record` could check the caller's postings against that provider instead of applying them.
- Add a public method to an Odoo module (the owner's own addon) that post-processes a transaction under Odoo's rights, and let `pay.record` call it. That is Odoo code, not OOM's.
- Take the payment as an `account.payment` the caller's postings make directly (create and post, public methods the login may call). No `payment.transaction` is made, so Odoo's Refund (S-0.4) is not offered for it.

# Refusals

```text
refused/not-applicable   the server is not Odoo 18, or lacks a model the pack stands on (names it)
refused/no-service-credential   the config names no act_as_conf or act_as (pay.payable)
refused/no-person        no person: the credential is not accepted, or the request runs as the service login (pay.payable)
refused/not-found        a named order that is not there or whose token does not match (pay.payable)
refused/no-website       the website is not there (pay.payable, a basket)
usage                    a parameter is missing, mistyped, empty or unknown; a person, a journal or a posting is never a parameter
```

# What the pack asks of Odoo

```text
sale.order            read, search_read
sale.order.line       search_read
payment.transaction   search_read
res.currency          read
website               search_read
account.journal, account.payment.method.line   search_read (pay.choices)
payment.provider      search_read (pay.choices; an access refusal is reported, not raised)
```

Nothing is written. No call reaches a payment provider.

# Tests

`./scripts/run-tests.sh --pack pay` runs `packs/pay/t/10-pay.t` against the fake. `20-pay-live.t` runs on shop18 (`ODOO_OOM_LIVE_PAY=1`, `ODOO_OOM_OPS_CONF`, `ODOO_OOM_PAY_DIR`; it is part of `scripts/release-proof.sh`): quotations made under a stamp, never a call to Stripe.
