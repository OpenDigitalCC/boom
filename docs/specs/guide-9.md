---
title: "The eighth try-out's guide items: 19 beside 16 and 18, and a mailing operator from start to finish"
subtitle: "From the eighth try-out (docs/use-cases/mailshot.md, 'Eighth try-out'), 0.21 on demo19 and demo16"
brand: plain
---

# Where this comes from

The eighth try-out found the guide enough on 19, and nearly enough for a mailing operator. This spec covers the wording in `docs/AGENT-GUIDE.md`, and in `docs/use-cases/documents.md` and `mailshot.md` where the same sentence stands. Code items are built beside this one in docs/specs/mailing-7.md and primitives-8.md: do not edit lib/ here.

Where a sentence depends on those specs, write it as they say it will ship in 0.22. Name the spec in your report, not in the guide. Check every other statement against the code, or a read on demo16 and demo19, before writing it. A sentence the code does not bear out is not written: report it instead.

Read first:
- `docs/specs/README.md`;
- the eighth try-out section of `docs/use-cases/mailshot.md`, every item and the guide sentences;
- `docs/specs/mailing-7.md` and `primitives-8.md`;
- `docs/AGENT-GUIDE.md`;
- `t/47`.

# What to say

1. **19 in the report table.** Give a 19 column beside 16 and 18, read with `core.reports` on demo19. Say that on 16 and 19 the Print menu's first `account.move` report is `account.report_invoice_with_payments`, and on 18 it is the vendor-bill one. A customer invoice prints with `account.report_invoice` on all three, or `with_payments` where it is bound, as you find.
2. **A field that differs on 19.** `stock.move` has no `name` on 19; use `reference`. Check this on demo19 with `core.read`. Put it where the guide reads stock moves back.
3. **Making a mailing operator, step by step.** Give the two rows exactly, as JSON lines: the `create` row (`action`, `login`, `name`, `email`, `groups` as a list of xml ids) and the `password` row. Say whether they go in one plan or two, as primitives-8 ships it. Say how the config copy is made: `login`, `credential = password`, `password_file` (mode 0600), `actor`, `mailcatcher`. Say how the user is taken away afterwards: `core.user` `deactivate`, with the administrator's config.
4. **What a mailing operator meets.**
   - `doctor`: the rights it cannot probe are `info` lines (primitives-8). Say what exit to expect.
   - Partner tags need a group the operator lacks. A tags column that names a new tag is held `tag-not-allowed` (mailing-7). Make the tag first with an administrator's config, or leave the column empty.
   - `send --now` works for the operator from 0.22 (mailing-7). Say what the read-back says when `mail.mail` is not readable.
   - Correct the sentence "The pack works for a user with the mass-mailing group ..." so that it is true as shipped.
5. **A failed apply in the tool** prints `fix:` and the way on (mailing-7). One clause in section 7.1.
6. **cleanup** finds partly-applied runs, and says ahead what it will hold `in-use` (mailing-7). Correct section 7.1 to match.
7. **The scratch directory.** A try-out or an agent run that writes scripts should give them stamped names, because the directory may be shared. One clause where the guide speaks of a config copy's place.

# Checks

- The guide stays under 940 lines. Fold text into existing paragraphs where you can. Raise t/47's cap only to 940.
- `t/47` passes.
- The offline suite passes: `./scripts/run-tests.sh --summary`.

Add a `debian/changelog` bullet under `0.22 UNRELEASED`: append it, keep the others.
