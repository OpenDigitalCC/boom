---
title: "stock-55: a transfer that stops at reserved, validate and cancel by id, and the shop's category totals"
subtitle: "Three requests from the BOOM Lab, accepted 03/12/2026 (boom inbox: reserve-without-validate, categories-no-all-count). With the core.user fix already on main, this is boom 0.55"
brand: plain
---

Read first:

- `docs/specs/README.md`, all of it;
- `docs/OPS.md`, the stock operations;
- `lib/Odoo/Ops/Stock/Transfer.pm` and `lib/Odoo/Ops/Stock/Validate.pm`. Validate.pm is the wizard loop `stock.transfer` already uses: backorder and expiry are each a decision of the caller's plan;
- `lib/Odoo/Ops/registry-index.json`, and how an operation is registered;
- the behaviour files of `stock.picking` under `behaviours/`;
- `packs/shop/README.md` and the `shop.categories` operation (shop-54, `docs/specs/shop-54.md`);
- `inbox/2026-12-03-reserve-without-validate.md` and `inbox/2026-12-03-categories-no-all-count.md`, the requests and their rulings;
- in the BOOM Lab, `/srv/projects/odoo/boomlab/bin/Lab18Pick.pm`, which does by hand today what part 1 builds: create, `action_confirm`, `action_assign`, `button_validate`, `action_cancel`.

# Why

A stock wall display shows the moves that are about to happen: transfers that are reserved and not yet validated. `stock.transfer` plans, approves and validates in one step, so a caller can neither leave a transfer reserved nor finish or cancel one made earlier. The lab's demo mover works around it with the plain client. Two of its validations failed today on a pallet with expired lots, because the plain client cannot answer `expiry.picking.confirmation`. Validate.pm can (`allow_expired`).

The demo shop's category filter has a count for every category but none for "All", or for the products in no category. It reads `shop.catalogue` a second time for that one number.

# 1. stock.transfer: stop at reserved

`stock.transfer` gains a plan setting `stop`, which takes `validated` (the default, today's behaviour, unchanged) or `reserved`.

With `stop: reserved`:
- it plans and approves as today;
- it creates the picking, then runs `action_confirm` and `action_assign`;
- it returns the picking id(s), their names and states, and per move the reserved quantity against the planned one. A move that Odoo reserved short is reported as short; it is not an error and is not decided for the caller;
- it does not validate;
- it is journalled like every transfer. Its revert cancels the picking (`action_cancel`) if it is not done, and is refused with a named reason if it is done.

# 2. stock.validate (new)

Validates existing pickings by id.

- Arguments: `pickings` (one or more ids). The decisions, both optional, are passed through to Validate.pm exactly: `backorder` (`create` or `cancel`) and `allow_expired` (boolean).
- Holds, named per picking, with nothing written for a held picking:
  - not found;
  - already done;
  - cancelled;
  - not reserved (a state other than `assigned`, with that state named);
  - a wizard the plan did not decide (backorder or expiry). Name the wizard and the setting that would answer it.
- It is journalled. Its revert is refused with a clear message: a validated picking is undone by a return, which is a separate, later operation. Say that in OPS.md.
- The answer, per picking: the state after, any backorder created (id and name), and the wizards answered.

# 3. stock.cancel (new)

Cancels existing pickings by id.

- Arguments: `pickings`.
- Holds, named per picking: not found; done (cannot be cancelled); already cancelled. An already-cancelled picking is reported as such and is not an error for the batch.
- It is journalled. Its revert is refused: Odoo has no un-cancel. Say so.
- The answer is the state after, per picking.

# 4. shop.categories: totals

With `counts` on, the report gains two numbers:
- `products_all`: the published, saleable products of the website, the same number `shop.catalogue` gives with no `category`;
- `products_uncategorised`: those with no public category.

With `counts` off, neither appears. The shop pack's version goes up by a minor (1.3.0 to 1.4.0), and its README documents the two fields.

# Behaviours and the mapper record

- Add `stock.picking` behaviour rows for `action_cancel` on a reserved picking, `action_assign` after `action_confirm`, and `button_validate` answering the expiry wizard. Do it for 16, 18 and 19, from each series' source, tagged as the README describes.
- Add `docs/MAPPER-SPEC.md` rows for what you verify live.

# Proof

- **Offline** (`./scripts/run-tests.sh`), with FakeOdoo extended faithfully:
  - `stop: reserved` leaves a picking `assigned` and reports a short reservation;
  - its revert cancels it;
  - `stock.validate` validates an assigned picking;
  - `stock.validate` holds each of the named cases;
  - `stock.validate` answers an expiry wizard only with `allow_expired`;
  - `stock.validate` makes a backorder only with `backorder: create`;
  - `stock.cancel` and its holds;
  - both reverts are refused with their messages;
  - `shop.categories` gives both totals equal to `shop.catalogue`'s count.
- **Live** on 16, 18 and 19 with the README's live harness:
  - reserve, then validate, on a real internal transfer;
  - reserve, then cancel;
  - validate a pallet with an expired lot, held without `allow_expired` and done with it;
  - the two totals against `shop.catalogue` on 16 and 18.

  Use only the lab databases the README names. Leave stock as you found it: move it back, or cancel.
- Paste the totals of `./scripts/run-tests.sh` and of each live series into your report.

# Documentation

- `docs/OPS.md`: `stop`, `stock.validate`, `stock.cancel`, and each revert's limits.
- `debian/changelog`: the 0.55 entries, under the open section the README describes. Leave `release.sh` to the maintainer: do not bump `$VERSION` and do not build the package.
- `packs/shop/README.md`: the two totals.

# Finish

Work in a worktree: `./scripts/worktree-add.sh stock55`. Commit on its branch through `tmp/commit-msg.txt`. Do not merge: the maintainer runs `worktree-merge.sh`. Report the branch, the commits, the test totals offline and per live series, and anything left undone or doubtful.
