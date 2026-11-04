---
title: "import-44: local times become UTC, and quiet reaches make, set and action"
subtitle: "A time-zone transform in the mapping file; the quiet option on the three operations that lack one; hr.employee on 19"
brand: plain
---

Read first: `docs/specs/README.md`; the filing `inbox/2026-10-27-time-zones-in-mapping-and-records-odoo-makes-on-import.md` (F1); `lib/Odoo/Ops/Source.pm` and the mapping grammar in `docs/OPS.md` (the `datetime` transform); `lib/Odoo/Ops/Quiet.pm` (from quiet-43) and `lib/Odoo/Ops/Core/Make.pm` (its `quiet`, from people-43); `lib/Odoo/Ops/Core/Set.pm`, `Action.pm`; the HR-client mapping `/srv/projects/clients/hr-client/tools/time-import/layouts/standard/mapping.yaml` (read only).

# T-1: a time-zone transform

Exports from time clocks carry local time, sometimes on a 12-hour clock or with an offset; the mapping can parse a datetime but not convert it, so every non-UTC row is held.

- Extend the `datetime` transform: `datetime:FORMAT:ZONE`, where ZONE is an IANA name (`America/New_York`), a fixed offset (`+05:30`), `UTC`, or `@column` taking the zone from another column of the row. The value is converted to UTC in Odoo's `%Y-%m-%d %H:%M:%S`. FORMAT accepts `%I` and `%p` (12-hour), and `%z` when the offset is in the value (then ZONE may be omitted).
- Use core Perl plus what Debian trixie ships that `debian/control` already names, or `DateTime` with `DateTime::TimeZone` if it must be added (then a `Depends` line and the reason in the commit, as the README says). Record the choice and why.
- A row whose value does not parse, or whose `@column` zone is unknown, is held with the value and the zone named. A local time that does not exist or exists twice on a DST change is held with the two candidates named; the caller chooses.
- Offline tests: a 12-hour value in New York across a DST boundary, an offset value, a `@column` zone, and the held cases.

# T-2: `quiet` on `core.set` and `core.action`

quiet-43 made one quiet context (`Odoo::Ops::Quiet`) and people-43 gave `core.make` a `quiet` that sends what the behaviour file records. `core.set` and `core.action` have none. Give both a `quiet` parameter with one rule across the three operations: the context sent is the union of the shared quiet context and the behaviour file's `suppress.context` for the effect the write touches; the plan names the keys sent and the effect silenced; `quiet` on a write that no recorded effect silences is still sent (the shared context does no harm) and the plan says no recorded effect applies. Reconcile `core.make`'s refusal of `quiet` on a model with no recorded context with this rule, so the three behave alike; keep the plan honest about what each key does. Offline tests; live on 16 and 18 with an assignee write on a stamped lead.

# T-3: `hr.employee` on 19

fields-43's live test stopped on 19 at `core.make hr.employee`, which needs the required one2many `version_ids` there. Read the 19 source for what Odoo does with a create that lacks it (a default version made, or a refusal), extend D-5's "filled by Odoo" rule if a one2many Odoo fills qualifies, and make the live test pass or skip on 19 with the reason stated. Report the finding.

# Tests and documentation

- Offline tests in `t/171-import44.t`; live in `t/172-import44-live.t`, gated, on 16 and 18, and run once on 19 for T-3.
- The full offline suite passes (`./scripts/run-tests.sh --summary`), t/47 included.
- `docs/OPS.md` for the transform and the parameters; `docs/AGENT-GUIDE.md` only where an existing line changes (cap 988 lines, at the cap now); `debian/changelog` under the open 0.44 entry.
