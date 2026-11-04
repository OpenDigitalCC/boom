---
title: "people-43: activities done, users deleted, rules on existing groups"
subtitle: "mail.activity feedback and done, a quiet activity create, a planned delete of an unused login, and core.access on a group that exists"
brand: plain
---

Read first: `docs/specs/README.md`; the filings `inbox/2026-10-28-mail-activity-done-and-feedback.md`, `inbox/2026-10-29-hr18-13-proof-accounts-archived-and-user-delete.md` (gap), `inbox/2026-10-27-three-gaps-from-the-payslip-access-work.md` (3), `inbox/2026-10-27-non-ascii-set-and-wizard-listing.md` (the 'also found' section on hr18 user settings); `behaviours/mail.activity/*.yaml`; `lib/Odoo/Ops/Core/Action.pm`, `ActionCommon.pm`, `User.pm`, `Access.pm`; the `crm` pack's activity operations.

# P-1: an activity marked done, with or without feedback

`core.action --set model=mail.activity --set method=action_feedback` answers `refused/unlisted-action`: the `mail.activity` behaviour files record effects but list no actions.

- Add `actions` to `behaviours/mail.activity/16.yaml` and `18.yaml` (17 and 19 from source, marked not probed live where so): `action_feedback` (kwargs `feedback`, optional `attachment_ids`) and `action_done`. Each states, from the source of that series, what happens to the activity: deleted, or archived when its type keeps done activities (find the field: `keep_done` on 17 and later, check 16), what is posted on the record's chatter, and that the next activity of a chained type is made (`creates`). The plan of a call reads the activity's type and says which of deleted or archived will happen to that activity.
- Either may be called by the activity's assignee without rights on the record (check the source of each series for the access check, and say what you found). The call runs as the signed-in user or as the person acted for, as every `core.action` does.
- There is no revert for these: the plan says so.
- Offline tests; live on 16 and 18 with a stamped activity assigned to the config user.

# P-2: an activity created without mailing the assignee

The `mail.activity` behaviour already records that create and write of `user_id` mail the assignee unless the context carries `mail_activity_quick_update`. Give the way the caller creates an activity (`core.make` on `mail.activity`, and the CRM pack's activity operation if it creates one) a quiet option that sends that context, the plan stating whether the assignee is mailed. Read the 18 source to confirm the key still holds there, and check whether quiet-43's shared quiet context (being built in parallel in `Odoo::Ops::Context` or near it) should hold it; if so, note that in the commit message rather than editing the other branch's code.

# P-3: delete a user that never did anything

`core.user` has `activate` and `deactivate` and no delete; `core.action` refuses `res.users`. Add `core.user` `delete`: a planned `unlink` of the named logins, per row, as Odoo's own `unlink` on `res.users`. The plan reads each login and says whether it has ever signed in (`login_date` or the log table the series keeps) and its linked partner and employee; Odoo decides, and a row Odoo refuses (records that depend on it, the superuser, the current user) is reported with Odoo's text and the rest go on, as the per-row pattern elsewhere does. The partner Odoo leaves behind is named in the result. There is no revert; the plan says so, and the run records the before-image of each user read at plan time. Refuse `delete` of the config's own login and of the admin user (id 2 or `base.user_admin`) with a refusal code. Offline tests; live on 16 and 18 with a stamped login made and deleted in the test.

# P-4: rules and access rows on an existing group, and a group category

Roles can create groups with their own access rows and rules but cannot attach a rule to an existing group, such as Payroll / Officer. Let a role file name an existing group by xml id as the target of rules and access rows, alongside the groups it creates. The plan names the group with its xml id and display name; the revert removes only what the role added, never the group. Refuse a group xml id that does not exist with its name.

`core.access` could not create a group category with the admin config (filing 2026-10-27). Reproduce offline from the code path (`ir.module.category` create) and on 16 live, find why, and fix it or report the refusal with Odoo's text and a fix line.

Offline tests for both; live on 16 with a stamped role.

# Tests and documentation

- Offline tests in `t/165-people43.t`; live in `t/166-people43-live.t`, gated, on 16 and 18 (the cluster instances). The hr18 key login is archived, so do not rely on `live-proof.sh hr18`.
- The full offline suite passes (`./scripts/run-tests.sh --summary`), t/47 included (new refusal codes where it says).
- `docs/OPS.md` for the new verb and options; `docs/AGENT-GUIDE.md` only where an existing line changes (cap 988 lines); `debian/changelog` under the open 0.43 entry.
