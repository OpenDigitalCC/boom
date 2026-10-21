# The credit pack

`credit` is debtor follow-up as a simple review, on Odoo 16 and 18: the open receivable balance of each customer in age buckets, the customers with overdue items, one customer's items, a reminder or a statement sent through Odoo, and a note or promise logged. Its operations are `credit.<op>`. The pack lists and sends; the caller decides who is chased, how and when. It invents no dunning level and no policy: an instance's own credit control (OCA `account_credit_control`) is not read by this pack.

It is for the OOM Lab's builders. Each operation lists its parameters, what its report holds (with portable types), what it refuses and why, and the plan lines it writes.

```text
packs/credit/
  pack.yaml        name credit, version 1.0.0, series [16, 18]
  lib/Odoo/Pack/Credit/*.pm
  t/               10-credit.t (offline, a fake 16 and 18), 20-credit-live.t (demo16 and demo18)
```

Series 16 and 18 only; 17 and 19 are not probed. `credit.remind` and `credit.statement` send through `core.mail`, which refuses any other series (`refused/series`).

# Who it runs as

The operator's own login, on an internal user (no `acts_for`, no service credential): everything is read and written as the config's login, so Odoo's record rules and access rights apply to it. Nothing here changes a user's groups. The login needs to read customers, journal items, entries and mail messages, to create internal notes and activities on customers, and to send mail from the customer's chatter (Odoo's composer). Rendering a PDF (the overdue invoices a reminder attaches, a statement) needs a web session: a config whose credential is `password` (an API-key config is refused `refused/needs-session` by `core.report`, unless the invoice has a stored PDF and `report_source` is `auto` or `attachment`).

# What the figures are

- **Open items** are the receivable journal items (`account_type` `asset_receivable`) of posted entries that are not reconciled (`reconciled` false), dated up to the `as_at` date, of a customer (`partner_id`). Odoo's residuals are used as they stand now: `amount_residual_currency` in the item's own currency and `amount_residual` in the company's. A payment made after `as_at` still reduces an invoice dated before it; the date moves the ages and leaves out items dated after it, and does not undo a later payment. An unapplied payment or a credit note is a negative open item.
- **Age** is in days past the due date (`date_maturity`) as at the date. An item due on or after the date is `current`. With the default bounds `30,60,90`: `1-30` is 1 to 30 days past due (an item due exactly 30 days before is in it), `31-60`, `61-90`, `over 90`. Other bounds (`15,45`) give `current`, `1-15`, `16-45`, `over 45`. An item with no due date counts as current. The pack's bucket edges are its own and are not the OCA statement's (which puts an item 30 days past due in its 30-60 bucket); the statement's bucket figures are Odoo's.
- **Amounts** are decimals rounded to the places of their currency. A customer owed in two currencies has a line for each; `balance` (Odoo's `credit`) and `over_limit` are in the company currency.
- **The credit limit** is Odoo's: `credit_limit` is the customer's limit (0 is no limit), `limit_used` is `use_partner_credit_limit`, and `over_limit` is the balance less the limit when the limit is above 0 and the balance is over it, else 0.
- **The last contact** is read from the customer's chatter, because Community has no follow-up or reminder field. The lines are the ones the pack writes: `credit.remind` and `credit.statement` log `Credit reminder sent: <template name> [<template id>]` or `Credit statement sent: ...` as an internal note once the mail is sent, and `credit.note` logs `Credit note`, `Credit call` or `Credit promise: 500.00 USD by 2026-11-01`. A mail sent any other way (Odoo's own Send button) is not seen by `credit.followup`.

Types below are portable: `text`, `integer`, `decimal`, `boolean` (1 or 0), `list`, `map`; an empty text is the empty string and an absent id or date is null. All reads answer live; nothing is cached.

# Reads

## credit.aged

The open balance of each customer in age buckets, a customer to a row, in the order of their names. Parameters: `partners` (list of integers; none: every customer with open items), `as_at` (text, `YYYY-MM-DD`, default today), `buckets` (list of integers in rising order, default `30,60,90`), `limit` (integer, 1 to 500, default 100 customers), `offset` (integer).

Each bucket is one grouped read by Odoo (`core.group`: the items of the customers in the page, in the bucket's due-date range, by customer and currency, summed). Report: `as_at`, `currency` (the company's), `buckets` (list of `label` text, `from` and `to`, days past due: `from` null for current, `to` null for the last), `count` (customers in this answer), `more` (boolean: customers follow, continue at `offset` plus `count`) and `rows`, one per customer:

