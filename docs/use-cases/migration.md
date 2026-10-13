---
title: "Migrating into Odoo with OOM"
subtitle: "A migration project that maps in its own code and loads through core.import"
brand: plain
---

# Purpose

How a migration project uses `libodoo-oom-perl`: the project reads the legacy system, maps each row into Odoo's own field names in its own code, and hands the records to `core.import`. OOM owns what follows - type checks, relations by name, matching on a key, the plan as the difference, one apply, read-back, journal, revert. Everything in this note was run on 13 October 2026 against the local Odoo 16 and 19 stacks with the files under `docs/examples/migration/`; the counts quoted are what those runs printed.

::: widebox
The mapping is the part that changes per project and belongs to the project. The load is the same every time and belongs to OOM. A migration is finished when a re-run of every load plans `unchanged` for every row that stood, and the holds are the rows a person decided about.
:::

# The shape of the project

```datatable
columns: Piece | Where | What it is
widths: 3.5cm | 3.5cm | X
bold: 1
---
Source reader | the project | reads the legacy table, export or API; DBI, CSV, whatever the source speaks
Mapping | the project | one function per target model: legacy columns to Odoo field names, the legacy spellings to codes, the judgements that hold a row
Records | the boundary | a list of `{ key, values, held? }` - the contract between the project and OOM
`core.import` | OOM | types, relations, matching, buckets, plan
`Runner` | OOM | apply once, before-images, read-back, journal, revert
Site config | the project's deployment | `url`, `db`, `login`, `api_key_file`, `allow_writes`, `runs_dir`
```

`docs/examples/migration/migrate.pl` is the whole middleware for one model in one file; a real project splits it by model and keeps the mapping tables in data.

# From the source shape to Odoo

The sample legacy table (`legacy-customers.csv`) has the columns a customer ledger usually has. The mapping to `res.partner`:

```datatable
columns: Legacy column | Odoo field | How
widths: 3.2cm | 3cm | X
bold: 1
---
`CUST_CODE` | `ref` | trimmed; the key. Empty code: the row is held `no-key`, because a created record could not be recognised on a re-run.
`INV_NAME` | `name` | title case
`ADDR1`, `ADDR2`, `TOWN`, `POSTCODE` | `street`, `street2`, `city`, `zip` | trimmed; postcode upper-cased
`COUNTRY` | `country_id` | the legacy spellings (`Untied Kingdom`, `UK`, `france`) mapped to an ISO code in the project; OOM resolves the code through `lookup: { country_id: 'code' }`. A spelling not in the table holds the row with its reason.
`TEL` | `phone` | trimmed
`EMAIL` | `email` | lower-cased; a value that is not an address holds the row (`rule:email '...' is not an address`)
`VAT_NO` | `vat` | spaces removed, upper-cased. Odoo validates the number itself where `base_vat` is installed - see Findings.
`ACCOUNT_STATUS` | `category_id` | `ON STOP` becomes a tag `On stop`; every row gets `Legacy import`; tags are created when missing (`create_missing`)
`CREDIT_LIMIT` | `comment` | carried as text in the notes, because the sample target has no credit-limit field
(constant) | `is_company`, `customer_rank` | `yes`, `1`
```

The judgements - what holds a row - are made once in the mapping and travel in the plan with their reason. Nothing is dropped on the way: a held row is in the plan, in the journal and in the next re-plan until the source is corrected.

# The run

## Configure the target first

`configure.yaml`: the modules the data needs, the parameters, the company. Plan, review, apply; a second run plans nothing.

```bash
oom-ops run   core.configure --conf site.conf \
  --set file=configure.yaml
oom-ops apply --conf site.conf --plan <plan.json>
```

## Partners through the middleware

```bash
perl migrate.pl --conf site.conf legacy-customers.csv
```

The first plan from the six sample rows:

```text
plan: create 3, duplicate-in-source 1, held-rule 1,
      new-res.partner.category 2, no-key 1
  held src:legacy-1004: held-rule - rule:email 'not-an-email' is not an address
  held src:line5: no-key - key ref is empty - a created record could not be
      recognised on a re-run
  held src:legacy-1002: duplicate-in-source - same ref as source row #2
```

Three partners to create, two tags to create first (support rows, outside the row count), three rows held by name. `--apply` applies it; the journal records each change with its outcome and the read-back.

## Products, then variants

Templates by `default_code` from a CSV in field names, through the command line; then what lives on the variant:

```bash
oom-ops run core.import --conf site.conf \
  --set model=product.template --set key=default_code \
  --set rows=products.csv
oom-ops apply --conf site.conf --plan <plan.json>
oom-ops run core.import --conf site.conf \
  --set model=product.product --set key=default_code \
  --set rows=variants.csv
oom-ops apply --conf site.conf --plan <plan.json>
```

