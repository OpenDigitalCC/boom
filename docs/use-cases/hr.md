---
title: "HR through OOM"
subtitle: "Employees, time off, attendance, timesheets, expenses, recruitment, contracts, payroll, appraisals, skills, courses, knowledge and badges: the reads, the imports and Odoo's own actions"
brand: plain
---

# The question

A program has to do what an HR officer does in Odoo: add an employee, book a leave, approve it, open a payslip, confirm an appraisal. OOM makes the same functions available outside Odoo. It reads what Odoo holds, loads records keyed by their natural fields, and calls the method behind each button. What the program does with them, and when, is its own: "approve after a manager says so" is the caller's rule, and OOM carries none. `docs/AGENT-GUIDE.md` (section 4.1) has the plan, the apply and the revert of an action; `docs/OPS.md` has every parameter.

All the commands below were run on hr18 on 2026-10-16: Odoo 18 with the HR modules installed (the Odoo HR apps, the OCA payroll, appraisal, timesheet sheet, course and shift modules), a screenshot demo whose existing records were not changed. Every record the runs made carries the stamp `g11-1016` and was reverted. `C` is the ops config. Ids are the ones that instance gave. Output is trimmed to the lines that matter.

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

The next steps are in the file and were not run here. `action_sheet_move_post` (to `post`) makes the journal entries when there are none and posts them, which takes numbers from the journal's sequence for good; its undo is `action_reset_expense_sheets`, which reverses the entries, and Odoo keeps both. The refusal is a wizard, `hr.expense.refuse.wizard` (`action_refuse`, value `reason`), reached by `core.wizard` after `action_refuse_expense_sheets` answers with its window. `action_cancel` (module `hr_expense_cancel`) deletes the entries and sets the report back to `submit`. `docs/TEST-RESULTS.md` has the live record of the post and its reset (`t/97-hr-actions-live.t`, 2026-10-16). The report that `action_submit_expenses` opened is in no journal: the revert of the expense import removes the expense and leaves the report, which the apply result of the submit named.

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

The other methods are in the file and were not run here. `action_payslip_done` computes the sheet first (unless the company sets `prevent_compute_on_confirm`), `action_payslip_cancel` is refused by Odoo for a done payslip unless the company allows it, and `refund_sheet` copies the payslip as a credit note, confirms it and answers with a window. A batch is `hr.payslip.run`: `close_payslip_run` and `draft_payslip_run` are each other's undo, and the wizard `hr.payslip.employees` (`compute_sheet`, value `employee_ids`, the batch from `active_id`) makes and computes a payslip for each employee in it, which takes a number for each. `docs/TEST-RESULTS.md` has the live record of the confirm, the cancel and the batch (`t/97-hr-actions-live.t`). A payslip prints with `core.reports --set model=hr.payslip` (`payroll.report_payslip`) and `core.report`, as `docs/use-cases/documents.md` shows for an invoice.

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

# Taking the trial data away

Revert each import run in the reverse of the order they were made, each a plan that is approved and applied. A record Odoo holds in a state it will not delete from is a note on the plan, not a hold: run the action the note names (`action_reset_confirm` for a leave in `refuse`, `action_refuse` for an allocation in `validate`), apply it, and plan the revert again. A payslip in `verify` goes back with `action_payslip_draft`. What Odoo made beside the records stays, because no journal holds it: the contact of an employee or a candidate, the report an expense opened, the calendar event of an approved leave (archived by the refuse), a queued mail, and a number taken from a sequence. `core.archive` archives a contact or an employee a revert holds. The end of a trial is those records, archived or left, and the consumed numbers; say it in the report.

# Proof

The commands above were run on hr18 on 2026-10-16 under the stamp `g11-1016`. `t/97-hr-actions-live.t` proves the actions of the HR models on hr18 (96 checks), and `t/52-core-action.t` proves `core.action` and `core.wizard` offline; both are in `docs/TEST-RESULTS.md`. Plain 18 is not an HR server: `t/97` records the refusal `not-applicable` there. 17 and 19 are not probed.
