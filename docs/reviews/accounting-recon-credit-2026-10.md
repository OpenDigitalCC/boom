---
title: "Bank reconciliation, debtor follow-up and counterparty statements on Odoo 16 and 18"
subtitle: "What Odoo and OCA offer, what OOM can read today, and what is missing. Research of 21 October 2026, from the Odoo source in the cluster's images and the local OCA clones"
brand: plain
standard-margins: true
---

# The headlines

- **Community 16 and 18 apply no reconciliation model.** The matching code in Community 16 (`_apply_rules`) is called only by Enterprise's reconciliation screen; Community 18 has no matching engine at all. `auto_reconcile` is a stored flag that something outside Community must act on.
- **OCA `account_reconcile_oca` (16.0, local clone) applies models**: at statement-line creation (models with `auto_reconcile` reconcile the line at once, so at import) and when a line is opened in its screen. There is no cron. Reading its proposal field (`reconcile_data_info`) can reconcile the line as a side effect, so it must be treated as a write. No 18.0 version is on this host.
- **The demo instances hold no bank statements** and no text-driven reconciliation model, so every live proof needs a built fixture.
- **OCA credit control is not on this host**; `partner_statement` (account-financial-reporting) is local for 18 and exists upstream for 16.

# Statement lines and what they were reconciled to

- `account.bank.statement.line` inherits `account.move`. Its own fields include `payment_ref` (the label), `partner_id`, `partner_name`, `account_number`, `transaction_type`, `amount`, `amount_residual`, `is_reconciled`, `running_balance`; the note is the move's `narration`. 18 adds `statement_name`, `statement_balance_end_real` and `transaction_details`.
- The to-check flag is `to_check` on 16 and `checked` on 18, with the meaning inverted.
- The line's move holds one liquidity line (the journal's default account), a suspense line while unreconciled (the journal's suspense account) and, once reconciled, the counterpart lines.
- A counterpart on a receivable, payable or outstanding account carries partials (`matched_debit_ids`, `matched_credit_ids`) to the invoice, bill or payment line. A write-off counterpart has none and may name the model that made it (`reconcile_model_id`).
- With OCA's `keep` mode the statement move keeps its suspense line and a separate move holds the counterparts, linked by partials.

# Matching keys differ between the series

- 16: `matching_number` is the full reconcile's name (`A1`) or the literal `P` for any partial; `account.full.reconcile` has a `name`.
- 18: `matching_number` is the full reconcile id as text (`5`) or `P<n>` per connected group of partials; `account.full.reconcile` has no `name`.
- `account.partial.reconcile` has the same shape on both: debit line, credit line, amount, `max_date`, full reconcile.

# Reconciliation models

Header fields: `rule_type` (`writeoff_button`, `writeoff_suggestion`, `invoice_matching`), `auto_reconcile`, `to_check`, `matching_order`. Conditions: journals, `match_nature` (received, paid, both), amount band, text on label, note and transaction type (`contains`, `not_contains`, `match_regex`, applied with `re.match`, so anchored at the start), partners and partner categories, currency, payment tolerance, months to look back. Counterpart lines: account, label, amount type and value, taxes, analytics. Partner mapping lines: partner, label regex, note regex. 18 adds `counterpart_type`.

Odoo 16's own text matching keeps alphanumeric tokens of four or more characters; a model's `auto_reconcile` acts only when the candidate allows it.

# Debtor facts

- Per customer: `credit` (receivable balance), `credit_limit` and whether it is used, payment terms, `trust`; 18 adds days sales outstanding.
- Per invoice: due date, payment state, residual, `invoice_payments_widget`.
- Aged balances are derived from the open receivable lines by due date.
- Community has no follow-up, reminder or "last reminder" field. The last contact can only be read from the chatter for a known template.
- `partner_statement`: outstanding, activity and detailed activity statements per partner and date range, with aging buckets and per-currency running balances; no mail template or statement run of its own (its roadmap says so); rendering its report gives the PDF.

# A partner's items and their matching

Community has no partner ledger report. The items are the posted receivable or payable `account.move.line` rows of the partner; the matching is the full reconcile, the partials, and on 18 the `P<n>` group. A running balance comes from an opening balance before the start date plus the rows in date order. "Open as at a date" must ignore partials dated after it, as `partner_statement` does.

# What OOM has and what is missing

- Has: `core.read` of every model above; `core.make` and `core.set` for reconciliation models; `core.wizard` (active ids) for `partner_statement`'s wizards; `core.report`; `comms.send` (lead-shaped).
- Missing: grouped reads (`read_group`), paging, reconcile and unreconcile operations, a statement-line trace, evidence grouping and model drafting, a partner-items read, a debtor read, and a templated mail on any record. These are specified in `docs/specs/acct-40.md` (generic), `recon-1.md` and `credit-1.md` (packs).
