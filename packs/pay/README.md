# The pay pack

`pay` carries the facts a card payment taken outside Odoo needs from Odoo 18.0 community: whether an order can be paid and for how much (`pay.payable`), and what a site may select its postings from (`pay.choices`). It decides no posting. OOM is a transport and interface layer: a journal, a payment method line or an account is never held, defaulted or guessed here, and an operation that needs one takes it in the call and refuses (`usage`) the call that lacks it. Nothing is defaulted.

It is for the sites agent (specs: `docs/specs/pay-48.md`, `docs/specs/pay-51.md`). Each operation lists its parameters, what its report holds (with portable types) and what it refuses.

```text
packs/pay/
  pack.yaml        name pay, version 1.4.0, series [18]
  lib/Odoo/Pack/Pay/*.pm
  t/               10-pay.t, 11-pay-settle.t, 12-pay-token.t and 13-pay-link.t (offline, on an Odoo 18.0 shaped fake that makes the transaction as Odoo does), 20-pay-live.t (shop18 and, for pay.settle, lab18), 21-pay-settle-live.t, 22-pay-token-live.t and 23-pay-link-live.t
```

The pack is for Odoo 18.0. A server that is not Odoo 18, or whose `payment`, `sale`, `account_payment` or `website_sale` models are missing, is refused `refused/not-applicable` by every operation, naming the series or the module. 16, 17 and 19 are not probed (the owner's ruling of 30/11/2026).

# What the pack does

`pay.payable` says whether an order can be paid and for how much; `pay.choices` lists what a site selects its postings from; `pay.record` records the payment Stripe took as Odoo's own transaction, which Odoo's cron then posts; `pay.settle` does the same when the provider confirmed it and no customer is signed in. Odoo gets one right the shop login does not have by default (read on `payment.provider`), which the operator gives ("What the operator makes in Odoo").

# Who each call runs as

`pay.payable` and `pay.record` declare `acts_for` as the shop pack does (`packs/shop/README.md`, "Who each call runs as"): the request carries the credential of the signed-in customer, Odoo says who that is, and the reads go through the service login (`act_as_conf`). A request that runs as the service login itself is `refused/no-person`; a configuration without a service credential is `refused/no-service-credential`. The audit names the person (`login`, `uid`) and the service login (`via`). No parameter names a person.

`pay.choices` acts for no one: it runs as the login of the configuration, for a site's settings screen.

`pay.link` (1.3.0) acts for no person either. Since 1.4.0 it is on the framework's `service_only` path as `pay.settle` is: the service credential alone (`act_as` through `oomd`, `act_as_conf` in process), `person: none` and the reason `staff-pay-link` in every audit line, and the request's own credential, a portal login's included, accepted and not used. Unlike `pay.settle` it is not allowed by default: the config's `service_only_allow` must name `pay.link`, else it is `refused/not-permitted`, at the run and again at the apply, the revert and the resume. Before 1.4.0 it checked the calling login's `share` flag and refused a portal login with `refused/service-only`; that refusal is gone, and a caller that ran `pay.link` with the service login's own credential now needs `act_as` (or `act_as_conf`) and `service_only_allow`.

`pay.settle` acts for no person either, and is not the same as `pay.choices`: it runs as the **service credential alone** (`act_as_conf` in-process, `act_as` through `oomd`), with `person: none` in the audit. It declares `service_only`, not `acts_for`, so it never asks for a person: a call made with a person's session is accepted and the person is not used. Every call to Odoo goes through the service login. Without a service credential it is `refused/no-service-credential`. It is available wherever a service credential is configured; no other setting enables it. A config may turn it off, `pay_settle = off` (default `on`), for an instance that wants no person-less payment write: the operation is then `refused/not-permitted`, naming the key, at plan and again at apply.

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
- `access_token` (text): **a secret.** On the basket path only (no `order` given), when the order is payable and holds a token: the found order's portal token. The caller that asked for the basket is the customer's own session, so the token goes only to the basket's owner; the site keeps it server-side (never in a page, a script, a URL a visitor sees or a browser store) and gives it to `pay.settle` with the payment. It is absent when `order` and `access_token` were given (the caller holds it), on every refusal (`not-found` included), and for an order that holds none. This read makes no token: the shop pack gives a basket its token when it makes the basket (`shop.basket_from`, `shop.line`), so a basket made by an older version of the pack has none, answers without the field, and its payment stays recorded by hand. boom keeps the field out of its own records: it is declared a `secret_fields` of the operation, so `report.json`, the audit log and every other file a run writes hold none of it, and only the answer to the caller carries it (OPS.md, "Secret report fields").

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

`version` (1.4.0: the definition is `Odoo::Ops::OrderVersion`, which the shop pack's `shop.basket` calls too, so the two answer the same value for one order) is `v1:` and the hex SHA-256 of a canonical JSON document (keys sorted, UTF-8) of what the customer is asked to pay for, which the caller compares for equality only and never opens. The order's `write_date` cannot stand for it: a line written on its own does not move the order's (`docs/MAPPER-SPEC.md` section 9).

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

# Writes

## pay.record

Record a card payment the provider (Stripe's hosted Checkout) took outside Odoo, as Odoo's own `payment.transaction`. Odoo does the posting; this operation does two public ORM calls through the service login and nothing else: it creates the transaction in state `draft` (the provider, the amount, the order's currency and partner, the order in `sale_order_ids`, `provider_reference` the PaymentIntent id, `operation` `online_redirect`, the provider's card payment method, and Odoo's own reference, which for a sale order is the order's name) and writes its `state` `done`. It never calls Odoo's cron or a private method. Odoo's post-processing cron (`payment.cron_post_process_payment_tx`, every ten minutes) then makes and posts the payment on the provider's journal, confirms the order and sets `is_post_processed`.

It is planned and applied like any OOM write, by the person who planned it and no one else (`acts_for`, as `pay.payable`). Parameters, all required:

```text
provider              text      stripe (the only provider)
provider_id           integer   the Odoo payment.provider id, from the site's config (pay.choices lists them)
order                 text      the quotation's name, S00042
version               text      the version pay.payable gave
amount                decimal   text such as 14.40, in currency; above 0
currency              text      the ISO code, GBP
payment_intent        text      Stripe's PaymentIntent id, pi_...: the transaction's provider_reference
charge, checkout_session, balance_transaction   text   Stripe's ids
fee, net              decimal   text, in fee_currency; 0 or more
fee_currency          text      the ISO code
paid_at               text      ISO 8601 in UTC, 2026-11-30T09:05:00Z
livemode              json      a JSON boolean, true or false
postings              json      { "journal_id": N, "payment_method_line_id": N }, both required
```

Any other form is refused `usage`, naming the field (`postings.journal_id` for a posting). **Postings come from the caller and nothing is defaulted:** a call without `postings`, or with one key, is `usage`; a key Odoo cannot honour is `usage`.

The rules run in this order, so a retry after a success is `recorded`, never `already-paid`:

1. **Idempotent on (provider, PaymentIntent).** A transaction that holds the PaymentIntent for that provider answers `recorded` with its ids and changes nothing. If its amount, currency or order differs from the call's it is `refused/conflict`, naming the field (`amount`, `currency` or `order`).
2. The provider is readable: otherwise `refused/not-permitted` (below). A provider id that is not there, or is not Stripe, is `refused/no-provider`.
3. **Version.** Recomputed from Odoo; a difference is `refused/changed`, whose message gives the new version.
4. **Amount and currency** must equal the order's total and currency, else `refused/amount-mismatch` (an order with a total of 0 has no amount to record).
5. **Payable.** The `pay.payable` reasons: `refused/cancelled`, `refused/already-paid` (another transaction is done or authorized), `refused/not-a-quotation`, `refused/expired`, `refused/nothing-to-pay`.
6. **Postings.** `refused/provider-disabled` when the provider's state is disabled. The caller's `journal_id` and `payment_method_line_id` are checked against the provider's own journal and its one inbound method line, read from Odoo; a difference is `refused/postings-mismatch`, naming both values (`journal_id: given 7, the provider's journal is 6`). OOM never overrides Odoo's posting. A provider with no card payment method is `refused/no-payment-method`.

The plan is the one change: bucket `record` (bucket `recorded` when the PaymentIntent is already held), a `custom` change that says it cannot be undone by OOM (a posted payment is reversed in Odoo by Refund). The rules 1 to 6 run at plan time and again at apply, so a quotation that changed between the two is `refused/changed` at apply.

The answer is the custom entry of the result (`custom[0].returned`):

- `outcome` (`recorded`), `created` (1 when this call made the transaction, 0 for a retry).
- `transaction` (integer), `reference` (text), `state` (text, `done`), `provider_reference` (text).
- `post_processed` (boolean): Odoo's `is_post_processed`. Until the cron has run it is 0, the order is still a draft and `payment` is null. A later call with the same PaymentIntent answers `recorded` with the current value, so a caller polls by retrying.
- `payment` (integer or null), `payment_state` (text), `journal` (the payment's journal id), `order` (name) and `order_state` (text).
- The result's `custom[0].created` names what Odoo made: `payment.transaction N (reference, done)`. Stripe's other ids (charge, session, balance transaction, fee, net, paid_at, livemode) are one note in the transaction's `state_message` ("Message" in Odoo): the transaction has no chatter on 18.0 (`payment.transaction` is not a `mail.thread`).

## pay.settle

A payment the provider confirmed (Stripe's signed event) with no customer signed in: a scheduled hand-off records it. The owner's ruling of 01/12/2026: it runs as the service user, it is a real-time financial transaction that must happen, and it is not off by default. It is `pay.record` for no person, kept a separate operation so that the audit and the operator always see that a payment was recorded with no person (spec: `docs/specs/pay-51.md`).

Parameters: exactly `pay.record`'s, and one more, required:

```text
access_token   text   the order's customer access token: the one pay.payable took for this order
```

**What binds the call to the order.** The access token is the customer's authority over one order, the same proof Odoo's portal uses. An order that is not there, an order that holds no token and a token that does not match are `refused/not-found`, and say nothing about which: one message and one set of fields, the same as `pay.payable`'s. The token is compared in constant time (`Odoo::Util::const_eq`) when the plan is made. It is never logged, journalled or put in a plan, a note, an audit line or an answer: the plan's parameters hold every parameter but this one. An empty token is `usage`.

**The rules** are `pay.record`'s rules 1 to 6, in the same order, with the same refusal codes and the same answer; the token check comes straight after rule 1:

1. **Idempotent on (provider, PaymentIntent)**: a transaction that holds it answers `recorded`, whatever the token, the version or the order's state now (so a retry of a recorded payment is `recorded` even if the token has since been regenerated), or `refused/conflict` for another amount, currency or order.
2. The token: `refused/not-found` (above). A first record always needs the order's current token.
3. The provider (`refused/not-permitted`, `refused/no-provider`), the version (`refused/changed`), the amount and currency (`refused/amount-mismatch`), the payable reasons (`refused/cancelled`, `already-paid`, `not-a-quotation`, `expired`, `nothing-to-pay`) and the postings (`refused/provider-disabled`, `postings-mismatch`, `no-payment-method`), as `pay.record`.

The plan is the one change, bucket `record` (bucket `recorded` when the PaymentIntent is already held), handled by `pay.settle`. The rules run at plan time and again at apply. The token is proved at plan time only: it is in no plan, so the apply reads the order again by its name and every other rule again, and a token regenerated between plan and apply is not seen.

**The audit.** Every line names the service login (`login`, `via`, `uid`), says `person: none` and the reason `provider-confirmed`, and carries no `acts_for`; the audit's `actor` is the caller's, as for any run. The transaction's `state_message` note says `recorded without a customer session (pay.settle)` beside the provider's ids. The run is kept in the run registry like any write. The plan's `acts_for` is `{ person: none, reason: provider-confirmed, login, uid, via }`.

**Robust.** A transient failure (a transport failure, a timeout where Odoo may have acted) is reported by the apply, not hidden: the result is not ok and, for a write whose answer never came, lists the change as unknown, so the caller retries the same call. The retry is safe: the idempotency rule finds the transaction. If the earlier attempt made the transaction (state `draft`) and its write to `done` was lost, the retry plans the one write that finishes it (`finish the transaction ...`, bucket `record`) and answers `recorded` with `created` 0; it never makes a second transaction. Odoo's cron then posts it, as for `pay.record`.

The answer is `pay.record`'s, the custom entry of the result (`custom[0].returned`): `outcome` (`recorded`), `created`, `transaction`, `reference`, `state`, `provider_reference`, `post_processed`, `payment`, `payment_state`, `journal`, `order`, `order_state`.

## pay.link

The address of the site's pay page for an order, with the order's access token, so that staff tooling or the site's operator page can send a customer to pay (1.3.0, `docs/specs/shop-62.md`, SM1480 decision 5). Parameters: `order` (the quotation's name, required, as `pay.payable` takes it), `path` (the site's pay page path, required: it starts with `/` and holds no query, fragment, space or control character, at most 512 characters; else `usage`), `website` (integer; default the first by sequence, as elsewhere in the pack).

It is planned and applied like any write, because an order with no `access_token` is given one at the apply. The answer is the custom entry of the result (`custom[0].returned`, with the two secrets): `order` (the name), `url` and `access_token`.

- **The url** is `https://<the website's domain><path>?order=<name>&access_token=<token>`, the name and the token URL-encoded (UTF-8; letters, digits and `-._~` are kept, every other byte is `%XX`), the path as given. Odoo holds a website's `domain` as a host, or as a host with a scheme and a slash (`https://shop.example/`); the host is what is used, with `https://`. A website with no `domain` is `refused/no-domain`, naming it.
- **The order must be payable as `pay.payable` decides it**: the same facts, in the same order, and the refusal is that word (`refused/cancelled`, `already-paid`, `not-a-quotation`, `expired`, `nothing-to-pay`); an order that is not there is `refused/not-found`. It is checked again at the apply.
- **The token.** An order that holds none is given one, made as the shop pack makes a basket's: a random version 4 UUID from `/dev/urandom`, the form Odoo's `_portal_ensure_token` makes, written with the order's own `write` and read back. It is made at the apply, so it is in no plan, journal or note. An order that holds one keeps it: the link uses it and nothing is written.
- **Secrets.** `url` and `access_token` are the operation's `secret_fields` (`docs/OPS.md`, "Secret report fields"): the caller's answer carries them, and the result's custom entry lists them as `secret`, so `result.json`, the journal, the plan, the audit log and every other file a run writes hold neither. The link is for the customer it is sent to: the caller keeps it server-side until then.
- **Plan line.** `make the pay link for S00042 at shop.example/pay`, and when the order holds no token `; the order has no access token, one is made when this is applied`. Bucket `link`. There is no revert: a token that was made stays on the order, which Odoo does not mind.

# What the operator makes in Odoo

OOM holds no configuration and never makes any of this at call time. On a site's Odoo 18.0 the operator makes, once:

1. **A group of its own with one read-only access row on `payment.provider`.** Odoo gives that model to Settings (`base.group_system`) alone, and creating a payment transaction reads the provider. In Settings, Technical, make a group named `OOM: read payment providers`; then an access row (Technical, Security, Access Rights) named for it, model `payment.provider`, that group, Read ticked and Write, Create and Delete not. Add the service login to the group. The login's other groups stay Sales User (`sales_team.group_sale_salesman_all_leads`), Contact Creation and Billing (`account.group_account_invoice`).
2. **The Stripe provider**, in test or enabled state (not disabled), with its keys, and its **journal** (a bank journal). Odoo makes the inbound payment method line that names the provider when the journal is set.
3. **Odoo's post-processing cron** active: "Payment: Post-process transactions". Odoo switches it on itself while some provider is not disabled; the operator checks it.

Then `pay.choices` lists the providers, journals and method lines, and the site's config holds the provider's id and, for `postings`, the provider's journal id and its inbound method line id. On OOM's own shop18 `scripts/shop-seed.pl --name shop18 --keys-dir tmp/shop18-secrets` makes all of this as Odoo's administrator through the ORM (placeholder keys marked as such, never a real key); it is idempotent.

`refused/not-permitted` is what `pay.record` answers when the login cannot read the provider. Its message names the right (`payment.provider`), and its fix says what to make.

# Refund

Odoo's Refund is offered on the payment that the cron makes from OOM's transaction (the payment holds the transaction; its `amount_available_for_refund` is the whole amount while the provider and the card method support refunds), and Odoo's refund wizard reads `support_refund` `partial`. Sending the refund is a request to Stripe: Odoo then makes the refund transaction, whose `source_transaction_id` is OOM's, and asks Stripe to refund the transaction's `provider_reference` as the `payment_intent`. That needs a real Stripe key and is the operator's act in Odoo; nothing in this pack and none of its tests sends it. So far the refund transaction's `source_transaction_id` is proved from Odoo 18.0's source only (`payment_transaction.py`, MAPPER-SPEC section 9). The live proof is to run on the explore platform, which is not live, with Stripe sandbox keys: a PaymentIntent confirmed with a test card, recorded by `pay.record`, posted by the cron, then refunded from Odoo. No Stripe key is kept on the development host.

# Refusals

```text
refused/not-applicable   the server is not Odoo 18, or lacks a model the pack stands on (names it)
refused/no-service-credential   the config names no act_as_conf or act_as (pay.payable, pay.record, pay.settle)
refused/no-person        no person: the credential is not accepted, or the request runs as the service login (pay.payable, pay.record; pay.settle asks for no person)
refused/not-found        a named order that is not there or whose token does not match (pay.payable, pay.settle); an order that is not there (pay.record, pay.link)
refused/not-permitted    the login cannot read payment.provider (pay.record, pay.settle); pay_settle is off (pay.settle)
refused/no-provider, refused/provider-disabled, refused/no-payment-method   the provider id is not a Stripe provider of this Odoo, is disabled, or has no card method (pay.record, pay.settle)
refused/conflict         the PaymentIntent is held for another amount, currency or order (pay.record, pay.settle)
refused/changed         the quotation's version is not the one given (pay.record, pay.settle)
refused/amount-mismatch  the amount or currency is not the order's (pay.record, pay.settle)
refused/cancelled, refused/already-paid, refused/not-a-quotation, refused/expired, refused/nothing-to-pay   the order cannot be paid (pay.record, pay.settle, pay.link)
refused/postings-mismatch   the postings are not the provider's own (pay.record, pay.settle)
refused/no-website       the website is not there (pay.payable, a basket; pay.link)
refused/no-domain        the website has no domain to put the link on (pay.link)
refused/not-permitted     pay.link when the config's service_only_allow does not name it (and pay.settle with pay_settle = off)
usage                    a parameter is missing, mistyped, empty or unknown (an empty access_token included); a person, a journal or a posting is never a parameter
```

# What the pack asks of Odoo

```text
sale.order            read, search_read
sale.order.line       search_read
payment.transaction   search_read, read; create and write (pay.record)
res.currency          read
website               search_read (pay.payable's basket; pay.link: name and domain)
sale.order            write (pay.link: the access token of an order that holds none)
payment.provider      read (pay.record)
payment.method, account.payment   read (pay.record)
account.journal, account.payment.method.line   search_read (pay.choices)
payment.provider      search_read (pay.choices; an access refusal is reported, not raised: providers is null)
```

pay.record and pay.settle write the transaction (pay.settle: through the service login, with the same calls as pay.record); pay.link writes one field, the access token of an order that holds none. No call reaches a payment provider, and OOM never runs a cron.

# Tests

`./scripts/run-tests.sh --pack pay` runs `packs/pay/t/10-pay.t`, `11-pay-settle.t`, `12-pay-token.t` and `13-pay-link.t` (pay.settle: the service login alone and `person: none` in the audit, the token and its one answer, `pay.record`'s refusals, a retry, a timeout then a retry, `pay_settle = off`, the token in no file) against the fake. `20-pay-live.t` runs on shop18 (`ODOO_OOM_LIVE_PAY=1`, `ODOO_OOM_OPS_CONF`, `ODOO_OOM_PAY_DIR`; it is part of `scripts/release-proof.sh`): quotations made under a stamp and a made-up PaymentIntent id (`pi_MADEUP_...`), never a call to Stripe. With `ODOO_OOM_PAY_SETTLE_CONF` (the service config) it also runs `pay.settle` on lab18: a quotation made as the consumer with the shop pack, recorded by the service login alone, retried, and posted by Odoo's cron. The test harness, not OOM, runs Odoo's post-processing cron once as Odoo's administrator, in place of the ten minutes Odoo waits.
