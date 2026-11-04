---
title: "revert-43: a revert that cannot happen or would harm is said before it is made, and side records are named"
subtitle: "The default-user template, a sealed journal, the payslip undo on hr18, and the records Odoo makes alongside an import or a send"
brand: plain
---

Read first: `docs/specs/README.md`; the filings `inbox/2026-10-27-non-ascii-set-and-wizard-listing.md` (F2 and the 'also found' sections on posted pay history, the pulse survey and hr18 user settings) and `inbox/2026-10-27-time-zones-in-mapping-and-records-odoo-makes-on-import.md` (F3 and "seen, not yet reproduced"); `lib/Odoo/Ops/Runner.pm` (`revert_plan`), `lib/Odoo/Ops/Runs.pm`, `lib/Odoo/Ops/Behaviour.pm`, `lib/Odoo/Ops/Core/Import.pm`, `lib/Odoo/Ops/Core/ActionCommon.pm` (how `core.action` reports what an action made); `behaviours/hr.payslip/18.yaml`.

OOM states facts; the caller decides. Where a revert would cause harm, the plan says so in Odoo's terms and names what would happen; refuse only where the spec says refuse.

# R-1: reverting a write to the default user template

Odoo 18 copies every group added to the default user template onto every internal user (read the source: `res_users`, `res.groups` write of `users`/`implied_ids`, the template `base.default_user` and how 18 propagates; check 16 too). A revert of a write that removed groups from the template puts them back, and Odoo then hands them to every internal user. the filing had such a run of 39 groups.

- When a revert plan (`revert --check` and `revert`) would write groups back onto the default template (find the template by xml id per series, not by name), it refuses with `refused/template-groups-propagate`, naming the groups and the count of internal users who would receive them, and a fix that tells the caller to add the groups they actually want explicitly. Record the propagation as an effect in a `res.users` (or `res.groups`) behaviour file for 18, and for 16 if 16 behaves alike.
- The same check applies to a forward write through `core.access` or `core.user` that adds groups to the template: the plan states the propagation with the count; it is not refused.
- Offline test with the fake holding a template user and three internal users.

# R-2: a sealed journal's hash seal

`revert --check` planned the revert of a journal's "secure posted entries with hash" setting, which Odoo refuses once entries are sealed. Read the 16 and 18 source (`account.journal` `restrict_mode_hash_table` and its write check). Record in the `account.journal` behaviour files that the setting cannot be turned off once a hashed entry exists, and have the revert plan hold that change (`hold`, with the reason in Odoo's own words) instead of planning a write that will fail. Offline test.

# R-3: the payslip undo on hr18

`behaviours/hr.payslip/18.yaml` names `action_payslip_draft` as the undo of `action_payslip_done`. On hr18, rules 477 to 480 now make Odoo refuse resetting a payslip with an entry to draft. Read those rules on hr18 (read-only, through `core.read` with `tmp/ops-hr18.conf`; they are `ir.rule` or server constraints, find out which) and decide from the evidence whether they are hr18 configuration or module behaviour. Update the behaviour file's note and undo for the case with an entry (the plan then says the undo is refused where an entry exists), with evidence lines in the file's style. Update `t/59-hr-expense-flow-live.t` so that with `ODOO_OOM_LIVE_POSTS=1` it expects the refusal on an instance that has those rules, rather than failing.

# R-4: the records Odoo makes alongside an import or an action are named

- `core.import`: creating `hr.employee` also made `res.partner` and `resource.calendar` rows; creating `hr.attendance` made `hr.attendance.overtime` rows. After apply, find the records each created row brought into being where the behaviour file names them (add a `creates` list to the `on: create` effects in the behaviour files for `hr.employee` 16 and 18 and `hr.attendance` 18, with evidence), name them in the run's apply summary and journal, and have `revert` list them as left behind (or remove them where the behaviour file says the revert may). Follow how `core.action` reports `creates` for an action.
- `survey.invite` (`action_invite`) and the applicant's Send Interview window on 18: list the window for `hr.applicant` in its behaviour file so `core.wizard` reaches it without a hand-built context, and give both `creates` lists (one `survey.user_input` per person, the mails) so the run names them and a revert lists them.
- The overtime left after an attendance revert: reproduce on 18 with a stamped employee; if Odoo leaves the overtime holding the reverted hours, record it as an effect in the `hr.attendance` behaviour file and have the revert plan say so. If it does not reproduce, say so in the commit message.
- Offline tests for each with the fake.

# Tests and documentation

- Offline tests in `t/161-revert43.t`; live in `t/162-revert43-live.t`, gated, on 16 and 18 (the cluster instances). The hr18 key login is archived, so do not rely on `live-proof.sh hr18`; reads of hr18 for R-3 use `tmp/ops-hr18.conf` and write nothing.
- The full offline suite passes (`./scripts/run-tests.sh --summary`), t/47 included (add new refusal codes where it says).
- `docs/OPS.md` where behaviour changes; `docs/AGENT-GUIDE.md` only where an existing line changes (cap 988 lines); `debian/changelog` under the open 0.43 entry.
