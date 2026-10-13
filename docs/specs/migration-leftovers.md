---
title: "Migration leftovers"
subtitle: "A dbi Source reader, transforms and holds, an ldap section, parameter unset, a mapping skeleton"
brand: plain
---

# Where this comes from

`docs/MIGRATION-TOOLS.md` (the mapping table and "Still open") and `docs/use-cases/migration.md`. The old tools' mapping templates under `/srv/projects/odoo/migration-to-odoo-tools/legacy-tools/odoo-manager/app/projects/yaml-templates/` are the acceptance material: each must be expressible as a `Source` mapping after this work without losing a field or a rule. Read `lib/Odoo/Ops/Source.pm`, `lib/Odoo/Ops/Core/Import.pm`, `lib/Odoo/Ops/Core/Configure.pm`, `lib/Odoo/Ops/Credential.pm` and `t/13`, `t/16`, `t/17` first.

# A dbi reader

```yaml
reader:
  kind: dbi
  credential: legacy-ledger        # a Credential naming dsn, user, password
  sql: "SELECT * FROM CUS_TBL WHERE CUS_CODE > 0 ORDER BY CUS_CODE"
  key: CUS_CODE
```

The credential is resolved by `Odoo::Ops::Credential` in a new kind `dsn`: a file with `dsn`, `user`, `password` lines (0600, refused inline in a mapping or config; the same discipline as API keys). Rows are the result set as records, keyed by the named column (or `row<n>`). `DBI` is loaded at run time (`require DBI`) so the deb does not depend on it; `libdbi-perl` goes into `Recommends` with the reason in the changelog. Column names arrive as the driver gives them; the mapping names them as they are. Test offline with `DBD::SQLite` if it is installed on this host (`perl -MDBD::SQLite -e1`); if not, with a fake `DBI` handle injected through a `dbh` argument to the reader (the reader must accept one for tests either way), and say which in the report.

# Transforms

Add to the `%TRANSFORM` table of `Odoo::Ops::Source`, each a dozen lines, each in the POD list, each tested:

- `title_case` - each word's first letter upper, the rest lower, on a collapsed string.
- `strip_html` - tags removed, entities `&amp; &lt; &gt; &quot; &nbsp;` decoded, whitespace collapsed.
- `round:N` - a number to N places (string in, string out; non-numeric left as is).
- `regex:PATTERN:REPLACEMENT` - a substitution, global; `\:` in the pattern or replacement is a literal colon; an invalid pattern refuses the mapping at load, by name.
- `vat:CC` - spaces removed, upper-cased, the country prefix added when absent; GB numbers checked with the 9-digit modulus-97 rule (the old `validate_vat` in `legacy-tools/.../DataTransforms.pm` has it); an invalid number becomes `undef` and the row records `invalid:vat` (see holds below).
- `phone:CC` - `Odoo::Ops::Match::norm_phones` with the country code; the first number kept, `+CC…` form.

# Holds from validation

Today a row is held by source flags, `hold_when` rules and overrides. Add a per-field `require:` that holds the row by name when the value, after transforms, does not satisfy it:

```yaml
fields:
  email: { from: EMAIL, transform: [trim, lower], require: email }
  vat:   { from: VAT_NO, transform: ["vat:GB"], require: present }
  zip:   { from: POSTCODE, require: "regex:^[A-Z]{1,2}[0-9][A-Z0-9]? ?[0-9][A-Z]{2}$" }
```

`require` is one of `present`, `email` (the shape `Match::norm_email` accepts), `regex:…`, `number`, `date` (YYYY-MM-DD). A failing field holds the row as `rule:<field> <require> failed` (first failure wins, all are listed in the reason), and the mapping-level `invalid:` marks from `vat:` behave the same. Held rows reach `core.import` and `crm.import` as `held-rule` today - no change there.

# core.configure additions

- `ldap` section: a list of servers for `ldap.server` keyed by `name`: `server`, `port` (389), `base`, `filter` (`(objectClass=*)`), `bind_user`, `bind_password_file` (a file; never a value in the YAML), `create_user` (true), `user_template` (a login, resolved with `active_test` off, held `unknown-template` by name when absent), `company` (by name, default the first). Held `module-missing` when `auth_ldap` is not installed and not in `modules.install` of the same file. Idempotent: a second run plans `unchanged`. Live on 16 and 19 with `auth_ldap` installed through the instance tool (an unreachable LDAP host is fine; Odoo stores the record).
- `modules.install`: call `ir.module.module.update_list` once before the search when any named module is not found, then search again, so a freshly mounted addon is seen; an unknown module stays `unknown-module`.
- `params`: a value of `~` (null) plans `param-unset` (`unlink` with the before-image) for a present parameter and `unchanged` for an absent one.

# mapping-skeleton

`oom-ops mapping-skeleton --conf C --set model=res.partner [--set pack=crm]` prints a `Source` mapping with every stored, writable field of the model commented out, in the mapping's field shape, with the portable type and the Odoo type beside each as a comment, relations with their comodel and the `lookup` the import would need, required fields marked, selection values listed. With `pack`, logical names instead of physical. It is a read operation (`core.skeleton`) that reports `{ mapping => $yaml_text }` and the CLI prints the text. Test offline on the fake's `fields_get`.

# Documentation

`docs/OPS.md` (sources, configure, a line for the skeleton), `docs/MIGRATION-TOOLS.md` ("Still open" becomes done, with the date), `docs/use-cases/migration.md` (the Source route gains the holds), `docs/examples/migration/partners.mapping.yaml` (use the new transforms and `require`), `debian/control` (Recommends), changelog.

# Out of scope

Any other reader kind, writing to a database, a mapping GUI.
