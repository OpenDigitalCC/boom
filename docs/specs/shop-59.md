---
title: "shop-59: sign-up and guest checkout in the shop pack"
subtitle: "A visitor can buy: they make an account by an email link, or check out as a guest. Owner's rulings of 04/12/2026. Builds on shop-58"
brand: plain
---

Read first:

- `docs/specs/README.md`, all of it;
- `docs/specs/shop-54.md` and `shop-58.md`;
- `packs/shop/README.md`, all of it: above all "Who each call runs as", the visitor login, `own`, `shop.basket_from`, `shop.confirm` and the `access_token` a basket carries;
- `docs/OPS.md`, "Acting for a person" and "Users and portal users (`core.user`)"; `lib/Odoo/Ops/ResetForm.pm` and how `core.user`'s `reset-take` uses it;
- the `pay` pack's README, for how `pay.payable` and `pay.settle` use a basket's `access_token`;
- Odoo's own `auth_signup` and `website_sale` (the source of each series in the images), for how Odoo itself signs up a b2c customer and takes a guest's order.

# Why

The demo shop has no way for a visitor to become a customer, so a visitor cannot buy. The owner ruled on 04/12/2026:

- a visitor can make an account, made usable by a link Odoo mails to the address given;
- the visitor sets their password on a shop page, never on Odoo's own `/web` pages;
- a visitor can also buy without an account, as a guest.

Business customers (tax-excluded, on account) stay made by staff. Neither path below makes one.

# 1. Sign-up

## shop.signup (write)

Acts for the visitor login (an anonymous visitor). Parameters: `name`, `email`, `website`, and `return_url`: the shop page the mailed link must open, which the page that sets the password serves.

- Makes a portal customer the way Odoo makes a b2c customer: Odoo's own flow, for the series, so that Odoo's rules and its signup mail apply. Use the series' signup route if it serves this, else the portal wizard as `core.user` does. Say which in the README, and why.
- The partner carries the website's public pricelist and no fiscal position of its own (a consumer). It is never a child of another partner.
- The mail is Odoo's own mail (its signup or invitation template), and the link in it opens `return_url` with Odoo's token. Find how Odoo builds that link for the series (the website's domain, `web.base.url`, the template's link) and make it open the shop page without editing an Odoo mail template if Odoo allows it. If it cannot be done without a template change, do not change the template; report exactly what is needed.
- **An address that already has an account** gets the same answer as a new one ("we have sent a link to that address"), and Odoo's own reset mail instead of a new account. The answer never says whether the address was known.
- A bound on how often one address can be mailed: at most one mail per address per 10 minutes. A second request inside that time gets the same answer and sends nothing. Keep the bound where the pack already keeps per-person state, never in Odoo.
- Refusals: `usage` for a missing or malformed name or email. A `return_url` whose host is not the website's own domain (or, for a lab site, the site's configured base) is refused.

## shop.password (write)

Acts for the visitor login. Parameters: `token` (Odoo's, from the link), `password`. It is `core.user`'s `reset-take` as the pack needs it: the token becomes the password through Odoo's own form, and the account is then usable to sign in. The password is never in a plan, journal, note or report; it reaches Odoo the way `reset-take` already passes one. An expired or used token is `refused/token-invalid`, and the report says nothing more.

# 2. Guest checkout

A guest buys with an email address and a delivery address, as Odoo's own shop lets a visitor do. The person is never a parameter, so a guest order is reached through what Odoo itself gives a guest: the order's `access_token`.

## shop.guest_basket (write)

Acts for the visitor login. Parameters: `lines` (as `shop.basket_from`), `email`, `name`, the address fields of `shop.address` (`street`, `street2`, `city`, `zip`, `country`, `phone`), `website`.

- Makes a new partner for the guest, as Odoo's own shop does for a guest checkout: a new partner per guest order, even when the address belongs to an existing customer. It is never linked to another customer's account, and nothing of an existing customer is read or shown.
- Makes the quotation for that partner, with the lines priced as `shop.basket_from` prices them (the public pricelist), and its `access_token`.
- Answers `order`, `name` and the `access_token`. The token is in the custom entry of the result, for the page to keep in the guest's session only. It is in no plan, journal or note, exactly as a basket's token is today.
- Row holds and reasons as `shop.basket_from`.

## A guest's later calls

`shop.basket`, `shop.line`, `shop.delivery_methods`, `shop.delivery` and `shop.confirm` take an optional `access_token`. With it, and only for a request as the visitor login, the order named must carry that token (compared in constant time), else `refused/not-yours` in the same words as today. That check stands in for `own` for that call alone. Without a token, nothing changes. `shop.address` and `shop.addresses` are for account holders only; a guest's address is set by `shop.guest_basket`.

Payment is as for a customer: the site authorises the card, then `shop.confirm` with the token. `pay.payable` already gives a basket's token to its owner; check that it, and `pay.settle`, work for a guest order through the same token, and say so.

## After a guest order

When the guest's email has no account, `shop.confirm` with `confirmed` may also send Odoo's own invitation for that partner, so the guest can later see the order under an account. Put it behind a parameter (`invite`, off by default), not on by itself.

# Versions

16 and 18.0, the pack's series (17 and 19 are not probed by the pack). The shop pack's version goes up by one minor step from shop-58's; record it in its changelog and in `CHANGELOG.md`.

# Tests

- Offline, each operation and each refusal above, and these in particular:
  - a known address gets the same answer as a new one, and no second account;
  - the per-address mail bound;
  - a guest token that is wrong, or another order's, is `not-yours`;
  - no password and no token is in any plan, journal or note.
- Live, on shop16 and shop18 (the mail is caught by the cluster's mailcatcher):
  - sign up a new address, read the link from the caught mail, check it opens `return_url`, set the password with `shop.password`, and sign in with it;
  - sign up a known address: the same answer, a reset mail, no new user;
  - a guest order from basket to `confirmed`, with the token, and a call with a wrong token refused.
- Run the whole offline suite before the merge. Report the totals.
- `./scripts/test-leftovers.sh`: the live tests leave no user or partner behind that the report would not name. Name the test logins so they are found, and archive them at the end.

# Done

- Do not start until shop-58 is merged on main.
- One branch, `build/shop59`, in its own worktree (`scripts/worktree-add.sh shop59`).
- Commits end with `Assisted-by: Claude Sonnet 5.5`.
- Do not merge, release or push. Report the commits, the offline and live totals, the doc places changed, and anything not done as written with the reason (above all the mail link).
