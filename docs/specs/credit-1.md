---
title: "credit-1: the credit pack, what to follow up and sending reminders and statements"
subtitle: "Debtor follow-up as a simple review: aged and overdue items per customer, the last contact, and a reminder or statement sent through Odoo. Odoo 16 and 18"
brand: plain
standard-margins: true
---

Read first: `docs/PURPOSE.md`, `docs/specs/README.md`, `docs/specs/acct-40.md` (built first: `core.group`, `core.mail`), `docs/reviews/accounting-recon-credit-2026-10.md`, `packs/README.md`.

# The rule this pack keeps

The pack lists and sends; the operator decides who is chased and how. No dunning levels or policies are invented in OOM. Where an instance uses OCA credit control (`account_credit_control`), its runs and levels are read as they are; where it does not, the pack works from Odoo's own facts.

# Facts available on Community 16 and 18

Per customer: receivable balance (`credit`), credit limit and whether it is used, payment terms, the open receivable items with due dates and residuals, `invoice_payments_widget` on invoices; 18 adds days sales outstanding. There is no follow-up or reminder field in Community: the last contact is read from the chatter (`mail.message` on the partner or the invoice) for templates the caller names.

# Operations

```datatable
columns: Op | Kind | Gives
widths: 3.6cm | 1.6cm | X
bold: 1
---
credit.aged | read | Per customer (or one): open receivable balance in age buckets the caller sets (default current, 1-30, 31-60, 61-90, over 90 days past due) as at a date, per currency, with the credit limit and how far over it; grouped in Odoo with core.group
credit.followup | read | The review list: customers with overdue items as at a date (minimum days and amount the caller sets), each with the overdue total, the oldest due date, the items, payment promises or notes logged, and the last reminder or statement sent (date, template, by whom) from the chatter for the templates named. Sorted as the caller asks; nothing decided
credit.items | read | One customer's open items with age, due date, residual, payments applied, and the invoice PDFs available
credit.remind | write | Send a reminder to a customer with a named template (the operator's own mail.template on res.partner), with the overdue invoices' PDFs attached or not; through core.mail; logged in the chatter so credit.followup sees it
credit.statement | write | Send a statement: with OCA partner_statement installed, its outstanding or activity statement PDF rendered by Odoo for the partner and date range and attached to a named template; without it, the statement data from credit.items rendered by the caller is not attached (the pack refuses, saying partner_statement is needed or a caller-supplied PDF file parameter is used)
credit.note | write | Log a note or schedule an activity on the customer (a call made, a promise to pay with a date and amount); read back by credit.followup
```

Rows forms for `credit.remind` and `credit.statement` (many customers in one plan, each with its own preview). `--dry-run` shows each rendered mail.

# OCA modules

- `partner_statement` (OCA account-financial-reporting): local for 18 in the cluster's custom addons; 16.0 exists upstream (version 16.0.1.3.3 in the OCA catalogue). Install on demo16 and demo18 for the live proof with the cluster's `addons-add` and `module-install`.
- `account_credit_control` and `account_invoice_overdue_reminder` (OCA credit-control) are not on this host. If the owner's instance uses credit control, a follow-up spec reads its runs and lines; this spec does not depend on it.

# Tests

- Offline against the fake.
- Live on demo16 and demo18 (shop16 has open invoices too): stamped customers with invoices at several ages and partial payments; credit.aged and credit.followup against hand-computed figures; a reminder and a statement sent to the cluster's mail catcher and read there; a note and a promise read back by followup. Remove what is made.

# Documentation

`packs/credit/README.md` for the lab, `docs/OPS.md` a paragraph, `debian/changelog`. State behaviour as it stands.
