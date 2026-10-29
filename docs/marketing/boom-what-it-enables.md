---
title: "BOOM: the Better Odoo Object Mapper"
subtitle: "Headless ERP working alongside headed ERP: what it is, what is there today, what is planned, and what it makes possible"
brand: plain
---

# In short

::: widebox
Odoo keeps the books, the stock, the people and the rules. BOOM lets any program, page, device or AI agent work with Odoo's inner workings directly, through Odoo's own logic and within the permissions of the person using it. Each job gets the simple interface it needs, and the full Odoo interface stays for the people who need all of it.
:::

Headless ERP
: Odoo runs as the system of record behind focused front ends: a page, a kiosk, a scanner, a script, an agent.

Headed ERP alongside
: The same Odoo, the same data, with the full Odoo interface for accountants, managers and administrators. The two run together on one database.

The connection
: BOOM connects to Odoo's controller and calls the same methods Odoo's own screens call. Every rule, computation, constraint and access check Odoo applies still applies.

The person
: Work runs as the signed-in Odoo user, with their groups and record rules, or as a service login acting for a named person, within limits the operation sets.

The versions
: One library across Odoo 16 to 19, with 16 and 18 proved on every release. The differences between series live in data files, so a new series is added as data.

# Who it is for

```datatable
columns: Situation | What BOOM gives
widths: 5.5cm | X
bold: 1
---
Customisations that are local to one business | A page or a small operation pack outside Odoo, in place of an Odoo module with its own development, upgrade and testing cycle
Requirements that are temporary | Something built for a campaign, an audit or a migration, then removed, with nothing left installed in Odoo
Task-based workers who are not regular Odoo users | A screen that does one job in the words of that job: pick this order, log these hours, book this leave
Shared screens on a production line, a warehouse or a counter | A touch-sized interface on one task, signed in as the operator
Other systems that need Odoo's data | Named operations with JSON answers, from the command line, a script or a resident daemon
Customers and suppliers outside the business | Self-service pages served by a separate site, with Odoo kept private behind it
AI agents | Operations an agent can call, each write shown as a plan before it happens and recorded after
```

# How it works

## The three layers

The mapper
: Models, fields, records and relations, read from the live server at runtime. Field definitions come from Odoo, so custom fields and modules are seen as they are installed.

The operations
: One named operation per Odoo action: 130 today, in 14 groups. Each read answers in plain, typed JSON. Each write is planned, approved, applied once through a journal, read back and recorded.

The tools and packs
: Compositions of operations for common jobs (mailshots, user accounts) and packs of operations for an application area (shop, CRM page, reconciliation, credit control). A pack is a folder of Perl modules; it can live with the application that uses it.

## Odoo's own logic, every time

- **Through the controller.** Calls go over Odoo's own RPC routes (JSON-RPC, XML-RPC, a web session, and JSON-2 on 19), into the same model methods the Odoo screens use.
- **A state is changed by its action.** A quotation is confirmed by Odoo's confirm, an invoice posted by Odoo's post, a payment reconciled by Odoo's reconcile. A state field is never written directly.
- **Odoo decides.** When Odoo refuses, the refusal comes back in Odoo's own words, with a stable code and a next step. BOOM keeps no copy of Odoo's rules.
- **Data integrity.** Computed fields, constraints, sequences, chatter, mail and access rules all run as they would for a person at a screen.

## Permissions

- **As the person.** A page signs in with the person's own Odoo login: they see and change what Odoo lets them, and nothing else.
- **For the person.** Where Odoo's own shop reads as the customer and writes with elevated rights scoped to them, an operation can do the same: it acts for a named person, and the scoping is declared in the operation.
- **Group checks.** An application can ask Odoo which groups a person holds before it offers a screen.
- **No credentials in files it writes.** Keys and passwords stay in files only their owner can read; logs, plans and journals never hold them.

## Every write is accountable

```datatable
columns: Step | What happens
widths: 3cm | X
bold: 1
---
Plan | The operation reads what is there and states each change it would make, with the records named
Approve | A person, a rule in the config, or the calling program approves the plan; an edited plan is refused
Apply | Each change is made once, through Odoo, and written to a journal as it happens
Read back | What Odoo now holds is read and compared with what was asked
Record | The run is kept: who asked, for whom, what changed, what Odoo said
Revert | Where Odoo allows it, a run is undone from its journal; where it does not, the plan says so before the write
```

## Performance

- **oomd, a resident daemon.** Loading, sign-in, the TLS connection and the field definitions are paid once by a worker that stays; a web page or job calls it over a local socket.
- **Caches.** Server version, field definitions and user identity are kept and checked against cheap reads of Odoo's own state, so a module install or upgrade is seen. An optional data cache answers a read from a file when the caller names how old an answer it accepts.
- **Measured on Odoo 16, 21 October 2026** (shop pack, local cluster): a change through oomd, plan then apply, took a median of 461 ms; BOOM added a median of 30 ms over the same requests made raw on the wire.
- **Several daemons per instance.** One per site, per agent, per scheduled job, each with its own login and packs.

## Across Odoo versions

```datatable
columns: Series | State
widths: 2.5cm | X
bold: 1
---
16 | The main focus: every release is proved live
17 | Partly mapped (one profile, six behaviour files); not probed on the local cluster
18 | The main focus: every release is proved live
19 | Proved live for the core, CRM, mail through the composer, and JSON-2
```

