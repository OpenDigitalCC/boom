---
title: "pay-48: an order's payable amount, recording a provider payment, and the posting choices"
subtitle: "lazysite's shop takes card payments through Stripe-hosted Checkout; OOM carries the facts to and from Odoo 18.0 and decides no posting"
brand: plain
---

Read first: `docs/specs/README.md`, above all `docs/PURPOSE.md` (OOM exposes Odoo; the caller runs the workflow); `docs/specs/shop18-48.md` (shop18 and its service login, built first); `packs/shop/README.md`, "Who each call runs as"; `inbox/2026-10-17-lazysite-payments-needs-two-operations.md` (lazysite's request, with the owner's note of 30/11/2026); `docs/OPS.md`, "Acting for a person"; `lib/Odoo/Ops/Stock/Transfer.pm` (the `custom` change pattern).

# Rulings this spec follows (the owner, 30/11/2026)

- The shop's Odoo is 18.0 community, on our cluster. These operations are for 18.0; 16, 17 and 19 are not probed and are refused `not-applicable`.
- There is no hold on Stripe.
- **Postings are configuration, never OOM's.** The journal, the payment method line and any account come in each call, from the lazysite extension's config for the site, or are selected there from what Odoo has. OOM holds no default, no fallback and no config of its own: it is a transport and interface layer.
- One service login, with Sales User and Billing (`account.group_account_invoice`). No administrator, no `base.group_system`, no `sudo` added by OOM.

# The pack

`packs/pay/`, operations `pay.*`, version 1.0.0, `series: [18]`, with the shape of `packs/shop/` (pack.yaml, lib, t, README). Every operation declares `acts_for` like the shop pack, except `pay.choices`, which runs as the service login alone, for a site's settings screen.

# S-0: facts first, on shop18

Before building `pay.record`, establish these on shop18 as the service login, from Odoo 18.0's source and live calls. Write them up as rows in `docs/MAPPER-SPEC.md` section 9, each with its evidence grade, and report them:

1. **Reading a provider.** `payment.provider` is readable by `base.group_system` only (OCB 18.0, `payment/security/ir.model.access.csv`). Does creating and reading a `payment.transaction` for a provider work for a Billing login that cannot read the provider? The exact answer: works, or the refusal Odoo gives.
2. **Bringing a transaction to done.** `_set_done` and `_post_process` are private, so RPC cannot call them. Which public path does 18.0 have for a transaction whose payment happened outside Odoo? Candidates to check, not assume: writing `state` plus Odoo's post-processing cron (`payment.cron_post_process_payment_tx`), and whatever else the source offers. For each path: what it posts (`_create_payment` takes the provider's journal and payment method line), whether the sale order is confirmed, and whether `is_post_processed` ends true.
3. **The postings a caller gives.** Can the journal and payment method line passed in be honoured by that path, without OOM copying Odoo's posting logic? For example: is the provider's own journal the one the site selected, checked rather than overridden? Say exactly what Odoo does.
4. **Refund.** Odoo's Stripe refund (`payment_stripe`, `_send_refund_request`, OCB 18.0) sends Stripe the transaction's `provider_reference` as `payment_intent`. Prove that a transaction recorded by the chosen path offers Odoo's Refund, and that the refund transaction points back at it (`source_transaction_id`). Sending the refund to Stripe needs a Stripe test key on shop18's provider, which the owner gives. Until then, write the refund as proved up to the request and not sent.

If a fact shows that `pay.record` cannot be done with this login and public methods, stop. Report the fact and the choices to the owner. Never reach for an administrator, `sudo`, a private method or raw SQL.

# S-1: `pay.payable` (A1, read)

