---
title: "pay-51: pay.settle, recording a confirmed payment with no customer session"
subtitle: "From lazysite (inbox 2026-12-01-from-lazysite-pay-record-without-a-person.md, its ruling 352): a scheduled hand-off records the payment after the provider's signed event, when no customer is signed in. The owner, 01/12/2026: it runs as the service user, it is a real-time financial transaction that must happen, and it is not off by default"
brand: plain
---

Read first: `docs/specs/README.md`; `docs/PURPOSE.md`; `docs/specs/pay-48.md`; `packs/pay/README.md` (all of it: `pay.payable`, the version, `pay.record`, the refusals); `packs/pay/lib/Odoo/Pack/Pay/*.pm`; `lib/Odoo/Ops/Acting.pm` (`service`, `person`); `docs/OPS.md` "Acting for a person".

# The ruling

The owner, 01/12/2026, for a payment the provider confirmed with no customer session:
- the call runs as the **service user**;
- it is a real-time financial transaction, so it **must happen**, and must not be fragile;
- it is **not off by default**.

lazysite leaves the shape to boom.

# The operation

`pay.settle`, a new operation of the pay pack, beside `pay.record`. The pack's version becomes 1.1.0.

It is kept separate from `pay.record` so that the audit and the operator always see that a payment was recorded with no person. A person-bound call and a person-less one are never confused through one flag.

**Who it runs as.** The service credential only (`act_as_conf` in-process, `act_as` through oomd), with no person:
- It does not declare `acts_for`, so it never asks for a person. A call made with a session is still accepted, and the person is named in the audit as the caller, not used.
- Every call to Odoo goes through the service login. Without a service credential it is `refused/no-service-credential`.
- It is available wherever a service credential is configured. No other setting enables it.
- A config may turn it off with `pay_settle = off` (default `on`). Document that this is for an instance that wants no person-less payment writes. While the key is off the operation is `refused/not-permitted`, naming the key.

**Parameters.** Exactly `pay.record`'s, plus one:

```text
access_token   text   the order's customer access token: the one pay.payable took for this order
```

**What binds the call to the order.** The access token is the customer's authority over one order, the same proof Odoo's portal uses. The call must name the order and its token:
- an order that is not there, or whose token does not match, is `refused/not-found`, and says nothing about which;
- the token is compared in constant time (`Odoo::Util::const_eq`);
- the token is never logged, journalled or put in a plan, a note or an answer.

**The rules.** `pay.record`'s rules 1 to 6, in the same order, with the same refusal codes and the same answer. This means:
- it is idempotent on (provider, PaymentIntent), so a retry after a success is `recorded`;
- the version, amount, currency, payable and postings checks all apply;
- `conflict` applies.

The token check comes after the idempotency check, so a retry of a recorded payment is `recorded` even if the token has since been regenerated. A first record always needs the current token.

**The audit.**
- Every line names the service login as the actor and says `person: none`, with the reason `provider-confirmed`.
- The transaction's `state_message` note says `recorded without a customer session (pay.settle)` beside the provider's ids.
- The run is kept in the run registry like any write.

**Robust, as the owner asks.**
- Every rule is read again at apply.
- A transient failure (transport, a timeout where Odoo may have acted) is reported so the caller retries. The retry is safe because of the idempotency check.
- Check that a timeout after Odoo created the transaction ends as `recorded` on the retry, never as a second transaction. There must be a test for it, offline with the fake.

# Tests

- **Offline, under both series' fakes where the pack runs** (18 only):
  - recorded as the service with no person;
  - the token wrong, or the order missing: `not-found`, with the same message both ways;
  - each of `pay.record`'s refusals through `pay.settle`;
  - a retry is `recorded`, with no second transaction;
  - a timeout then a retry is `recorded`;
  - `pay_settle = off` is refused;
  - no service credential is refused;
  - the token appears in no plan, journal or audit line.
- **Live on lab18** (`/srv/projects/odoo/boomlab/sites/lab18.conf`; admin config `/srv/projects/odoo/boomlab/tmp/odoo-lab18/admin.conf`; the shop role configs and the service config under `/srv/projects/odoo/boomlab/tmp/odoo-lab18/shop/`, `ops-lab18-service.conf`): extend `packs/pay/t/20-pay-live.t`, or add a live file beside it, gated as that file is.
  - Make a quotation as the consumer with the shop pack, and take `pay.payable`'s version and the order's token.
  - Record it with `pay.settle` as the service alone, then retry.
  - Prove that Odoo's cron posts it and confirms the order, as for `pay.record`.
  - Use the provider lab18's seed made (test state, placeholder keys; nothing calls Stripe) and invented `pi_` ids.
- The full offline suite passes.

# Documentation

- `packs/pay/README.md`: a `pay.settle` section; "Who each call runs as"; the refusals list; `pay_settle` in the config keys.
- `docs/OPS.md`: the config key.
- `packs/pay/pack.yaml`: version 1.1.0, and `oom_min` if the core gains anything.
- `debian/changelog`: the open 0.51 entry, or a new one at the top if none is open on the branch.
- The lazysite reply note is the OOM agent's to write, not the builder's.
