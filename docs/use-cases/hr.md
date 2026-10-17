---
title: "HR through OOM"
subtitle: "Employees, time off, attendance, timesheets, expenses, recruitment, contracts, payroll, appraisals, skills, courses, knowledge and badges: the reads, the imports and Odoo's own actions"
brand: plain
---

# The question

A program has to do what an HR officer does in Odoo: add an employee, book a leave, approve it, open a payslip, confirm an appraisal. OOM makes the same functions available outside Odoo. It reads what Odoo holds, loads records keyed by their natural fields, and calls the method behind each button. What the program does with them, and when, is its own: "approve after a manager says so" is the caller's rule, and OOM carries none. `docs/AGENT-GUIDE.md` (section 4.1) has the plan, the apply and the revert of an action; `docs/OPS.md` has every parameter.

All the commands below were run on hr18 on 2026-10-16: Odoo 18 with the HR modules installed (the Odoo HR apps, the OCA payroll, appraisal, timesheet sheet, course and shift modules), a screenshot demo whose existing records were not changed. Every record the runs made carries the stamp `g11-1016` and was reverted. `C` is the ops config. Ids are the ones that instance gave. Output is trimmed to the lines that matter.

The steps for public holidays, accrual plans, resume lines, shift plans, candidate skills and surveys, timers, autodraft sheets, attendance, a contract's renewal and overtime, HR settings and files were run on hr18 on 2026-10-17 under the stamp `hx2-1017`, with the same `C`; the records they made were taken away at the end. The HR behaviour files exist for Odoo 18 only: on another series `core.action` finds no HR method listed and refuses it by name, while reads, imports and attachments work as on any model.

# Three things serve every area

- **Reads.** `core.read` takes `model`, a JSON `domain`, `fields`, `ids`, `limit`, `order` and `archived=1`. A many2one is its id and `<field>_name`. An empty value is `null`. A boolean is `1` or `0`.
- **Imports.** `core.import` loads rows in Odoo's field names, keyed by the fields `key` names. A key is one or more char, integer, date, datetime or many2one fields (a leave is `employee_id,request_date_from`, an attendance `employee_id,check_in`). A related record is named by the field `lookup` says (`{"employee_id":"name"}`; `id` to give an id). A name that matches more than one record is held `ambiguous`. A second run of the file is all `unchanged`. An import never writes a state that Odoo changes by a method: that row is held `state-field`, naming `core.action`.
- **Actions.** `core.action` calls a method a model's behaviour file lists. `core.wizard` creates a wizard's transient record and calls its method. `oom-ops describe core.action --set model=M --conf C` lists the methods of a model with their states, their `undo` and their module, and `oom-ops list --conf C` ends with all of them. A revert follows the `undo` the file names, and holds `irreversible` when it names none.

The HR modules differ from one server to the next. A model or a method whose module the server lacks is `not applicable here: module X is not installed`, refused `not-applicable`, and the rest works. `oom-ops list --conf C` says which apply on this server.

```bash
oom-ops doctor --conf $C
oom-ops list --conf $C
oom-ops run core.read --conf $C --set model=fleet.vehicle
```

```text
info    module.fleet               module fleet: not installed; not applicable here: fleet.vehicle
ok      module.hr_holidays         module hr_holidays: installed
...
core.action methods (a behaviour file lists them; oom-ops describe core.action --set model=M --conf F)
  hr.leave action_approve                          applies
  hr.leave action_validate                         applies
oom-ops: refused/not-applicable: core.read: model fleet.vehicle is not on this server: module fleet is not installed
fix: install the module on this server, or leave the call to a server that has it
```

On a plain 18 without `hr_holidays`, `core.action` and `core.read` of `hr.leave` are refused the same way: `model hr.leave is not on this server: module hr_holidays is not installed`. `core.check pack=hr` is a `usage` error: OOM has no HR pack, and `core.read`, `core.import` and `core.action` reach the models.

# Employees

Read:

```bash
oom-ops run core.read --conf $C --set model=hr.employee --set fields=name,job_title,department_id,active --set limit=5
```

```text
    { "active" : 1, "department_id" : 2, "department_id_name" : "Operations", "id" : 2, "job_title" : "Operations Manager", "name" : "Alice Archer" },
    { "active" : 1, "department_id" : 2, "department_id_name" : "Operations", "id" : 3, "job_title" : "Operations Analyst", "name" : "Bruno Castell" },
    ...
  "count" : 5, "limit_reached" : true, "model" : "hr.employee"
```

Import: key `name`, the department and the job named by `name`. A row is `{"name":"g11-1016 Employee","job_title":"Tester","department_id":"Operations","job_id":"Operations Analyst","work_email":"employee@g11-1016.example.com"}`. A second file with `on_match=overwrite` changes the fields it carries (an empty value in a row is never written and never clears).

```bash
oom-ops run core.import --conf $C --set model=hr.employee --set key=name --set rows=employee.jsonl --set 'lookup={"department_id":"name","job_id":"name"}'
oom-ops run core.import --conf $C --set model=hr.employee --set key=name --set rows=employee2.jsonl --set on_match=overwrite
```

```text
  will write  1    create: 1
  hr.employee: 1 rows, keyed by name; on match: fill
created:
  hr.employee: 46
  will write  1    update: 1
  hr.employee: 1 rows, keyed by name; on match: overwrite
written:
  hr.employee: 46
```

Odoo makes a contact (`res.partner`) with the employee. The revert of the import removes the employee and leaves the contact. A revert is held `referenced` while a record that restricts the delete points at the employee (an expense report, a leave): `1 hr.expense.sheet row(s) point at hr.employee 46 through employee_id with ondelete restrict, so Odoo would refuse the delete; remove or repoint them first`.

Actions: the employee has no method in its file. The departure is a wizard, `hr.departure.wizard`, and `core.wizard` runs it. It writes `departure_reason_id`, `departure_date` and `departure_description` (Odoo adds an inactive attendance record when the date is written). `core.archive` and `core.unarchive` archive and restore an employee through Odoo's own action.

```bash
oom-ops run core.wizard --conf $C --set model=hr.departure.wizard --set for=hr.employee --set records=46 --set 'values={"departure_reason_id":1,"departure_date":"2027-06-30","departure_description":"g11-1016"}' --set method=action_register_departure --check
```

```text
changes:
  hr.departure.wizard action_register_departure for hr.employee 46 (g11-1016 Employee); values {"departure_date":"2027-06-30","departure_description":"g11-1016","departure_reason_id":1}; context {"active_id":46,"active_ids":[46],"active_model":"hr.employee"}
checked only: no run was recorded and nothing was written
```

# Time off

Read the leave types, the leaves and the allocations with `core.read` on `hr.leave.type`, `hr.leave` and `hr.leave.allocation`. A type says how it is validated (`leave_validation_type`: `no_validation`, `hr`, `manager` or `both`) and whether it needs an allocation (`requires_allocation`).

Import a leave: key `employee_id,request_date_from`, the employee and the type by `name`. A row is `{"employee_id":"g11-1016 Employee","holiday_status_id":"Sick Time Off","request_date_from":"2027-03-09","request_date_to":"2027-03-09","private_name":"g11-1016 sick day"}`. The leave is made in `confirm`. A second run finds each row by employee and date (`skip 2 unchanged: 2`). An allocation is keyed by `name`: `{"name":"g11-1016 allocation","employee_id":"g11-1016 Employee","holiday_status_id":"Compensatory Days","number_of_days":2,"date_from":"2027-01-01"}`.

```bash
oom-ops run core.import --conf $C --set model=hr.leave --set key=employee_id,request_date_from --set rows=leave.jsonl --set 'lookup={"employee_id":"name","holiday_status_id":"name"}'
oom-ops run core.import --conf $C --set model=hr.leave.allocation --set key=name --set rows=alloc.jsonl --set 'lookup={"employee_id":"name","holiday_status_id":"name"}'
```

```text
created:
  hr.leave: 113 114
created:
  hr.leave.allocation: 41
```

Actions on a leave: `action_approve` (undo `action_refuse`), `action_validate` (undo `action_refuse`), `action_refuse` (undo `action_reset_confirm`), `action_reset_confirm`, and `action_cancel`, which answers with the cancel wizard's window. On an allocation: `action_approve`, `action_validate`, `action_refuse` and `action_set_to_confirm`. Odoo records the acting user's employee as the approver, and a type with two approvals moves to `validate1` first. Refusing a leave mails the leave manager. The wizard that cancels is `hr.holidays.cancel.leave` (`action_cancel_leave`, value `reason`, undo `action_reset_confirm`); Odoo cancels only a leave of the acting user's own employee that is validated and starts today or later. The guide shows that run.

```bash
oom-ops run core.action --conf $C --set model=hr.leave --set record=113 --set method=action_approve
oom-ops run core.action --conf $C --set model=hr.leave --set record=113 --set method=action_refuse
oom-ops run core.action --conf $C --set model=hr.leave --set record=113 --set method=action_reset_confirm
oom-ops run core.action --conf $C --set model=hr.leave.allocation --set 'record=name=g11-1016 allocation' --set method=action_approve
```

