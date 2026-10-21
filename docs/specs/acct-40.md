---
title: "acct-40: the generic pieces bank reconciliation, debtor follow-up and counterparty statements need"
subtitle: "Core primitives (any caller, any model), Odoo 16 and 18. The packs recon-1 and credit-1 are built on them"
brand: plain
standard-margins: true
---

Read first: `docs/PURPOSE.md`, `docs/specs/README.md`, `docs/OPS.md` (`core.read`, `core.action`, `core.wizard`, `core.report`, `comms.send`), and the research summary `docs/reviews/accounting-recon-credit-2026-10.md`.

# Why

The owner wants, on 16 and 18:

- tools to read the bank reconciliation queue and its history, grouped so a reconciliation model can be proposed, tuned, validated by hand and then set to auto-validate;
- a simple review of debtors to follow up, with reminders and statements sent;
- a view of a partner's items and what each is matched with, to compare with the partner's own statement.

These are not new Odoo facts but questions OOM cannot ask today. Four primitives are missing, all generic.

# G-1: `core.group` (grouped reads)

`read_group` as a read operation: `model`, `domain`, `groupby` (fields, with Odoo's date granularity `date:month` and the like), `fields` with aggregates (`amount:sum`, `id:count`, `balance:sum`), `orderby`, `limit`, `lazy` off; the `context` keys of `core.read`. Rows as Odoo returns them, with each group's domain (`__domain`) so a caller can drill in with `core.read`. Read scope `read_group` on the model. Series facts (16 and 18 group syntax and the aggregate spelling) go in `docs/MAPPER-SPEC.md`.

# G-2: paging in `core.read`

`offset` (and a `count` answer, the total matching rows from `search_count`) so a caller can page through a queue larger than one answer.

# G-3: reconciliation actions on move lines

Core `account.*` operations (the account profile pack exists; behaviour files for `account.move.line` and `account.bank.statement.line` on 16 and 18):

`account.reconcile`
: Reconcile a list of journal items (`account.move.line` ids) with Odoo's own `reconcile()`. Refused before any call when the lines are on different accounts, an account is not reconcilable, a line is not posted or is already reconciled (Odoo's own words where Odoo refuses). The plan shows each line (move, account, partner, residual) and the expected outcome (full or partial, and the residual left). Apply reads back `full_reconcile_id`, the partials made and `matching_number`. Revert: `remove_move_reconcile` on the same lines.

`account.unreconcile`
: Undo the reconciliation of given journal items (`remove_move_reconcile`), naming every partial removed. Revert: reconcile them again.

`account.statement_undo`
: `action_undo_reconciliation` on statement lines: the line back to liquidity plus suspense. Irreversible in OOM's terms (Odoo removes the counterparts); the plan says what will be removed.

# G-4: `core.mail` (a templated mail on any record)

`comms.send` is shaped for leads. `core.mail` sends one `mail.template` (by xml id or id) on one record of any model through Odoo's composer (`mail.compose.message` in comment mode), as the config's login, with optional report attachments rendered by Odoo (report xml ids rendered for the same record or named records), optional extra recipients (partners), and `--dry-run` showing the rendered subject and body. Planned, approved where the config says, journalled; the sent `mail.message` is read back. Mail goes where the instance's outgoing server sends it (the cluster's catcher on dev). Irreversible. Rows form for many records.

# Tests and documentation

- Offline for all four against the fake (add `read_group` with aggregates and the partial/full reconcile shape of 16 and 18 to it).
- Live on demo16 and demo18: `core.group` of `account.move.line` by partner and month; paging; a reconcile of an invoice with a payment and its undo; a `core.mail` of an invoice template with the invoice PDF to a stamped partner, caught by the catcher. Use stamped records; remove what is made.
- `docs/OPS.md`, `docs/MAPPER-SPEC.md` section 9 rows, `debian/changelog` under the open entry, no `docs/AGENT-GUIDE.md` line (it is at its cap). State behaviour as it stands.
