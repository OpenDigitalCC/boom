---
title: "Migration tools under OOM"
subtitle: "What the odoo-manager and etl tools did, and how libodoo-oom-perl now carries that work"
brand: plain
---

# Purpose

Two tool sets were customised for a migration project (MSSQL and CSV into Odoo 17) and were placed in `inbox/migration-tools/` on 13 October 2026: `odoo-manager/` and `etl/`. This note records what each piece did, judged from the source, and maps every function onto the OOM surface as shipped in 0.05 - what is already covered, what is a small addition, and what is a new operation. The intent is that the next migration is run through `oom-ops` with plans, journals and read-back, and the old tools are retired.

Nothing here has been run; the old tools need a FreeTDS/ODBC container and a live MSSQL source that this host does not have. Claims about the old code are read from it; claims about OOM are from the 0.05 tree and its tests.

::: widebox
OOM already holds the three things the old tools lacked: a preview before any write, a journal with before-images, and read-back after. What it lacks for a migration is one generic load operation over any model (the old tools' `import_data`), a DBI reader beside csv and json, and a handful of transforms. The old tools' real workhorse - YAML mapping, source rows, transforms, held rows with reasons - is the shape `Odoo::Ops::Source` already has.
:::

# What was in the folder

## odoo-manager

A Perl container (Debian trixie, `Frontier::Client` XML-RPC, `DBD::ODBC` over FreeTDS, `Excel::Writer::XLSX`) mounted at `/srv/app`, kept alive with `sleep infinity` and driven by `docker compose exec`. Four libraries, eleven one-shot scripts and one project.

```datatable
columns: Piece | What it does | State
widths: 4cm | X | 3.5cm
bold: 1
---
`OdooConnect.pm` | XML-RPC client authenticating with login and password from `config.json`; system parameter get/set/unset, model and field listing, module install (`update_list` then `button_immediate_install`), user password set, LDAP server add/list/remove (`ldap.server`), and an `import_data` that maps rows through a YAML mapping and batch-creates 100 at a time. | Working for the admin verbs; `import_data` is a sketch (see Findings).
`DataExporter.pm` | YAML mapping to a source (MSSQL table or CSV), field mapping with static, computed and composite fields, transforms, then an `.xlsx` for Odoo's own import screen. | The most complete piece; this is the path the project used.
`DataTransforms.pm` | 35 named transforms: case and trim, strip HTML, round/cast/multiply, VAT and phone formatting, email cleaning, regex replace/extract/match, `map_value`, `default_if_empty`, `chain`, and validation that leaves `[INVALID:...]` markers collected into a `_validation_errors` pseudo-field. | Working; three date transforms are placeholders returning their input (`transform_functions_todo.md`).
`DBYAMLWriter.pm` | `fields_get` on a model to a skeleton mapping YAML: every field listed, `ignore: 1`, a default transform by type, relation targets. | Working; the generated `product.product.yaml` in the project is its output.
`common-scripts/` | Eleven one-liners over `OdooConnect`: model list, fields, records, modules list and install (from a file), system params get and set, user password, LDAP add/list/remove. | Working; each prints or warns, none previews.
`projects/<name>/` | The migration itself: a target Odoo 17, an MSSQL source, CSV exports of products and contacts, a module list, an LDAP server YAML, mapping templates for partner (invoice and delivery addresses) and product, and notes listing prerequisites (a renamed warehouse, a unit of measure, unique barcodes). | Partial; `run_load.sh` installs modules and the LDAP server, the data loads were run by hand.
```

## etl

A second container (`perl:latest`, `DBIx::Class`, `DBD::Pg`, `DBD::ODBC`) with three files: a `hello.pl`, a table `etl_transform_columns (table_name, column_name, transform_type)` and a script registering which columns of an interim Postgres table get which transform type. It is the start of a staging-database design - land raw rows in Postgres, tag columns, transform in place, then load - and went no further.

# Findings on the old code

These matter because they are the reasons not to port the code as it stands.

No preview, no record
: Every script writes on invocation. `import_data` batch-creates and, on failure, `warn`s and carries on, so a half-loaded batch leaves no record of which rows landed. There is no journal, no before-image and no way to re-run safely: a second run creates duplicates, because nothing is keyed.

`import_data` is a sketch
: `my $value = $row->{$field_name} or next` drops every `0`, empty string and `undef`, so a boolean `false`, a zero price and a blank are all silently omitted. Only `trim`, `round` and `lookup` are applied on this path; the 35 transforms live in `DataTransforms.pm`, which this path never loads. `_lookup_record` tests `$field->{required}` on a string, so a missing relation never dies. Many2one lookups are by `name` with `limit 1` - the first match wins without saying so.

Two half-paths instead of one
: The export-to-xlsx path (complete) and the direct-RPC path (sketch) share a mapping format but not code; transforms, composite fields and validation exist only on the export path. The project used the xlsx path and Odoo's import screen, which is why the RPC path was never finished.

Password authentication
: `OdooConnect` logs in with the admin password from `config.json`. Odoo 16 and 19 both accept API keys over RPC (MAPPER-SPEC §9); a key minted for the migration user is the OOM way.

Validation as markers
: Invalid values become `[INVALID:...]` strings carried into an `_validation_errors` pseudo-field, which the composite `comment` writes into the partner's notes. The data arrives, with its faults written into it. OOM's shape is the opposite: a row with a fault is held by name and never written, and the hold is in the plan for a person to resolve.

Generated documentation
: `data_exporter_documentation.md` is corrupted - an unescaped `$` in a regex example swallowed a block and the later sections are repeated three times. It is not a reference.


# Mapping onto OOM

```datatable
columns: Old piece | OOM today (0.05) | Gap
widths: 3.8cm | X | X
bold: 1
---
`OdooConnect` connection | `Odoo::Client` over JSON-RPC, XML-RPC or the web session; API key from a 0600 file, TLS CA pinning, typed `Odoo::Error`, retries on transport faults only. Booleans are plain, the `Frontier::RPC2::Boolean` conversion goes away. | None.
`module-install.pl`, `modules-list.pl` | `core.configure` section `modules.install`: `button_immediate_install`, verified by the module row's state, unknown names held as `unknown-module`; the owning slot restart is the cluster's `odoo-instance.sh module-install`. | Done 13 October 2026 (0.08): `update_list` is called once before the search when a named module is not found. Live on 16, 18, 19 (t/24).
`system-param-set.pl`, `system-params-get.pl` | `core.configure` section `params`: create or write with a before-image, idempotent. | Done 13 October 2026 (0.08): `~` as the desired value plans `param-unset` (an `unlink` with a before-image). Live on 16, 18, 19 (t/24).
`system-user-password.pl` | Not in `core.configure` by design: users are created without a password (`no_reset_password`) and the cluster's `odoo-instance.sh user-set-password` writes a generated one to a 0600 file. | A mapper-level password set would put the secret in the plan file. If needed, an operation taking `password-file=` and journalling a redacted `vals`. Not needed for a migration.
`system-ldap-*.pl` | An `ldap` section in `core.configure` (0.08): servers of `auth_ldap`, held `module-missing` when it is not installed or in the same file, `user_template` resolved by login with archived users included, the password from a `bind_password_file` and never in the plan. | Done 13 October 2026. The model is `res.company.ldap`, not `ldap.server`, and has no name field: a server is recognised by company and host. Live on 16, 18, 19 (t/24).
`model-list.pl`, `model-get-fields.pl`, `model-get-records.pl` | The mapper: `$odoo->model($m)->fields_get`, `search_read`; `core.check` and `crm.inspect` for shaped reads. | None; these are one-line Perl, not operations.
`DBYAMLWriter` | `Odoo::Ops::Profile` descriptors and `Odoo::Portable::describe` know the field types; nothing writes a mapping skeleton (as of 0.05). | Done 13 October 2026 (0.08): `oom-ops mapping-skeleton --set model=<model>` (the read operation `core.skeleton`) prints a `Source` mapping with every stored, writable field commented out and its types beside it. Live on 16, 18, 19.
`DataExporter` sources (MSSQL, CSV) | `Odoo::Ops::Source` readers `csv`, `jsonl`, `json-dir`; paths relative to the mapping. | Done 13 October 2026 (0.08): `kind: dbi` with `credential:` (a 600-mode file of `dsn`, `user`, `password`, read by `Odoo::Ops::Credential`) and `sql:`; `table:` + `order_by:` was not built (write the SELECT). `libdbi-perl` is a Recommends of the deb; the database's own driver (`DBD::ODBC` for MSSQL) is the project's. Offline on DBD::SQLite and a fake handle; live through SQLite into `core.import` on 16, 18, 19.
`DataExporter` field kinds | `from` with `transform`, `template` (Template Toolkit over the whole record - this is the composite `comment` field), `const`, `map`, `add`, per-field `on_match`. | None in shape.
`DataTransforms` | `trim lower upper collapse split digits blank_undef`. | Done 13 October 2026 (0.08): `title_case`, `regex:PATTERN:REPLACEMENT`, `strip_html`, `round:N`, `vat:CC` (format and check, GB checksum), `phone:CC`. `str_to_date` with `%Y-%m-%d` (the only format the templates use) is the identity on an ISO date; `require: date` checks it. Other date formats are still a program's job.
Validation (`[INVALID:...]`, `_validation_errors`) | Held rows with a reason: `hold_flags`, `hold_when` rules over the raw record, `overrides` per key; every row comes back as `values`, `held` or `error`. | Done 13 October 2026 (0.08): a per-field `require:` (`present`, `email`, `number`, `date`, `regex:...`) and the `invalid:vat` mark from `vat:` hold the row as `rule:FIELD REQUIRE failed`. The old `skip_if_invalid` is this; the old `error_placeholder` blanked the field and wrote the fault into the notes, and is deliberately not carried: the whole row is held.
`import_data` and the xlsx round trip | `crm.import`: plan create or update per row by a `Match` key, per-field `on_match` policy, before-images, verify by read-back, journal, revert - for leads only. | **`core.import`** (the one real piece of work): the same cycle over any model named in the mapping, see below.
`etl` interim Postgres | The plan file is the interim: rows read, transformed, keyed and judged, written to `plan.json` for review, then applied once and journalled. | None. At some twelve thousand products a staging database adds nothing; the held list in the plan is the column-tagging the etl table was for.
`projects/<name>/notes.md` prerequisites | `core.configure` has no warehouse or unit section. | These are three rows: a `stock.warehouse` write by `code`, a `uom.uom` create, and a duplicate-barcode hold. The first two are `core.import` rows with a two-line mapping; the third is a `Source` duplicate-key hold (`Match->has_key`).
```

# `core.import` - shipped in 0.06

The old `import_data` and `DataExporter` collapse into one operation with the shape `crm.import` already has, generalised. The owner's ruling of 13 October 2026 sets its first case: the mapping is done in middleware, in a separate project that consumes OOM, so the operation takes records already in Odoo field names, in-process, and owns everything after the mapping. Built, offline-tested (t/17, 54 checks) and live on 16 and 19 (t/96, 31 checks each: partners with a country by code and a tag created when missing, product templates by `default_code`, variant barcodes, a re-run all unchanged, an overwrite with before-images, and the same through `oom-ops` from a CSV).

entry
: `records` (a Perl list, the middleware case), `rows` (a `.jsonl`, `.json` list or `.csv` in field names) or `mapping` (a `Source` mapping targeting the model) - exactly one per run. A record is `{ key, values, held?, error? }` or a flat map; a hold the caller decided travels with its reason.

mapping
: A `Source` mapping whose `target` is either a profile logical model (as now) or a physical model name with `key:` naming the field that identifies a row (`ref`, `default_code`, `barcode`, `login`). Physical targets get descriptors from `fields_get` through `Odoo::Portable`, so type checks and portable readings still apply.

relations
: `many2one` by a named lookup field (`lookup: res.country.code`), `many2many` by a list of names to `[4, id]` commands, both resolved in the plan with `active_test` off where the old tool needed it; an unresolved lookup holds the row by name (`lookup: country 'Untied Kingdom' not found`) rather than taking the first `name` match.

buckets
: `create`, `update`, `unchanged`, `held`, `error`; `input_count` equals their sum (`feedback_buckets_must_sum`).

apply
: `create` with a list of values (one call per batch; 16 and 19 both accept a list and return a list), `write` per changed row, `verify` by reading the key field and the written fields back; journal and revert as the Runner already does.

re-run
: A second run of the same mapping plans `unchanged` for every row that landed, which is the test that the load is keyed; the old tools had no equivalent, and that is what made them dangerous to re-run.

Done on 13 October 2026 (0.08), offline (t/22, t/23, t/16, t/17) and live on 16, 18 and 19 (t/24; 17 not probed): the `dbi` Source reader and the transforms and `require` holds (for a mapping done in OOM rather than in middleware); the `ldap` section, `update_list` and parameter unset in `core.configure`; `mapping-skeleton`. The old `yaml-templates/` remain the acceptance material for the mapping side. Read against them: `trim`, `title_case`, `strip_html`, `round`, `regex_replace`, `split_by_comma`, `value_map`/`map_value` (the mapping's `map`), `constant` (`const`), `clean_email` (`trim`, `lower`), `validate_email` (`require: email`), `format_vat` and `validate_vat` (`vat:GB`) and `cast` and `lookup` (`core.import`'s type coercion and `lookup`) are each expressible; the LDAP template's fields (server, base, filter, user, password, company, create_user, user_template) are each in the `ldap` section, the company by name rather than id. `str_to_date` formats other than `%Y-%m-%d`, and the `error_placeholder` note-writing, are not carried.

::: recommendation
Retire `odoo-manager` and `etl`; keep their mapping templates as the acceptance cases for the mapping side. The folder stays out of git.
:::

# What the next migration looks like

```bash
oom-ops run core.configure --conf ops.conf \
  --set file=migration/configure.yaml        # modules, params, ldap
oom-ops apply <run>
oom-ops run core.import --conf ops.conf \
  --set mapping=migration/partners.yaml      # dbi reader, keyed by ref
oom-ops apply <run>
oom-ops run core.import --conf ops.conf \
  --set mapping=migration/products.yaml      # csv reader, keyed by default_code
oom-ops apply <run>
```

Each `run` writes a plan to review - counts per bucket, every held row with its reason - and nothing moves until `apply`. Each `apply` leaves a journal with before-images and a result with `verified` beside `done`. Running the same three commands again plans `unchanged` throughout, which is the proof the migration is complete and the proof it can be rehearsed on a clone before the live cut.