```text
hr.leave 113 (g11-1016 Employee on Sick Time Off: 1 days (03/09/2027)): action_approve; state confirm -> validate; Odoo answered with true
hr.leave 113 (g11-1016 Employee on Sick Time Off: 1 days (03/09/2027)): action_refuse; state validate -> refuse; Odoo answered with true
hr.leave 113 (g11-1016 Employee on Sick Time Off: 1 days (03/09/2027)): action_reset_confirm; state refuse -> confirm; Odoo answered with true
hr.leave.allocation 41 (Allocation of Compensatory Days: 2.00 days to g11-1016 Employee): action_approve; state confirm -> validate; Odoo answered with true
```

Approving a leave makes a resource leave and a calendar event, and refusing it archives the event. The revert of the approve is the refuse (`action_refuse`, from the file's `undo`). A revert of a leave import plans the delete of a leave in `refuse` with the note `hr.leave 114 is in state refuse; Odoo deletes a time off only from confirm or cancel; state operations for hr.leave: core.action`, and an allocation in `validate` with `Odoo deletes an allocation only from confirm or refuse`: run `action_reset_confirm` or `action_refuse` first, then the revert.

## Public holidays, time-off types and accrual plans

On 18 the public holidays of a year are a `calendar.public.holiday` record, a year and a country with dated lines (`hr_holidays_public` builds on `calendar_public_holiday`; hr18 has no model `hr.holidays.public`). The model has no state and no validate method. Import the year (key `year,country_id`, the country by `code`) and its lines (key `public_holiday_id,date`, the year by `id`); Odoo makes a calendar event for every line. A second run of the lines is `unchanged`.

```bash
oom-ops run core.import --conf $C --set model=calendar.public.holiday --set key=year,country_id --set rows=years.jsonl --set 'lookup={"country_id":"code"}'
oom-ops run core.import --conf $C --set model=calendar.public.holiday.line --set key=public_holiday_id,date --set rows=lines.jsonl --set 'lookup={"public_holiday_id":"id"}'
```

The one public method that makes records is the wizard that copies a year forward, `calendar.public.holiday.next.year` (`create_public_holidays`, values `public_holiday_ids` and `year`). It is run for the template year:

```bash
oom-ops run core.wizard --conf $C --set model=calendar.public.holiday.next.year --set for=calendar.public.holiday --set records=139 --set 'values={"public_holiday_ids":[[6,0,[139]]],"year":2088}' --set method=create_public_holidays
```

```text
calendar.public.holiday.next.year 82: create_public_holidays; calendar.public.holiday 139 (2087 (Iceland)); Odoo answered with a window: calendar.public.holiday (list,form)
  made: calendar.public.holiday 141 (2088 (Iceland))
  made: calendar.public.holiday.line 175 (hx2-1017 24128 spring)
  made: calendar.public.holiday.line 176 (hx2-1017 24128 national)
  made: calendar.event 346 (hx2-1017 24128 spring (Iceland))
  made: calendar.event 347 (hx2-1017 24128 national (Iceland))
```

Odoo refuses a template with a line on 29 February (`You cannot use as template the public holidays of a year that includes public holidays on 29th of February (2016, 2020...), please select a template from another year.`) and a year that exists already (`You can't create duplicate public holiday per year and/or country`); either makes nothing. The wizard has no undo, so a revert names the five records and holds `irreversible`. To take a year away, delete its lines first (each line's delete takes its event with it), then the year.

A time-off type and its settings are an `hr.leave.type` row (key `name`; the selections are given by value: `leave_validation_type` `hr`, `requires_allocation` `yes`, `allocation_validation_type` `hr`, `request_unit` `day`). An accrual plan is an `hr.leave.accrual.plan` (key `name`; `transition_mode` `immediately`, `accrued_gain_time` `end`, `carryover_date` `year_start`) with levels in `hr.leave.accrual.level` (key `accrual_plan_id,start_count`, the plan by `name`; a row names `start_type`, `added_value`, `added_value_type`, `frequency`, `week_day`, `accrual_validity_type` and `action_with_unused_accruals`). An allocation that follows the plan has `allocation_type` `accrual` and `accrual_plan_id`, and is approved like any allocation:

```bash
oom-ops run core.import --conf $C --set model=hr.leave.type --set key=name --set rows=type.jsonl
oom-ops run core.import --conf $C --set model=hr.leave.accrual.plan --set key=name --set rows=plan.jsonl
oom-ops run core.import --conf $C --set model=hr.leave.accrual.level --set key=accrual_plan_id,start_count --set rows=level.jsonl --set 'lookup={"accrual_plan_id":"name"}'
oom-ops run core.import --conf $C --set model=hr.leave.allocation --set key=name --set rows=accrual.jsonl --set 'lookup={"employee_id":"name","holiday_status_id":"name","accrual_plan_id":"name"}'
oom-ops run core.action --conf $C --set model=hr.leave.allocation --set 'record=name=hx2-1017 24128 allocation' --set method=action_approve
```

```text
hr.leave.allocation 61 (Allocation of hx2-1017 24128 Accrued Type: 0.00 days to hx2-1017 24128 Employee): action_approve; state confirm -> validate; Odoo answered with true
```

# Attendance

Import: key `employee_id,check_in`, the employee named by `name`. A row is `{"employee_id":"g11-1016 Employee","check_in":"2027-03-01 08:00:00","check_out":"2027-03-01 16:30:00"}`; times are UTC. A check-in with no check-out reads `check_out` as `null`.

```bash
oom-ops run core.import --conf $C --set model=hr.attendance --set key=employee_id,check_in --set rows=att.jsonl --set 'lookup={"employee_id":"name"}'
oom-ops run core.action --conf $C --set model=hr.attendance --set record=317 --set method=action_approve_overtime
```

```text
created:
  hr.attendance: 317
hr.attendance 317 (08:30 (03:00:00-11:30:00)): action_approve_overtime; overtime_status approved -> approved; Odoo answered with nothing
```

`action_approve_overtime` and `action_refuse_overtime` write `overtime_status` (each is the other's undo). The status is a plain field, so the file says `written_by: write` and an import may write it too. On a new attendance it reads `approved` already, and the call changes nothing.

An employee is checked in and out by a badge with the OCA `hr_attendance_rfid`. Its `register_attendance(card_code)` is an `@api.model` method: it takes the card code and no records, finds the employee by `rfid_card_code` and checks them in, or out when they are in. The behaviour file lists it `on: model` with one `str` parameter, so `core.action` calls it with `args` and no record, and the `made:` line is the read-back (a model-level method has no record to read). Odoo's own `hr_attendance` changes an attendance only through `_attendance_action_change`, a private method that the kiosk and the systray reach over HTTP, so `core.action` refuses it (`refused/unlisted-action`, `is private`).

```bash
oom-ops run core.action --conf $C --set model=hr.employee --set method=register_attendance --set 'args=["ac4-1017-25383"]'
oom-ops run core.action --conf $C --set model=hr.employee --set method=register_attendance --set 'args=["ac4-1017-25383"]'
```

```text
hr.employee: register_attendance(card_code="ac4-1017-25383"); no records; creates: hr.attendance
made: hr.attendance 379 (From 04:23:27, approved)
hr.employee: register_attendance; Odoo answered: {"action":"check_in","employee_id":160,"employee_name":"ac4-1017 25383 Badge Employee","error_message":"","logged":1,"rfid_card_code":"ac4-1017-25383"}
hr.employee: register_attendance; Odoo answered: {"action":"check_out","employee_id":160,"employee_name":"ac4-1017 25383 Badge Employee","error_message":"","logged":1,"rfid_card_code":"ac4-1017-25383"}; no record made in hr.attendance by this login while it ran
```

The first call made the attendance (`check_in`); the second closed it and made none (`check_out`), and the line says so. A card no employee holds is answered by Odoo with `logged` false and `No employee found with card ...` in `error_message`: an answer, not a refusal. A record is refused (`usage`: it takes no records), and so is a missing or mistyped card code (`argument 1 (card_code) must be str, got int`). The method has no undo: the revert is held `irreversible`, naming the method and the attendance Odoo made. The call with the ids first, as a record method gets them, is Odoo's own refusal (`register_attendance() takes 2 positional arguments but 3 were given`). Other ways to make an attendance are the import above (`check_in`, `check_out`); the overtime of an attendance is `action_approve_overtime` and `action_refuse_overtime`, run on 2026-10-17 (`overtime_status approved -> refused`, and back by the revert). Run on hr18 on 2026-10-17 under the stamp `ac4-1017` (`t/60-hr-coverage-live.t`).

# Timesheets

Timesheet lines are `account.analytic.line`: read them with `core.read` (`fields=name,date,employee_id,unit_amount`). On hr18 an approved leave has lines of its own (`Conference travel (personal) - Time Off (1/3)`). The weekly sheet is `hr_timesheet.sheet`: key `employee_id,date_start`, the employee named by `name` (a date key). Odoo wants the employee to have a login. A row is `{"employee_id":"Alice Archer","date_start":"2027-05-03","date_end":"2027-05-09"}`, in a week with no lines.

```bash
oom-ops run core.import --conf $C --set model=hr_timesheet.sheet --set key=employee_id,date_start --set rows=tsheet.jsonl --set 'lookup={"employee_id":"name"}'
oom-ops run core.action --conf $C --set model=hr_timesheet.sheet --set record=13 --set method=action_timesheet_confirm
oom-ops run core.action --conf $C --set model=hr_timesheet.sheet --set record=13 --set method=action_timesheet_done
oom-ops run core.action --conf $C --set model=hr_timesheet.sheet --set record=13 --set method=action_timesheet_draft
```

```text
created:
  hr_timesheet.sheet: 13
hr_timesheet.sheet 13 (Week 18, 2027 (Alice Archer)): action_timesheet_confirm; state draft -> confirm; Odoo answered with nothing
hr_timesheet.sheet 13 (Week 18, 2027 (Alice Archer)): action_timesheet_done; state confirm -> done; Odoo answered with nothing
hr_timesheet.sheet 13 (Week 18, 2027 (Alice Archer)): action_timesheet_draft; state done -> draft; Odoo answered with nothing
```

The methods are `action_timesheet_confirm` (undo `action_timesheet_refuse`), `action_timesheet_done` (records the acting user's employee as the reviewer; undo `action_timesheet_draft`), `action_timesheet_refuse` and `action_timesheet_draft`. Review needs the rights of the policy's reviewer; Odoo answers if the user lacks them.

A timer is a timesheet line with a start (`date_time`) and no hours (`unit_amount` 0); `button_end_work` gives it the hours between its start and now. With the OCA `project_timesheet_time_control` the buttons are listed on `project.task` (`button_start_work`, `button_end_work`) and on `account.analytic.line` (`button_end_work`, `button_resume_work`). Start and resume answer with a window on the wizard `hr.timesheet.switch`; the timer is started by that wizard, through `core.wizard` with `action_switch`. The listed wizard makes a line, so the result names it.

```bash
oom-ops run core.action --conf $C --set model=project.task --set record=30 --set method=button_start_work
oom-ops run core.wizard --conf $C --set model=hr.timesheet.switch --set for=project.task --set records=30 --set 'values={"name":"hx2-1017 24128 timer","project_id":40,"task_id":30,"date_time":"2031-03-04 15:00:00","analytic_line_id":387,"running_timer_id":false}' --set method=action_switch
oom-ops run core.action --conf $C --set model=project.task --set record=30 --set method=button_end_work --set 'context={"stop_dt":"2031-03-04 17:00:00"}'
```

```text
project.task 30 (hx2-1017 24128 Task): button_start_work; Odoo answered with a window: hr.timesheet.switch (form); it is a wizard: use core.wizard --set model=hr.timesheet.switch --set for=project.task --set method=action_switch
hr.timesheet.switch 54: action_switch; project.task 30 (hx2-1017 24128 Task); Odoo answered with nothing
  made: account.analytic.line 388 (hx2-1017 24128 Project - hx2-1017 24128 Task)
project.task 30 (hx2-1017 24128 Task): button_end_work; Odoo answered with true
```

The context `stop_dt` ends the timer at that moment (it is how a program stops a timer at a time it chooses; without it the end is the moment of the call). Three answers of Odoo on hr18 matter to a caller:

- The acting user's employee has two placeholder timers on hr18, and the wizard looks for "the" running timer to stop: `2 running timers found. Cannot know which one to stop. Please stop them manually.` Giving `running_timer_id` as `false` in the values skips that search.
- With no line to copy (`analytic_line_id` absent), `hr_timesheet_time_control_begin_end` (installed on hr18) makes Odoo answer `unsupported operand type(s) for +: 'dict_keys' and 'list'` and nothing is made. With a line to copy (any stopped line of the task) the timer starts as a copy of it.
- `button_end_work` on a task with no timer running is refused (`No running timer found in Task X. Refresh the page and check again.`), and on a line that has hours, `Cannot stop timer 388 because it is not running. Refresh the page and check again.`

`button_resume_work` on a stopped line answers with the same wizard window; the wizard run for that line (`for=account.analytic.line`, `analytic_line_id` the line) starts a copy, and `button_end_work` with `stop_dt` on the copy gave it 1.5 hours. The wizard has no undo: the revert names the line it made and holds `irreversible`.

A project has the same two buttons (`project.project`: `button_start_work`, `button_end_work`); `button_resume_work` belongs to the line only. `button_start_work` on a project answers with the same window on `hr.timesheet.switch`, asking for no task. The wizard run `for=project.project`, with `analytic_line_id` a line of the project that has no task and `running_timer_id` false, started a copy of it: a running line on the project with no task, named in the result; `button_end_work` on the project with `stop_dt` gave it 2.5 hours (a start at 09:00, a stop at 11:30). From the source, `button_end_work` stops every running line of the acting user whose project is the project, the lines of its tasks included. With none running Odoo refuses: `No running timer found in Project X. Refresh the page and check again.` (hr18, 2026-10-17, `t/60-hr-coverage-live.t`).

A sheet for lines that are on none is made by the company setting `timesheet_sheets_autodraft` when a line is made or changed, and on request by `action_autodraft_timesheet_sheets` on the lines (`hr_timesheet_sheet_autodraft`). With the setting off Odoo makes no sheet; with it on, two lines of one week got one draft sheet, named in the result:

```bash
oom-ops run core.action --conf $C --set model=account.analytic.line --set records=390,391 --set method=action_autodraft_timesheet_sheets
```

```text
account.analytic.line 390 (hx2-1017 24128 Autodraft Project): action_autodraft_timesheet_sheets; Odoo answered with nothing
  made: hr_timesheet.sheet 41 (Week 15, 2031 (hx2-1017 24128 Employee), draft)
account.analytic.line 391 (hx2-1017 24128 Autodraft Project): action_autodraft_timesheet_sheets; Odoo answered with nothing
```

The first line's change made the sheet, which took both lines, so the second made nothing; a second call over the same lines makes nothing either. The sheet covers the company's period (2031-04-07 to 2031-04-13 here). The setting itself is changed through `core.configure` (the section on settings below).

# Expenses

Import an expense: key `name`, the employee and the product named by `name`. A row is `{"name":"g11-1016 lunch","employee_id":"g11-1016 Employee","product_id":"Meals","total_amount_currency":12.5,"payment_mode":"own_account","date":"2027-03-02"}`. The expense is made in `draft`.

An expense report is a separate record. `action_submit_expenses` on an expense makes a draft report for it and answers with a window on the report, whose `res_id` is the report's id. Then the report's methods: `action_submit_sheet` (`approval_state` and `state` go to `submit`), `action_approve_expense_sheets` (to `approve`; the acting user must be allowed to approve, and when a similar expense is approved already Odoo answers with the duplicate wizard's window and approves nothing). This example stops at `approve`; the report has no journal entries yet.

```bash
oom-ops run core.import --conf $C --set model=hr.expense --set key=name --set rows=exp.jsonl --set 'lookup={"employee_id":"name","product_id":"name"}'
oom-ops run core.action --conf $C --set model=hr.expense --set record=39 --set method=action_submit_expenses
oom-ops run core.action --conf $C --set model=hr.expense.sheet --set record=16 --set method=action_submit_sheet
oom-ops run core.action --conf $C --set model=hr.expense.sheet --set record=16 --set method=action_approve_expense_sheets
oom-ops run core.read --conf $C --set model=hr.expense.sheet --set ids=16 --set fields=name,state,approval_state,account_move_ids
```

```text
created:
  hr.expense: 39
hr.expense 39 (g11-1016 lunch): action_submit_expenses; state draft -> reported; Odoo answered with a window: hr.expense.sheet (form)
hr.expense.sheet 16 (EX0016): action_submit_sheet; approval_state none -> submit, state draft -> submit; Odoo answered with nothing
hr.expense.sheet 16 (EX0016): action_approve_expense_sheets; approval_state submit -> approve, state submit -> approve; Odoo answered with nothing
{ "rows" : [ { "account_move_ids" : [], "approval_state" : "approve", "id" : 16, "name" : "g11-1016 lunch", "state" : "approve" } ], ... }
```

Apply names what Odoo made. The submit of an expense made the report, which is in no journal, so the line is what a caller has to act on (live 2026-10-17, `t/97-hr-actions-live.t` on hr18, stamp `act-1016`; the ids are that run's):

```text
hr.expense 43 (act-1016 19569 expense): action_submit_expenses; state draft -> reported; Odoo answered with a window: hr.expense.sheet (form)
  made: hr.expense.sheet 20 (EX0020, draft)
```

`--json` carries it as `created: [ { "model": "hr.expense.sheet", "id": 20, "name": "EX0020", "state": "draft" } ]` on the change, and the link `sheet_id` read back names the same report. The revert plan of the submit holds `irreversible` (the file names no undo) and says `Odoo made hr.expense.sheet 20 (EX0020, draft) when it ran; the revert does not remove it`; its notes end with `Odoo made hr.expense.sheet 20 while the run's actions ran; the revert plans no change to them`. Whether to keep the report or reset and remove it is the caller's. The approve makes a draft journal entry on a plain 18 (`made: account.move 143 (Draft Bill (act-1016 19644 expense), draft)`, named by `account_move_ids`, live 2026-10-17 on the plain 18) and the reset deletes it; hr18 has the OCA `hr_expense_invoice`, which leaves the entry to the post, so the approve there says nothing was made.

The revert of the approve is `action_reset_expense_sheets` (the file's `undo`), and the report reads `draft` again:

```bash
oom-ops revert --conf $C --journal $J
```

```text
hr.expense.sheet 16 (EX0016): action_reset_expense_sheets; approval_state approve -> none, state approve -> draft; Odoo answered with nothing
```

The rest of the report's life is its own methods and, where Odoo asks for one, a wizard. The commands below were run on hr18 on 2026-10-17 under the stamp `hx1-1017` (`t/59-hr-expense-flow-live.t`; the posting and the payment with `ODOO_OOM_LIVE_POSTS=1`), and the ids are that run's. Each answer is the line `core.action` or `core.wizard` printed after the apply, with the `made:` lines under it.

**Post and pay.** `action_sheet_move_post` (to `post`) makes the journal entries when there are none and posts them, which takes numbers from the journal's sequence for good. Its undo is `action_reset_expense_sheets`, which reverses the entries; Odoo keeps both. Paying is the wizard. `action_register_payment` answers with the payment wizard's window and changes nothing, and the window carries the context the button sets: `active_model` `account.move`, `active_ids` the report's `account_move_ids`, and with the OCA `hr_expense_payment` the report in `expense_sheet_ids`. `core.wizard` takes that context from the caller:

```bash
oom-ops run core.action --conf $C --set model=hr.expense.sheet --set record=169 --set method=action_sheet_move_post
oom-ops run core.action --conf $C --set model=hr.expense.sheet --set record=169 --set method=action_register_payment
oom-ops run core.wizard --conf $C --set model=account.payment.register --set for=hr.expense.sheet --set records=169 --set method=action_create_payments --set 'context={"active_model":"account.move","active_ids":[94],"expense_sheet_ids":[169]}'
oom-ops run core.read --conf $C --set model=hr.expense.sheet --set ids=169 --set fields=state,payment_state,payment_ids,account_move_ids
```

```text
hr.expense.sheet 169 (EX0169): action_sheet_move_post; approval_state approve -> approve, state approve -> post, validation_status no -> no; Odoo answered with nothing
  made: account.move 94 (BILL/2026/10/0019 (hx1-1017 24155 post and pay), posted)
hr.expense.sheet 169 (EX0169): action_register_payment; approval_state approve -> approve, state post -> post, validation_status no -> no; Odoo answered with a window: account.payment.register (form); it is a wizard: use core.wizard --set model=account.payment.register --set for=hr.expense.sheet --set method=action_create_payments
account.payment.register 11: action_create_payments; hr.expense.sheet 169 (EX0169): approval_state approve -> approve, state post -> done, validation_status no -> no; Odoo answered with a window: account.payment (form)
  made: account.payment 11 (PBNK1/2026/00001)
  made: account.move 95 (PBNK1/2026/00001 (hx1-1017 24155 post and pay), posted)
{ "rows" : [ { "account_move_ids" : [ 94 ], "id" : 169, "payment_ids" : [ 11 ], "payment_state" : "paid", "state" : "done" } ], ... }
```

A report paid by the company (`payment_mode` `company_account`) is refused at the approve on hr18, in Odoo's words: `A default outstanding account must be defined in the settings for company-paid expenses. Or specify one in the Journal for the Manual Payment (Bank) payment method.` The post makes the payment itself for such a report once that setting exists; that case is not run here.

**Cancel.** `action_cancel` (the OCA `hr_expense_cancel`) sets the report's `state` back to `submit` and takes the entries away. On the paid report above it deleted the bill, cancelled the payment and left it in `payment_ids`, and `payment_state` went from `paid` to `not_paid`. On an approved report with no entries it only moves the state. It has no `undo`, so its revert is held `irreversible`.

```bash
oom-ops run core.action --conf $C --set model=hr.expense.sheet --set record=169 --set method=action_cancel
```

```text
hr.expense.sheet 169 (EX0169): action_cancel; approval_state approve -> approve, state done -> submit, validation_status no -> no; Odoo answered with nothing
```

**A bill from an expense.** With the OCA `hr_expense_invoice`, `action_expense_create_invoice` on an expense makes a draft vendor bill for it (one line, the untaxed amount) and sets it as the expense's `invoice_id`. The expense must be in a report: for one in none Odoo refuses with `Vendor bill state must be Posted`, because the bill is in draft. The bill is posted by its own action (`account.post`). When every expense of a report carries a posted bill, the report's post makes a transfer entry in a general journal instead of a bill, and `action_cancel` deletes that entry and cancels the bill.

```bash
oom-ops run core.action --conf $C --set model=hr.expense --set record=213 --set method=action_expense_create_invoice
```

```text
hr.expense 213 (hx1-1017 24155 invoice): action_expense_create_invoice; state reported -> reported; Odoo answered with true
  made: account.move 93 (Draft Bill, draft)
```

```bash
oom-ops run core.action --conf $C --set model=hr.expense.sheet --set record=170 --set method=action_sheet_move_post
```

```text
hr.expense.sheet 170 (EX0170): action_sheet_move_post; approval_state approve -> approve, state approve -> post, validation_status no -> no; Odoo answered with nothing
  made: account.move 97 (MISC/2026/10/0001 (hx1-1017 24155 bill linked), posted)
```

**Approval steps.** With the OCA `base_tier_validation` and `hr_expense_tier_validation` a report can be held until reviewers approve it. A tier definition (the model, a domain, the reviewer) is data the server holds; the report's `validation_status` is `no` until `request_validation` makes the reviews, `pending` while one waits, then `validated` or `rejected`. `core.action` shows it beside the two states. While a review is pending Odoo refuses the approve in its words, `A validation process is still open for at least one record.`, and approves once the reviews are. The methods are not `action_*`: `request_validation` makes a `tier.review` (named, and read back through `review_ids`), `validate_tier` and `reject_tier` act as the reviewer the acting user is, and `restart_validation` deletes the reviews. A definition that asks for a comment makes `validate_tier` and `reject_tier` answer with the comment wizard's window, and `core.wizard` finishes it. A review's `status` is never written: `core.import` holds a row that sets it, `state-field`.

```bash
oom-ops run core.action --conf $C --set model=hr.expense.sheet --set record=164 --set method=request_validation
oom-ops run core.action --conf $C --set model=hr.expense.sheet --set record=164 --set method=action_approve_expense_sheets
oom-ops run core.action --conf $C --set model=hr.expense.sheet --set record=164 --set method=validate_tier
oom-ops run core.action --conf $C --set model=hr.expense.sheet --set record=166 --set method=validate_tier
oom-ops run core.wizard --conf $C --set model=comment.wizard --set for=hr.expense.sheet --set records=166 --set method=add_comment --set 'values={"res_model":"hr.expense.sheet","res_id":166,"review_ids":[[6,0,[74]]],"validate_reject":"validate","comment":"fine"}'
oom-ops run core.action --conf $C --set model=hr.expense.sheet --set record=166 --set method=restart_validation
```

```text
hr.expense.sheet 164 (EX0164): request_validation; approval_state submit -> submit, state submit -> submit, validation_status no -> pending; Odoo answered: tier.review(71,)
  made: tier.review 71 (hx1-1017 24155 tier, pending)
failed: hr.expense.sheet 164: A validation process is still open for at least one record.
hr.expense.sheet 164 (EX0164): validate_tier; approval_state submit -> submit, state submit -> submit, validation_status pending -> validated; Odoo answered with nothing
hr.expense.sheet 166 (EX0166): validate_tier; approval_state submit -> submit, state submit -> submit, validation_status pending -> pending; Odoo answered with a window: comment.wizard (form); it is a wizard: use core.wizard --set model=comment.wizard --set for=hr.expense.sheet --set method=add_comment
comment.wizard 18: add_comment; hr.expense.sheet 166 (EX0166): approval_state submit -> submit, state submit -> submit, validation_status pending -> validated; Odoo answered with nothing
```

The revert of `request_validation` is `restart_validation` (its `undo`), as long as nothing moved the status on since; a plan made before a rejection is refused as stale. Once a validation is done and the report is still submitted, `action_reset_expense_sheets` is refused (`You are not allowed to write those fields under validation.`): `restart_validation` first, then the reset.

**Exceptions.** With the OCA `hr_expense_exception` and `base_exception`, an active exception rule that fails a report makes the submit fail. Odoo's answer is `{"src_model": "hr.expense.sheet", "target_model": "hr.expense.sheet"}`; the exception is stored on the report (`exception_ids`) in a transaction of its own, so the report is not submitted and the exception stays. `action_ignore_exceptions` sets `ignore_exception` on the report (Odoo refuses it for a blocking rule), and the submit that follows goes through. `detect_exceptions` runs the rules and stores what they find; it answers with the same error when it finds one. The wizard `expense.sheet.exception.confirm` (`action_confirm`, value `ignore`) resets the report, ignores the exception and submits again, and on hr18 Odoo raises the exception once more inside that call, so it is refused and changes nothing. The way past is the two actions.

```bash
oom-ops run core.action --conf $C --set model=hr.expense.sheet --set record=163 --set method=action_submit_sheet
oom-ops run core.wizard --conf $C --set model=expense.sheet.exception.confirm --set for=hr.expense.sheet --set records=163 --set method=action_confirm --set 'values={"ignore":true}'
oom-ops run core.action --conf $C --set model=hr.expense.sheet --set record=163 --set method=action_ignore_exceptions
oom-ops run core.action --conf $C --set model=hr.expense.sheet --set record=163 --set method=action_submit_sheet
```

```text
failed: hr.expense.sheet 163: {"src_model": "hr.expense.sheet", "target_model": "hr.expense.sheet"}
failed: expense.sheet.exception.confirm expense.sheet.exception.confirm:163: {"src_model": "hr.expense.sheet", "target_model": "hr.expense.sheet"}
hr.expense.sheet 163 (EX0163): action_ignore_exceptions; approval_state none -> none, state draft -> draft, validation_status no -> no; Odoo answered with true
hr.expense.sheet 163 (EX0163): action_submit_sheet; approval_state none -> submit, state draft -> submit, validation_status no -> no; Odoo answered with nothing
```

**Petty cash and advances.** `petty.cash` is a holder with an account and a limit; it has no method that changes state. A report whose expenses are paid from petty cash (`payment_mode` `petty_cash`, `petty_cash_id`) makes and posts its entry at the approve (`made: account.move 99 (BILL/2026/10/0019 (hx1-1017 24155 petty), posted)`, state `post`), so `action_sheet_move_post` after it is refused in Odoo's words, `The entry BILL/2026/10/0019 (id 99) must be in draft.`, and the reset reverses the entry. The holder's balance is what its account holds from posted entries, funded by a vendor bill marked petty cash. A report for more than the balance is refused when the report is made: `Not enough money in petty cash holder. You are requesting 900.00$, but the balance is 200.00$.` An advance (`hr_expense_advance_clearing`) adds no method either: an advance and its clearing are reports like any other, posted by `action_sheet_move_post`, and the clearing report (`advance_sheet_id`) reconciles against the advance when it is posted (read from the module's source, not run on hr18). The advance product needs a payable account, and on hr18 it has none, so Odoo refuses an advance expense (`Employee advance product has no payable account`); that path is not run here.

**Splitting an expense and confirming a duplicate.** Two methods of the expense itself are listed. `action_approve_duplicates` posts one message on each expense the same employee has with the same product, date, amount and currency (the expense included), saying that the acting user confirms the expense is not a duplicate; it changes no state, and the author shown is OdooBot. `action_split_wizard` answers with a window on `hr.expense.split.wizard` and changes nothing on the expense (it makes the wizard and two halves of the amount as transient records, which Odoo removes itself). The split is made by the wizard's `action_split_expense`, through `core.wizard` with the expense as the record: the first line is written onto the expense and every further line becomes a copy of it, which is what the split makes. `expense_split_line_ids` is a list of create commands, and each line needs `expense_id`, `currency_id` and `company_id` with `name`, `product_id`, `total_amount_currency` and `employee_id`: without `expense_id` Odoo answered `Expected singleton: res.currency()`.

```bash
oom-ops run core.action --conf $C --set model=hr.expense --set record=309 --set method=action_approve_duplicates
oom-ops run core.wizard --conf $C --set model=hr.expense.split.wizard --set for=hr.expense --set records=276 --set method=action_split_expense --set 'values={"expense_id":276,"expense_split_line_ids":[[0,0,{"expense_id":276,"name":"part","product_id":<product>,"total_amount_currency":10,"employee_id":<employee>,"currency_id":<currency>,"company_id":<company>}],[0,0,{"expense_id":276,"name":"part","product_id":<product>,"total_amount_currency":20,"employee_id":<employee>,"currency_id":<currency>,"company_id":<company>}]]}'
```

```text
hr.expense 309 (hx1-1017 40102 twin a): action_approve_duplicates; state draft -> draft; Odoo answered with nothing
  made: mail.message 5388 (hx1-1017 40102 twin a)
  made: mail.message 5389 (hx1-1017 40102 twin b)
hr.expense.split.wizard 4: action_split_expense; hr.expense 276 (hx1-1017 39927 twin a): state draft -> draft; Odoo answered with a window: hr.expense (list,form)
  made: hr.expense 278 (hx1-1017 39927 part, draft)
```

The expense of 30 read 10 afterwards and its copy 20. The wizard has no undo, so the revert holds `irreversible`. The commands ran on hr18 on 2026-10-17 (`t/59-hr-expense-flow-live.t`); the ids are those runs', and `<product>`, `<employee>`, `<currency>` and `<company>` stand for the ids of the expense's own.

The methods that only open a screen (`action_open_account_moves`, `action_view_invoices`, `open_clear_advance`, `action_popup_exceptions`) and the hooks `set_to_paid` and `set_to_posted`, which write the state directly, are not listed, so `core.action` refuses them (`refused/unlisted-action`). The refusal of the expense report is a wizard, `hr.expense.refuse.wizard` (`action_refuse`, value `reason`), reached by `core.wizard` after `action_refuse_expense_sheets` answers with its window. `docs/TEST-RESULTS.md` has the live record of the post and its reset (`t/97-hr-actions-live.t`, 2026-10-16). The report that `action_submit_expenses` opened is in no journal: the revert of the expense import removes the expense and leaves the report, which the apply result of the submit named.

# Recruitment

Import a candidate: key `partner_name`, a row `{"partner_name":"g11-1016 Candidate","email_from":"candidate@g11-1016.example.com"}`. Odoo makes a contact for it. Import an applicant: key `candidate_id`, the candidate named by `partner_name`, the job and the stage by `name`. A stage is moved by a write of `stage_id`: the same key and `on_match=overwrite`.

```bash
oom-ops run core.import --conf $C --set model=hr.candidate --set key=partner_name --set rows=cand.jsonl
oom-ops run core.import --conf $C --set model=hr.applicant --set key=candidate_id --set rows=appl.jsonl --set 'lookup={"candidate_id":"partner_name","job_id":"name","stage_id":"name"}'
oom-ops run core.import --conf $C --set model=hr.applicant --set key=candidate_id --set rows=appl2.jsonl --set 'lookup={"candidate_id":"partner_name","job_id":"name","stage_id":"name"}' --set on_match=overwrite
```

```text
created:
  hr.candidate: 32
created:
  hr.applicant: 33
written:
  hr.applicant: 33
```

Actions: `create_employee_from_applicant` makes an employee from the applicant's candidate (making the contact when it has none), copies the job, the department and the company's email and phone, and answers with a window on the employee. The application stays `ongoing`. `create_employee_from_candidate` does the same from a candidate, without the job fields. `reset_applicant` puts the application back in the first open stage of its job. `archive_applicant` answers with a window: the refusal is the wizard `applicant.get.refuse.reason` (`action_refuse_reason_apply`), whose `applicant_ids` is a command, `[[6,0,[33]]]`. It writes `refuse_reason_id`, `active` and `refuse_date`. With `send_mail` it mails the applicants from a template, and Odoo asks for the template. The two plans below were checked and not applied, because both leave records no revert reaches (an employee, an archived application).

```bash
oom-ops run core.action --conf $C --set model=hr.applicant --set record=33 --set method=create_employee_from_applicant --check
oom-ops run core.wizard --conf $C --set model=applicant.get.refuse.reason --set for=hr.applicant --set records=33 --set 'values={"refuse_reason_id":1,"send_mail":false,"applicant_ids":[[6,0,[33]]]}' --set method=action_refuse_reason_apply --check
```

```text
changes:
  hr.applicant 33 (g11-1016 Candidate): create_employee_from_applicant; creates: hr.employee, res.partner
checked only: no run was recorded and nothing was written
changes:
  applicant.get.refuse.reason action_refuse_reason_apply for hr.applicant 33 (g11-1016 Candidate); values {"applicant_ids":[[6,0,[33]]],"refuse_reason_id":1,"send_mail":false}; context {"active_id":33,"active_ids":[33],"active_model":"hr.applicant","active_test":false}
checked only: no run was recorded and nothing was written
```

Apply names the employee (live 2026-10-17, `t/97-hr-actions-live.t` on hr18; the hire of an applicant whose candidate had a contact):

```text
hr.applicant 37 (act-1016 19569 Candidate): create_employee_from_applicant; Odoo answered with a window: hr.employee (form,list)
  made: hr.employee 63 (act-1016 19569 Candidate)
```

`employee_id` read back names it. A candidate with no contact gets one from Odoo, and both are named: `create_employee_from_candidate` on such a candidate printed `made: hr.employee 64 (act-1016 19569 Candidate Two)` and `made: res.partner 136 (act-1016 19569 Candidate Two)`. Odoo also makes the employee's resource, resume line and calendar; they belong to the employee and are not listed. The window on the employee adds nothing, because `hr.employee` is a model the search covered. The revert plan of the hire says `Odoo made hr.employee 63 (...) when it ran; the revert does not remove it`.

`docs/TEST-RESULTS.md` has the live record of the hire and the refusal (`t/97-hr-actions-live.t`).

A candidate's skills are `hr.candidate.skill` rows (`hr_recruitment_skills`): key `candidate_id,skill_id`, the candidate named by `partner_name`, the skill, its level and its type by `id` (the levels share names across types, as in the next section but one). The candidate's `skill_ids` reads them, and a second run is `unchanged`. A job carries its interview survey in `survey_id` (`hr_recruitment_survey`; the survey by its `title`), and an application for the job reads it back. Two methods of the application are listed: `action_print_survey` answers with an `ir.actions.act_url`, and `action_send_survey` answers with a window on the `survey.invite` wizard and sends nothing (the invitation is that wizard, which mails the applicant). Odoo refuses to send a survey that has no questions.

```bash
oom-ops run core.import --conf $C --set model=hr.candidate.skill --set key=candidate_id,skill_id --set rows=cskill.jsonl --set 'lookup={"candidate_id":"partner_name","skill_id":"id","skill_level_id":"id","skill_type_id":"id"}'
oom-ops run core.import --conf $C --set model=hr.job --set key=name --set rows=job.jsonl --set 'lookup={"survey_id":"title"}'
oom-ops run core.action --conf $C --set model=hr.applicant --set record=57 --set method=action_send_survey
```

```text
created:
  hr.candidate.skill: 14
created:
  hr.job: 40
hr.applicant 57 (hx2-1017 24128 Candidate): action_send_survey; Odoo answered with a window: survey.invite (form)
```

With a survey that has no questions the same call fails in Odoo's words: `You cannot send an invitation for a survey that has no questions.`

# Contracts

Import: key `name`, the employee and the structure type named by `name`. A row is `{"name":"g11-1016 contract","employee_id":"g11-1016 Employee","wage":3000,"date_start":"2027-01-01","structure_type_id":"Employee"}`. The contract has a state (`draft`, `open`, `close`, `cancel`) that Odoo's status bar writes. Its file says `written_by: write` and lists no method, so an import may set `state`:

```bash
oom-ops run core.import --conf $C --set model=hr.contract --set key=name --set rows=contract.jsonl --set 'lookup={"employee_id":"name","structure_type_id":"name"}'
oom-ops run core.import --conf $C --set model=hr.contract --set key=name --set rows=contract-open.jsonl --set on_match=overwrite
oom-ops run core.read --conf $C --set model=hr.contract --set domain='[["name","=","g11-1016 contract"]]' --set fields=name,employee_id,state,wage,date_start,date_end
```

```text
created:
  hr.contract: 34
written:
  hr.contract: 34
{ "rows" : [ { "date_end" : null, "date_start" : "2027-01-01", "employee_id" : 46, "employee_id_name" : "g11-1016 Employee", "id" : 34, "name" : "g11-1016 contract", "state" : "open", "wage" : 3000 } ], ... }
```

`contract-open.jsonl` is `{"name":"g11-1016 contract","state":"open"}`. The revert of the second import writes the state back, and the revert of the first deletes the contract.

Two OCA modules add to the contract. `action_update_overtime` (`hr_contract_update_overtime`) recomputes the overtime of the employee's attendances that fall within the contract's dates and posts `Overtime updated` on the contract; a contract that is not `open` or `close` is skipped without a word. The renew wizard `hr.contract.renew.wizard` (`hr_contract_renew`, `action_renew_contract`, values `contract_id` and `date_end`) copies the contract into a new draft contract that starts on `date_end` and sets the old contract's end date to the day before. It acts on one contract, so it takes `records` of one id, and the new contract is named in the result. The copy keeps the old contract's end date, so Odoo refuses the renewal when that date is before `date_end` (`start date (2032-01-01) must be earlier than contract end date (2031-01-01)`).

```bash
oom-ops run core.action --conf $C --set model=hr.contract --set record=110 --set method=action_update_overtime
oom-ops run core.wizard --conf $C --set model=hr.contract.renew.wizard --set for=hr.contract --set records=110 --set 'values={"contract_id":110,"date_end":"2032-01-01"}' --set method=action_renew_contract
```

```text
hr.contract 110 (hx2-1017 24128 contract): action_update_overtime; state open -> open; Odoo answered with nothing
hr.contract.renew.wizard 31: action_renew_contract; hr.contract 110 (hx2-1017 24128 contract): state open -> open; Odoo answered with a window: hr.contract (form)
  made: hr.contract 111 (Extend Contract for hx2-1017 24128 Employee, draft)
```

The state of a contract is moved by a write, as above, and by the cron method `update_state`, which is a model method with no record, so `core.action` lists it nowhere (`refused/unlisted-action`, the fix names `behaviours/hr.contract/18.yaml`). A write of `close` gave a contract that had no end date the end date 2031-01-01 (its start date); clear the end date before renewing it. The renew wizard has no undo, so a revert names the new contract and holds `irreversible`.

# Payroll

Import a payslip: key `employee_id,date_from` (a date key), the employee, the contract and the structure named by `name`. A row is `{"name":"g11-1016 payslip","employee_id":"g11-1016 Employee","contract_id":"g11-1016 contract","struct_id":"Salaried structure","date_from":"2027-01-01","date_to":"2027-01-31"}`. The payslip is made in `draft`, with no lines and no number. `compute_sheet` builds the lines and moves it to `verify`. It takes a number from the payslip sequence when the payslip has none, and a number taken stays taken. `action_payslip_draft` is its undo and brings the payslip back.

```bash
oom-ops run core.import --conf $C --set model=hr.payslip --set key=employee_id,date_from --set rows=payslip.jsonl --set 'lookup={"employee_id":"name","contract_id":"name","struct_id":"name"}'
oom-ops run core.action --conf $C --set model=hr.payslip --set record=45 --set method=compute_sheet
oom-ops run core.read --conf $C --set model=hr.payslip --set ids=45 --set fields=name,state,number,line_ids
oom-ops run core.action --conf $C --set model=hr.payslip --set record=45 --set method=action_payslip_draft
```

```text
created:
  hr.payslip: 45
hr.payslip 45 (g11-1016 payslip): compute_sheet; state draft -> verify; Odoo answered with true
{ "rows" : [ { "id" : 45, "line_ids" : [ 465, 466, 467, 468, 469, 470 ], "name" : "g11-1016 payslip", "number" : "SLIP/044", "state" : "verify" } ], ... }
hr.payslip 45 (g11-1016 payslip): action_payslip_draft; state verify -> draft; Odoo answered with true
```

The other methods are in the file. `action_payslip_done` computes the sheet first (unless the company sets `prevent_compute_on_confirm`), `action_payslip_cancel` is refused by Odoo for a done payslip unless the company allows it, and `refund_sheet` copies the payslip as a credit note, confirms it and answers with a window. A batch is `hr.payslip.run`: `close_payslip_run` and `draft_payslip_run` are each other's undo, and the wizard `hr.payslip.employees` (`compute_sheet`, value `employee_ids`, the batch from `active_id`) makes and computes a payslip for each employee in it, which takes a number for each. `docs/TEST-RESULTS.md` has the live record of the confirm, the cancel and the batch (`t/97-hr-actions-live.t`). A payslip prints with `core.reports --set model=hr.payslip` (`payroll.report_payslip`) and `core.report`, as `docs/use-cases/documents.md` shows for an invoice.

**Payroll accounting.** With the OCA `payroll_account`, confirming a payslip makes its journal entry from the debit and credit accounts of its salary rules, writes it as the payslip's `move_id` and posts it, in the contract's journal; a payslip none of whose rules carries an account makes no entry (the demo rules carry none). Posting takes a number from that journal for good. Run on hr18 on 2026-10-17 under the stamp `hx1-1017` (`t/59-hr-expense-flow-live.t` with `ODOO_OOM_LIVE_POSTS=1`; the ids are that run's) on a payslip whose rule carries two accounts:

```bash
oom-ops run core.action --conf $C --set model=hr.payslip --set record=71 --set method=compute_sheet
oom-ops run core.action --conf $C --set model=hr.payslip --set record=71 --set method=action_payslip_done
oom-ops run core.action --conf $C --set model=hr.payslip --set record=71 --set method=refund_sheet
oom-ops run core.action --conf $C --set model=hr.payslip --set record=71 --set method=action_payslip_cancel
oom-ops run core.read --conf $C --set model=hr.payslip --set ids=71 --set fields=state,move_id,refunded_id
```

```text
hr.payslip 71 (hx1-1017 24155 payslip): compute_sheet; state draft -> verify; Odoo answered with true
hr.payslip 71 (hx1-1017 24155 payslip): action_payslip_done; state verify -> done; Odoo answered with true
  made: account.move 101 (MISC/2031/02/0001 (SLIP/070), posted)
hr.payslip 71 (hx1-1017 24155 payslip): refund_sheet; state done -> done; Odoo answered with a window: hr.payslip (list, form)
  made: hr.payslip 72 (Refund: hx1-1017 24155 payslip, done)
  made: hr.payslip.line 677 (hx1-1017 24155 rule)
  made: account.move 102 (MISC/2031/02/0002 (SLIP/071), posted)
failed: hr.payslip 71: Cannot cancel a payslip that is done.
```

The refund is a credit note, confirmed, with its own posted entry; the original's `refunded_id` names it, and Odoo will not cancel the original until the credit note is cancelled. The cancel of a done payslip is refused in Odoo's words, and the refusal rolls back what `payroll_account` had begun: the entry is still there. `action_payslip_draft`, the undo of the confirm, brings the payslip back and leaves the entry in place (`move_id` still names it); the cancel of that draft payslip then deletes the entry, and `move_id` reads `null`. So the revert of a confirm leaves a posted entry that the cancel removes, and the revert plan says so (`Odoo made account.move 101 ... when it ran; the revert does not remove it`).

**Sending payslips out.** With the OCA `hr_payroll_document` the wizard `payroll.management.wizard` (`send_payrolls`, values `subject` and `payrolls`, the attachments to split) reads the employee identification numbers out of the text of the PDFs, makes one PDF for each employee found (encrypted with the number, unless the employee opts out), stores it on the employee as a payroll attachment and sends it with a mail template. No action opens it and no record is its subject (it is a menu window), so its entry is `on: model` and `records` is not given (it is refused `usage`: `opened from a menu, not from a record`); the entry is listed under `ir.attachment`, which `for` names, and the PDFs travel in the values:

```bash
oom-ops run core.wizard --conf $C --set model=payroll.management.wizard --set for=ir.attachment --set method=send_payrolls --set 'values={"subject":"June","payrolls":[[6,0,[2929]]]}'
```

```text
payroll.management.wizard 11: send_payrolls; Odoo answered with an action: ir.actions.client (display_notification)
  made: ir.attachment 3588 (Payroll_hx1-1017 39821 June_hx1-1017 39821 Employee.pdf)
  made: ir.attachment 3589 (Payroll_hx1-1017 39821 June_hx1-1017 39821 Employee.pdf)
  made: ir.attachment.payroll.custom 41 (ir.attachment.payroll.custom,41)
  made: mail.mail 593 (Payroll hx1-1017 39821 June)
```

A wizard opened with no records has no target to read before and after, so the `made:` lines are the read-back; an entry that lists no `creates:` says `nothing read back: a wizard opened with no records has none`.

hr18 has no mail server, so the mail was made and its state is `exception` with the reason `-2 Name or service not known`: the wizard runs, the payroll attachment and the payroll record stay, and nothing was delivered. The `made:` lines also list the employee's avatar images (`image_1920` and the smaller sizes), which Odoo stored for the first time while the wizard read the employee. The wizard gives the mail template the attachment, and writes the PDF under `/tmp` of the Odoo server. The company needs a country, and an employee is found by `identification_id`.

# Appraisals

Import: key `employee_id`. The row needs `date_close` and `manager_ids`; the managers are employees named by `name`; the template is given by `id`, because a template has no `name` field to look up (`oom-ops run core.read --set model=hr.appraisal.template` lists them). A row is `{"employee_id":"g11-1016 Employee","manager_ids":"Alice Archer","date_close":"2027-02-01","appraisal_template_id":1}`.

```bash
oom-ops run core.import --conf $C --set model=hr.appraisal --set key=employee_id --set rows=appr.jsonl --set 'lookup={"employee_id":"name","manager_ids":"name","appraisal_template_id":"id"}'
oom-ops run core.action --conf $C --set model=hr.appraisal --set record=19 --set method=action_confirm
oom-ops run core.action --conf $C --set model=hr.appraisal --set record=19 --set method=action_back
```

```text
created:
  hr.appraisal: 19
hr.appraisal 19 (g11-1016 Employee): action_confirm; state 1_new -> 2_pending; Odoo answered with nothing
hr.appraisal 19 (g11-1016 Employee): action_back; state 2_pending -> 1_new; Odoo answered with nothing
```

`action_confirm` (undo `action_back`) and `action_done` (to `3_done`; undo `action_back`) send mail to the employee, when the appraisal is visible to the employee and has a work email, and to the managers, and `action_confirm` makes feedback activities. hr18 has no outgoing mail server, so Odoo kept the mail as a queued `mail.mail` row. `action_publish_manager_feedback` toggles `manager_feedback_published`, and `action_send_appraisal_request` answers with the request wizard's window (`hr.appraisal.request.wizard`, `send_button`, which mails the recipients).

# Skills

Import: key `employee_id,skill_id`, the skill named by `name`. The level and the type are given by `id`: two levels are called `Expert` (ids 11 and 15, of different types), and a name that matches both is held `ambiguous` (section 4 of the guide has the hold). A row is `{"employee_id":"g11-1016 Employee","skill_id":"Accounting","skill_level_id":15,"skill_type_id":3}`. `core.read` of `hr.skill.level` shows each level with its `skill_type_id_name`.

```bash
oom-ops run core.import --conf $C --set model=hr.employee.skill --set key=employee_id,skill_id --set rows=skill.jsonl --set 'lookup={"employee_id":"name","skill_id":"name","skill_level_id":"id","skill_type_id":"id"}'
```

```text
created:
  hr.employee.skill: 124
```

A resume line is `hr.resume.line`: key `employee_id,name`, the employee and the line type (`Experience`, `Education`, ...) named by `name`. A row is `{"employee_id":"hx2-1017 24128 Employee","name":"hx2-1017 24128 Analyst","date_start":"2020-01-06","date_end":"2022-06-30","line_type_id":"Experience","description":"Stamped by the coverage test"}`. A second run is `unchanged`, and the revert of the import deletes the line.

```bash
oom-ops run core.import --conf $C --set model=hr.resume.line --set key=employee_id,name --set rows=resume.jsonl --set 'lookup={"employee_id":"name","line_type_id":"name"}'
```

```text
created:
  hr.resume.line: 237
```

# Courses

Import a course schedule: key `name`. Odoo requires `name`, `course_id`, `authorized_by` and `cost`. A row is `{"name":"g11-1016 course","course_id":"Workplace Safety Basics","authorized_by":"Alice Archer","cost":100,"start_date":"2027-04-01","end_date":"2027-04-01","attendant_ids":"g11-1016 Employee"}`, with the course, the employee who authorises it and the attendants named by `name`.

```bash
oom-ops run core.import --conf $C --set model=hr.course.schedule --set key=name --set rows=sched.jsonl --set 'lookup={"course_id":"name","authorized_by":"name","attendant_ids":"name"}'
oom-ops run core.action --conf $C --set model=hr.course.schedule --set record=6 --set method=draft2waiting
oom-ops run core.action --conf $C --set model=hr.course.schedule --set record=6 --set method=back2draft
```

```text
created:
  hr.course.schedule: 6
hr.course.schedule 6 (g11-1016 course): draft2waiting; state draft -> waiting_attendees; Odoo answered with nothing
hr.course.schedule 6 (g11-1016 course): back2draft; state waiting_attendees -> draft; Odoo answered with nothing
```

The course goes `draft`, `waiting_attendees`, `in_progress`, `in_validation`, `completed`, by `draft2waiting` (undo `back2draft`), `waiting2inprogress` (makes an attendee for each employee in `attendant_ids`), `inprogress2validation` and `validation2complete` (Odoo refuses while an active attendee's result is pending). `cancel_course` (undo `back2draft`) cancels it, and `all_passed` sets every attendee's result to passed.

# Knowledge

Import a page: key `name`, a row `{"name":"g11-1016 page","type":"content","content":"A page made by the guide"}`. Odoo adds a `document.page.history` row for each version, `approved` when the page needs no approval. Read the versions with `core.read` on `document.page.history` (`fields=page_id,state,display_name`). The approval flow is `action_to_approve` (undo `action_cancel`), `action_approve` (only an approver may), `action_cancel` (undo `action_draft`), `action_draft` and `action_cancel_and_draft`; `action_to_approve` mails the approver groups' users.

```bash
oom-ops run core.import --conf $C --set model=document.page --set key=name --set rows=page.jsonl
oom-ops run core.read --conf $C --set model=document.page.history --set domain='[["page_id","=",14]]' --set fields=page_id,state,display_name
```

```text
created:
  document.page: 14
{ "rows" : [ { "display_name" : "g11-1016 page #15", "id" : 15, "page_id" : 14, "page_id_name" : "g11-1016 page", "state" : "approved" } ], ... }
```

# Badges and the rest

A badge is a record: key `name`, a row `{"name":"g11-1016 badge","description":"Stamped for the guide"}`. Granting it is a wizard on the badge: `core.wizard` with `model=gamification.badge.user.wizard`, `for=gamification.badge`, `records` the badge's id, `method=action_grant_badge` and `values` `user_id`, or `employee_id` with `hr_gamification` (a many2one value is an id), and `comment`. It makes the grant and mails the badge to the user; Odoo refuses a grant to the acting user. The plan was checked and not applied, because it mails.

```bash
oom-ops run core.import --conf $C --set model=gamification.badge --set key=name --set rows=badge.jsonl
oom-ops run core.wizard --conf $C --set model=gamification.badge.user.wizard --set for=gamification.badge --set records=15 --set 'values={"employee_id":2}' --set method=action_grant_badge --check
```

```text
created:
  gamification.badge: 15
changes:
  gamification.badge.user.wizard action_grant_badge for gamification.badge 15 (g11-1016 badge); values {"employee_id":2}; context {"active_id":15,"active_ids":[15],"active_model":"gamification.badge","default_badge_id":15}
checked only: no run was recorded and nothing was written
```

The other listed models, each read with `core.read` and described by `describe core.action`:

- `gamification.challenge`: `action_start` (draft to `inprogress`), `action_check` (deletes the goals in progress and makes them again for the participants; it may mail and award badges) and `action_report_progress` (mails the progress report).
- `hr.work.entry`: `action_validate` (Odoo checks the entries first; one with no type or overlapping another is marked `conflict`, nothing is validated and Odoo answers `false`).
- `hr.shift.planning`: `generate_shifts` (to `assignment`), `regenerate_shifts` (deletes the planning's shifts and makes them again) and `copy_to_planning` (a window on the copy wizard).
- `slide.channel`: `action_channel_enroll` and `action_channel_invite` answer with the invite wizard's window (`slide.channel.invite`).
- `survey.survey`: `action_send_survey` answers with the invite wizard's window (`survey.invite`).

A shift planning has no name field. It is one week of one year, unique on `year,week_number`, so the key is those two integers: a row is `{"year":2088,"week_number":17}`, and a run that wants to find its own plan again reads `year=2088` first. The planning is made `new`; `generate_shifts` makes a shift for every employee marked for shift planning (nine on hr18) and moves it to `assignment`, `regenerate_shifts` deletes and makes them again. A shift has no name either, so Odoo names it `hr.shift.planning.shift,277`; the result lists the shifts by id.

```bash
oom-ops run core.import --conf $C --set model=hr.shift.planning --set key=year,week_number --set rows=plan.jsonl
oom-ops run core.action --conf $C --set model=hr.shift.planning --set record=18 --set method=generate_shifts
```

```text
created:
  hr.shift.planning: 18
hr.shift.planning 18 (2088 Week 17 (2088-04-19 - 2088-04-25)): generate_shifts; Odoo answered with nothing
  made: hr.shift.planning.shift 277 (hr.shift.planning.shift,277)
  ... (nine shifts)
```

A resource booking (`resource_booking`, `resource.booking`) is scheduled by writing its `start` (Odoo makes or moves its calendar meeting), and its state is computed: `pending` with no meeting, `scheduled` with one, `confirmed` when the requester has accepted it, `canceled` when it is archived. A row sets no state, and one that does is held `state-field`, naming `core.action`. The four methods are listed:

```bash
oom-ops run core.import --conf $C --set model=resource.booking --set key=name --set rows=booking.jsonl --set 'lookup={"type_id":"name","partner_ids":"name"}'
oom-ops run core.action --conf $C --set model=resource.booking --set record=41 --set method=action_confirm
oom-ops run core.action --conf $C --set model=resource.booking --set record=41 --set method=action_unschedule
oom-ops run core.action --conf $C --set model=resource.booking --set record=41 --set method=action_cancel
```

```text
created:
  resource.booking: 41
resource.booking 41 (hx2-1017 24128 booking): action_confirm; state scheduled -> confirmed; Odoo answered with nothing
resource.booking 41 (hx2-1017 24128 booking): action_unschedule; state confirmed -> pending; Odoo answered with nothing
resource.booking 41 (hx2-1017 24128 booking): action_cancel; state scheduled -> canceled; Odoo answered with nothing
```

`action_schedule` answers with a window on `calendar.event` and changes nothing (the state stays `pending`). `action_confirm` makes the requester and the resources' users attendees of the meeting and accepts the requester's attendance; `action_unschedule` deletes the meeting and leaves the booking, to be scheduled again by writing `start`; `action_cancel` deletes the meeting and archives the booking, and `core.unarchive` brings the booking back as `pending`, without its meeting. The working hours are the type's calendar in its time zone (America/New_York on hr18), so a start at 15:00 UTC is inside them and one at 10:00 UTC is not: Odoo answers `Cannot schedule these bookings because no resources are selected for them`.

# Settings and files

HR settings are `res.config.settings` fields, set with `core.configure` (the `settings:` section of its file); the plan compares them with what the server holds and applies the difference as the Settings page would. A setting that belongs to the company (`timesheet_sheets_autodraft` is a field of the company) is read from the company, so the plan for `false` while the company has it on is a change and not `unchanged`. `hr_employee_self_edit` moves the config parameter `hr.hr_employee_self_edit`, which was absent, `True` while the setting was on, and absent again after. A second plan of the same file is `unchanged`. Both settings were read first and put back.

```bash
oom-ops run core.configure --conf $C --set file=settings-on.yaml
oom-ops approve --conf $C --plan $RUN/plan.json
oom-ops apply --conf $C --plan $RUN/plan.json
oom-ops run core.configure --conf $C --set file=settings-on.yaml --check
oom-ops run core.read --conf $C --set model=ir.config_parameter --set 'domain=[["key","=","hr.hr_employee_self_edit"]]' --set fields=key,value
```

`settings-on.yaml` is `settings:` with `hr_employee_self_edit: true` under it. The plan, the apply and the second plan:

```text
plan 20261017080402-core.configure  (core.configure on hr18)
  will write  1    settings: 1
  skip        0
  hold        0
apply 20261017080402-core.configure  (core.configure)
  done          1    verified: 1  not verified: 0
custom:
  settings (settings): returned nothing
plan (not recorded)  (core.configure on hr18)
  will write  0
  skip        1    unchanged: 1
```

A settings change has no revert (the journal says so); putting it back is the same file with `false`.

Files go in by two routes. A file in the DMS is a `dms.file`, loaded by `core.import` with the `content` field given as base64 text (key `directory_id,name`, the directory by `id`); `content` reads back as it was written. A file on an employee's documents (`hr_employee_document`) is an attachment on the employee, made by `core.attach` (a row `{"model":"hr.employee","record":153,"file":"/path/passport.txt","name":"hx2-1017 passport.txt"}`); the employee's `document_count` reads 1 and a second run is `unchanged`. `core.attach` defines no inverse, so its revert is held `irreversible`, saying the attachment goes when the employee is deleted. With `hr_dms_field`, a `dms.field.template` for `hr.employee` gives every new employee a directory in its storage; the directory is visible to the acting user only through a `dms.access.group` the template names, and a file goes into it with the same import. While such a template exists every employee anyone creates gets a directory, so a program keeps the template for as long as it needs and deletes it (its directories go with it). An employee made before the template exists gets a directory from the template's `create_dms_directory`, an `@api.model` method that takes no arguments and reads the record from the context (`res_model`, `res_id`); it is listed `on: model` for `dms.field.template`, so `core.action` calls it with that context and no record, and the `made:` line names the directory (`made: dms.directory 40 (ac4-1017 25383 Directory Employee)`; Odoo answered `dms.directory(40,)`). A second call for the same employee is Odoo's refusal, `There is already a linked directory created.` Run on hr18 on 2026-10-17 under the stamp `ac4-1017`, with the template deleted straight after.

```bash
oom-ops run core.import --conf $C --set model=dms.file --set key=directory_id,name --set rows=file.jsonl --set 'lookup={"directory_id":"id"}'
oom-ops run core.attach --conf $C --set rows=docs.jsonl
```

```text
created:
  dms.file: 29
plan 20261017080359-core.attach  (core.attach on hr18)
  will write  1    attach: 1
  skip        0
  hold        0
apply 20261017080359-core.attach  (core.attach)
  done          1    verified: 1  not verified: 0
custom:
  src:row1 (attach): returned {"checksum":"7ec5d00cef5c702aa6bcab0698cb144fd3383bf5","file_size":23,"id":2942}
```

# Taking the trial data away

Revert each import run in the reverse of the order they were made, each a plan that is approved and applied. A record Odoo holds in a state it will not delete from is a note on the plan, not a hold: run the action the note names (`action_reset_confirm` for a leave in `refuse`, `action_refuse` for an allocation in `validate`), apply it, and plan the revert again. A payslip in `verify` goes back with `action_payslip_draft`. What Odoo made beside the records stays, because no journal holds it: the contact of an employee or a candidate, the report an expense opened, the calendar event of an approved leave (archived by the refuse), a queued mail, and a number taken from a sequence. `core.archive` archives a contact or an employee a revert holds. The records a wizard made (the years, lines and events of a public-holiday copy, the shifts of a plan, the contract of a renewal, the timer line of a switch) are named in the result and stay until the caller removes them: a year's lines go first, because each line's delete takes its calendar event with it. The end of a trial is those records, archived or left, and the consumed numbers; say it in the report.

# Proof

The commands above were run on hr18 on 2026-10-16 under the stamp `g11-1016`. `t/97-hr-actions-live.t` proves the actions of the HR models on hr18 (96 checks), and `t/52-core-action.t` proves `core.action` and `core.wizard` offline; both are in `docs/TEST-RESULTS.md`. Plain 18 is not an HR server: `t/97` records the refusal `not-applicable` there. 17 and 19 are not probed. The public-holiday, accrual, resume, shift, candidate-skill, survey, timer, autodraft, attendance, contract-renewal, booking, settings and file steps were run on 2026-10-17 under the stamp `hx2-1017` by `t/60-hr-coverage-live.t` on hr18 (177 checks), and `t/60-hr-coverage.t` proves their behaviour files and refusals offline (61 checks); both are in `docs/TEST-RESULTS.md`. Every record the live run made was removed, and the two settings it changed were read first and put back.
