---
title: "0.28 cleanup: the six follow-ups F1 to F6"
subtitle: "The owner's ruling of 2026-10-17: the small follow-ups from the 0.25 to 0.27 build reports go into 0.28 as one piece"
brand: plain
---

# The items

| Ref | What | Where it came from |
|---|---|---|
| F1 | List the timer methods on `project.project` (`button_start_work`, `button_end_work`, `button_resume_work`, and the `hr.timesheet.switch` wizard if it applies), with source evidence and a live run. They are the same `project_timesheet_time_control` mixin as `project.task`. | actions-3 part B, finding 7 |
| F2 | List `hr.expense` `action_split_wizard` (and the split wizard's own method) and `action_approve_duplicates`, with source evidence and a live run. Name what the split makes (`creates:`). | actions-3 part A |
| F3 | A `wizards:` entry may be `on: model`, the same rule as for actions (actions-4): `core.wizard` creates the transient and calls its method with no target records, when the entry says so. Build it only with a real entry to list. Search the installed HR, stock, sale and account modules on 18 for a wizard whose button is not tied to a record. If none exists, write the finding in the report and in `docs/MAPPER-SPEC.md` section 9, and build nothing. | actions-4, not done |
| F4 | `t/35-core-user-live.t` and `t/87-accounts-live.t` cannot run on hr18, because `tmp/ops-hr18.conf` is a password config. Make each test skip with a clear reason when its config has no API key, or take the key path from a second config the way `live-proof.sh` finds the session config. Do not add a key to `ops-hr18.conf`, and do not print it. | keys-1 and session-2 reports |
| F5 | `t/58-audit-live.t` archives what it cannot delete and leaves it on hr18 (`hr.leave` 149, `hr.leave.type` 69, `hr.employee` 181, `res.users` 121 at the last run). Remove its records through Odoo's own actions in order (refuse and reset a leave before its delete, a user's partner after the user). Then delete what the earlier runs left, by its stamp only. The `LEFT` line ends `nothing`. | keys-1 report |
| F6 | `core.doctor` says "applied with N failed and M not attempted" for a run that stopped at a failure. Say what the registry says: the run's state (`failed`, `partly-applied`) and the counts, in the words `runs` uses. | 0.18 runner report |

# Rules

Read `docs/PURPOSE.md` and `docs/specs/README.md` first. These are facts and listings only, so make no decision for the caller. Each listing needs source evidence (the OCA tree under `/srv/projects/odoo/hosting/odoo-cluster/custom/odoo18`, core in the image) and a live run on hr18. hr18 is a test instance. Stamp everything and leave nothing.

# Tests and documentation

- Offline tests for F3 (if built) and F6. Behaviour-file loading covers F1 and F2.
- Live: the HR files on hr18, and the usual files on 16, 18 and 19.
- Update `docs/OPS.md` where behaviour changes, `docs/use-cases/hr.md` for F1 and F2, and `docs/MAPPER-SPEC.md` section 9.
- Add bullets under the open 0.28 entry of `debian/changelog`.
- State the behaviour as it stands, with no history. `docs/AGENT-GUIDE.md` stays at or under 990 lines (it is 988).
