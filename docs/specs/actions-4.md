---
title: "core.action calls a listed model-level method"
subtitle: "The owner's ruling of 2026-10-17, from the actions-3 finding: core.action cannot call an @api.model method, which blocks attendance by badge and DMS directory creation"
brand: plain
---

# Where this comes from

`core.action` passes record ids as the first argument. Some public Odoo methods take no records: they are `@api.model` methods, called on the model with their own arguments. actions-3 found two the HR coverage needs:
- `hr.employee` `register_attendance(card_code)` (OCA `hr_attendance_rfid`): the only public way to check an employee in or out. Called with record ids, Odoo answered `register_attendance() takes 2 positional arguments but 3 were given`. Called with the card code alone, it checked an employee in and then out.
- `dms.field.template` `create_dms_directory`.

The owner ruled on 2026-10-17 that OOM may call a model-level method, only when the behaviour file lists it. This is the same rule as for a record method: Odoo's own method, listed, nothing guessed.

Read first:
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- `docs/specs/actions-1.md` and `actions-2.md`;
- `lib/Odoo/Ops/Core/Action.pm` and `ActionCommon.pm`;
- `lib/Odoo/Ops/Behaviour.pm`;
- `behaviours/hr.employee/18.yaml`, which says why `register_attendance` is not listed yet;
- `t/52-core-action.t`, `t/60-hr-coverage-live.t`.

# The behaviour entry

An `actions:` entry gains `on: model` (the default is `on: records`):

```yaml
actions:
- method: register_attendance
  module: hr_attendance_rfid
  on: model
  params:                 # the positional arguments, in order, with their types
  - name: card_code
    type: str
  creates:
  - model: hr.attendance
  evidence: ...
```

`params` names and types the positional arguments the method takes (`str`, `int`, `bool`, `json`). A model-level entry without `params` takes none.

# core.action

`oom-ops run core.action --set model=M --set method=NAME [--set args=JSON] [--set context=JSON]`

- For an `on: model` entry, `record` and `records` are refused with `usage`: the method takes no records. `args` is a JSON list checked against `params`: count and type. A mismatch is refused with `usage`, naming the parameter.
- For an `on: records` entry, an `args` list is passed after the ids, as now.
- The plan is one custom change. It shows the model, the method and the arguments. It does not predict the result.
- Apply calls `execute_kw(model, method, args, {context})` with no ids. The result is reported as now: `nothing`, `true`, a window, or a value (a dict or list summarised in one line, with the full value in `returned`).
- `creates:` works as actions-2 has it: the records this login made in each listed model while the call ran are named in `made:` lines. A model-level method has no record to read back, so there is no state before and after. When `creates:` is listed, the `made:` lines are the read-back. When it is not, the line says `nothing read back: a model-level method has no record`.
- Revert plans the entry's `undo` when it names one (also a model-level entry, with the same arguments), or holds `irreversible`, naming what was made.
- The audit `action` event carries `ids: []` and `args_count`. Argument values are never logged, as for every parameter.

# Entries to list

Each needs source evidence and a live run on hr18:
- `hr.employee` `register_attendance(card_code)` (hr_attendance_rfid), with `creates: hr.attendance`. The live test gives a stamped employee a stamped card code, calls it twice (in, then out), and reads the attendance.
- `dms.field.template` `create_dms_directory`. Read its signature in the source first. If it takes arguments, list them in `params`.

Add an entry only for a method the source shows is `@api.model` and public.

# Tests

- Offline: `t/52` or a new file for:
  - `on: model` loading;
  - args count and type refusals;
  - `record` refused;
  - the `execute_kw` shape with no ids;
  - `made:` lines and the `nothing read back` line;
  - revert held `irreversible`.
- Live on hr18 (`tmp/ops-hr18.conf`): the two entries above in `t/60-hr-coverage-live.t`. Stamp everything and leave nothing.
- `./scripts/live-proof.sh hr18` with the HR files, and the usual 16, 18 and 19 files.

# Documentation

- `docs/OPS.md`: `core.action` describes `on: model`, `params` and `args`.
- `docs/AGENT-GUIDE.md` section 4.1: at most two sentences. The guide is at 987 lines, with a cap of 990.
- `docs/use-cases/hr.md`: the attendance section shows the badge check-in.
- `docs/MAPPER-SPEC.md` section 9: rows for the two entries.
- `debian/changelog`: bullets under the open 0.26 entry.
- State the behaviour as it stands, with no history.
