---
title: "quality-47: a data-quality read that returns counts and ids"
subtitle: "core.quality counts duplicates, empty required fields, broken links and malformed values on one model, and never returns a value"
brand: plain
---

Read first: `docs/specs/README.md`; `lib/Odoo/Ops/Core/Group.pm` and `lib/Odoo/Ops/Core/Read.pm` (follow their parameter, scope and answer shape); `lib/Odoo/Ops/Core/ReadContext.pm`; `docs/OPS.md` on `core.group`. For the idea only, not the code: `/srv/projects/odoo/research/mcp-odoo/src/src/odoo_mcp/data_quality.py` (an external Odoo MCP server reviewed on 18 November; its checks were correct on demo18, but it returns sample rows, which OOM must not do).

Owner decision (18 November): OOM gets a data-quality read to run before a migration rehearsal, returning **counts and record ids only**. A value of a client's record (a name, an email, a VAT number) never leaves the operation: not in the answer, not in a message, not in an error, not in a log line.

# Q-1: `core.quality`

A read operation. `read_scope`: the named model's `search_count`, `search_read`, `read_group` and `fields_get`, and for the `dangling` check the `search` of each many2one's comodel (declared the way `core.read` declares a model given as a parameter).

Parameters:

- `model` (str, required).
- `checks` (list, default `duplicates,required,dangling,format`): any of the four below; an unknown name is a usage error naming it.
- `fields` (list, optional): the fields the checks look at. Without it: `duplicates` and `format` look at the model's stored char fields whose name is `email`, `email_from`, `email_normalized`, `vat`, `ref`, `barcode`, `default_code`, `phone`, `mobile` or `login`, where the model has them; `required` and `dangling` look at every stored field of the right kind. A named field the model lacks is a usage error naming it.
- `domain` (json, default `[]`) and `archived` (bool), as in `core.read`: the records checked.
- `ids_per_finding` (int, default 20, at most 200): how many record ids a finding lists.
- `batch` (int, default 2000): records read per `search_read` page.

Checks, each giving zero or more findings:

`duplicates`
: For each field, records whose values are equal after normalising: trim, collapse inner whitespace, case-fold; for an email field also drop a `mailto:` prefix. Empty values are not duplicates. A finding is per field: `groups` (how many distinct normalised values occur more than once), `records` (how many records are in those groups), and `sample` (up to `ids_per_finding` groups, each a list of record ids, largest groups first). Values are compared in memory and are never put in the finding; a group is named by its position, not its value.

`required`
: For each stored field `fields_get` marks `required` (not a boolean, and not one with a default Odoo fills: skip a field when `default_get` gives it a value), the records where it is empty (`search_count` of `[(f, '=', False)]` within `domain`). A finding: `field`, `records`, `sample` (ids).

`dangling`
: For each stored many2one, records that point at a record of the comodel that does not exist (`read_group` by the field gives the referenced ids; the comodel's `search` with `active_test` off on those ids gives the ones that exist; the rest are dangling). A finding: `field`, `comodel`, `targets` (how many missing ids), `records`, `sample`.

`format`
: For email fields: a value with no `@`, with whitespace inside, or with more than one `@`. For every field checked: a value with leading or trailing whitespace. A finding: `field`, `kind` (`email` or `whitespace`), `records`, `sample`.

The answer: `model`, `series`, `checked` (records in `domain`), `findings` (a list, each carrying `check` plus the keys above), and `clean` (true when there is none). A check that cannot run on the model (no field of its kind) gives no finding and is named in `skipped` with the reason. When `checked` is above 200,000, the operation is refused `refused/too-large` naming the count and saying to narrow `domain`. Odoo's own refusals come back as Odoo gave them, as in `core.read`; but an error that would carry a value (none known; check Odoo's `read_group` errors) must not be passed into a message.

`oom-ops run core.quality` prints the findings one per line in the shape of `core.group`'s rows, plus a final `clean` or the number of findings.

# Tests and documentation

- Offline `t/180-quality47.t` on the fake. Cover:
  - each check, with a finding and without one;
  - the normalisation: case, spaces, `mailto:`;
  - empty values ignored;
  - the default field set, and a named field the model lacks;
  - `required` skipping a field with a default, and booleans;
  - `dangling` with an archived target that exists, which is not dangling;
  - `ids_per_finding` and its cap;
  - the `too-large` refusal;
  - batching across pages.

  Also add a test that no value appears anywhere in the answer or the printed output: seed values with a unique marker and assert the marker is absent from the serialised answer and from STDOUT and STDERR. Add what the fake needs (`default_get` if it lacks it; keep it strict).
- Live `t/181-quality47-live.t`, gated like `t/177`, on 16 and 18 (the ops configs). It seeds stamped partners:
  - two whose emails differ only in case and spacing;
  - one with an email without `@`;
  - one with a trailing space in `ref`.

  Run `core.quality` with `domain` limited to the stamp, and assert the findings and counts exactly, and that no seeded value appears in the output. Clean up by archiving, as `t/177` does. Record the runs in `docs/TEST-RESULTS.md`.
- `docs/OPS.md`: a `core.quality` section in the voice of `core.group`, and a line in the operations table. Say plainly that it is for before a migration, that it returns counts and ids only, and that `dangling` reads the comodel with `active_test` off.
- `docs/MAPPER-SPEC.md` section 9: any series difference found, for example `default_get` or `read_group` on a many2one between 16 and 18.
- `debian/changelog`: bullets under the open 0.47 entry.

Out of scope: fixing anything it finds; checks across models; phone-number parsing.
