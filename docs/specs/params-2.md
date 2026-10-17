---
title: "params-2: a declared rows parameter (R-1), and core.report's bytes inline (O-11)"
subtitle: "The owner's ruling of 2026-10-18 on inbox/2026-10-18-lazysite-a-declared-rows-parameter.md (lazysite SM1166) and inbox/2026-10-17-oom-lab-quotation-app-findings.md: both into 0.32"
brand: plain
---

Read first:
- the two filings;
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- `lib/Odoo/Ops/Operation.pm` (the parameter types and their checks);
- `bin/oom-ops` (`describe`, `--set`);
- `lib/Odoo/Ops/Core/Report.pm`;
- `lib/Odoo/Ops/CRM/Export.pm` (its inline rows);
- the lab's quotation pack at `/srv/projects/odoo/oom/lazysite-oom-dev/apps/oom-quote/` (read-only).

# R-1: a rows parameter type

A parameter can declare a list of small rows, so a caller (lazysite) can check a value without knowing the operation. `json` stays for the operator only, because a domain is code.

- **Declaration**, in an operation's `params`:

  ```perl
  lines => { type => 'rows', max => 50, required => 1,
             row => { product_id => 'int', qty => 'int', discount => 'int?' } }
  ```

  - each row field is `str`, `int` or `bool`, with `?` for optional;
  - `max` is required;
  - `describe` (and `--json` describe) prints the declaration, and lazysite reads it there.
- **Values.**
  - In the library and the daemon: an array of hashes.
  - On the command line, `--set lines=JSON` with a JSON array of flat objects.
  - Given as `--rows lines=FILE`, a file in the same JSON.
- **Checks, before anything else.** The value must be an array of at most `max` rows. Each row is a hash with only the declared keys, every required key present, and each value of its declared type with no nesting. Strings follow the `str` rules (length, no control characters). A breach is `usage`, naming the row number and the key, as a bad `int` is refused today.
- **Sharing the rules.** `Odoo::Ops::Operation` exposes the check as a class method, `check_rows($decl, $value)`, so a caller can run the same rule before sending.
- **First user.** Add one core use where it serves: if `core.make` (record-1) can create a record with its one2many lines from rows (for example `sale.order` with `order_line` rows of `product_id`, `product_uom_qty`), do it as a `lines.<field>` rows parameter. Check against `fields_get` that the field is a one2many and that each row key is a field of the comodel. Otherwise leave core as it is, and prove the type through a test operation and the crm-page pack.

  Do not build a quotation pack here.

# O-11: core.report inline

- **`inline=1`** returns the rendered file in the report as base64 (`content_base64`), with its `name`, `mimetype` and `bytes`, instead of writing it to a path. `out` and `inline` are exclusive.
- **A cap.** `max_inline_bytes` (default 10 MiB, config key) refuses a larger render with a `refused/too-large` naming the size, so a page cannot pull an unbounded file through memory.
- **Supported interface.** A pack calls `core.report` inline through `Odoo::Ops::Pack->read` (packs-1), so the lab's `lab.quote.pdf` need not subclass `Report` or call `_render`. Add `core.report` to the reads `Pack->read` allows if it is not there.
- **The audit** records the report name and bytes, never the content.

# Tests

- **Offline:**
  - every rows check, with a row number and key in each error;
  - `describe` output;
  - `check_rows`;
  - the `core.make` lines case, if built;
  - inline report: size, cap, exclusivity, base64 round trip, nothing in the audit;
  - `Pack->read` of `core.report`.
- **Live on 16, 18 and 19 and hr18:**
  - an inline sale order PDF, whose bytes start `%PDF`;
  - the rows path where built: a stamped quotation with two lines, reverted.

  Do not use `lzs16`.

# Documentation

- `docs/OPS.md`: "Rows parameters" and `core.report inline`.
- `docs/AGENT-GUIDE.md`: no new line.
- `debian/changelog`: bullets under the open 0.32 entry.
- Rebuild the registry index if modules are added.
- State the behaviour as it stands.
