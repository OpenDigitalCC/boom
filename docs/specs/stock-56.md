---
title: "stock-56: stop at reserved for a named package or lot"
subtitle: "Follow-up to stock-55 (03/12/2026). The BOOM Lab's wall demo moves whole pallets and must show them as about to move"
brand: plain
---

Read first:

- `docs/specs/README.md`, all of it;
- `docs/specs/stock-55.md` and its commit cb57ef4, in particular how `stock.transfer` with `stop: reserved` refuses rows naming a lot, package or result package;
- `lib/Odoo/Ops/Stock/Transfer.pm`, `Pickings.pm`, `ValidatePickings.pm` and `Cancel.pm`;
- in the BOOM Lab, `/srv/projects/odoo/boomlab/bin/Lab18Pick.pm` `reserve`. It does by hand what this spec builds: it reads the pallet's quants, creates the picking, runs `action_confirm`, then creates one `stock.move.line` per quant, with `package_id` and `result_package_id` set to the pallet and `lot_id` and the quantity from the quant, and no `action_assign`.

# Why

With `stop: reserved`, stock-55 lets Odoo choose what it reserves (`action_assign`), so a row that names a lot or package is refused: Odoo might reserve something else. A wall display moves named pallets. It needs the named pallet reserved, so the move shows as "about to move" and the later `stock.validate` moves exactly that pallet.

# 1. stock.transfer, stop: reserved, rows naming a package or a lot

- A row that names a package, a lot, or both, is no longer refused with `stop: reserved`.
- The plan reads the quants that match the row: location, product, and the named package and/or lot, with a positive quantity not already reserved.
  - The row is held, with a named reason, if the matching unreserved quantity is less than the row's quantity, or if nothing matches. Never fall back to another lot or package.
  - A row naming a package with no product or quantity means the whole package: every quant in it, each line at its full quantity. This is the pallet case.
- Apply:
  1. create the picking;
  2. `action_confirm`;
  3. for each matching quant, create a `stock.move.line` on the right move, with the location, the destination, the product, the quantity, `lot_id`, `package_id`, and `result_package_id` (the same package when the whole package moves, else as the row says).
  - Do not call `action_assign` for these moves.
  - Rows naming nothing still use `action_assign`, as stock-55 does.
- The answer is the same as stock-55's: the picking, its state and, per move, reserved against planned. Say per line which quant it took.
- The revert is unchanged: it cancels the picking if not done.
- Check per series what the hand-made move line needs to count as reserved, and record it:
  - 16: `reserved_uom_qty` / `product_uom_qty` on the move line, and the quant's `reserved_quantity`;
  - 17 and later: `quantity`, and `picked`.
  - After apply, `stock.validate` (stock-55) must validate the picking and move exactly that pallet. Prove this live.

# 2. Behaviours and the mapper record

- `stock.move.line` behaviour rows for 16, 18 and 19: an explicit move line with a package on a confirmed picking reserves the quant and makes the picking `assigned`. Note anything the series differs on.
- Add `docs/MAPPER-SPEC.md` rows for what you verify live.
- Add the hold codes you introduce to the agent guide's error table, which t/47 checks.

# Proof

- **Offline**, with FakeOdoo extended faithfully:
  - a whole-package reserve, then validate, then the package's quants are at the destination;
  - a lot row;
  - held when the quantity is short;
  - held on a reserved quant;
  - no fallback to another package;
  - the revert cancels.
- **Live** on 16, 18 and 19 (the README's live harness):
  - reserve a whole package, check it shows as reserved and the picking is `assigned`, validate it, check the package is at the destination, then move it back;
  - reserve a package, then cancel it, and check the quants are unreserved;
  - a lot row on one series.

  Leave stock as you found it.
- Paste the totals of `./scripts/run-tests.sh` and of each live series into your report.

# Documentation and finish

- `docs/OPS.md`: `stop: reserved` with packages and lots.
- `debian/changelog`: an UNRELEASED 0.56 entry. Do not bump `$VERSION` and do not build.
- Make new test files executable, as the others are.
- Work in a worktree: `./scripts/worktree-add.sh stock56`. Commit on its branch through `tmp/commit-msg.txt`, with `Assisted-by: Claude Sonnet 5.5`. Do not merge.
- Report the branch, the commits, the totals, and anything doubtful.
