---
title: "After the fifth try-out, the guide and the use case: what a revert can and cannot take away, the archive route, the read, the transition, the end state"
subtitle: "Items 5 (the text), 9 (the text), 12, 13, 14 and the seven sentences of the fifth try-out (docs/use-cases/mailshot.md, 'Fifth try-out, with the guide only (0.17)')"
brand: plain
---

# Where this comes from

The fifth try-out reached three printed files with the guide alone and stopped three times in the cleanup: a line's revert that planned clean and failed, a partner and two products it could not revert with no named archive operation, and an end state the guide did not describe. Two other pieces run in parallel and this piece writes the guide for what they build: `docs/specs/runner-3.md` (a line's revert holds on its parent naming `account.draft`, `sale.cancel` or `purchase.cancel`; run states `failed`, `partly-applied`, `nothing`; a resume marking the original `reverted`; `volatile` counters left out of `changed-since`; `withdraw` of several runs) and `docs/specs/primitives-5.md` (`core.archive`, `core.unarchive`, `core.read`; the transition line `sale.order 135 (S00134): draft -> sale` in the plan; `core.skeleton` with `out=` and plain text; `stored_name`; `matrix` with both flags and ordered by pack; `refused/exists` on a reprint). A fourth piece, `docs/specs/take-reset.md`, adds `oom-accounts take-reset` and a `core.user` row: its agent writes its own two sentences in section 8, leave that section alone. Write for their behaviour as those specs state it; where a fenced command would name an operation that does not exist on your branch yet (`core.archive`, `core.unarchive`, `core.read`, `withdraw --run A --run B`, `matrix --conf C --series 16`, `core.skeleton out=`), put it in prose with backticks and list it in your report so it is fenced after the merge. Do not touch `lib/`, `bin/`, `behaviours/`, `t/` other than `t/47`. Read first: `docs/specs/README.md`; the try-out section (every item and sentence, verbatim); `docs/AGENT-GUIDE.md` (sections 4 and 6 above all); `docs/use-cases/documents.md`; `t/47`.

# The guide

- Section 6, the revert walk for imported data, rewritten to what is true after the other pieces: lines first, and a line of a posted or confirmed document holds `state` naming the operation (`account.draft`, `sale.cancel`, `purchase.cancel`); run it, then plan the revert again; then the headers; then the product and the partner, which may hold `referenced` (the stock moves a confirm leaves; a cancel does not remove them) and are then archived with `core.archive`, the end state of a trial that confirmed anything: archived partner and products, cancelled moves and pickings, consumed numbers. Say that plainly as the expected end, and that a trial that never confirms reverts to nothing. The counters sentence: Odoo's own counters (`customer_rank`, `supplier_rank`) no longer make a record `changed-since`.
- Section 6: a failed apply leaves the run `failed` (or `partly-applied`), `resume` finishes it, and the original run then reads `reverted`; a plan with nothing to apply is `nothing` and not live; `withdraw` takes several runs.
- Section 4: the transition line in the plan; `core.skeleton` writes `out=` or prints text; `stored` is the id and `stored_name` the file name; `existing records considered` counts the lines Odoo added too (receivable and tax lines on an invoice); the same product twice on one document meets the composite key's `duplicate-in-source`, so a trial uses two products; confirming an order makes its products undeletable (archive is the end); the state operations are proved live on 16, 18 and 19 (drop "written to their specification").
- Section 4: `core.read` is the plain read (model, domain, fields); an import's `--check` is not a read.
- Section 3: `doctor`'s `tls.chain` warning names the proxy certificate's expiry; on the development cluster that is the operator's to renew, not the agent's; `doctor` exits 1 on a warning and the agent carries on.
- Section 5: rows for the codes the other pieces introduce, by their specs' names (`refused/exists`, the holds `already`, `unknown-record`, `no-active-field` of `core.archive`, the states are not codes); list them in your report.
- Every sentence the try-out quoted under "Guide sentences that were wrong or incomplete" is corrected. The line cap in t/47 may rise with a comment.

# The use case

`docs/use-cases/documents.md`: "Taking the trial data away" rewritten to the same walk (lines with the state hold and the operation to run, headers, product and partner archived), and the end state stated; `account.draft` named before the invoice lines.

# Tests and documentation

`t/47` (the sections, the fences that can be fenced now, the rows), TEST-RESULTS (an offline entry), the run-book's items 5 (the guide half), 9 (the sentence), 12, 13, 14 marked "Done in 0.18" in place (a line under each; item 12 says it is the operator's and what doctor says), `debian/changelog` under `0.18 UNRELEASED` (open: append).

# Out of scope

Any code; section 8 (the take-reset piece writes it); 17.
