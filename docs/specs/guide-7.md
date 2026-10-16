---
title: "The sixth try-out's guide items"
subtitle: "From the sixth try-out (docs/use-cases/mailshot.md, 'Sixth try-out'), 0.19 on demo16"
brand: plain
---

# Where this comes from

The sixth try-out found the guide alone enough for the documents and a mailshot. What it found wrong or missing is wording. This spec covers it all in `docs/AGENT-GUIDE.md`, and in `docs/use-cases/documents.md` where the same sentence stands. Two code items are being built beside this one in docs/specs/primitives-6.md: do not edit lib/ here. Read first: `docs/specs/README.md`; the sixth try-out section of `docs/use-cases/mailshot.md` (every item and the guide sentences); `docs/AGENT-GUIDE.md`; `docs/use-cases/documents.md`; `t/47` (the error table check). Check every statement against the code or a live read on demo16 before writing it. A sentence the try-out asks for that the code does not bear out is not written: report it.

# What to say

1. **A hold exits 0.** A state operation given an id or `name=` that matches nothing is a hold (`unknown-sale.order`), exit 0, like `already` and `nothing to apply`. A malformed reference is a usage error, exit 2. A script must read `hold` and `nothing_to_apply` in the `--json` output, not only the exit code. Put it in section 5 beside the exit codes.
2. **A draft invoice has no number.** The transition line names the number when the record has one, so `account.post` on a draft prints `account.move 74: draft -> posted` and the number appears in the read-back.
3. **The stored copy.** Only the first render of a report that stores a copy makes the copy. Printing after posting, as the guide says, makes the stored copy equal to the print, so the comparison proves the stored copy is the posted document. The attachment row carries `stored`, `stored_name`, `stored_at` and `checksum_ok`. Primitives-6 adds the first two, so write them as shipped in 0.20. Explain the `note`: the report names its stored file with an expression OOM does not evaluate, so OOM takes the newest PDF on the record.
4. **A re-render is not byte-stable.** wkhtmltopdf writes the creation time into the PDF, so a second render has a new sha1 at the same size. A sha1 is stable for a stored copy read back, not across renders. `overwrite=1` replaces the earlier file.
5. **What can be deleted, and the end state.** A once-posted invoice reset with `account.draft` can be deleted by its revert, and its number stays consumed. A partner is held `referenced` only while a document points at it: after the documents are reverted, the partner's import revert plans clean and deletes it. A product a confirmed order moved stock for stays held by its cancelled stock moves, and is archived with `core.archive`. Rewrite the reverse-order steps and the expected end state to say this: delete what plans clean, archive what stays held. Name what is left: archived products, cancelled moves and pickings, consumed numbers.
6. **Nothing resets a cancelled sale order to draft.** Say so, unless the code has an operation for it (check `oom-ops list`).
7. **The queue's `cancel` row.** An opted-out, blacklisted or duplicate recipient leaves a `mail.mail` row in state `cancel`, so `--queue` shows `cancel 1` for a delivered mailing with one opt-out. It is not a stuck mail. Correct the sentence "empty once delivered".
8. **Same-second run ids.** Two plans made in the same second get a `-2` suffix on the second id. One clause in the run registry section.
9. **The send note.** When `send` reports the next cron call a day away "with no cron worker", the mailing still goes at once if Odoo made a one-off trigger, and `mailing.status`'s `queue_due.triggers` shows it. One clause where the guide describes the note. Check against the code what the note says first.

# Checks

- The guide stays under 900 lines.
- `t/47` passes, so section 5's table still matches every `code =>` literal.
- The offline suite passes: `./scripts/run-tests.sh --summary`.

Add a `debian/changelog` bullet under `0.20 UNRELEASED`: append to the entry, keep the others. Add TEST-RESULTS if a test changed.