- `partner` (integer), `name`, `balance` (decimal, Odoo's receivable balance), `open_total` (decimal, the sum of the items in the company currency), `credit_limit`, `limit_used` (boolean), `over_limit` (decimal);
- `payment_term` (integer or null) and `payment_term_name`; `days_sales_outstanding` (decimal, 18 only);
- `currencies`, a list of `currency` (code), `currency_id`, `total` (decimal) and `amounts` (map of bucket label to decimal).

A customer with nothing open has no row. Errors: `usage` for a date that is not one, buckets that do not rise, a limit out of range or a customer that is not an id.

## credit.followup

The review list: the customers with overdue items, each with what the caller needs to decide. Parameters: `as_at`, `min_days` (integer, default 1: an item counts when it is at least this many days past due; 0 counts an item due that day), `min_amount` (text number, default 0: the customer's overdue total in the company currency is at least this), `partners`, `templates` (list of mail templates, xml id or id: whose last reminder or statement is reported; none: any the pack sent), `order` (`oldest`, the oldest due date first, the default; `amount`, the largest overdue first; or `name`), `limit` (1 to 200, default 50), `offset`, `max_notes` (default 5), `with_items` (boolean, default 1). Only items with a positive residual are overdue; an unapplied credit is reported beside the total, not taken from it. Nothing is decided: a customer meeting the thresholds is listed, however recently they were written to.

Report: `as_at`, `currency`, `total` (customers meeting the thresholds, over all pages), `count`, `more`, `rows`, one per customer:

- `partner`, `name`, `email`, `balance` (decimal), `overdue_total` (decimal, company currency), `oldest_due` (text), `days_past_due` (integer, of the oldest item), `overdue_count`, `unapplied_credit` (decimal, positive: open credit on the customer of any age) and `currencies` (list of `currency`, `overdue` in the item's currency);
- `last_sent` (map or null): `kind` (`reminder` or `statement`), `date`, `template` (integer), `template_name`, `by` (integer, the author's partner), `by_name`, `message` (the chatter message); the newest for the templates named. `sent` (list of the same maps, the newest for each template);
- `notes` (list, newest first, at most `max_notes`): `kind` (`note`, `call`, `promise`), `message`, `date`, `by`, `by_name`, `text`, `on` (`res.partner` or `account.move`: a note may be on one of the customer's invoices) and `record`; a promise adds `promise_date`, `promise_amount` (decimal) and `promise_currency`;
- `activities` (list): `activity`, `summary`, `note`, `due`, `user`, `user_name`, `type`: the activities scheduled on the customer, whoever made them;
- `items` (list, when `with_items`): the overdue items as `credit.items` gives them (without payments and PDFs).

Errors: `usage` for an `order` off the list, `min_amount` that is no number, a range out of bounds; `refused/unknown-template` for a template named that is not there.

## credit.items

One customer's open items, oldest due first. Parameters: `partner` (integer, required), `as_at`, `limit` (1 to 500, default 200), `offset`. Report: `partner` (`id`, `name`), `as_at`, `balance` (decimal), `total` (open items in all), `count`, `more`, `totals` (list of `currency`, `residual` and `overdue`, the sums over the whole customer by Odoo's `core.group`, `overdue` being the items due before the date, credits included), `partner_statement` (boolean: the statement module is installed) and `rows`, one per item:

- `line` (the journal item), `move` (the entry), `name` (its number), `ref`, `move_type` (`out_invoice`, `out_refund`, `entry`), `invoice_date`, `date`, `due`, `days_past_due` (0 when not yet due), `age_days` (days since the invoice date), `currency`, `payment_state`;
- `original` (the item's amount in its currency), `paid`, `residual` (decimals in the item's currency; `original` less `paid`), `residual_company`;
- `payments` (list): the payments applied, from the invoice's own payments widget: `date`, `amount`, `ref`, `journal`, `method`, `move`, `payment`;
- `pdf` (map): `report` (`account.account_invoices`, the report to print it with), `available` (boolean: an out invoice or credit note) and `stored` (integer or null: the attachment of a PDF Odoo already stores) with `stored_name`.

Errors: `refused/unknown-partner`; `usage` for a bad date or range.

# Writes

Each is planned (`oom-ops run`, the dry run) and applied (`oom-ops apply`) like any OOM write, by the login. Several customers in one plan are several rows, each with its own preview.

## credit.remind

Send a reminder: the caller's own `mail.template` made for `res.partner`, rendered for the customer and sent through Odoo's composer (`core.mail`), as the login, with the PDFs of the customer's overdue invoices attached when asked. Parameters: `partner` (integer) or `partners` (list), or `rows` (a `.jsonl`, `.json` or `.csv` file) or `items` (a list of maps, for a program); `template` (text, xml id or id; required); `attach` (boolean, default 0); `invoices` (list of invoice ids to attach instead of the overdue ones); `invoice_report` (default `account.account_invoices`); `report_source` (`render`, `attachment` or `auto`, default `auto`); `as_at` and `min_days` (which invoices are overdue, as in `credit.followup`); `also` (list of extra recipient partners). A row may carry `partner`, `template`, `attach`, `invoices`, `also`, `as_at`, `min_days`, `invoice_report` and `report_source`; the parameters are the defaults for a row that leaves one out.

- **Plan lines.** For each customer: `res.partner N (Name): mail 'Subject' to Name; 2 attachments` (bucket `mail`, a `core.mail` change) and the plan notes carrying the rendered subject, recipients with addresses, the attachments and the body as text. After a mail a support change in bucket `log`: `log the reminder in the chatter of res.partner N`, the internal note that `credit.followup` reads (it is outside the row count). The chatter line is made after the mail is sent; a run that stopped before the mail leaves none.
- **Buckets.** `mail`, `log`. **Holds** (a reason on the row, nothing sent): `unknown-record` (no such customer), `unknown-template`, `template-model` (the template is made for another model), `unknown-report`, `unknown-partner` (an extra recipient), `no-recipient` (the template names nobody for the customer and no `also`), `nothing-to-attach` (`attach` and no overdue invoice), `invalid` (a row with no customer or no template).
- **Apply** renders the template again and refuses `refused/stale` when the mail is not the one the plan showed; it reads back the comment Odoo posted on the customer, the notification of each recipient (`sent`, `exception`, `ready`, with Odoo's failure text) and the `mail.mail` it queued. A mail Odoo could not send is reported as the state Odoo gives.
- **Revert** holds the mail `irreversible` (a sent mail cannot be taken back) and removes the chatter line.
- Errors: `usage` for no customer, `report_source` off its list, a rows file that is not a map per row; `refused/needs-session` when a PDF is to be rendered and the config has no web session.

## credit.statement

Send customers their statement as a PDF attached to the caller's `mail.template` on `res.partner`. With OCA `partner_statement` installed, Odoo renders the outstanding statement (items open at the date, aged) or the activity statement (a date range) of the customer: the report's data are the options of the render, the map the module's wizard builds (`date_end`, `company_id`, `partner_ids`, `show_aging_buckets`, `show_only_overdue`, `account_type` receivable, `aging_type`, and `date_start` for activity), sent to the report route as Odoo's own print action sends them (`core.report` with `options`). Without the module the pack refuses and says so, unless the caller supplies the PDF. Parameters: `partner` or `partners`, or `rows` or `items`; `template` (required); `kind` (`outstanding`, the default, or `activity`); `as_at` (the statement date, default today); `date_start` (activity: the start of the range, required); `aging` (`days` or `months`); `buckets` (boolean, default 1: show the aging buckets); `only_overdue` (boolean); `file` (a PDF the caller made, attached as it is instead of a rendered statement; refused unless it starts with `%PDF-`); `also`. A row may carry `partner`, `template`, `kind`, `as_at`, `date_start`, `file`, `also`.

- **Plan lines.** As `credit.remind`: the `mail` change with the statement in its attachments (the PDF is rendered when the plan is made, and the plan carries it, so what is sent is what was approved), and the `log` line `Outstanding statement as at 2026-10-21 (2 pages) was sent with the template.` in the chatter.
- **Buckets.** `mail`, `log`. **Holds:** `unknown-record`, `unknown-template`, `template-model`, `unknown-report`, `unknown-partner`, `no-recipient`, `invalid`.
- **Refusals.** `refused/needs-partner-statement` (no `partner_statement` and a customer with no `file`; the fix says to install it or give `file`), `usage` (a kind or aging off its list, an activity statement with no `date_start`, a range that ends before it starts, a file that is not there or is not a PDF), `refused/needs-session`.
- **Revert** as `credit.remind`.

## credit.note

Log what was done or promised on a customer, and optionally schedule an activity; `credit.followup` reads both back. Parameters: `partner` (integer, required); `note` (text); `kind` (`note`, `call` or `promise`, default `note`); for a promise `promise_date` (`YYYY-MM-DD`) and `promise_amount` (a number above 0) are required, `promise_currency` (default the company's); `invoice` (an invoice id of the customer: the note goes on the invoice's chatter instead of the customer's); `activity_due` (a date: an activity is scheduled on the customer), `activity_summary` (default the first line of the note), `activity_type` (xml id or id, default `mail.mail_activity_data_todo`) and `activity_user` (a user id, default the login). Nothing is sent to anyone.

- **Plan lines.** `log 'Credit promise: 200.00 USD by 2026-10-28' in the chatter of res.partner N` (bucket `note`, an internal note with the subtype Note, a `mail.message` created as the CRM pack's note is, because the customer's `message_post` needs a sender with an address) and `schedule 'Chase' for 2026-10-28 on res.partner N` (bucket `activity`, a `mail.activity`).
- **Holds:** `unknown-partner`, `unknown-invoice` (no such invoice, or not the customer's), `empty` (no note and no activity), `unknown-activity-type`. Errors: `usage` for a kind off the list, a promise without a date or an amount, a date that is not one.
- **Revert** removes what the apply made (the note, the activity).

# What the pack does not do

It does not choose who is reminded, how often, or with which template; it has no dunning levels, no escalation, no schedule. It does not write off, reconcile or change an item. It does not read OCA credit control's runs and levels. A caller that wants a policy builds it from `credit.followup` (the facts), `credit.remind` and `credit.statement` (the sends) and `credit.note` (the record), and runs the workflow itself.

# Proof

Offline: `packs/credit/t/10-credit.t` on a fake 16 and 18. Live: `packs/credit/t/20-credit-live.t` on demo16 and demo18 (`./scripts/live-proof.sh 16 packs/credit/t/20-credit-live.t`; a stamped fixture of customers with invoices at several ages, a partial payment, an unapplied payment, a credit limit, mail only to the cluster's mail catcher; everything it makes is removed). The results are in `docs/TEST-RESULTS.md`.
