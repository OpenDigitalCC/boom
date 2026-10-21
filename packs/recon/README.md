# The recon pack

`recon` is bank reconciliation evidence and counterparty statements on Odoo 16 and 18: the queue of unreconciled bank statement lines, a line traced to what it was reconciled to, reconciled history grouped so that a reconciliation model can be drafted from it, the model replayed against that history, saved and set to auto, statement lines reconciled as the caller names, and a partner's items with what each is matched to, set against the partner's own statement. Its operations are `recon.<op>`.

It is for the OOM Lab's accounting apps (`oom-recon`, `oom-statement`; the screens are in `lazysite-oom-dev/inbox/2026-10-21-accounting-apps-ui-requirements.md`). OOM reports facts, groups, a draft and a replay; the operator decides thresholds, accounts and whether a model validates by itself. Nothing in the pack picks a threshold, an account when the evidence is mixed, or auto-validation.

```text
packs/recon/
  pack.yaml        name recon, version 1.0.0, series [16, 18]
  lib/Odoo/Pack/Recon/*.pm
  t/               10-recon.t (offline), 20-recon-live.t (demo16 and demo18)
```

It is built on core pieces and reaches them through `Odoo::Ops::Pack`: grouped reads (`core.group`), paging, and the plan lines of `account.reconcile` and friends. It needs Odoo's `account` module. A server that is not Odoo 16 or 18 is refused `refused/series` by every operation, naming the series.

# Rules every operation keeps

- **A read reads.** `recon.queue`, `recon.trace`, `recon.evidence`, `recon.model_test`, `recon.partner_items` and `recon.partner_compare` write nothing. On Odoo 16 with OCA `account_reconcile_oca`, the module's computed field `reconcile_data_info` can reconcile a statement line as a side effect of being read; the pack never reads it. A statement line is read as a record, by the fields named in the operations below. The live test reads every queue line and asserts that the queue is the same afterwards.
- **A write is a plan.** `recon.apply`, `recon.model_save` and `recon.model_auto` plan; `oom-ops apply` (or the library's runner) carries them out, journals them, reads them back and can revert them.
- **Types.** Every parameter is `str`, `int`, `bool`, `json`, `list`, `rows` or `file` (a binding can feed any of them). In the answers below: `id` is an integer, `decimal` a JSON number (money to two places), `text` a string (empty when Odoo holds nothing), `date` text `YYYY-MM-DD`, `bool` a JSON true or false, `id|null` and `text|null` may be null, `[x]` a list, `{...}` an object.
- **Refusals** carry a stable `kind/code` and a `fix`: `refused/series` (not 16 or 18), `refused/unknown-model`, `refused/unknown-partner`, `refused/unknown-currency`, `refused/oca-missing` (via=oca without the module), `refused/stale` (at apply, an item or the line moved since the plan). A wrong parameter is `usage`, naming it.

# The two series

- **The check flag.** `to_check` is a field of Odoo 16 (true: the line needs checking); `checked` is a field of Odoo 18 (true: the line has been checked). A row has both keys: the series' own is a bool, the other is `null`. They are not inverted into one: they mean different things.
- **`matching_number`.** On 16 it is the full reconcile's name (`A17`) or the text `P` for any partial; on 18 it is the full reconcile's id as text (`9`) or `P<n>` for a group of partials. `account.full.reconcile` has a `name` on 16 and none on 18. The pack gives one **matching key** that is the same on both: `F<id>` for a group joined by a full reconcile (the id of the full reconcile), else `P<n>` where n is the smallest partial id of the group (items joined by partials, followed through to the other items up to 400 items). An item with no partial has no key. Odoo's own text is kept beside it as `raw`.
- **`counterpart_type`** is a field of reconciliation models on 18 (`general`, `sale`, `purchase`); drafts set it `general` on 18 and a draft that names it on 16 is a `usage` error.
- **What applies models.** Community 16 and 18 apply none. OCA `account_reconcile_oca` (16 only; no 18 version was available to probe) applies models with `auto_reconcile` when a statement line is created, and when a line is opened in its screen; there is no scheduled job. Enterprise's `account_accountant` applies them in its reconciliation screen (not available here: not probed). `recon.model_test` and the plan of `recon.model_auto` say which applies on the instance: `applies` is `oca`, `enterprise`, `neither` or `unknown` (a login that may not read the installed modules; then `recon.apply` with `via=auto` takes Odoo's own calls and says so), with `oca_version` and `words`. Where it is `neither` the model is stored and `recon.apply` applies it.