Creating a template creates its variant; the second import matches the variant by the same code and writes the barcode. Both series: templates `create 3`, variants `update 2`, re-plan `unchanged 3`.

## The proof: re-run

```text
plan: duplicate-in-source 1, held-rule 1, no-key 1, unchanged 3
```

Every row that stood is `unchanged`; the three holds stand until the source is corrected. This is the state both local instances ended in.

# What apply taught

The first apply on the 19 instance did not finish:

```text
applied: done 2, failed 1, held 0, not_attempted 5, skipped 0; verified 2
```

The journal named the failure: Odoo refused the first partner because its VAT number did not pass the `base_vat` check (`The VAT number [GB123456789] ... does not seem to be valid`). The runner stops at a failed change by default, so the rows behind it were `not_attempted`; nothing half-landed. The source value was corrected and the load re-run: the two tags created on the first attempt were found by their `unique_by` and `skipped`, the partner created, the next failure (a French number) named in turn, corrected, and the third run ended `done 1, skipped 2`.

Two lessons for the mapping:

- Odoo's own validations run at apply, not at plan. A mapping should carry the checks it can (a VAT checksum, a postcode shape) as holds, so the plan says so before anything is written.
- The 16 instance has no `base_vat`, so the same rows loaded there first time. The target's installed modules are part of the migration's facts; `core.configure` makes them explicit.

# Two routes for the mapping

```datatable
columns: Route | When | File
widths: 3cm | X | 4.5cm
bold: 1
---
A program | the mapping needs code: lookups across tables, dates in several shapes, rules with more than one condition, a source that is not a file | `migrate.pl`
A Source mapping | the mapping is column to field with transforms, value maps, templates and simple holds; no program to deploy | `partners.mapping.yaml`
```

Both produce the same records and the same plan shape. Since 0.08 the mapping file also covers what used to need the program for a ledger like this one: `title_case` and `phone:44` as transforms, a `require: email` that holds a row with a bad address (`rule:email email failed`), a `require: present` on the name, and a `kind: dbi` reader for the ledger's database itself (credential in a 600-mode file, never in the mapping). The mapping-file route planned on the six sample rows, on 16 and on 19, after the program's route had loaded them (13 October 2026, plan only): `update 3, held-rule 1, no-key 1, duplicate-in-source 1`. The three updates are the differences the plan shows and `on_match` decides - the `+44` form of the telephone number on all three, and the VAT number's spacing on `1001`, which the file leaves as the ledger holds it. For a one-country ledger `vat: { transform: ["vat:GB"] }` checks the number as well and holds a bad one as `rule:vat invalid:vat`, which is the check this note says a mapping should carry; the sample is not one country, so the example file shows the line commented.

`oom-ops mapping-skeleton --conf site.conf --set model=res.partner` starts a mapping for a model by printing every stored, writable field commented out with its type, comodel and required marks, which is the way to begin the next model.

# Rehearsal and cut-over

rehearse on a clone
: Run the whole sequence against a copy of the target (on the cluster, a snapshot of the live database into an idle slot). Review the plans, apply, re-run until every load is `unchanged`. Keep the holds list: it is the data-quality report for the source owner.

cut over
: Freeze the source, run the same sequence against the live target. The plans should match the rehearsal's shape; a surprise is a changed source.

undo
: Every apply leaves a journal; `oom-ops revert --journal <journal.jsonl>` plans the undo (deletes creates, restores before-images) as a plan of its own, applied the same way.

re-run after the cut
: A late batch from the source is the same load again: new rows `create`, corrected rows `update`, the rest `unchanged`.

# Findings recorded from these runs

- The root product category is `All` on Odoo 16 and `Goods` on 19: a category named in a mapping must be the series' own (MAPPER-SPEC section 9). The sample products carry no category for that reason.
- Related fields with an inverse (`product.product.name`, `type`) report `store: false, readonly: false` and are writable; OOM refuses only read-only non-stored fields.
- One RPC call per change, with a read-back each: measure the rehearsal and plan the cut-over window from it rather than from the row count.
- Writes carry `tracking_disable` and the mail-silencing context: a load leaves no chatter and sends no mail.

# Files

```datatable
columns: File | Purpose
widths: 5.5cm | X
bold: 1
---
`legacy-customers.csv` | six sample rows in a legacy ledger's shape, including the three that must be held
`migrate.pl` | the middleware: read, map, judge, plan, `--apply`
`partners.mapping.yaml` | the same mapping as a Source file, with the transforms and `require` holds of 0.08
`products.csv`, `variants.csv` | templates and variant barcodes in field names
`configure.yaml` | the target's modules, parameters and company
```
