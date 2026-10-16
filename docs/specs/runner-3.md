---
title: "After the fifth try-out, the runner and the registry: a line's revert holds on its parent, a failed run says failed, a resume marks the original, counters do not make a record stale, nothing-to-apply runs close"
subtitle: "Items 1, 2, 3, 4, 8 of the fifth try-out (docs/use-cases/mailshot.md, 'Fifth try-out, with the guide only (0.17)')"
brand: plain
---

# Where this comes from

The fifth try-out took three documents from nothing to printed files with the guide alone and met its friction in the reverts: the lines of a posted invoice or a confirmed order planned clean and failed on apply (three times on the guide's own path), the failed runs read `applied`, a `resume` that finished the undo did not mark the original run `reverted`, the partner was `changed-since` on a counter Odoo bumps on every confirm, and twelve all-held or nothing-to-apply plans stayed `planned`. This piece is the runner's and the registry's share. Two other pieces run in parallel: `docs/specs/primitives-5.md` (operations and `oom-ops` commands: do not touch `lib/Odoo/Ops/Core/`, `Documents/`, `Matrix.pm`, `bin/oom-ops`'s `matrix` and `skeleton` commands) and `docs/specs/guide-6.md` (the guide and use case: do not touch `docs/AGENT-GUIDE.md`, `docs/use-cases/documents.md`, `t/47`); a fourth, `docs/specs/take-reset.md`, is in build on `core.user` and `oom-accounts` (do not touch them). Read first: `docs/specs/README.md`; the try-out section (items 1 to 5 and 8, verbatim); `docs/specs/documents-pack.md` (the `unlink_requires` shape and the `state` hold it added), `runner-fixes.md` (the `changed-since` and `referenced` holds); `lib/Odoo/Ops/Runner.pm`, `Runs.pm`, `Behaviour.pm`; `behaviours/sale.order/16.yaml`, `purchase.order/16.yaml`, `account.move/16.yaml`, `res.partner/16.yaml`; `bin/oom-ops` (`runs`, `withdraw`, `resume`, the states printed); `t/31-runs.t`, `t/32-cli-runs.t`, `t/34-resume.t`, `t/45-runner-fixes.t`, `t/49-documents-pack.t`, `t/84-runner-fixes-live.t`, `t/49-documents-pack-live.t`; the 16, 18 and 19 source for the three line models' `unlink` rules (`sale.order.line._unlink_except_confirmed`, `purchase.order.line.unlink`, `account.move.line._unlink_except_posted` or their names on each series).

# A line's revert holds on its parent (item 1)

`unlink_requires` grows a parent form: `unlink_requires: { parent: order_id, state: [draft, sent, cancel] }` on `sale.order.line` and `purchase.order.line`, `{ parent: move_id, state: [draft, cancel] }` on `account.move.line` (the states Odoo's own rule allows, read from the source per series: a purchase line is deleted from `draft`, `sent` and `cancel` by its rule; confirm each), with behaviour files for the three line models on 16, 18 and 19 (the `state` field is the parent's; nothing else is claimed). The runner's revert of a create reads the parent's state through the parent field and holds `state` with the reason naming the parent and the operation that gets there (`account.move.line 150: its move INV/2026/00005 (54) is posted; Odoo deletes a line only from draft or cancel: oom-ops run account.draft --set move=54`). The same look is taken by `core.import` when a row would be deleted (none today; say so) and by `mailing.delete` (no parent rule; unchanged).

# A run that stopped is not applied (item 2)

`Odoo::Ops::Runs`: a run whose apply ended with at least one failed change and no applied one reads `failed`; with some applied and some failed, `partly-applied`; `applied` only when every change was applied or skipped. `runs` prints the state, and TOUCHED lists what was applied. `resume` on a `failed` or `partly-applied` run is the way forward (the `fix:` from `docs/specs/primitives-4.md` names it already). The states table in OPS.md gains the two.

# A resume that finishes a revert marks the original (item 3)

When a revert run (one made by `revert`, carrying the run it undoes) is completed by `resume`, the original run is marked `reverted` (or `partly-reverted`) exactly as it would have been had the revert applied at once; the revert run itself ends `applied`. Prove it on the fake: a revert that fails on one change, then a resume that finishes it, then `runs` showing the original `reverted`.

# Counters do not make a record stale (item 4)

The behaviour file for `res.partner` (16, 18, 19) names `volatile` fields Odoo maintains itself (`customer_rank`, `supplier_rank`, `message_*`, `activity_*`, and any other counter the source shows the confirms touch: read `sale.order.action_confirm` and `purchase.order.button_confirm` for the rank writes); the runner's `changed-since` comparison leaves a model's `volatile` fields out, beside the fields it already ignores, and the reason it prints when it does hold stays as it is. `product.product` likewise if a confirm touches a counter on it (check). The guide piece writes the sentence.

# Nothing-to-apply runs close (item 8)

A plan with nothing to apply (every row held or skipped, `nothing_to_apply` in `run.json` from `docs/specs/cli-ergonomics.md`) is recorded in state `nothing` (closed: not live, not listed by default, listed by `--state nothing` or `--all`), and `approve`/`apply` of such a run say so and exit 0 without a write. `withdraw` takes several run ids (`oom-ops withdraw --run A --run B`, or a comma list) and `--planned-by X --since T` to withdraw every live planned run of an actor since a time, printing one line each. The states table in OPS.md gains `nothing`.

# Tests and documentation

Offline: `t/45` or `t/49` (the parent hold on the three line models), `t/31` and `t/32` (`failed`, `partly-applied`, `nothing`, the multi-withdraw), `t/34` (the resume marking the original), `t/45` (volatile fields). Live: `t/49-documents-pack-live.t` on 16, 18 and 19 gains the line revert held on the parent, the cancel, the revert applying, and the partner revert no longer held on `customer_rank` (`./scripts/live-proof.sh <S> t/49-documents-pack-live.t`); do not touch records of other stamps (mailing 24, tryout-1015, live-test, OOMT, OOMM, g1015, ag1015, t2-1309, t2b1015, t3-1705, t4-2017, t5-0510, m4guide, oomR*). Docs: OPS.md (the states, the hold, `withdraw`), MAPPER-SPEC section 9 (the line unlink rules per series; the rank bumps), TEST-RESULTS, the run-book's items 1, 2, 3, 4, 8 marked "Done in 0.18" in place, `debian/changelog` under `0.18 UNRELEASED` (open: append). Buckets and holds declared (t/99).

# Out of scope

An archive operation (`primitives-5`); the guide text; 17.
