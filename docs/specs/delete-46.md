---
title: "delete-46: a general delete with guard rails"
subtitle: "core.delete removes named records of a model the behaviour files list as deletable, in the states they name, through Odoo's own unlink"
brand: plain
---

Read first: `docs/specs/README.md`; the filing `inbox/2026-11-17-no-general-delete-for-draft-records.md` in `/srv/projects/odoo/inbox/` (refer to it by its date only; never copy an instance name, client name or path from it into the tree); `lib/Odoo/Ops/Mailing/Delete.pm` and `lib/Odoo/Ops/Discuss/Delete.pm` (the two domain deletes: follow their plan and result shape); `lib/Odoo/Ops/Behaviour.pm` and `lib/Odoo/Ops/Runner.pm` where they handle `unlink_requires` (around Runner lines 1350-1410); `behaviours/hr.payslip/18.yaml`, `behaviours/hr.payslip.run/18.yaml`, `behaviours/mailing.mailing/*.yaml`, `behaviours/account.analytic.line/*`; `docs/OPS.md` on `mailing.delete` and `core.archive`.

Owner decisions (17 November): the first deletable models are draft payslips and draft payslip batches on 18, draft mailings, and analytic lines outside a done timesheet sheet (where the behaviour files can say so with evidence); the marker guard is optional, and a delete of more than 20 records without it is refused.

# D-1: what may be deleted is a behaviour fact

A new behaviour key, distinct from `unlink_requires` (which records what **Odoo** allows): `delete` records what **OOM** lets `core.delete` remove.

```yaml
delete:
  states: [draft]          # the state field's values (the file's state.field) in which core.delete may remove a record
  noun: payslip            # for messages
  parent:                  # optional, as unlink_requires.parent: the rule reads the parent's state instead
  evidence: ...
```

`Odoo::Ops::Behaviour` loads and checks it (a `config` error naming the file for a bad shape; `states` must be a subset of `unlink_requires.states` where the file has both). Add it, with evidence lines, to `hr.payslip/18`, `hr.payslip.run/18` (draft), `mailing.mailing/16` and `/18` (draft), and to `account.analytic.line` for the series where the timesheet sheet's state can be expressed as a parent rule from source or a probe (if it cannot, leave the line out and say why in the report). A model with no `delete` key is not deletable.

# D-2: `core.delete`

A write operation, `write_scope` the named model plus what the cascade reads. Parameters: `model` (str, required), `ids` (list of int, required, at least one), `marker` (str, optional), `quiet` only if the shared rule gives it for free (otherwise leave it out).

The plan, per record:

- refused, by name, when the model has no `delete` key on the series (`refused/not-deletable`, saying which models are deletable on this series), when an id does not exist (`unknown-record`), or when the record's state is outside `delete.states` (a hold, `not-deletable-state`, naming the record, its state and the allowed states);
- with `marker`, every record's display name must contain it (case-sensitive), else a hold `no-marker` naming the record; without `marker`, more than 20 records is refused as a whole (`refused/too-many`, saying to name a marker or split the call);
- an `unlink` change whose `before` is a full read of the record: every stored field, binary fields recorded by name and byte length only (never their content), so the journal keeps what was there;
- the cascade: for each one2many of the model whose inverse many2one has `on_delete = cascade` (read from `ir.model.fields`, which the op declares in `read_scope`), the child records Odoo would delete with it, named (model, id, display name) and counted, recursively to depth 3; deeper than that is a hold `cascade-deep` naming the path. Attachments (`ir.attachment` by `res_model`/`res_id`) and messages (`mail.message` by `model`/`res_id`) are counted, and the plan says they go with the record. A child model whose own `unlink_requires` its state forbids is a hold naming it (Odoo would refuse the whole unlink).

The plan says plainly that a delete has no revert. Apply runs Odoo's own `unlink` on the records (one call per model, the ids together, so Odoo's own checks see the set) through the Runner, so access rules and `_unlink_*` checks apply; a refusal is a `fault` carrying Odoo's message as Odoo gave it. The read-back proves each id is gone. `oom-ops revert` of such a run says the change has no inverse, naming the record and where its before-image is in the journal.

# Tests and documentation

- Offline: `t/178-delete46.t` on the fake: the behaviour key and its checks; each refusal and hold above; the marker guard and the 20-record limit; the cascade naming children (add `ir.model.fields` `on_delete` to the fake if it has none; keep it strict); the before-image with a binary field recorded as name and length; one unlink call per model; a fault passed through in Odoo's words; revert refusing with the reason.
- Live: `t/179-delete46-live.t`, gated, on hr18 (`/srv/projects/odoo/oom/tmp/ops-hr18-key.conf`): make a stamped payslip batch with two draft payslips whose names carry a fresh marker, plan `core.delete` of the batch with that marker, prove the plan names the two payslips if they cascade (or that it refuses or holds them if they do not, whichever Odoo's schema says), apply, prove all are gone; prove a payslip moved to `verify` by `compute_sheet` is held `not-deletable-state`; prove a model with no `delete` key is refused. On 16 or 18 (the ops configs): a stamped draft mailing deleted by `core.delete`. Record runs in `docs/TEST-RESULTS.md`.
- `docs/OPS.md` (a `core.delete` section in the voice of `mailing.delete`, and the operations table), the behaviour schema in `Behaviour.pm`'s POD, the refusal code table if it lists codes, `docs/MAPPER-SPEC.md` section 9 for any series fact found, `debian/changelog` (open 0.46 entry: add bullets under it).