# The normalised label

One stated, deterministic rule, shown in `recon.queue`'s `normalisation` and `recon.evidence`'s: lower case; a date (`2026-09-03`, `03/09/2026`, `3.9.26`, `3 Sep 2026`) becomes `<date>`; an amount with two decimals (`12.50`, `1,234.50`) becomes `<amt>`; every other run of three or more digits becomes `<n>`; every other character that is not a letter or digit becomes a space; spaces collapse. `STRIPE PAYOUT 2026-09-03 PO40900` is `stripe payout <date> po<n>`. Odoo 16's own matching tokens (each whitespace-separated word of the label stripped to letters and digits, four characters or more) are kept alongside as `odoo_tokens` (with `tokens=1` on the queue); `label_tokens` are the letter-only words of four or more characters, sorted, which stay the same when a number in the label changes.

# Which screen calls what

```text
Queue            recon.queue            filters, count and total per journal, the lines
Line detail      recon.trace            a line: its items, partials, documents, write-offs, models; recon.queue's row
Groups           recon.evidence         the history grouped by the key the person picks
Model draft      recon.evidence         the draft of a group; recon.model_test to test it; recon.model_save to store it
Validate         recon.model_test       the queue lines the model selects and what it proposes; recon.apply to apply them
Auto-validate    recon.model_auto       the switch, with the test counts in its plan; recon.model_test's applies says what acts
Items            recon.partner_items    the partner's items with running balance and matching
Compare          recon.partner_compare  the partner's items against the supplied statement
```

For an unreconciled line the queue offers no candidate itself: the open items of the line's partner are `recon.partner_items` (`open_at_end`), and a saved model's own proposals and candidate items are `recon.model_test`'s `queue`; either hands `recon.apply` the item ids.

The Validate screen's record of how many lines were applied as proposed and how many were changed by hand is the app's: `recon.model_test` gives `counts.applied_with_model` (history lines whose items name the model, because `recon.apply` or the module made them from it) and `counts.disagreeing` (lines the model selects that were reconciled otherwise), and `recon.trace` names the model on each write-off item.

# recon.queue

Reads the unreconciled bank statement lines (`is_reconciled` false), newest first.

```text
journal      int     only this journal
date_from    str     lines dated on or after (YYYY-MM-DD)
date_to      str     lines dated on or before
sign         str     in (money received), out (money paid) or both (default)
amount_min   str     the absolute amount is at least this
amount_max   str     the absolute amount is at most this
partner      int     only this partner
text         str     the label, the bank's partner name or the note contains this (case-insensitive)
tokens       bool    add each line's label_tokens and odoo_tokens
sort         str     date (default), amount or label
asc          bool    oldest, smallest or first first (default: newest, largest or last first)
limit        int     lines in the answer, 1 to 1000 (default 80)
offset       int     lines to skip (the order ends in id)
```

The answer:

```text
series       int
count        int     the whole filter's lines (all pages)
limit, offset  int
rows         [ line ]
journals     [ { journal id, name text, count int, total decimal } ]   over the whole filter
total        { count int, amount decimal }
normalisation  text
```

A line: `line id`, `date`, `label` (the statement label, `payment_ref`), `note` (plain text of the move's narration), `reference`, `partner id|null`, `partner_name text` (the partner's name, else the bank's), `bank_partner_name text`, `account_number`, `transaction_type`, `amount decimal` (positive: received), `residual decimal` (Odoo's own, minus the suspense item: for a fully unreconciled line the negative of the amount), `currency text`, `journal id`, `journal_name`, `move id`, `reconciled bool`, `to_check bool|null` (16), `checked bool|null` (18), `label_norm text`.

