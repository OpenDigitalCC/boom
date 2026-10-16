---
title: "The guide for Odoo's actions and for a module-shaped OOM, with HR as the example"
subtitle: "After primitives-10, actions-1 and modules-1 land"
brand: plain
---

# Where this comes from

0.24 adds `core.action` and `core.wizard`, HR behaviour files, date keys, the `ambiguous` hold, `null` for an empty value, and `not applicable here` for an absent module. This spec writes them into the guide and the use cases, as the behaviour stands, on the merged tree. The code is the truth.

Read first:
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- the three specs and the merged code;
- `docs/AGENT-GUIDE.md`;
- `docs/OPS.md`;
- `t/47`.

# What to write

1. **The guide's section 1:** OOM's operations follow the installed modules. What is absent is `not applicable here`, and the rest works. The caller reads `list --conf` to see what applies.
2. **A new section, "Odoo's actions":** `core.action` and `core.wizard`.
   - What they are, and how a behaviour file lists the methods.
   - What the plan shows, and what the apply reports (state before and after, what Odoo returned, a window answer).
   - Revert with an `undo`, or `irreversible`.
   - That OOM does not predict: Odoo refuses at apply, and the caller decides what next.
   - How to see the list: `describe core.action --set model=M`.
   - One worked example on hr18 (a leave approved and refused), quoted from a real run under your own stamp, and one wizard example (the leave cancel).
3. **A new use case, `docs/use-cases/hr.md`:** shipped like `documents.md` (add it to `debian/libodoo-oom-perl.install` and the `dh_compress -X` list).
   - The HR functions through OOM, by area: employees, time off, attendance, timesheets, expenses, recruitment, contracts, payroll, appraisals, skills, courses, knowledge, badges.
   - For each area: the reads, the imports (with keys and lookups that work, including date keys), and the actions.
   - Commands as run on hr18.
   - It states facts and commands. The workflow ("approve after a manager says so") is the caller's, and the use case says so once.
4. **Section 4:**
   - empty values read as `null`;
   - the `ambiguous` hold;
   - date and datetime keys;
   - a JSON boolean.
5. **Section 5:** the new codes (`unlisted-action`, `unlisted-wizard`, `not-applicable`, `ambiguous`) are in the table. Check the merged table.
6. **Section 6:** revert of a `core.action` change.

# Checks

- `t/47` passes, including its no-history checks across the shipped documents. Add `hr.md` to that list.
- The guide stays under 990 lines.
- `./scripts/run-tests.sh --summary` passes.
- On hr18, never change or delete an existing record. Stamp yours `g11-1016` and revert them.

`debian/changelog`: one bullet under `0.24 UNRELEASED` (append).
