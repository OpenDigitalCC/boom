---
title: "The documentation states OOM as it stands"
subtitle: "After primitives-9 and mailing-8 land: the guide, OPS.md, MAPPER-SPEC, the README and the use cases describe the current behaviour only, and the ninth try-out's guide sentences are written"
brand: plain
---

# Where this comes from

The owner ruled, with the 0.23 review (`docs/reviews/scope-review-2026-10-16.md`, head): "make sure documentation forgets the temporary features. Don't say what it doesn't do any more, [no] documentation in a changelog, just state the behaviour as it stands after these changes."

This spec runs after primitives-9 and mailing-8 are merged, on the merged tree. The code is the truth: read it for every sentence you write.

Read first:
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- the review's head;
- `docs/specs/primitives-9.md` and `mailing-8.md`, and the merged code they changed;
- the ninth try-out section of `docs/use-cases/mailshot.md`;
- `t/47`.

# The rule for every shipped document

The shipped documents are those named in `debian/*.docs`, `debian/*.install` and the man pages: the guide, OPS.md, USAGE.md, MAPPER-SPEC, PURPOSE, README, TEST-PLAN and the two use cases. In them:

- State what OOM does now. Describe each behaviour once, where a reader looks for it.
- No history:
  - no "no longer", "used to", "now", "from 0.2x", "since 0.1x", "(0.18)", "was" about OOM's own behaviour;
  - no "Done in 0.1x" annotations;
  - no "proved on 16 on 2026-10-15" dates inside running text, except in the one "How to read this guide" paragraph, which may say when the quoted output was taken.
- No description of a removed feature, not even to say it is gone: `stores_copy`, the first-bound note, cleanup's cross-login and in-use predictions, `force_for`, `withdraw --planned-by`, the parent-state revert hold, the `then:` `--now` choice, `%HELD_WAY` advice, hard-coded group names.
- Quoted output must be output the current code prints. Re-run a command on demo16, 18 or 19 (reads, or under your own stamp) where a quote changed, or cut the quote.
- The guide and OPS.md agree with `PURPOSE.md`: the caller runs the workflow, and OOM reports and refuses.

# The try-out record leaves the shipped use case

`docs/use-cases/mailshot.md` ships in `odoo-oom-tools` and holds the nine try-out sections, from "Answered by the second pass" and "Second try-out" to the end. Move those sections verbatim into a new `docs/tryouts.md`. That is a development record, not shipped, with a short header saying what it is. The use case keeps only how to do the mailshot as it stands. `docs/use-cases/documents.md` gets the same treatment if it holds any history.

# The ninth try-out's guide sentences

Write each one where it belongs, after checking it against the code:
- The original vendor bill report prints the PDF attached to the bill as its main attachment. Set it with `core.import` on `account.move`, column `message_main_attachment_id` with `lookup` by the attachment's name. `core.attach` attaches a file and does not make it the main attachment.
- Whether a report stores a copy is seen by printing once and reading `stored` on the row, or `source=attachment`. `core.reports` shows the report's `attachment` expression and `binding` as Odoo holds them.
- Lines that repeat a product on one document are keyed by `move_id,name` (or `order_id,name`).
- An administrator makes a partner tag with `core.import` on `res.partner.category`. Check it works on demo16 under your own stamp, then remove the tag.
- A held row in `prepare` makes no contact for that row.
- After `send --now` by a user who may not read `mail.mail`, the apply reads `not verified` with a note and exit 0. A script reads the run state and the counters.
- A cancelled trace may carry a `mail_id`. Correct the sentence that says otherwise.
- On a shared instance, filter `mailing.status` by `subject=` or `mailing=`.
- `core.user` `deactivate` archives the user. Its partner stays, and `core.archive` archives it.
- If two lines of a config set the same key, say which wins. Check `Config.pm` first.
- `runs close`: when to use it (a run OOM cannot finish or undo, closed with a reason), and that the caller decides when.
- Section 6: a revert plan states a record's state, and the state operations that exist, as a note. Odoo refuses at apply if it must, and the caller then runs the state operation and `resume`.

# Checks

- `t/47` passes. Change its checks that pinned removed text, and add checks that no shipped document contains the history words listed above. A short regex list is fine.
- The guide stays under 940 lines.
- The offline suite passes: `./scripts/run-tests.sh --summary`.
- `debian/changelog`: one bullet under `0.23 UNRELEASED` (append). It is the one place history is written.
