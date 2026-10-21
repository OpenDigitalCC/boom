---
title: "recon-1: the recon pack, bank reconciliation evidence and counterparty statements"
subtitle: "Read the queue and the history, propose a reconciliation model from evidence, test it, and list a partner's items with what each is matched to. Odoo 16 and 18"
brand: plain
standard-margins: true
---

Read first: `docs/PURPOSE.md`, `docs/specs/README.md`, `docs/specs/acct-40.md` (built first), `docs/reviews/accounting-recon-credit-2026-10.md`, `packs/README.md` and the shop pack as the model of a pack.

# The rule this pack keeps

OOM reports facts and a draft; the operator decides. The pack never chooses a clustering threshold, a write-off account when the evidence is mixed, or whether a model auto-validates. It says what history shows and how a model would have behaved on it.

# What Odoo does and does not do (the research)

- A statement line's own move holds a liquidity line, a suspense line while unreconciled, and the counterpart lines once reconciled; counterparts on a receivable or payable account carry partials to the invoice, bill or payment; write-offs carry none and may name the model that made them (`reconcile_model_id`).
- `matching_number` differs: 16 stores the full reconcile's name (`A1`) or `P` for any partial; 18 stores the full reconcile id as text, or `P<n>` per partial group. 18's full reconcile has no name.
- Community 16 and 18 apply no reconciliation model. On 16, OCA `account_reconcile_oca` applies them at statement-line creation and when a line is opened (reading its proposal can reconcile it as a side effect). 18 Community has no matching engine.

# Operations

```datatable
columns: Op | Kind | Gives
widths: 3.6cm | 1.6cm | X
bold: 1
---
recon.queue | read | Unreconciled statement lines (journal, date range, sign, amount band, text): date, label, note, reference, partner, partner name, account number, transaction type, amount, residual, journal, the to-check flag (16 to_check, 18 checked, read the series), and a normalised label (below)
recon.trace | read | One or many statement lines: the liquidity, suspense and counterpart lines; per counterpart its account, partner, taxes, label, amount and reconcile model; the partials and the matched documents (invoice, bill, payment: number, partner, date, amount); a matching key the same on 16 and 18
recon.evidence | read | Reconciled history in a journal and date range, grouped by a caller-chosen key (journal, sign, normalised label prefix or token set, optionally partner and amount band). Per group: line count, amount range, date span, each distinct counterpart signature with its share, the lines that differ from the majority, the models already involved, and a draft reconciliation model (fields as account.reconcile.model takes them) built from the dominant signature
recon.model_test | read | A model (existing id or a draft dict) replayed against history: which lines its conditions select, and for each whether its counterpart equals what was actually done. Counts: selected, agreeing, disagreeing, missed lines of the group. Facts for the operator, never a verdict
recon.model_save | write | Create or update an account.reconcile.model from a draft dict (with its counterpart lines and partner mapping), auto_reconcile off unless given; revert restores the before-image
recon.model_auto | write | Set or clear auto_reconcile on a model; the plan carries the model's latest model_test counts so the operator sees the evidence at the decision
recon.apply | write | Reconcile chosen statement lines as the caller names: to given journal items (an invoice, bill or payment line) and/or a write-off (account, label, taxes, amount) or a named model's counterpart. On 16 with account_reconcile_oca through its reconcile path; otherwise by editing the statement move (counterparts replace the suspense line) and reconciling with Odoo's reconcile(). Revert: undo the line's reconciliation (acct-40 G-3)
recon.partner_items | read | A partner's receivable and/or payable items in a date range and currency: date, due date, number, reference, label, debit, credit, balance, running balance from an opening balance (computed with core.group), residual, and the matching: the group key, the other items in the group, partials with amounts and dates, and whether each item was open as at the end date (partials after it not counted)
recon.partner_compare | read | The partner's items set against the counterparty's statement rows supplied by the caller (rows or a CSV file: date, reference, amount): matched pairs by reference and amount within a caller-set tolerance and date window, amount differences, items only in Odoo, rows only on their statement, and both balances at the end date
```

## Normalising a label

A stated, deterministic rule the caller can see and override: lower case; dates, long numbers and amounts replaced by placeholders; non-alphanumeric characters collapsed; Odoo's own token rule kept alongside (alphanumeric tokens of four or more characters, as Odoo 16's matching does). The draft model uses `match_label` with `contains` for a mid-label fragment and `match_regex` only for a prefix (Odoo applies the regex with `re.match`, anchored at the start).

## What a draft model holds

`rule_type`, `match_journal_ids`, `match_nature` (from the sign), `match_amount` band if the group has one, `match_label` (`contains` or `match_regex` with its parameter), `match_partner_ids` or a partner mapping line when the group has one partner, and `line_ids` from the dominant counterpart signature (account, label, taxes, `amount_type` percentage 100 for a single write-off line). Fields Odoo 18 adds (`counterpart_type`) are set per series.

# Series and editions

- 16 and 18 are both supported for every read; `matching_number` is normalised into one key with the raw value kept.
- `recon.model_save` and `recon.model_auto` work on any edition; whether Odoo applies the model is said in the answer: Enterprise accounting (if `account_accountant` is installed), OCA `account_reconcile_oca` (installed, and its version), or neither (the model is stored; apply it through `recon.apply`).
- `recon.apply` is the same call on every edition; the path it takes is named in the plan.

# Tests

- Offline against the fake (add statement lines, suspense, partials and reconcile models of both series).
- Live: the instances hold no statement lines, so build a fixture on demo16 and demo18 under a stamp with `core.import`/`core.make`: a bank journal, about 60 statement lines over three months with repeated labels (a card processor settlement, bank charges, a standing order rent, customer payments quoting invoice numbers), reconcile them as an accountant would through `recon.apply`, then run evidence, draft a model, test it, save it, set auto, and on 16 with `account_reconcile_oca` installed (on demo16 only: it is an OCA module; install it with the cluster's `addons-add` from https://github.com/OCA/account-reconcile 16.0 and `module-install`) import a second month and see the model applied. For the counterparty view: a partner with invoices, partials and payments, and a supplied statement with one missing item and one amount difference. Remove the fixture at the end.

# Documentation

`packs/recon/README.md` for the lab (every op's parameters, answer fields with portable types, refusals, plan lines), `docs/OPS.md` a paragraph pointing to it, `debian/changelog`. State behaviour as it stands.