Parameters: `order` (the quotation's name, `S00042`) and `access_token` (the portal token the customer holds); or no `order`, for the signed-in customer's current basket (the shop pack's basket rule).

The token is compared in constant time (`Odoo::Util` has, or gains, a constant-time compare) with the order's `access_token`. A wrong token answers `refused/not-found`, the same answer as a missing order, so that the token cannot be used to probe which orders exist. The README says so, and the reply to lazysite says it differs from their "token wrong" kind.

The report:

- `payable` (bool), with `refusal` when false: `not-found`, `cancelled`, `already-paid` (a transaction for the order in state `done` or `authorized`), `expired` (`validity_date` passed), `nothing-to-pay` (total zero), `not-a-quotation` (any other state). Each reason is a fact read from Odoo, and the facts are reported beside it (`state`, `validity_date`, the transactions' ids and states).
- `order` (the order's name, `S00042`), always present when an order was found, so that a basket call names the order it found.
- `amount` (decimal string, the order's `amount_total`), `currency` (ISO code), `partner_name` (display name, for the Checkout description).
- `version`: see S-3.

# S-2: `pay.choices` (read, for the site's settings)

What a site may select its postings from, with ids and names only: payment journals (`account.journal`, type bank or cash), and their inbound payment method lines (`account.payment.method.line`, with the provider each one names). Add the payment providers (`payment.provider`: name, code, state, journal) only if S-0.1 shows the login can read them; otherwise the report says they are not readable for this login. Nothing is chosen or ranked: lazysite stores the selection in its own config.

The report's shape (agreed with lazysite, 30/11/2026):

- `journals`: a list of `{id, name, type}`.
- `method_lines`: a list of `{id, name, journal_id, payment_provider_id}`. The last field is the provider's id or null (`account_payment`, `account.payment.method.line.payment_provider_id`, OCB 18.0). It is the id only, so it does not depend on reading the provider.
- `providers`: a list of `{id, name, code, state, journal_id}` when readable. Otherwise it is `null`, and `providers_reason` names Odoo's refusal.

lazysite's ruling 338 lets the login read `payment.provider`. On 18.0, only `base.group_system` has that right, and Sales User plus Billing do not. OOM does not add it: an administrator group, or an access row added in Odoo, is the owner's call. Until then, `providers` is `null` and the site picks a method line, which names its provider by id.

# S-3: the quotation version

The order's `write_date` cannot be relied on, because a line can be written on its own; S-0 records whether that moves the order's `write_date` on 18.0. The version is the hex SHA-256 of a canonical JSON document holding:

- the order's currency, pricelist, fiscal position, carrier, `amount_untaxed`, `amount_tax` and `amount_total`;
- its lines sorted by id, each with product, quantity, unit of measure, unit price, discount, tax ids (sorted), subtotal, total, display type and the delivery flag.

Keys are sorted and numbers are written as Odoo returns them. The README lists the fields; changing the list changes every version, so it is versioned (`v1:` before the hash).

# S-4: `pay.record` (A2, write, idempotent)

Parameters: `provider` (`stripe`), `provider_id` (the Odoo `payment.provider` id, from lazysite's config), `order`, `version`, `amount`, `currency`, `payment_intent` (Stripe's PaymentIntent id: the transaction's `provider_reference`), `charge`, `checkout_session`, `balance_transaction`, `fee`, `fee_currency`, `net`, `paid_at`, `livemode`, and `postings` (json: `journal_id`, `payment_method_line_id`, and any other key S-0.3 shows Odoo can honour). Every posting key is required where S-0 shows it is used; none has a default.

Formats:

- `amount`, `fee` and `net` are decimal strings. `amount` is in `currency`; `fee` and `net` are in `fee_currency`.
- `paid_at` is ISO 8601 in UTC (`2026-11-30T09:05:00Z`).
- `livemode` is a JSON boolean.
- Any other form is refused `usage`, naming the field.

- **Idempotent on (provider, payment intent):** a transaction already holding that `provider_reference` for that provider answers `recorded` with its ids and changes nothing. One whose amount, currency or order differs is refused `refused/conflict`, naming the field.
- **Version:** recomputed (S-3) at plan time and again at apply. If it differs from `version`, the call is refused `refused/changed`, with the new version.
- **Amount and currency** must equal the order's total and currency, else `refused/amount-mismatch`.
- **Payable:** the S-1 checks hold at apply, else the S-1 refusal.
- **The write** is a plan with `custom` changes on the path S-0.2 found: create the `payment.transaction` (provider, amount, currency, partner, the order in `sale_order_ids`, `provider_reference` the PaymentIntent id, and Odoo's own reference for a sale order), bring it to done, and read back the transaction, the payment it made, its journal and the order's state. Stripe's other ids (charge, session, balance transaction, fee, net, paid_at, livemode) go into the transaction's chatter as one note, so the operator sees them in Odoo. Each `made:` line names what Odoo created.
- `revert_plan` names what it cannot undo (a posted payment) and does not pretend.

The rules run in the order above. The idempotency check comes first, so a retry after a success answers `recorded` (never `already-paid`). lazysite retries for up to three days; a retry after a timeout is idempotent through the first rule.

Every refusal reaches the caller as `refused/<code>`. The version is opaque to the caller (`v1:` plus hex), compared only for equality.

# S-6: the path for `pay.record`, after S-0 (the owner, 30/11/2026)

S-0 found two facts, recorded in MAPPER-SPEC section 9:

- the Billing login cannot create a `payment.transaction`, because `create` reads the provider and only `base.group_system` can read `payment.provider`;
- no public method brings a transaction to done.

The owner chose standard Odoo, with one read right added:

- **Read right.** Odoo grants the service login read on `payment.provider` through an access row on a group of its own: "OOM: read payment providers", one `ir.model.access` row, read only. The login is added to that group.
  - On shop18, `scripts/shop-seed.pl` makes the group as Odoo's administrator. This is setup on OOM's own instance, like the rest of the seed, done through the ORM.
  - On a site's Odoo, the operator makes it. `packs/pay/README.md` says exactly what to make.
  - OOM never makes it at call time. `pay.record` refuses `refused/not-permitted`, naming the missing right, when the login cannot read the provider.
- **Provider.** The Stripe provider is enabled (test mode on shop18), with its journal, and an inbound payment method line names it.
  - On shop18 the seed sets this. Its keys are placeholders marked as such, never a real key, and nothing calls Stripe.
  - Odoo's post-processing cron (`payment.cron_post_process_payment_tx`) is active.
- **The write.** `pay.record` creates the transaction in state `draft` (provider, amount, currency, partner, the order in `sale_order_ids`, `provider_reference` the PaymentIntent id, Odoo's own reference) and writes `state` `done`, both public ORM calls. It does not call the cron or any private method.
  - The report says `recorded`, with `post_processed` read from `is_post_processed`.
  - Until the cron runs, the payment and the order's confirmation are pending. A later `pay.record` with the same PaymentIntent answers `recorded` with the current `post_processed`, so a caller can poll by retrying.
- **Postings.** The caller's `postings.journal_id` and `postings.payment_method_line_id` are checked against the provider's own journal and its inbound method line, read from Odoo. A difference is refused `refused/postings-mismatch`, naming both values. OOM never overrides Odoo's posting and never defaults the postings.

S-0.2 and S-0.4 are now proved live on shop18:

- the cron post-processes the transaction OOM wrote (payment created on the provider's journal, order confirmed, `is_post_processed` true);
- `last_state_change` and anything else the cron's search needs hold for a transaction written this way;
- Refund is offered, and the refund transaction's `source_transaction_id` points back.

The live test may run the cron through Odoo's administrator, as the test harness, never as OOM. It says so. If any step fails live, stop and report, as in S-0.

# S-5: proved

- Offline: `packs/pay/t/10-pay.t` against the fake, taught a strict `payment.transaction`: every refusal, idempotency (second call, conflicting call), the version changing when each listed field changes and staying when nothing does, `pay.choices` with and without provider access, and postings never defaulted (a call without them is refused `usage`).
- Live on shop18 (`packs/pay/t/20-pay-live.t`, `ODOO_OOM_LIVE_PAY=1`, `ODOO_OOM_OPS_CONF=/srv/projects/odoo/oom/tmp/ops-shop18.conf`), with a seeded quotation under a stamp:
  - `pay.payable` with the right token, a wrong token, a cancelled order, an expired one, and a basket;
  - `pay.choices`;
  - `pay.record` once, then again (idempotent), then with a changed amount (conflict), and after a line change (changed);
  - the transaction offers Refund and points at the PaymentIntent id (S-0.4);
  - the audit names the person and `via`;
  - `check_access_rights` shows the login uses no right beyond Sales User and Billing.
  - Stripe is never called: the PaymentIntent ids are made up under the stamp and are marked as such.
- `scripts/release-proof.sh` runs the live file on shop18.
- The offline suite passes.

# Documentation

`packs/pay/README.md` for the sites agent: each operation's parameters, report fields with portable types, refusals and codes, the version's fields, and that postings come from the caller and nothing is defaulted. `docs/OPS.md`: a short paragraph pointing to it. `docs/MAPPER-SPEC.md` section 9 (the S-0 facts). `debian/changelog` under the open 0.48 entry. When it ships, a note to `/srv/projects/lazysite/inbox/` saying what is built, with the README's path.
