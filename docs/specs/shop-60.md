---
title: "shop-60: the sign-up partner carries the website, the link's validity, and an order mail"
subtitle: "Follow-up to shop-59 from the BOOM Lab demo shop (04/12/2026). Answers inbox/2026-12-04-shop-signup-no-website-on-the-partner.md"
brand: plain
---

Read first:

- `docs/specs/README.md`, all of it;
- `docs/specs/shop-59.md`;
- `packs/shop/README.md` (`shop.signup`, `shop.guest_basket`, `shop.confirm`);
- `packs/shop/lib/Odoo/Pack/Shop/Signup.pm`, `GuestBasket.pm` and `Confirm.pm`;
- the note this answers: `inbox/2026-12-04-shop-signup-no-website-on-the-partner.md`;
- in the BOOM Lab, `bin/lab18-shop-mail.pl`, item 4 (the lab's stop-gap default).

# 1. The partner carries the website

- `shop.signup` puts `website_id` in its plan but leaves it out of the partner's create in `apply_custom`. Put it in the create.
- `shop.guest_basket` likewise: the guest's new partner carries the website.
- **Why it matters:** Odoo builds a mailed link from the partner's website `domain`, else `web.base.url`, so today the link names Odoo's own address.
- **Tests:**
  - live: a sign-up's partner reads back with the website;
  - live, with the website's `domain` set for the test (restored afterwards): the caught mail's link is on that domain;
  - both on an instance with no `ir.default` of `res.partner.website_id`. The test checks there is none, and says so.

# 2. How long the link lives

- `shop.signup`'s answer gains `valid_hours`. Take the shorter of Odoo's two settings, `auth_signup.reset_password.validity.hours` and `auth_signup.signup.validity.hours`, read through the service login. If that login cannot read them, take the series' defaults and say so in the README.
- The answer stays the same whether the address was known or not.

# 3. An order mail on confirm

- `shop.confirm` takes an optional `notify` (boolean, off by default).
- With it on and the outcome `confirmed`, Odoo's own order confirmation mail is sent to the order's partner: the template and the way Odoo's own shop sends it, for the series. It goes to a guest and to a customer alike.
- Off, nothing changes.
- A short order sends nothing.
- **Tests:**
  - live: a guest order confirmed with `notify` reaches the mailcatcher;
  - live: without `notify`, nothing reaches it.

# Versions

16 and 18.0, the pack's series. The shop pack goes up by one minor step. Open a new 0.60 entry in `debian/changelog` (leave `$VERSION` alone), and add an entry to `packs/shop/CHANGES`.

# Tests

As above, and the whole offline suite before the merge. Report the totals. The live tests restore every instance setting they change, and leave nothing that `./scripts/test-leftovers.sh` would not name. Never delete a record the run did not create.

# Done

- One branch, `build/shop60`, in its own worktree (`scripts/worktree-add.sh shop60`).
- Commits end with `Assisted-by: Claude Sonnet 5.5`.
- Do not merge, release or push. Report the commits, the offline and live totals, and the doc places changed.