# recon.trace

One or many statement lines traced to their journal items.

```text
lines        list    statement line ids (at most 200)
```

The answer: `series`, `count`, `missing [ids]` (ids that are no statement line) and `rows`, one per line:

```text
line, statement (the queue's row, with label_tokens and odoo_tokens),
entry          { move id, name text }
liquidity      [ item ]       the journal's liquidity item
suspense       [ item ]       the suspense item (an unreconciled line has one)
counterparts   [ counterpart ]
documents      [ document ]   each distinct invoice, bill, payment... matched
write_offs     [ item ids ]   counterparts with no partial
models         [ { id, name } ]   reconciliation models named on its items
matching_keys  [ text ]
signature      text           the signature recon.evidence groups by (see below), none for an unreconciled line
```

An `item` is `{ item id, account { id, code, name }, partner id|null, label, balance decimal, residual decimal }`. A `counterpart` is an item plus `kind` (`matched` when it has partials, `writeoff` when it has none, `tax` for a tax item), `tax_line bool`, `tax { id, name }|null`, `taxes [ { id, name } ]` (taxes on the item), `reconcile_model { id, name }|null`, `matching { key text|null, raw text|null, full_reconcile { id, name text|null }|null }` and `partials [ { id, amount decimal, date, with_item id, role (debit or credit), full_reconcile id|null, document } ]`. A `document` is `{ move id, number, type (invoice, bill, credit_note, vendor_credit_note, receipt, payment, entry), payment { id, name }|null, reference, partner id|null, partner_name, date, amount decimal, state, item id, item_balance, item_residual }`.

# recon.evidence

The reconciled history of a journal and date range, grouped by a key the caller chooses, with a draft reconciliation model per group.

```text
journal      int     the journal (without it every journal)
date_from, date_to   str   the history's range
by           list    the parts of the key: journal, sign, label, partner, amount (default sign,label)
label_mode   str     prefix (default) or tokens
label_words  int     words of the normalised label in a prefix key (default 2)
amount_band  str     width of an amount band on the absolute amount (needed with by=amount)
min_count    int     list only groups of at least this many lines (default 1)
limit        int     most groups listed, largest first, 1 to 500 (default 50)
examples     int     sample lines per signature and exceptions listed per group, 0 to 100 (default 5)
max_lines    int     most history lines read (default 5000); the answer says when there were more
line_ids     bool    list every line id of a group (default 1)
```

The key is the person's: how alike lines must be to group (the words, the band), the smallest group worth listing and the number of groups are parameters, never decided here. A key part: `sign` is `in` or `out`; `label` is the first `label_words` words of the normalised label up to the first placeholder (`prefix`) or the sorted set of its letter-only words of four or more characters (`tokens`); `partner` is `partner <id>` or `(no partner)`; `amount` is a band `lo-hi` of the given width. `journal` is `journal <id>`. Parts are joined by ` | ` in the order journal, sign, label, partner, amount.

