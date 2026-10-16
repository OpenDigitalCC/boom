---
title: "Use cases"
subtitle: "What libodoo-oom-perl has been used for, each with its proof"
brand: plain
---

# Index

Each note describes a way of using OOM that was built and run, names the executable record, and points at the example files to start from.

```datatable
columns: Note | What it covers | Proof | Start from
widths: 3.6cm | X | 3.2cm | 3.4cm
bold: 1
---
`migration.md` | a migration project: mapping the legacy shape in the project's own code, `core.import` for the load, products then variants, re-run as the proof, the apply failure that Odoo's validation caused, rehearsal and cut-over | `t/96`, the runs of 13 October 2026 on 16 and 19 | `docs/examples/migration/`
`headless-erp.md` | Odoo behind an application: a lead with a scanned card, basket to paid order, expense from a receipt, portal self-service over the web session | `t/95`, 7 of 7 on 16 and 19 | the code in the note
`configuration-as-code.md` | an instance brought to a declared state: modules, parameters, settings, company, users, languages | `t/16`, live on 16 and 19 | `docs/examples/configure.yaml`
`crm-operations.md` | the crm pack as run on a live CRM: leads from a web-form source, activities with a brief, display reads with portable types, follow-up mail | the crm-ops's runs | `docs/OPS.md`
`mailshot.md` | a mailshot through Odoo's mass mailing: contacts onto a list from a file, a draft from HTML with the unsubscribe link, a test read in a mail catcher, the send, and progress from Odoo's counters (opens, clicks, cancelled opt-outs); driven by `oom-ops` alone, or by `oom-mailshot` | `t/85`, 142 checks on 16; the tool, `oom-mailshot`: `t/83` | `docs/examples/mailing/`
`documents.md` | "print this invoice and give me the file": an invoice, a sale order and a purchase order made, confirmed or posted and brought to the calling service as files, by render over a web session or from a stored copy, with the multi-host caveat and the revert order; installed with the library at `/usr/share/doc/libodoo-oom-perl/use-cases/documents.md` | `t/48-core-report-live.t` on 16, 18 and 19 | `docs/OPS.md` ("Documents")
`hr.md` | the HR functions of Odoo 18 outside Odoo, by area (employees, time off, attendance, timesheets, expenses, recruitment, contracts, payroll, appraisals, skills, courses, knowledge, badges): the reads, the keyed imports (date keys included) and Odoo's own actions through `core.action` and `core.wizard`; installed with the library at `/usr/share/doc/libodoo-oom-perl/use-cases/hr.md` | `t/97-hr-actions-live.t` on hr18; the commands of the note, run on hr18 on 16 October 2026 | `docs/OPS.md` ("Odoo's own actions")
`lazysite.md` | a Perl web platform on Odoo: a form becomes a record, a person acts as themselves over the session, pages read portable descriptors and write through named operations; written to survive the platform's own changes | the session and import proofs above; the platform side is design | `docs/MAPPER-SPEC.md`
```

# The pattern they share

```datatable
columns: Need | OOM piece
widths: 5cm | X
bold: 1
---
talk to Odoo from Perl | `Odoo::Client`, `Model`, `Record`: RPC with typed errors, `fields_get` introspection, x2many commands
act as a person | `Odoo::Transport::Session`: sign in once, carry the session, every call attributed
change live data safely | `Odoo::Ops`: a named operation plans, a person reviews, apply once, read back, journal, revert
load records | `core.import`: records in field names, keyed, planned as the difference
declare an instance | `core.configure`: one file, the plan is the difference
load leads with CRM rules | `crm.import` and the crm pack
send a mailshot with opt-out handling | `mailing.*`: contacts, a draft, a test, the send, progress from Odoo's counters; `oom-mailshot` puts them in order and enforces test-before-send
```
