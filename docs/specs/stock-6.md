---
title: "stock-6: what the lab's stock and picking apps lacked (O-12 to O-18)"
subtitle: "From inbox/2026-10-17-oom-lab-stock-and-picking-apps-findings.md, for 0.33. O-19 (speed) is answered by oomd (0.31) and is not built here"
brand: plain
---

Read first:
- the filing;
- the apps' `FINDINGS.md` and packs at `/srv/projects/odoo/oom/lazysite-oom-dev/apps/oom-stock/` and `apps/oom-pick/` (read-only);
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- `lib/Odoo/Ops/Stock/Validate.pm` and `Transfer.pm`;
- `lib/Odoo/Model.pm` (`read`);
- `lib/Odoo/Ops/Runner.pm` (call changes, `verify`) and `Guard.pm` (scope);
- `bin/oom-ops` (`run --json`).

| Ref | Build |
|---|---|
| O-12 | **`stock.validate` takes `backorder = create | cancel`**, with no default when Odoo asks: the caller chooses. When Odoo raises the backorder wizard and the caller gave no choice, the change is held `backorder-choice`, naming the moves short. That is information, not a decision. With a choice, Validate answers the wizard Odoo's own way (`stock.backorder.confirmation` made with the action's context, then `process` or `process_cancel_backorder`). The other wizards stay as they are. Prove both choices live on 16, 18 and 19. |
| O-13 | **`stock.transfer` takes a list of lines** (product, lot, quantity, source package, result package) for one transfer, with the steps unchanged. One line stays as now. This uses the rows parameter type (params-2) on the command line and in the library. Prove it with a package move of a package holding three quants. |
| O-14 | **`Odoo::Model->read`, `browse` and `unlink` coerce numeric-string ids to numbers.** An id that is not a positive integer is refused as `usage`, naming it. The "may lack read rights" hint is given only for an access fault, never for "Database fetch misses ids". |
| O-15 | **A `call` change on a model whose behaviour file names a state field** reads that state back after the call. `action_assign`, `action_confirm` and the like then say `state assigned -> ...` rather than "not verified". A call with an explicit `verify` keeps it. A call on a model with no state field stays "not verified", and says so. |
| O-16 | **A plan's scope is checked at plan time.** After `plan`, OOM lists the (model, method) pairs the plan's changes will call at apply: creates, writes, unlinks, calls, a custom change's declared calls, and read-backs. Any pair outside the operation's declared scope is refused at plan, as `refused/scope`, naming each pair. A custom change declares its apply calls (`calls => [[model, method], ...]`) so it can be checked. A custom change without them is checked at apply as now, and the plan says `scope checked at apply` for it. |
| O-17 | **A custom change says whether it can be undone.** `Operation` gains `undo_custom` documentation, and the plan line of a custom change whose operation has no `undo_custom` ends `revert: none`. `revert` already holds such a change `irreversible`; make the message name the operation. |
| O-18 | **`oom-ops run --json` of a read includes its `fields` block,** as `--schema` prints it. |

# Tests

- **Offline:** each item. For O-16, a plan that calls an undeclared method must be refused at plan.
- **Live on 16, 18 and 19, and hr18 where it applies:**
  - O-12, both choices;
  - O-13, the three-quant package move;
  - O-15, `action_assign` state read-back.

  Stamp records `st6-1018` and remove or cancel them. Do not use `lzs16`.

# Documentation

- `docs/OPS.md` for each item.
- `docs/AGENT-GUIDE.md`: no new line (988 or fewer by `wc -l`; join into an existing line).
- `debian/changelog`: bullets under the open 0.33 entry.
- Rebuild the registry index if modules are added.
- State the behaviour as it stands.
