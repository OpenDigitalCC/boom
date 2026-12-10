---
title: "shop-63: lazysite's basket asks, the service operations on the service_only path, and shop.confirm_paid"
subtitle: "From lazysite's notes of 10/12/2026 (four asks from the basket design, ruling 371; and shop.confirm paid from the payment hand-off, ruling 372)"
brand: plain
---

Read first:

- `docs/specs/README.md` (all of it: the live instances are now on aidev-ctr-1), `docs/specs/agent-guide.md`;
- `docs/specs/shop-62.md` and the code it made (`Abandoned.pm`, `GuestMatch.pm`, `Confirm.pm`, `Pay/Link.pm`, `Shop/Common.pm` `service_only`);
- `docs/OPS.md`, "Acting for a person (`acts_for`)" and its "Acting for no person (`service_only`)", and how `pay.settle` uses it (`packs/pay/lib/Odoo/Pack/Pay/Settle.pm`, `service_only_allow`, `apply_gate`);
- `packs/shop/README.md` (`shop.guest_basket`, `shop.basket`, `shop.basket_from`, `shop.address`, the token rule) and `packs/pay/README.md` (`pay.payable`'s `version`, `Pay::Common->version`);
- the existing tests under `packs/shop/t` and `packs/pay/t`.

# 1. The three service operations onto the `service_only` path

`shop.abandoned`, `shop.guest_match` and `pay.link` check the calling login themselves (`Shop::Common->service_only`, refusing a portal login). Move them onto the framework's path, as `pay.settle` is: `sub service_only { 1 }`, `sub acts_for { 0 }`, the service credential from `act_as` (oomd) or `act_as_conf` (in process), allowed only when the config's `service_only_allow` names them (else `refused/not-permitted`, at run and again at apply, revert and resume). The request's own credential, a portal login's included, is accepted and not used. Remove `Shop::Common->service_only` and `refused/service-only` if nothing else uses them, and say so in CHANGES (a caller that ran them with a service login's own credential now needs `act_as` and `service_only_allow`). The audit lines carry `person: none` and a `service_reason` per operation (`abandoned-basket`, `guest-email-confirmed`, `staff-pay-link`).

Tests: offline, each of the three refused without `service_only_allow`, refused without a service credential, and run with a portal request credential plus `act_as`; the shop-62 behaviour tests keep passing. Live on shop16 and shop18 (and pay.link on shop18): through an in-process config with `act_as_conf` and `service_only_allow`.

# 2. `shop.confirm_paid` (new, `service_only`)

For the site's payment hand-off, which acts for no person and may run after Odoo's post-processing cron has confirmed the order.

- Parameters: `order` (name), `access_token` (required, proved in constant time as `pay.settle` proves it), `website`, `assign_to`, `notify`, as `shop.confirm`'s.
- The order must be of the website and in `draft`, `sent` or `sale`. Anything else is refused with the pack's words.
- `draft`/`sent`: Odoo's `action_confirm` once, then as `shop.confirm` with `paid`. `sale`: never `action_confirm` again; read the reservations as they stand.
- Answer as `shop.confirm` with `paid`: `confirmed` or `oversold` (short lines, the staff activity with the same assignee order, `flagged`), `notify` sends Odoo's confirmation mail only when this call confirmed the order (an order the cron confirmed has had its mail from Odoo, if the site configured it; say what the series do in the README). Never refund, void or cancel.
- A repeat call on an order it already flagged makes no second activity (look for the open one it made).
- `shop.confirm` keeps `paid` for a visitor still on the page; the README says which to use when.

Tests: offline (draft, sent, sale, short and not, repeat without a second activity, wrong token, not allowed without `service_only_allow`); live on shop16 and shop18 including an order confirmed by Odoo before the call.

# 3. A guest quotation from an email or a phone, and its address later

- `shop.guest_basket`: `name`, `street`, `city`, `zip`, `country` become optional; at least one of `email` and `phone` is required (`usage` otherwise). The partner is made with what is given; a missing name is the email or the phone, as Odoo shows a partner with no name is not allowed.
- New `shop.guest_address`: `order` and `access_token` (the token rule), `website`, and the address fields (`name`, `street`, `city`, `zip`, `country`, `phone`, `email`). Sets them on the guest's own partner (never on another partner), only while the order is a draft quotation, then lets Odoo recompute the order's fiscal position, pricelist and taxes as a changed address does. Runs as the visitor login with the token, like `shop.line`.

# 4. A caller-supplied `access_token` on `shop.guest_basket`

Optional `access_token` parameter: at least 32 characters of `[A-Za-z0-9_-]` (`usage` otherwise). With it the quotation carries that token. A repeat with the same token finds the same quotation and answers it without the token (the idempotency key and the token are both honoured; say how they combine in the README). A token already on another order is `refused` with words that do not reveal that order.

# 5. `version` in `shop.basket`'s answer

`shop.basket` answers `version`, the same `v1:` value `pay.payable` gives for the same order (call the shared code, do not copy it: move `Pay::Common->version` somewhere both packs can use, or have the shop pack call it, and keep pay's answer byte-identical). Live test: `shop.basket` and `pay.payable` agree on one order on shop18.

# 6. `shop.price_lines` (new, read only)

`website`, `lines` (rows of `variant` and `quantity`, as `shop.basket_from`). Answers each line's unit price, subtotal, tax and total and the totals, priced exactly as `shop.basket_from` prices them for the visitor (same pricelist, fiscal position, taxes), with no order made and nothing written. A variant that is not sold on the website is a row error, not a failure of the whole call. Runs as the visitor login. Test: the same rows through `shop.price_lines` and through `shop.basket_from` then `shop.basket` give the same figures on 16 and 18.

# Versions

Open a 0.63 entry in `debian/changelog` (leave `$VERSION` alone). Shop to 1.11.0, pay to 1.4.0 (pay.link's change), each with a CHANGES entry; README and `pack.yaml` for each new or changed operation; `docs/OPS.md` where the service_only list or the shop bullets change.

# Tests

As above, then the whole offline suite (`./scripts/run-tests.sh --summary`). Live runs on shop16 and shop18 (now on aidev-ctr-1; the configs in `/srv/projects/odoo/boom/tmp/` point there and `SSL_CERT_FILE` must be `/srv/projects/odoo/hosting/tmp/ctr1-ca.pem`). Every test command under `flock -o /srv/projects/odoo/boom/tmp/heavy.lock nice -n 19 taskset -c 0,1 timeout 1800`. Leave nothing `./scripts/test-leftovers.sh` would name; never delete or change a record the run did not create.

# Done

- One branch, `build/shop63`, in its worktree (`scripts/worktree-add.sh shop63`).
- Commits end with `Assisted-by: Claude Sonnet 5.5 <noreply@anthropic.com>`.
- Do not merge, release or push. Report the commits, the offline and live totals, the doc places changed, and any route you chose where this spec left one open.
