---
title: "Revert for custom changes, and a queue with resume"
subtitle: "Every change says how it is undone; a run over many rows survives a stop"
brand: plain
---

# Where this comes from

`Odoo::Ops::Runner::revert_plan` undoes creates (`unlink`) and writes (the before-image back) from a journal and holds everything else as irreversible. The stock operations apply `custom` changes (transfers, dispatches, links) and instead carry their own `reverse=<journal>` parameter (`stock.net`, `stock.relocate`), which a person must know to call; `stock.dispatch` and `stock.link-stranded` say "irreversible" (a validated picking is undone by a return). And a run over many rows - eighty dispatches, ten thousand partners - stops at the first failure with the rest `not_attempted`, and nothing resumes it except planning again. Read `Runner.pm` (apply, revert_plan, `_apply_batch`), `Odoo::Ops::Stock::Net::_plan_reverse`, `Relocate::_plan_reverse`, `Odoo::Ops::Stock::Dispatch`, `LinkStranded`, `Odoo::Ops::Operation`, and the run-registry specification (`docs/specs/run-registry.md`) - that piece is being built at the same time on another branch; do not implement its registry, but write your resume so it can be driven by `oom-ops resume` later: a plain `Runner->resume_plan($ctx, $journal_path)` returning a new unapplied plan.

# Revert for custom changes

A `custom` change may declare how it is undone: the operation that planned it implements a class method `undo_custom($class, $journal_entry)` returning either a change (the opposite action, as a `custom` change of the same handler, or a plain `write`/`unlink`) or `undef` with a reason (`irreversible`). `Runner->revert_plan` calls it for every done custom entry, newest first, and adds what it returns; an `undef` becomes a `hold` in the revert plan with the reason, as calls are today. Move the knowledge from `Net::_plan_reverse` and `Relocate::_plan_reverse` into their `undo_custom` (a transfer's undo is the opposite transfer, with the series caveat the 16 package rule imposes - the undo change says so in its reason and the apply will refuse on 16 where Odoo does); keep `reverse=` working as a thin wrapper over the same code. `stock.dispatch` and `stock.link-stranded` return `undef` with "undone by a return picking - plan one with stock.return" (do not build the return). `core.configure`'s custom kinds (settings, chart, lang) stay irreversible as they are.

The revert plan carries `reverts: <journal path>` and each undo change names the journal entry it undoes (`undoes: <seq>`), so the registry can link them.

# Resume

`Runner->resume_plan($ctx, $journal_path)`: reads the journal, takes the original plan from the same directory, and returns a new unapplied plan of the changes whose outcome was `failed` or `not_attempted`, in their original order, keys unchanged, with before-images re-read from the server now (a write whose record changed since planning is held `stale` in the new plan rather than refused wholesale - so one changed row does not block the rest). Holds and skips are not carried. The plan notes which run it resumes. `oom-ops resume --conf C --journal <journal.jsonl>` saves it as a new run (the registry piece will record the link; here, just the note). Creates that carried `unique_by` keep it, so a row created by the failed attempt's partial batch is found and skipped.

# A queue over rows

For operations whose input is many independent rows (`core.import`, `stock.dispatch`, `stock.link-stranded`), apply already journals per change and stops at the first failure. Add `continue_on_error` semantics that distinguish "the row failed" from "the connection failed": a fault of kind `fault` (Odoo refused this row) counts the change `failed` and continues to the next row when `--continue-on-error` is given, as now; a fault of kind `transport` (the server is gone) stops regardless, so a dead connection never marks every remaining row failed. Add `--stop-after N` (stop once N changes have failed) and `--only KEY,KEY` (apply only the named change keys from the plan, the rest `not_attempted`) to `oom-ops apply` and the Runner. Both are what a person uses to work a big plan in parts and to retry one row.

# Tests and documentation

Offline: `t/33-revert-custom.t` (a transfer's undo through `revert_plan` on the stock fixture, a dispatch held irreversible with the reason, `reverse=` still working), `t/34-resume.t` (a journal with a failure in the middle, the resume plan's shape, a stale row held, unique_by kept, transport fault stops while a row fault continues, `--stop-after`, `--only`). Live: extend `t/94-stock-live.t` with one revert through `oom-ops revert` of a `stock.relocate` journal on 16 and 19. `docs/OPS.md` (revert, resume, apply options), the 0.09 changelog bullet (open `0.09 UNRELEASED` at the top if absent).

# Out of scope

The run registry itself, returns, any UI.
