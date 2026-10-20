---
title: "helpdesk-2: the helpdesk service login never deletes; a raised ticket gets the portal's email"
subtitle: "Owner rulings, 2026-10-20, after helpdesk-1"
brand: plain
---

Read first: `docs/PURPOSE.md`, `docs/specs/README.md`, `docs/specs/helpdesk-1.md`, the helpdesk survey rows in `docs/MAPPER-SPEC.md` section 9, `lib/Odoo/Ops/Helpdesk/`, `t/130`, `t/131`, `t/132`, and `docs/specs/shop-3.md` (the shop's never-delete rule, the model to follow).

# Rulings

1. **The follower rule stays as OCA ships it.** OOM changes nothing there. `t/131` keeps its labelled FINDING.
2. **Never delete.**
   - The helpdesk service login runs as "User: Team tickets" (`helpdesk_mgmt.group_helpdesk_user_team`), a member of each team it serves.
   - The undo of `helpdesk.raise` moves the ticket to the team's closed stage, or the first closed stage if the team has none of its own. It never deletes, and the revert plan says so.
   - The same applies to any other helpdesk operation whose undo would delete a ticket.
3. **A raised ticket gets the portal's acknowledgement.** On 16 the module's portal form sets `stage_id` at create, so the stage's mail template fires. `helpdesk.raise` sets the team's first stage at create in the same way on 16 and 18, so the customer gets the same email the portal sends. Prove it reaches the cluster's mail catcher on both series.

# Also

- Run the mail-catcher assertions that helpdesk-1 could not, because the catcher was hung then and has since been restarted. Reply mail and close mail should reach the catcher on 16 and 18.
- Make the live tests' service login "User: Team tickets" with team membership. They currently use "User". Record the record-rule cache fact from helpdesk-1: team membership is not seen until a group of the user is written.

# Tests and documentation

- Offline: the never-delete revert and the first stage at raise.
- Live: on demo16 and demo18, one series at a time. Remove what the tests make.
- `docs/OPS.md`, `docs/TEST-RESULTS.md`, `debian/changelog` under the open 0.38 entry.
- No `docs/AGENT-GUIDE.md` line; it is at its cap.

# Addendum (owner, 2026-10-20): `helpdesk.create` sends the first stage too

An operator's `helpdesk.create` sets the team's first stage in the create, exactly as `helpdesk.raise` does (the same order as `_get_applicable_stages`, the plan line naming the template or saying there is none), unless the caller names a `stage`. On 16 this is what makes the acknowledgement go; on 18 Odoo already does it, and the behaviour is now the same on both. The module fix that would make this unnecessary is written up in `/srv/projects/odoo/oca/module-fixes/helpdesk/003-16-api-ticket-gets-no-stage-mail.md`. Live on demo16 and demo18: an operator-made ticket's acknowledgement reaches the catcher.
