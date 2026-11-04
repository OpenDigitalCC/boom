---
title: "fields-43: text, many-to-many and empty values reach Odoo as meant"
subtitle: "UTF-8 on the command line, many-to-many in core.set and core.make, clearing a field in core.import, refused versus not found, defaulted required fields, and the URL an action returns"
brand: plain
---

Read first: `docs/specs/README.md`; the filings `inbox/2026-10-27-non-ascii-set-and-wizard-listing.md` (F1, F3 and the 'also found' sections on posted pay history and the pulse survey), `inbox/2026-10-27-task-assignment-mail-and-clearing-a-field-on-import.md` (gap 2), `inbox/2026-10-28-core-import-cannot-empty-a-many2many.md`, `inbox/2026-10-27-three-gaps-from-the-payslip-access-work.md` (1 and 2); `lib/Odoo/Ops/Core/Set.pm`, `Make.pm`, `Import.pm`, `Get.pm`, `Action.pm`, `ActionCommon.pm`; `bin/oom-ops` (argument handling).

# D-1: `--set` decodes its arguments as UTF-8 once

A title with an em-dash given with `--set` was stored garbled, with a "Wide character" warning; the same text from a JSON file was stored right (hr18 runs 20261027220117 and 20261027220210). Find where command-line values are read and where they are encoded for the wire, and make the path decode once and encode once: the stored text equals the typed text. Check every entry point that takes values from `@ARGV` (`oom-ops`, the tools' scripts that pass `--set` or similar). Offline test that sends a value with an em-dash, an accented letter and a character outside the BMP through the `oom-ops` argument path into the fake and reads back the same characters, with no warning.

# D-2: many-to-many in `core.set` and `core.make`

`core.set` and `core.make` refuse many2many fields; `core.import` handles them. Allow them in both, taking the value as a list of ids or of names resolved the way `core.import` resolves them (reuse its resolver), and writing Odoo's replace command (`[[6, 0, ids]]`) with the before value in the plan so the revert puts the old set back. An empty list means clear (D-3). one2many stays refused. Offline tests.

# D-3: an empty value that is meant

`core.import` never writes an empty value, so it could not clear `user_ids` that Odoo defaulted on create (35 tasks), nor empty `document.page.groups_id`. Evidence from hr18: `[]` with `policy overwrite` planned `unchanged`; `false` planned `[[6, 0, [0]]]`, a set to id 0 (a fault in itself: fix it); `[[5,0,0]]` was held unresolved.

- In a row, a JSON `[]` for a many2many with policy `overwrite` means set to none; JSON `false` for a many2one with policy `overwrite` means set to empty. Under the other policies an empty value still leaves the field alone, as now.
- A clear is planned as a write with the before value, and reverted by writing the before value back.
- `false` never becomes `[0]` or id 0 anywhere: find where that happened and fix it.
- For a created record, a field Odoo defaulted that the row clears is written after the create in the same run (state the step in the plan), because the create alone cannot stop the default.
- `core.set` takes the same empty values with the same meaning.
- Offline tests for each case.

# D-4: `core.get` tells a refusal from a missing record

`core.get` reads through `search_read`, so a record the user may not read reads as "has no record with id 31". When the search by id comes back empty, check with `read` on that id (or `check_access_rights` plus `check_access_rule` where `read` cannot be told apart) and answer `refused/access` with Odoo's own text when Odoo refuses, `not-found` only when the record does not exist. Apply the same to any other read operation that shares the code. Offline test with the fake refusing a read; add `access` to the refusal code inventory if it is not there (t/47).

# D-5: a required field Odoo fills on create

`core.make` refused `hr.employee` because `resource_id` is required, though Odoo makes it on create; `core.import` made the same employee. Make `core.make` treat a required field as satisfied when Odoo fills it: a default in `default_get`, or a field `core.import` already treats as filled (share that logic rather than writing a second copy; read how `core.import` decides). The plan names the fields left for Odoo to fill. Offline test.

# D-6: `core.action` gives the URL it was answered with

"Consult Interview" returned an `ir.actions.act_url`; `core.action` said a URL was returned but not which. Report the URL (and its `target`) in the answer. Offline test.

# Tests and documentation

- Offline tests in `t/163-fields43.t`; live in `t/164-fields43-live.t`, gated, on 16 and 18 (the cluster instances), covering D-1, D-2 and D-3 with stamped records. The hr18 key login is archived, so do not rely on `live-proof.sh hr18`.
- The full offline suite passes (`./scripts/run-tests.sh --summary`), t/47 included.
- `docs/OPS.md` for the new values and answers; `docs/AGENT-GUIDE.md` only where an existing line changes (cap 988 lines); `debian/changelog` under the open 0.43 entry.
