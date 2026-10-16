---
title: "An administrator may undo another user's run on the same instance"
subtitle: "Owner ruling, 2026-10-16: 'yes, admin can reverse user change'. From the eighth try-out's leftover (a mailing operator's partly-applied subscribe run that the admin config could not revert)"
brand: plain
---

# Where this comes from

A journal is bound to its instance and its login: `Runner::revert_plan` (and `resume_plan`, and `apply` of a plan) compare url, db and login, and refuse `refused/instance` when they differ. The eighth try-out's mailing operator left a `partly-applied` subscribe run, `20261016170511-mailing.subscribe`, in the registry of `/srv/projects/odoo/oom/tmp/ops-local16.conf`. The operator user is now deactivated, so nobody can revert it, and the run stays open.

The owner ruled: an administrator may reverse another user's change.

Read first:
- `docs/specs/README.md`;
- `lib/Odoo/Ops/Runner.pm`: the instance check, `revert_plan`, `resume_plan`;
- `lib/Odoo/Ops/Runs.pm`: the run record, `planned_by` and `applied_by`;
- `lib/Odoo/Ops/Core/Doctor.pm` `_has_group` and `lib/Odoo/Ops/Core/Rights.pm` (`@ADMIN`): how OOM asks whether the user is an administrator;
- `lib/Odoo/Tools/Mailshot.pm` `cleanup` (it names the run's owner and keeps it since 0.22);
- `t/34`, `t/50`, `t/46`.

# The rule

`revert` of a journal made by another login on the same url and db is allowed when the reverting user is an administrator, meaning a member of `base.group_system` as Odoo answers at plan time (`has_group`). Otherwise it stays `refused/instance`, with a fix line that says an administrator's config may revert it.

The same holds for `resume` of a revert. A `resume` of an ordinary apply stays bound to its login. That is finishing someone else's write, not undoing it, and the ruling does not cover it. A different url or db is always refused.

When the rule lets an administrator revert another login's run:
- The plan says so in a note: `this run was applied by <login>; you revert it as an administrator (<your login>)`.
- The revert's run record carries `reverted_for: <login>`.
- The audit line of each write names both logins.
- The original run reads `reverted` (or `partly-reverted`) as for its own login.

# cleanup

`oom-mailshot cleanup` with an administrator's config reverts the subscribe runs of the stamp made by another login, as it does its own. It no longer keeps them with the owner's name. Without administrator rights it keeps them as 0.22 does now.

# Tests

- Offline: `t/50` or `t/34`.
  - A journal of login A, reverted by login B with `base.group_system`, is planned with the note and applied. The original reads `reverted`.
  - The same by B without the group is refused, with the new fix line.
  - A different db is refused either way.
  - `resume` of an apply by another login is refused.
- `t/46`: cleanup by an administrator reverts another login's subscribe run.
- Live on 16: in the mailing-operator block of `t/83` or `t/85`, the operator makes a subscribe run under the test's stamp, and the admin config reverts it. Run `./scripts/live-proof.sh 16 t/85-mailing-live.t t/83-mailshot-tool-live.t`.
- Then, with `/srv/projects/odoo/oom/tmp/ops-local16.conf`, revert the try-out's leftover run `20261016170511-mailing.subscribe` (stamp `t8-1016`; you may touch `t8-1016` records for this only). Use `--check` first, then approve and apply. Report what it did, and that the run reads `reverted` or `partly-reverted`.

# Documentation

- OPS.md: the rule.
- The guide: section 6, where revert is described. Add one sentence: an administrator's config may revert another user's run on the same instance, and the plan says whose it was.
- TEST-RESULTS.
- `debian/changelog` under `0.22 UNRELEASED`: append a bullet, keep the others.

Never touch other stamps on demo16: mailing 24, tryout-1015, live-test, OOMT, OOMM, g1015, ag1015, t2-1309, t2b1015, t3-1705, t4-2017, t5-0510, t6-1016, t7-1016, m5r-1016, m4guide, oomR*, oomA*, r3p*, HR Demo. Buckets and holds declared (t/99).
