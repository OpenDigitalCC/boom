---
title: "Name what an Odoo action created, so the caller can decide what to do with it"
subtitle: "The owner's ruling of 2026-10-17: a revert cannot take back records an action made as a side effect; OOM names them and the caller decides"
brand: plain
---

# Where this comes from

`core.action` and `core.wizard` call Odoo's own methods. Some of those methods create records as a side effect:
- `hr.expense` `action_submit_expenses` makes an `hr.expense.sheet`;
- `hr.applicant` `create_employee_from_applicant` makes an `hr.employee`;
- posting an expense sheet makes an `account.move`.

On hr18 the 0.24 live runs left such records behind: an empty draft expense report (16) and posted bills. OOM did not say they had been made. A revert plans the entry's `undo`, or holds `irreversible`, and says nothing of them either.

The owner ruled on 2026-10-17 that OOM names what was created, so the caller can decide what to do. This is a fact, not a decision (`docs/PURPOSE.md`). OOM does not delete, archive or cancel these records itself. It reads what Odoo made and says so, in the apply result, in the journal, in `runs show`, in the revert plan and in the audit line.

Read first:
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- `docs/specs/actions-1.md`;
- `lib/Odoo/Ops/Core/Action.pm`, `Wizard.pm` and `ActionCommon.pm` (`answer`);
- `lib/Odoo/Ops/Behaviour.pm`;
- the HR behaviour files under `behaviours/`;
- `lib/Odoo/Ops/Runner.pm` (custom changes, the journal, `revert_plan`);
- `t/97-hr-actions-live.t`.

A sibling spec, audit-1, adds the `action` audit event. Its `created` key is filled from this spec's result. Agree the key name (`created`, a list of `{ model, id, name }`) and nothing else. Do not edit `Audit.pm` here.

# Behaviour files: creates

An `actions:` or `wizards:` entry gains `creates:`, a list of the models the method is known to create records in, each with its evidence:

```yaml
actions:
- method: create_employee_from_applicant
  creates:
  - model: hr.employee
    link: employee_id        # optional: the field on the target that points at what was made
  evidence: ...
```

Add `creates:` to every HR entry for which the 0.24 live runs or Odoo's source show a record being made, with the evidence line. The entries are at least: expense submit (`hr.expense.sheet`, link `sheet_id`), hire (`hr.employee`, link `employee_id`), sheet post (`account.move`, link `account_move_ids`, the field on 18). Check each against the 18.0 source and a live run. Do not list an entry from memory.

# How OOM finds what was made

For each model in `creates:`, at apply:
1. Before the call, read the highest id in that model, with `active_test` off.
2. Make the call.
3. Search that model for ids above the one read, with `create_uid` equal to the session's uid. Read `display_name`, and the state field when the model's behaviour file names one.

Those records are reported as **made by this login in M while the action ran**. The words are exact. A record another process made as the same login in the same moment would also match, and the line does not claim more than that.

Also:
- When the entry names a `link`, the target's read-back value of that field is reported beside them (`employee_id set to hr.employee 47`). A record named by the link that is not in the search result is reported as **linked, not made in this call**.
- When Odoo's answer is a window naming a `res_id` in a model the search covered, nothing more is said. When the model is one the search did not cover, the line adds `Odoo's answer names M <id>`. It does not say the record was made.
- Transient models (`_transient`, read from `ir.model`) are never reported. The wizard's own record is not news.
- An action with no `creates:` entry reports nothing new. The plan line says `creates: not listed`, so a caller can tell "nothing listed" from "nothing made".

# Where it is stated

- **Apply result and printed output:** one line per change, `made: hr.expense.sheet 16 (EX0016, draft)`. In `--json` the change carries `created: [ { model, id, name, state } ]`.
- **The journal** keeps `created` on the change, so `runs show` and a later revert can read it.
- **Revert plan:** a `core.action` change that made records lists them on its line, whether the revert plans an undo or holds `irreversible`. For example: `irreversible: action_submit_expenses; Odoo made hr.expense.sheet 16 (EX0016, draft) when it ran; the revert does not remove it`. The plan's notes end with one line per model listing the ids. A revert never plans a change to those records.
- **`runs show`** lists them under the change.
- **The audit** `action` event carries `created` (audit-1).

The guide adds one paragraph to its section 4.1. The records an action made are named. Whether to keep them, cancel them through their own action (`core.action`), or archive them (`core.archive`) is the caller's choice. Odoo refuses to delete some of them, such as a posted entry.

# Tests

- Offline: extend the HR actions test file, or add one, against FakeOdoo. Give the fake `create_uid` on create, and a method that creates a record in another model. Cover:
  - one record made;
  - none made;
  - a record made by another uid (not reported);
  - a link pointing at an older record ("linked, not made in this call");
  - a window `res_id` outside the searched models;
  - a transient model ignored;
  - `creates: not listed`;
  - the revert plan line and notes;
  - `runs show`.
- Live on hr18 (`tmp/ops-hr18.conf`). hr18 is for testing only now, so its records may be changed:
  - expense submit names the sheet;
  - hire names the employee;
  - the revert plan of each lists them;
  - the test then removes what it made through Odoo's own actions where it can, and lists the rest in its `LEFT` line.

  Posting stays behind `ODOO_OOM_LIVE_POSTS=1`.
- `./scripts/live-proof.sh hr18 t/97-hr-actions-live.t` and the HR files, plus the usual 16, 18 and 19 files.

# Documentation

- `docs/OPS.md`: the `core.action` and `core.wizard` sections describe `creates:` and the `made:` line.
- `docs/AGENT-GUIDE.md` section 4.1: the paragraph above. Keep under the 990-line cap.
- `docs/use-cases/hr.md`: the expense and hire steps show the `made:` line from the live run.
- `docs/MAPPER-SPEC.md` section 9: a row per `creates:` fact, with its evidence.
- `debian/changelog`: bullets under the open entry.
- State the behaviour as it stands, with no history.
