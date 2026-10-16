---
title: "Facts the HR survey found wrong: empty values, ambiguous lookups, booleans, rights, keys"
subtitle: "From docs/reviews/hr18-survey-2026-10-16.md, sections 6 and 8, 0.22 on hr18 (Odoo 18 with 285 HR modules)"
brand: plain
---

# Where this comes from

A survey drove OOM against hr18 across every installed HR module. Section 6 of the survey lists what OOM did wrong or reported untrue. Most of it is general, not HR. This spec fixes those facts. Odoo's actions are docs/specs/actions-1.md, built beside this one: do not edit `lib/Odoo/Ops/Behaviour.pm`, `behaviours/` or add operations here.

Read first:
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- the survey, sections 3, 6 and 8;
- `lib/Odoo/Portable.pm`, `lib/Odoo/Record.pm` and wherever a read value is turned into output;
- `lib/Odoo/Ops/Core/Import.pm` (`_resolve`, the key check);
- `lib/Odoo/Ops/Runner.pm` (before images, undo values);
- `lib/Odoo/Ops/Core/Rights.pm`, `Skeleton.pm`, `Unarchive.pm`;
- `t/33`, `t/96`, `t/50`.

Write documentation as the behaviour stands, with no history (`docs/specs/guide-10.md`'s rule).

# The facts to fix

1. **Odoo's `false` is not `0` (survey 6.3, the root of 6.2).** Odoo answers `false` for an empty char, text, html, date, datetime, selection, binary and many2one. OOM shows it as `0`, and a real `"0"` can then only be told from empty by its quotes.
   - Make every read surface (`core.read`, the `--json` output, the record objects) give an empty value of these types as JSON `null`.
   - A boolean stays `true` or `false` (or `1` and `0` where OOM prints booleans that way today: be consistent and say which in OPS.md).
   - Use `fields_get` types to decide. Never guess from the value.
2. **Revert restores empty as empty (6.2).** A before image records an empty field as empty (`null`). The undo writes Odoo's `false` back, never `0` or `"0"`. Old journals hold `0` for a field that was empty: when the field's type is not numeric or boolean, read that `0` as empty.
   - Test it: write a char, html and date field that was empty, revert, and read back empty. Do this offline and live on 16 and 18.
3. **An ambiguous lookup is held (6.4).** When a `lookup` value matches more than one record (active, or archived when the import reaches archived ones), the row is held `ambiguous`, naming the ids and the field. It never picks the first. Declare it (t/99) and add it to the guide's section 5 table: that one table edit is allowed.
4. **A JSON `true` for a boolean is accepted (6.5).** `true`, `false`, `1` and `0` all mean what they say for a boolean field. A value of the wrong type gets a reason that names the field's type, not "a list".
5. **`core.rights` prints the chain, not a Perl reference (6.6).** Fix the `via` chains. Check `core.rights` and `core.whoami` against `matrix`. They are `-` in every column there: probe them, or mark them as reads that apply on every series.
6. **Minor (6.7).**
   - `core.unarchive`'s journal label says `unarchive`.
   - `core.skeleton` marks a field `REQUIRED` only when Odoo requires it and has no default (`fields_get` `required` and `default_get`).
7. **A date or datetime field can be a key (section 8).** `core.import` accepts `date` and `datetime` fields in a key, composite or alone. Values compare as Odoo stores them: a datetime in UTC, as the guide says for datetimes. This lets `hr.leave` key on `employee_id,request_date_from`, and `hr.attendance` on `employee_id,check_in`.

# Tests and checks

- Offline: `./scripts/run-tests.sh --summary` by the worktree's absolute path. Each fix has a test, and tests that pinned the wrong value are changed.
- Live:
  - `live-proof.sh 16 t/96-core-import-live.t t/50-core-archive-read-live.t`, and the same on 18.
  - `live-proof.sh hr18` with a new or extended live test for item 2 (revert of empty fields on `hr.employee`), item 3 (`hr.skill.level` `Expert` is ambiguous on hr18) and item 7 (an `hr.attendance` keyed on `employee_id,check_in`).
  - `live-proof.sh hr18 <test>` uses `tmp/ops-hr18.conf`.
- On hr18 the data is a screenshot demo: never change or delete an existing record. Stamp yours `p10-1016` and revert them.

Docs: OPS.md, MAPPER-SPEC, TEST-RESULTS, and a `debian/changelog` bullet under `0.24 UNRELEASED` (append). Never touch other stamps on the demo instances (mailing 24, tryout-1015, live-test, OOMT, OOMM, g1015, ag1015, t2-1309, t2b1015, t3-1705, t4-2017, t5-0510, t6-1016, t7-1016, t8-1016, t9-1016, m5r-1016, m4guide, oomR*, oomA*, r3p*, p8d*, g10-1016, hrs-1016, HR Demo, Northwind).