The answer: `series`, `filter`, `lines int` (read), `history_lines int` (the filter's total), `truncated bool`, `key { by, label_mode, label_words, amount_band, min_count }`, `group_count int`, `listed int`, `groups`, `normalisation`. A group:

```text
key text, parts { journal, sign, label, partner, band [lo, hi] },
count int, amount { min, max, sum }, dates { from, to }, partner id|null (the one partner of all its lines),
line_ids [ids]   (in date order; hand them to recon.model_test as lines)
signatures       [ { signature text, count, share decimal (4 places), elements [ { kind, account { id, code, name }, taxes [ { id, name } ] } ], sample_lines [ids] } ]   largest first
dominant         text   the signature with the most lines (ties: the first alphabetically)
exceptions       { count int, lines [ { line, date, label, amount, signature } ] }   lines not of the dominant signature
models           [ { id, name, lines int } ]   reconciliation models named on the items of its lines
label_fragments  [ text ]   with label_mode tokens: the words every line shares, longest first
draft            { model dict } | null, draft_reason text when null
```

A **signature** is what the line's entry holds besides its liquidity and suspense items, sorted: `match@CODE` for an item matched (it has partials) to an invoice, bill or payment on that account, `writeoff@CODE` for one that was not, with `+tax:IDS` when it carries taxes. Several matched items on one account are one element. `none` is an entry with no other item.

The **draft** is the dominant signature turned into the fields `recon.model_save` takes: `rule_type` (`invoice_matching` when the signature has a matched item, else `writeoff_suggestion`); `auto_reconcile` false; `match_journal_ids`; `match_nature` (`amount_received`, `amount_paid` or `both` from the signs); `match_amount` `between` with the band's ends when the key has an amount band; `match_label` `match_regex` with the prefix as a pattern anchored at the start (`[^a-z0-9]*bank[^a-z0-9]+charges`; Odoo applies the pattern with Python's `re.match` to the lower-cased label) or `contains` with the longest shared word in token mode; `match_partner` true and `match_partner_ids` when the group has one partner; `line_ids` for the write-off items (`account_id`, `label` when every line carries the same, `amount_type` `percentage`, `amount_string` `100` for a single item, otherwise each item's share of the statement amount to two places with the last taking the rest, `tax_ids`, `force_tax_included` true when it carries taxes); `counterpart_type` `general` on 18; a `name`. A `null` draft says why.

# recon.model_test

A model replayed against reconciled history.

```text
model, draft          int, json   an existing model (id) or a draft dict (not both)
journal               int         read this journal's history (default the model's journals, else all)
date_from, date_to    str         the history's range
lines                 list        the statement lines of the group the model is for (recon.evidence's line_ids), to count the missed
examples              int         lines described behind each count, 0 to 200 (default 20)
max_lines             int         most history lines read (default 5000)
queue                 bool        also list the unreconciled lines the model selects (default 1)
queue_from, queue_to  str         the queue's date range (default: every unreconciled line)
queue_max             int         most queue lines read (default 500)
candidates_for        int         queue lines an invoice-matching model lists open items for (default 20)
```

The conditions are Odoo 16's `_is_applicable_for`, term by term: journals, amount nature, amount band, partner (and partner categories), then label, note and transaction type compared in lower case (`contains`, `not_contains`, `match_regex` with `re.match`, anchored at the start, the pattern lower-cased as Odoo lower-cases it); the model's own partner mapping lines give a partner to a line that has none. They are the model's conditions on 18 too, where Community Odoo has no code that applies them; the answer's `notes` says so. A pattern that is not a pattern is a `usage` error naming the field.

For each line the model selects, its counterpart is compared with what was done: a `writeoff_suggestion` model agrees when the line's other items are exactly the model's write-off items (same accounts and taxes, and the same amounts when no tax is involved, as Odoo allots them: a `percentage` line takes its share of what is still to be counterparted, a `fixed` line its amount) and nothing was matched to a document; an `invoice_matching` model agrees when the line was matched to documents (and anything written off is on the model's own accounts), and the search for the invoice (label tokens, amounts, partner) is Odoo's engine and is not replayed; a `writeoff_button` model is applied by a button and selects nothing.

The answer:

```text
series, model { dict as recon.model_save takes it, id when it exists }
applies   { applies (enterprise | oca | neither | unknown), enterprise bool|null, oca bool|null, oca_version text|null, words text }
history   { lines int, history_lines int, truncated bool }
counts    { selected, agreeing, disagreeing, missed (null without lines), selected_outside (null without lines), not_selected, applied_with_model }
lines     { agreeing, disagreeing, missed, selected_outside }: each { ids [ids], rows [ { line, date, label, amount, signature, reason } ] }   rows are the first examples
queue     { selected int, read int, proposals [ proposal ] }   with queue on
notes     [ text ]
```

A queue **proposal**: `line`, `date`, `label`, `amount`, `partner`; for a write-off model `proposal [ { account id, label, amount decimal (the item's balance: a received amount is a credit, negative), taxes [ids] } ]` and `left decimal` (what the model leaves on suspense), or `proposal` null with a `reason` for an `amount_type` the operation does not replay (`percentage_st_line`, `regex`); for an invoice-matching model `candidates [ { item id, number, partner, date, due, residual, why [ text ] } ]` (the partner's open receivable and payable items of the right sign, or with the same amount when the line has no partner; `why` lists `partner`, `reference in label`, `amount equals the residual`), null with a `reason` beyond `candidates_for`. Give `recon.apply` the proposal's account and amount, or the model, or a candidate's item.

# recon.model_save (writes)

```text
draft    json    the model as a dict of account.reconcile.model fields, with line_ids and partner_mapping_line_ids (recon.evidence's draft, edited)
id       int     update this model instead of creating one
```

A create is one `create` change with the lines inside it, `auto_reconcile` off unless the draft says otherwise, keyed on the name. Buckets: `create`, `update`, `unchanged`, `line-create`, `line-update`, `line-remove`. Holds (each names the fact): `name-exists` (a model of that name exists: give its id to update it, or another name), `unknown-model`, `unknown-record` (an account, tax, journal, partner or category the draft names does not exist), `no-name`. An update writes the header fields the draft names that differ (with the before-image) and, when the draft names `line_ids` or `partner_mapping_line_ids`, replaces the model's lines in order: one written in place, a surplus one removed, a new one made. The draft is checked against what the model takes: an unknown key, an enumeration Odoo does not have, a line without an account is `usage` and names it.

Plan line: `create reconciliation model 'Draft out bank charges' (writeoff_suggestion, auto_reconcile off) with 1 counterpart line(s)`; `update reconciliation model 5: match_amount, name`. Revert removes a model this run made and puts back the fields and lines it wrote; lines it removed are not made again.

# recon.model_auto (writes)

```text
model    int     the account.reconcile.model (id)
auto     bool    1 to turn auto_reconcile on, 0 to turn it off
journal, date_from, date_to, lines, max_lines   as recon.model_test: the test whose counts the plan carries
```

Buckets `auto-on`, `auto-off`, `unchanged`; hold `unknown-model`. The plan's notes and line carry the model's counts, replayed when the plan is made (`test over 40 reconciled line(s): selected 8, agreeing 7, disagreeing 1, missed 0, selected outside the group 0; 0 line(s) already name the model`), what applies models on this instance, and, for `auto-on`, that whatever applies the model will reconcile the lines it selects without asking and that whether the counts are enough is the operator's. Revert puts the flag back.

# recon.apply (writes)

Reconciles statement lines as the caller names, one row per line.

```text
rows   rows (at most 200): { line int, items str?, account int?, label str?, amount str?, taxes str?, model int?, partner int? }
via    str    auto (default), oca or community
```

- `items`: journal item ids, comma-separated (an invoice's or bill's receivable or payable item, a payment's item). The statement amount is spread over them in the order given: an item larger than what is left is reconciled in part, an item of the other sign (a credit note) is taken whole.
- `account`, `label`, `amount`, `taxes`, `partner`: a write-off item for what is left after the items, or for `amount` (unsigned, not more than what is left). With `taxes` (one tax id; it needs `account`) the amount includes the tax: the base item (carrying the tax) and the tax item are what Odoo's `account.tax` `compute_all` makes of it with `force_price_include`, as a reconciliation model does; both land in the plan.
- `model`: a reconciliation model, whose counterpart lines make the write-off items as Odoo allots them (`percentage` and `fixed` lines, with the tax items of a line that has taxes: one tax when the line's amount includes it, as Odoo allows); the items name the model (`reconcile_model_id`). Not together with `account`.
- What is left on the line after both stays on its suspense item; the line then reads partly reconciled.

The path is named in the plan (`path: ...`) and in the answer (`path`): `oca` when `via` is `auto` or `oca` and Odoo 16 has `account_reconcile_oca` (the counterparts are written to the line's `reconcile_data_info` and its `reconcile_bank_line` runs, so the journal's reconcile mode, edit or keep, is the module's); otherwise `community` (Odoo 18; 16 without the module; `via=community`): the statement entry is put back to draft, its suspense item replaced by the counterpart items, posted, and each counterpart reconciled with its journal item by Odoo's `reconcile()`. `via=oca` where the module is missing is `refused/oca-missing`. If a reconcile fails after the entry was changed, the line is put back to liquidity plus suspense and the failure is reported.

Bucket `reconcile`. Holds: `unknown-line`, `already-reconciled`, `has-counterparts` (the entry already holds items beyond liquidity and suspense; undo it first with `account.statement_undo`), `no-suspense`, `nothing-named`, `unknown-item`, `item-unavailable` (not posted, already reconciled, account not reconcilable, nothing left; Odoo's words), `bad-account`, `unknown-model`, `model-unsupported` (no line, several taxes on a line whose amount includes its tax, or an `amount_type` Odoo works out from the statement line), `account-and-model`, `no-remainder`, `amount-over` (including a model whose items and their tax pass what is left), `unknown-tax`, `taxes` (taxes without an account, or several on an amount that includes its tax), `currency` (a foreign currency; not covered), `overlap` (a line or an item named twice). A row key the operation does not take, or an item, tax or amount that is no number, is `usage`.

Plan line: `reconcile statement line 16 (PAYMENT INV/2026/0005 THANK YOU, 60) by community: match INV/2026/0005 (item 5): take 60.00 of 60.00 (cleared); nothing left on suspense`; a part payment reads `(a partial: 25.00 stays open)`; `write off 15.00 to 628000 Bank charges (model 9)`; with a tax `write off 20.00 to ... Bank charges; tax 3.00 to ... (Purchase Tax 15%)`; `leave 85.00 on the suspense item`.

At apply the items are compared with the plan (`refused/stale` when an item's residual or state, or the entry, changed) and read back; the answer per line (`custom` in the run result): `outcome` (`reconciled`, `partial` or `unchanged`), `path`, `line { id, is_reconciled bool, residual decimal }`, `counterparts [ids]` (the items made), `items [ { id, reconciled, residual, matching_number, full_reconcile_id } ]`, `partials [ { id, debit, credit, amount, date } ]` and `left decimal`. The change is verified when the line and the items read as the plan expected. Revert undoes the line's reconciliation (`action_undo_reconciliation`; `unreconcile_bank_line` on the OCA path): the counterpart items are removed and the line reads liquidity plus suspense again.

# recon.partner_items

A partner's receivable and/or payable items in a date range.

```text
partner      int     the partner (id; a company's child contacts are other partners)
kind         str     receivable, payable or both (default)
date_from    str     items dated on or after; the sum of those before is the opening balance
date_to      str     items dated on or before, and the day "open" is judged at (default today)
currency     str     a currency code: only items in it, in its amounts (amount_currency); without one the company currency (balance)
max_items    int     most items read (default 5000)
```

The answer: `series`, `partner { id, name }`, `kind`, `date_from`, `date_to`, `currency text|null`, `basis text`, `opening_balance decimal`, `closing_balance decimal`, `debit`, `credit`, `count`, `items_in_range`, `truncated bool`, `open { count, amount }`, `rows`, `groups`. A row:

```text
item id, date, due, number (the entry's name), reference, label, kind (receivable | payable), account id, journal id, payment id|null,
currency text, amount_currency decimal, debit, credit, balance, running_balance (opening balance plus the items so far, in date order),
residual (Odoo's now), reconciled bool, open_at_end bool, residual_at_end decimal,
matching { key text|null, raw text|null, full_reconcile id|null,
           group_items [ { item, number, date, balance } ]   the other items of its group, even outside the range
           partials [ { id, amount, date, with { item, number, date, balance }, role, counted_at_end bool } ] }
```

`open_at_end` counts only the partials dated (`max_date`, the later of the two items' dates) on or before `date_to`: a partial made later does not settle the item. A group: `{ key, full_reconcile, items [ ... ], partials [ids] }`. The opening balance is a grouped read (`core.group`) of the partner's items before `date_from`.

# recon.partner_compare

The partner's items set against the counterparty's statement.

```text
partner, kind, date_from, date_to, currency, max_items   as recon.partner_items
tolerance        str    REQUIRED  amounts within this of each other match (0 for exact)
window           int    REQUIRED  dates within this many days match (0 for the same day)
statement_sign   str    same (default) or opposite: whether the statement shows amounts with the sign Odoo's items have
                        (opposite for a supplier's statement of what we owe: their invoice is positive, ours a negative payable item)
opening_theirs   str    the statement's balance before date_from; without it Odoo's opening balance is taken, and said
rows             rows   the statement: { date str, reference str?, amount str, text str? } (at most 5000)
file             file   or a CSV file (--file file=PATH); give rows or a file, not both
col_date, col_reference, col_amount   str   CSV columns by header or by number from 1 (defaults date, reference, amount)
col_credit       str    CSV: a credit column; col_amount is then the debit column and the amount is debit minus credit
date_format      str    ymd (default), dmy or mdy
decimal          str    . (default) or ,
delimiter        str    CSV: default the first of comma, semicolon or tab the header holds
```

The tolerance and the window are the caller's: they have no default. A row and an item match when the row's reference equals the item's number, reference or label (lower case, punctuation dropped) or holds the item's number. Each item is used once; the closest amount, then date, wins.

```text
partner, date_from, date_to, currency, rule text (the matching rule and the tolerance, window and sign in words)
counts               { items, rows, matched, amount_differences, date_differences, only_odoo, only_theirs, unreadable, out_of_range }
matched              [ { row { n, date, reference, amount, text }, item { item, number, reference, date, due, balance, open_at_end, matching_key }, matched_on, amount_difference, days } ]
amount_differences   [ pair ]   the reference matches within the window and the amount is out of tolerance (Odoo minus the statement)
date_differences     [ pair ]   the reference and amount match and the date is outside the window
only_odoo            [ item ]   items no row matches
only_theirs          [ row ]    rows no item matches
unreadable           [ { n, why } ]   statement rows that could not be read, by row number
out_of_range         [ row ]    statement rows outside the date range
balances             { ours { opening, closing }, theirs { opening, closing, opening_assumed bool }, difference, explained { only_odoo, only_theirs, amount_differences, within_tolerance, opening, total }, unexplained }
truncated            bool
```

The difference of the two closing balances is explained by the lists: items only in Odoo add their balance, rows only on the statement take theirs off, the amount differences and what was let through within the tolerance add theirs, and a difference of the opening balances adds itself. `unexplained` is what is left (rounding, or a row the range cut). Export of the comparison as CSV or PDF is the app's.

# Not covered

- Foreign currency lines and items in `recon.apply` (`currency` hold); a write-off amount that does not include its tax on a row (`taxes` is always the gross amount; a model line may add its tax on top, with one or several taxes).
- Enterprise accounting's reconciliation screen: not probed.
- OCA `account_reconcile_oca` on 18: no 18 version was available; on 18 `recon.apply` takes Odoo's own calls.
- OCA's `keep` reconcile mode: the path hands the module the counterparts; its result in `keep` mode was not probed.
- Partner statements by commercial partner (a company and its contacts): a partner's items are those of its own id.

# Tests and live proof

`./scripts/run-tests.sh --pack recon` runs `t/10-recon.t` against the recon fake (`t/lib/Odoo/Test/ReconWorld.pm`, built on the acct-40 reconciliation fake). `t/20-recon-live.t` is gated like core's live tests and runs by `./scripts/live-proof.sh 16 packs/recon/t/20-recon-live.t` (and 18): it builds a stamped bank journal, 60 statement lines over three months, 30 invoices and a counterparty, reconciles two months with `recon.apply`, takes the evidence, drafts, tests, saves and sets auto, imports the third month with `core.import`, compares a supplied statement, and removes everything it made. `docs/TEST-RESULTS.md` has the runs.
