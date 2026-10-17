---
title: "record-1: one-record primitives for pages, and the lab's three defects"
subtitle: "The owner's ruling of 2026-10-17 on the lab filing 2026-10-17-oom-lab-findings-from-lazysite-pages.md: generic ops first (O-1's generic half), and fixes for O-2, O-3 and O-4"
brand: plain
---

Read first:
- the filing;
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- `docs/reviews/packs-and-oomd-design-2026-10-17.md`, section "Core primitives for pages";
- the lab's own pack `/srv/projects/odoo/oom/lazysite-oom-dev/apps/oom-crm/lib/` (read-only), which shows what a page needs.

# The primitives

A lazysite binding can feed only `str`, `int` and `bool` parameters from a request, and every one of these takes only those:

| Op | Kind | Parameters | Does |
|---|---|---|---|
| `core.get` | read | `model`, `id` (int), `fields` (comma list as str) | One record. Each many2one gives its id under the field and its label under `<field>_name` with `portable_type: text`. Each field carries its portable type. A missing id is `refused/missing`, naming it. |
| `core.set` | write | `model`, `id`, and one `set.<field>` per field (str, typed and checked against `fields_get`: integer, float, monetary, boolean, date, datetime, selection by key, many2one by id, char, text, html) | Writes those fields of one record. The plan shows each field's before and after. A state field the behaviour file says is changed by actions is refused as `state-field`, as `core.import` refuses it. One2many and many2many are refused by name (a later piece). |
| `core.make` | write | `model`, and `set.<field>` pairs as above | Creates one record and names it (`made:`). Required fields without a default are refused at plan, by name. |

They go through plans, journals, read-back, revert and the audit like every write. The `set.` prefix keeps field names out of OOM's own parameter names. How a binding passes `set.*` pairs from a request is lazysite's to settle (note it in the report for the sites agent).

# The defects

| Ref | Fix |
|---|---|
| O-2 | `core.read` (and every read that returns `<field>_name`) gives the label `portable_type: text`. Check every pack's reads for the same gap. |
| O-3 | The stale check at apply compares the before-image normalised the way the runner's verify does (a many2one as its id, whether the plan held `[id, label]` or the bare id). Add a test with each form. Either form in a plan applies; nothing else changes. |
| O-4 | An invariant is checked only around writes made by the pack that declares it, or by operations that opt in to it. The CRM pack's `probability-manual` no longer judges a `core.make` of a lead. The plan says which invariants it will check. Prove it with the lab's case: a plain lead create applies clean. |
| O-7 | `docs/OPS.md` says plainly that `oom-ops run` prints text, and `--json` gives JSON for scripts. One sentence, no history. |

# Tests

- **Offline:**
  - each primitive: typing, refusals, state-field, required fields, revert, audit with no values;
  - O-2's type;
  - O-3 with both before-image forms;
  - O-4 with a foreign write.
- **Live on 16, 18 and 19 and hr18:** `core.get`, `core.set` and `core.make` round trips on `res.partner` and `crm.lead`, stamped and reverted; the lab's O-4 case on 16. Do not use `lzs16`.

# Documentation

- `docs/OPS.md`: the three primitives.
- `docs/AGENT-GUIDE.md`: at most one line (cap 990).
- `debian/changelog`: bullets under the open 0.29 entry.
- State the behaviour as it stands.