- **What changes between series is data.** A profile per area maps portable names to each series' fields; a behaviour file per model lists its actions, states and deletion rules. Behaviour files exist today for 58 models, from sale orders and invoices to leave, payslips and helpdesk tickets.
- **A new series is added as files.** Its profiles and behaviour files are written from its source and proved live; the operations and the applications above them stay as they are.
- **Facts are recorded with evidence.** Each series difference is written down with the date and the test that proved it.

## Packaging

- Three Debian packages: the library and operations, the tools, and the packs.
- Runs on any host that reaches Odoo over HTTPS; nothing is installed in Odoo itself.
- Proved in a clean container on every release.

# What is there today

```datatable
columns: Area | Operations
widths: 3.5cm | X
bold: 1
---
Core | Read, group and page any model; make, set, archive and import records; run any Odoo action or wizard; render and fetch reports; templated mail on any record; users, access and group checks; a health check of the connection
CRM | Leads: inspect, export, import, update, assign, tag, note, activities, lost; a pack for a lead page
Mailing | Lists, contacts, subscriptions, blacklist; mailings created, previewed, tested, sent in chunks or slices scheduled in Odoo's own queue; status and cleanup
Helpdesk | Tickets for staff and for customers (their own tickets, replies and closing); teams, stages, tags, categories
Discuss | Channels, messages, posting and read state
Sales and purchase | Confirm and cancel orders through Odoo's actions
Stock | Inspect, adjust, transfer, relocate and dispatch
Shop | Catalogue, product, availability, basket as a quotation, addresses, delivery methods, confirmation, orders
Accounting | Post, draft and cancel; reconcile and unreconcile journal items; undo a bank statement line
Reconciliation | The bank queue, what each line was reconciled to, the history grouped into evidence, a draft reconciliation model tested against history, validation, auto-validate
Credit control | Ageing, the follow-up review, a customer's open items, reminders, statements, notes and promises to pay
Counterparty statements | A partner's items with their matching, and comparison with the partner's own statement
```

## In daily use

- An AI agent runs a live CRM on Odoo 16 through the operations.
- Customer mailshots are prepared, tested and queued on a live Odoo 16 through the mailshot tool.

## Built in the lab

A lazysite site whose apps work on a live Odoo through BOOM: staff sign in with their Odoo login, and the public forms need none. Twelve apps, each a page set and an operation pack, and a public Expo form, built to be ported into real sites:

```datatable
columns: App | For
widths: 3.5cm | X
bold: 1
---
oom-pick and oom-stock | Picking and stock work in the warehouse, with stock look-up, moves and picking scanned by the phone's camera
oom-quote | Quotations
oom-purchase | Supplier onboarding: a public supplier account form, a review queue in a CRM team, correction with a change note, then the supplier, its accounts contact and its bank account made in Odoo
oom-crm | Leads and their history
Expo form | Each visitor straight into Odoo's CRM from a public form
oom-expense | Expense claims
oom-timesheet and oom-attendance | Time and attendance logging
oom-timeoff | Leave requests and balances
oom-payslip and oom-people | Payslips and the staff directory
oom-core | Shared pieces for the other apps
```

- **Offline.** The lab site installs as an app on a phone or tablet. Reads are kept for use out of signal; expenses, time-off requests and timesheet lines are queued and sent on reconnect, each with a key the browser makes so a resend is recognised.
- **A customer-facing face.** The supplier and Expo forms are served with the company name and the form only, with no internal menus or sign-in, for a separate subdomain of a real site.

# What is planned

```datatable
columns: Planned | State
widths: 5.5cm | X
bold: 1
---
Reconciliation workbench, follow-up review, counterparty statement | Operations built (0.40); screen requirements with the lab
E-commerce, full order lifecycle | Filed: basket as quotation, customer accounts and portal logins, invoice and payment reconciliation, courier
Card payments on a site | Filed: an order's payable amount and recording a provider payment, with accounting kept in Odoo
```

# What could be there

Each of these is built from operations that exist today; what is missing is the front end.

```datatable
columns: Use | What it would look like
widths: 5cm | X
bold: 1
---
Kiosks and self-service screens | A touch screen on one task (clock in, collect an order, register a visitor), signed in as the operator or acting for the visitor
Customer onboarding | A form that makes the customer, their addresses and a portal login in Odoo, with each step planned and recorded, as the supplier form does for suppliers
Product brochure pages | A focused page per product or range, read from the catalogue as it stands
Several brands from one Odoo | One site per brand, each with its own daemon, login and packs, on one Odoo database
Price list management | Price lists imported, compared and updated by key, each change planned before it is applied
Product lifecycle documents | Documents kept against products and stages, with Odoo's attachments and states
Bespoke devices | A device that calls the daemon on its host, with the same permissions and journal as any other caller
Offline CRM for visits | The lab's offline queue extended to leads and notes, so a visit out of signal is recorded and sent on reconnect
Integration with other systems | A system that calls the operations on a schedule or an event, with structured answers and errors
AI assistants for staff | An agent that reads for a person and proposes writes as plans the person approves, through a standard agent interface
```

# Why it holds together

- **One source of truth.** Every front end reads and writes the same Odoo. Nothing is copied into a second store to keep in step.
- **One set of rules.** Odoo's business logic and permissions apply to every caller, headless or headed.
- **One record.** Every write, from any front end, is planned, applied, read back and recorded the same way.
- **Small pieces.** A page, a pack, a daemon: each can be added or removed without touching Odoo or the other front ends.
