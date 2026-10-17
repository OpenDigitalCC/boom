---
title: "HR coverage on 18: the remaining Odoo actions in the installed modules, and the functions not yet tried"
subtitle: "The owner's ruling of 2026-10-17: extend HR coverage in 0.26 to every installed HR module's actions; OOM may be used by its first external project"
brand: plain
---

# Where this comes from

On hr18 (Odoo 18, 285 modules), OOM 0.24 lists 60 actions and 13 wizards across 16 modules (actions-1). A comparison on 2026-10-17 of the installed modules against the behaviour files found Odoo actions that change a record's state but are not listed, and HR functions the survey (`docs/reviews/hr18-survey-2026-10-16.md`) marked NOT TRIED. The owner ruled that 0.26 covers them. OOM may soon be used by an external project, so every entry must be proved, documented in the shipped HR use case, and stated as it stands.

This spec builds on actions-1 and actions-2: the `creates:` key and the `made:` line exist. Use them on every entry here that makes a record.

Read first:
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- `docs/specs/actions-1.md` and `actions-2.md`;
- `lib/Odoo/Ops/Core/Action.pm`, `Wizard.pm` and `ActionCommon.pm`;
- the HR behaviour files under `behaviours/`;
- `docs/use-cases/hr.md`;
- `t/97-hr-actions-live.t`.

The OCA source is under `/srv/projects/odoo/hosting/odoo-cluster/custom/odoo18` (read-only). Odoo's core source is in the odoo18 image.

# Actions to list

For each row, read the module's source and list the methods that change state or make a record. Give each its `module`, `from`, `to`, `undo` (only when Odoo has an inverse action), `wizard` (when the method answers with one), `creates` and `evidence` (source path and the live test). Methods that only open a screen (`action_open_*`, `action_view_*`, `action_get_*_view`) are not listed, and the behaviour file's `note` says so in one line.

```datatable
columns: Area | Modules | Model(s) | Functions
widths: 2.5cm | 4.5cm | 3.5cm | X
bold: 1
---
Expenses | `hr_expense` (core), `hr_expense_payment`, `hr_expense_invoice` | `hr.expense.sheet`, `hr.expense` | approve, post the report (`action_sheet_move_post`), register payment (the payment wizard), create an invoice from an expense, cancel
Advances | `hr_expense_advance_clearing` | `hr.expense.sheet`, `hr.expense` | post an advance, clear it against expenses, register its payment and its return
Petty cash | `hr_expense_petty_cash` | `hr.expense.sheet`, `petty.cash` | post a report paid from petty cash
Exceptions | `hr_expense_exception`, `base_exception` | `hr.expense.sheet` | submit and confirm past an exception, and the exception wizard
Approval steps | `base_tier_validation`, `hr_expense_tier_validation` | `hr.expense.sheet`, `tier.review` | request validation, validate, reject, restart (the methods these modules name, which are not `action_*`)
Contracts | `hr_contract` (core), `hr_contract_renew`, `hr_contract_update_overtime` | `hr.contract` | the contract's state (find whether Odoo 18 changes it by action or by write, and set `state.written_by` from that fact), renew, update overtime
Public holidays | `hr_holidays_public` | `hr.holidays.public`, its wizard | validate, and the wizard that creates the next year's holidays
Resource booking | `resource_booking` | `resource.booking` | confirm, schedule, unschedule, cancel
Payroll documents | `hr_payroll_document` | the send wizard | send payslips out (on hr18 there is no mail server: prove that the wizard runs and what it queues, nothing more)
Payroll accounting | `payroll_account` | `hr.payslip` | confirm and cancel with accounting: check that the entries already listed hold with this module installed, and add `creates: account.move`
Timesheet timers | `project_timesheet_time_control` | `account.analytic.line`, `project.task` | start, stop, resume
Timesheet autodraft | `hr_timesheet_sheet_autodraft` | `hr_timesheet.sheet` | the autodraft method, when it can be called on records (if it runs only from a cron, a note saying so)
Attendance | `hr_attendance` (core) | `hr.employee`, `hr.attendance` | check in and check out for an employee, when Odoo offers that as a method (`_attendance_action_change` is private: when only a private method exists, a note says so and nothing is listed)
```

A row whose module turns out to offer no public method that changes state ends with a one-line note in the behaviour file saying so, with evidence. Nothing is listed from memory.

# Functions not yet tried

Prove these live with the primitives that exist (`core.import`, `core.read`, `core.configure`, `core.attach`), and write each into `docs/use-cases/hr.md` with the command and its answer:
- resume lines (`hr.resume.line`);
- shift planning creation (`hr.shift.planning`): the model has no name field, so give it the stamp through a related record or state how the test finds its own;
- recruitment skills and survey (`hr_recruitment_skills`, `hr_recruitment_survey`);
- time-off settings, accrual plans, public holidays (`hr_holidays_settings`, `hr.leave.accrual.plan`);
- HR settings through `core.configure`;
- a file into DMS (`dms.file`) and into an employee's documents (`hr_employee_document`, `hr_dms_field`) through `core.attach` or `core.import`, whichever OOM's docs say applies. If neither applies, report what fact is missing and stop there.

A function that does not work is a finding: say which fact is missing or wrong, and fix it inside this spec only when the fix is a fact (a wrong message, a missing listing). A request for OOM to decide goes in the report, not the code.

# Tests

- Offline: extend the HR test files for the new behaviour entries (each entry loads, refusals name the file, `creates:` read), with FakeOdoo where an action needs to be simulated.
- Live on hr18 (`tmp/ops-hr18.conf`). hr18 is for testing only now, so its records may be changed. Stamp every record. Each listed action gets one round trip: plan, apply, read back, revert or note. Posting and payment run only with `ODOO_OOM_LIVE_POSTS=1`. Run the file once with it set, as the proof, and record what was left. Without it the file must pass and leave nothing it can remove.
- `./scripts/live-proof.sh hr18` with the HR files, and the usual 16, 18 and 19 files.

# Documentation

- `docs/use-cases/hr.md`: every new action and function in its area, with the command and Odoo's answer from the live run. The page states what OOM covers on 18 as it stands, and says once that HR behaviour files exist for 18 only.
- `docs/OPS.md`: none, unless an operation changes.
- `docs/MAPPER-SPEC.md` section 9: a row per new fact, with evidence.
- `docs/AGENT-GUIDE.md`: only if a general rule changes; keep under its cap.
- `debian/changelog`: bullets under the open entry.
- State the behaviour as it stands, with no history.
