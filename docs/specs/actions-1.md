---
title: "Odoo's actions through OOM: core.action and core.wizard, with HR behaviour files"
subtitle: "From docs/reviews/hr18-survey-2026-10-16.md, sections 3, 4 and 6.1: 38 Odoo actions on hr18 that OOM could not call, and state written past them"
brand: plain
---

# Where this comes from

The survey found 38 HR functions that are Odoo actions OOM cannot call: leave approve and refuse, expense submit to post, payslip compute and confirm, appraisal confirm, hire, timesheet review, course stages and more (section 4). It also found that `core.import` writes `state` on HR models past those actions (6.1), because the `state-field` hold needs a behaviour file and none exists for `hr.*`.

`docs/PURPOSE.md` says OOM makes Odoo's functions available and the calling program decides when to use them. So this spec adds two general primitives, not a hand-written operation per action. Which actions they may call is declared as data, per model and per module, in behaviour files. A smaller module set has fewer models and fewer actions, and everything present still works.

Read first:
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- the survey, sections 3, 4, 6.1 and 7;
- `lib/Odoo/Ops/Behaviour.pm` and `behaviours/sale.order/18.yaml` (the `state` block, `effects`);
- `lib/Odoo/Ops/Documents/Common.pm` and the sale pack (`plan_state`, `apply_state`, `undo_state`), which is how a state operation works today;
- `lib/Odoo/Ops/Core/Archive.pm`, a simple custom-change operation to copy;
- `lib/Odoo/Ops/Core/Import.pm` (`_state_field_hold`);
- `lib/Odoo/Ops/Runner.pm` (custom changes, read-back);
- `t/49`, `t/50`.

