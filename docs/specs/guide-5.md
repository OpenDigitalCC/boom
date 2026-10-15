---
title: "After the fourth try-out, the guide, the tool and the package: the documents story, lines, the actor, the tag, cleanup's then:, the shipped use case"
subtitle: "Items 2 (the guide half), 3 (the sentence), 6, 11, 12, 13, 16 and the six sentences of the fourth try-out (docs/use-cases/mailshot.md, 'Fourth try-out, with the guide only (0.16)')"
brand: plain
---

# Where this comes from

The fourth try-out found the mailshot clean and the documents story thin in the guide: no worked example for an order with lines, a confirm the guide names and cannot do, a use-case page it points at that the package does not ship, an actor that separates nobody, and a cleanup `then:` that offers to do nothing. Two other pieces run in parallel and this piece writes the guide for what they build: `docs/specs/primitives-4.md` (usage kinds with fixes, a failed apply printing why, notes on `mailing.test` and `mailing.send`, `names=` beside `email=`, the draft's stored copy note, composite `key=` for lines) and `docs/specs/documents-pack.md` (`sale.confirm`, `sale.cancel`, `purchase.confirm`, `purchase.cancel`, `account.post`, `account.cancel`, `account.draft`; the `state` hold on revert and the `state-field` hold on import). Write the guide for their behaviour as those specs state it; where a fenced command would name an operation that does not exist on your branch yet, t/47 fails: put such commands in prose with backticks, not in a bash fence, and say in your report which ones, so the fences are made after the merge. Do not touch `lib/Odoo/Ops/`, `bin/oom-ops`, `behaviours/`, `profiles/`, `t/42`, `t/44`, `t/45`, `t/48`, `t/49`. Read first: `docs/specs/README.md`; the try-out section (every item and sentence, verbatim); `docs/AGENT-GUIDE.md`; `docs/use-cases/documents.md`; `lib/Odoo/Tools/Mailshot.pm`, `bin/oom-mailshot`; `debian/libodoo-oom-perl.docs`, `debian/odoo-oom-tools.docs`, `debian/rules`; `t/46`, `t/47`, `t/83`; `docs/use-cases/mailshot.md`'s "With the tool" section.

# The guide

- Section 4, documents: a worked example from nothing to three PDFs: `core.import` of a partner, a product, an order and its lines (a second import with `key=order_id,product_id`, as the other piece makes it work; say a many2one key alone suits one line per order), the same for a purchase order and a draft invoice (`move_id`), then `sale.confirm`, `purchase.confirm`, `account.post`, then `core.reports` and `core.report` for each with the `source` that fits and what the row says (`stored` on the invoice; the draft note). Say that the three state operations exist and what they hold on. Point at the shipped copy of the use case (`/usr/share/doc/libodoo-oom-perl/use-cases/documents.md`, below), not the repository path.
- Section 4: the stored copy of a draft (the other piece's note) in one sentence.
- Section 5: the `config` row says what the kind means after the sweep (the config file, the credential files, the transport), and `usage` covers the parameters and the data; the table gains rows for every code the two other pieces introduce, by the names their specs give (`state`, `already`, `state-field`, `unknown-sale`, `unknown-purchase`, `unknown-move` or whatever they name: take the names from their specs and say in your report which rows you added on trust, so the inventory check after the merge is quick).
- Section 2: the actor. Say that `actor` in a config copy may carry the stamp (`actor = t4-2017`, the same kind of one-line addition as `mailcatcher`), that `--since` narrows a shared registry, and that `--record` is the surest filter.
- Section 6: a revert can fail on Odoo's state rule (an order is deleted only from `cancel`), the plan now holds `state` naming the cancel operation, and the order of reverts for imported data: lines, then headers, then product, then partner (the reverse of creation), with `runs --since` listing them; say plainly that no stamp cleanup for imported data exists yet.
- Section 7.1: the example tag `trade` is not stamped; a tag that exists already is shared; stamp the tags in a trial.
- Section 7.2: the two notes the primitives now print (`mailing.test` without `to`, `mailing.send` with no applied test), and `names=`.
- The ruling on state: one sentence in section 1 or 6: a state is changed through its operation, never written; `core.import` holds a row that sets `state` on such a model.
- `doctor`'s file paths (item 16): say in section 3 that doctor names the credential files by path and mode and that the paths are not secrets.
- Every sentence the try-out quoted under "Guide sentences that were wrong or incomplete" is corrected. The line cap in t/47 may rise with a comment.

# The tool (item 13)

`oom-mailshot cleanup --check` that finds nothing prints `would do nothing` and no `then:`; plain `cleanup` with nothing to do says the same and exits 0 without the needs-approval refusal. `t/46` covers both.

# The package

`docs/use-cases/documents.md` ships in `libodoo-oom-perl` at `/usr/share/doc/libodoo-oom-perl/use-cases/documents.md` (uncompressed, like the guide: `dh_compress -X`), and the use-cases README's entry says so; `docs/use-cases/mailshot.md` already ships with the tools package. `t/47`'s packaging checks (the `debian/*.docs` lines) gain the new file. The documents use case itself gains the three state operations in its commands (prose until the merge if the fence check needs it) and the revert order for cleanup.

# Tests and documentation

`t/46` (cleanup with nothing to do), `t/47` (the sections, the fences that can be fenced now, the table rows, the packaging line), `t/83` unchanged unless the tool change needs a live line. Docs: the guide, `docs/use-cases/documents.md`, the use-cases README, `debian/libodoo-oom-perl.docs`, `debian/rules` if the compress exclusion needs it, TEST-RESULTS, the run-book's items 2 (the guide sentence), 3 (the sentence), 6, 11, 12, 13, 16 marked "Done in 0.17" in place (a line under each), `debian/changelog` under `0.17 UNRELEASED` (open: append).

# Out of scope

Any operation code; a cleanup tool for imported data (noted as absent); 17.