Write documentation as the behaviour stands, with no history (`docs/specs/guide-10.md`'s rule). A sibling spec, primitives-10, fixes empty values and lookups: do not edit `Portable.pm`, `Record.pm` or `Import.pm`'s `_resolve` here.

# core.action

`oom-ops run core.action --set model=M --set record=<id | name=... | ref=...> --set method=NAME [--set records=id,id] [--set context=JSON] [--set args=JSON]`

- The method must be listed for the model in its behaviour file (`actions:` below), or the plan is refused with `refused/unlisted-action`. Its fix names the behaviour file to add it to, and says `oom-ops describe core.action --set model=M` lists the methods. A method starting with `_` is always refused.
- The plan is one custom change per record. It shows the record (id, display name), the method, and the record's state field and value as read now, when the behaviour file names one. The plan does not predict the result.
- Apply calls the method through `execute_kw` on the record ids, with the context. Then it reads the record back and reports the state before and after as a fact, plus what the method returned:
  - nothing, or `true`: reported as that;
  - a window action dict: reported as `Odoo answered with a window: <res_model> (<view_mode>)`. A window means Odoo wants a wizard or shows a record; OOM does not follow it. When the behaviour file names the wizard for that method, the line says to use `core.wizard`.
- If Odoo refuses, the change fails with Odoo's words and `resume` works as for any failed change.
- `revert` of a `core.action` change: when the behaviour file names an inverse action for the method (`undo: action_reset_confirm`), the revert plans that action. Otherwise it is held `irreversible`, naming the method. No guess.

# core.wizard

`oom-ops run core.wizard --set model=<transient> --set for=<model> --set records=<ids or name=...> --set values=JSON --set method=NAME [--set context=JSON]`

- It does what a button in Odoo does: create the transient record with the values and the context the button gives (`active_model`, `active_id`, `active_ids` from `for` and `records`, plus `context`), then call the method on it.
- The wizard model and method must be listed in the target model's behaviour file (`wizards:`). Otherwise the plan is refused with `refused/unlisted-wizard`.
- The plan shows the values, the context and the records. Apply reports what the method returned, as `core.action` does, and reads back the state of the target records before and after.
- `revert` is held `irreversible` unless the behaviour file names an undo for it.

# Behaviour files: actions, wizards, module, state

A behaviour file gains these keys:

```yaml
model: hr.leave
series: 18
module: hr_holidays            # the module that provides the model
state:
  field: state
  written_by: actions          # core.import holds a row that sets it (state-field)
  operations:
  - core.action
actions:
- method: action_approve
  module: hr_holidays
  from: [confirm]
  to: [validate1, validate]
  undo: action_refuse          # only where Odoo has an inverse
  note: needs the acting user to be an employee with the right to approve
wizards:
- model: hr.holidays.cancel.leave
  method: action_cancel_leave
  button: action_cancel
  values: [reason]
```

- `from` and `to` are documentation for the reader and for `describe`. OOM does not refuse on them: Odoo decides.
- `module` on an action lets a module add actions to a model another module provides (`hr_expense_cancel` adds to `hr.expense.sheet`). An action whose module is not installed is listed by `describe` as `not applicable here: module X is not installed` and refused by `core.action` with that reason.
- `state.field` may be any field (`approval_state` on `hr.expense.sheet`). `core.import`'s `state-field` hold reads it, so the four bypasses of survey 6.1 are held.

# The HR behaviour files to write (Odoo 18)

Read each from the 18 source (`./scripts/cluster.sh src 18 <path>`) and from the OCA module source in the cluster (`./scripts/cluster.sh find 18 <pattern>`). Write one file per model, with `actions`, `wizards`, `state` and `module`, for every model in the survey's section 4:
- `hr.leave`, `hr.leave.allocation`;
- `hr.expense`, `hr.expense.sheet`;
- `hr.applicant`, `hr.candidate`;
- `hr.appraisal` (OCA);
- `hr_timesheet.sheet` (OCA);
- `hr.payslip` and `hr.payslip.run` (OCA payroll), with the `hr.payslip.employees` wizard;
- `hr.contract`: no actions; its state is a status-bar write, `written_by: write`, so it is not held;
- `hr.attendance` (overtime);
- `hr.employee` (the departure wizard);
- `hr.work.entry`, `hr.course.schedule`, `hr.shift.planning`, `document.page.history`;
- `gamification.challenge`, `gamification.badge.user.wizard` (on `gamification.badge`);
- `slide.channel`, `survey.survey`.

Include only public methods, and give each its evidence line (source path, and live when you ran it). A method that sends mail says so in its `note`.

# Live proof on hr18

`live-proof.sh hr18 <test>` uses `tmp/ops-hr18.conf`. Add `t/97-hr-actions-live.t`. On records you make under the stamp `act-1016`, never existing ones (the data is a screenshot demo), prove:
- a leave: create, `core.action action_approve` (state read back), `action_refuse`, `action_reset_confirm`;
- an allocation approved;
- an expense sheet: submit, approve, post (or as far as the demo's journals allow, saying where it stopped and Odoo's words);
- a payslip: `compute_sheet` (lines appear, number consumed), `action_payslip_done`, `action_payslip_cancel`;
- an appraisal: confirm and back;
- a timesheet sheet: confirm and done;
- an applicant hired with `create_employee_from_applicant`;
- the leave cancel wizard through `core.wizard`;
- `core.import` of `state` on `hr.leave` held `state-field`;
- `refused/unlisted-action` for a method not listed.

Revert or archive everything after.

Then clear the survey's leftover: leave 100 (`hrs-1016 leave auto`, state `validate`). Cancel it through `core.wizard hr.holidays.cancel.leave`, then revert its import run if it plans clean, or archive what stays. The same for the `calendar.event` it made, if it is still live. Report the end state.

# Tests and checks

- Offline: `t/` tests for `core.action` and `core.wizard` with the fake, covering a listed method, an unlisted one, a private one, a window answer, a refusal from Odoo, revert with and without `undo`, a module not installed, and the `state-field` hold for a behaviour file's `state.field`.
- `./scripts/run-tests.sh --summary`. `t/47` and `t/99` pass. Add the new codes to the guide's section 5 table: that one table edit is allowed.
- Live: `live-proof.sh hr18 t/97-hr-actions-live.t`, and `live-proof.sh 16 t/49-documents-pack-live.t` and the same on 18 (nothing in the sale or account path changed).

Docs: OPS.md (both operations, the behaviour keys), MAPPER-SPEC (one row per HR model with its evidence), TEST-RESULTS, and a `debian/changelog` bullet under `0.24 UNRELEASED` (append). Never touch other stamps (see primitives-10). On hr18 never change or delete an existing record, except the survey's own `hrs-1016` leftovers named above.
