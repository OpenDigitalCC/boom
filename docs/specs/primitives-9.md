---
title: "Core held to its purpose: facts instead of guesses, runs close, the ninth try-out's core facts"
subtitle: "From docs/reviews/scope-review-2026-10-16.md (the owner's decisions at its head) and the ninth try-out"
brand: plain
---

# Where this comes from

The owner ruled on OOM's purpose (`docs/PURPOSE.md`): a layer that exposes Odoo outside Odoo, with thin helpers. The calling program runs the workflow. A review of 0.18 to 0.22 sorted every added behaviour into KEEP, SIMPLIFY and REMOVE, and the owner accepted it with two changes, written at the head of the review. This spec holds the core rows. The mailing pack and the tools are in docs/specs/mailing-8.md, built beside this one: do not edit `lib/Odoo/Ops/Mailing/` or `lib/Odoo/Tools/` here.

The guide is rewritten after both land (docs/specs/guide-10.md): do not edit `docs/AGENT-GUIDE.md` or the use cases here. Do update `docs/OPS.md` and `docs/MAPPER-SPEC.md` for what you change, stating the behaviour as it now stands. Write no "no longer", no "used to", no "from 0.2x", and no history. History goes in `debian/changelog` only.

Read first:
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- `docs/reviews/scope-review-2026-10-16.md`, the head and every row named here;
- the ninth try-out section of `docs/use-cases/mailshot.md`.

# Rows to change

Row numbers are the review's.

1. **Row 7 and the header holds of 0.17.** The revert does not hold on a record's state, neither the line's parent nor the header's own. Where a behaviour file says Odoo deletes the record only from certain states and the record (or its parent) is in another, the plan carries a note stating the fact, for example `account.move.line 150: its move INV/2026/00005 (54) is posted`. Name the state operations that exist for that model as listed in the pack (`account.draft`), as a fact about what exists. The change is planned and Odoo refuses at apply if it must. The run then reads `failed` or `partly-applied`, with Odoo's words, and `resume` works as for any failed change. Keep the behaviour files' state lists as data for the note. Remove the `state` hold bucket from revert if nothing else uses it (t/99).
2. **Rows 28 to 30.** `core.reports` rows carry what the server holds: `binding`, `attachment` (the expression, or null) and `attachment_use`, if the series has it (read it). Remove `stores_copy`, the first-bound `note` and the `no-stored-copy` fix that names other reports. `core.report`'s `no-stored-copy` refusal says what was found: `no attachment on account.move 92 for report <name>` (or that the report has no attachment expression). Its fix names `source=render`, and nothing circular.
3. **Row 33.** Remove `_has_access_rules` and the "does not exist" skip. Keep the transient and abstract skip, which reads `ir.model`'s own flags (row 32). A model whose read is refused is named in the note with Odoo's reason.
4. **Rows 17, 18, 27 and 38: `doctor` and group names.**
   - No hard-coded group names in core. A refused probe's line is `info` with Odoo's refusal text: the model, and the groups Odoo lists.
   - `doctor`'s pack-coverage table (`%EXACT_SERIES`) is replaced by asking each pack whether it covers the series. Use the same function the mailing pack uses (`Mailing::Common::ready`, or a small `covers($series)` on the pack). If that function lives in `Mailing/`, ask the mailing agent's spec for it, and meanwhile call it by name without editing that file.
   - `probe.rights:*` becomes one generic read probe per model `doctor` needs, its line carrying Odoo's text.
   - Ninth try-out item 17: one line per model asked.
5. **Row 8.** `withdraw` takes repeated `--run` ids. Remove `--planned-by` and `--since` from it.
6. **Row 24** (KEEP): `Error.pm`'s access fix stays built from Odoo's text. Check it has no hard-coded group table, and remove any.

# Add: runs close

`oom-ops runs close --run <id> [--run <id>] --reason <text>`, as the review's last section proposes:
- It records `state: closed` with `closed: { by, at, reason, was }`. The folder, the journal and TOUCHED stay, and nothing goes to Odoo.
- `runs` lists a closed run only with `--state closed` or `--all`. `apply`, `resume` and `revert` of it are refused (`closed`).
- It is allowed from `failed`, `partly-applied` and `partly-reverted`.
- From other states it is refused with code `state`: for `planned` and `approved`, with a fix naming `withdraw`; for `applied`, with a fix naming `revert`.
- An unknown id or an empty `--reason` is `usage`.
- Add the codes to the guide's section 5 table if they are new. That one table edit in `docs/AGENT-GUIDE.md` is allowed, so that t/47 passes.

Then close the eighth try-out's leftover run `20261016170511-mailing.subscribe` in the registry of `/srv/projects/odoo/oom/tmp/ops-local16.conf`, with the reason `list 186 was deleted by cleanup; nothing left to undo`. Report its state.

# The ninth try-out's core facts

- **Item 1.** A report route's HTTP 4xx with Odoo's message in the body is not `transport`. It is `refused` (or `fault`, if that fits the error kinds better), with Odoo's message verbatim and no fix about the url or CA file. A real transport fault (no answer, TLS, 5xx without Odoo's error) stays `transport`.
- **Item 8.** The `core.attach` revert hold names its real cause: the attachment is not reverted by OOM (say why from the code), and it goes when its record is deleted.
- **Item 15.** A revert plan that deletes a record says which records name it through a many2many, as a fact in the plan, for example `mailing.mailing 521 names this list`. No hold.

# Tests and checks

- Change the tests that pinned the removed behaviour; do not leave them skipped.
- Offline: `./scripts/run-tests.sh --summary`. `t/47` and `t/99` pass.
- Live, by the worktree's absolute script path: `live-proof.sh 16|18|19 t/48-core-report-live.t t/49-documents-pack-live.t t/50-core-archive-read-live.t`. On 16 also `t/84-runner-fixes-live.t` and `t/37-doctor-operator-live.t`.
- t/49's line-revert walk now expects the planned delete to fail at apply on a posted parent, then `account.draft` and `resume` to finish it. Prove that on 16, 18 and 19.

Docs: OPS.md, MAPPER-SPEC, TEST-RESULTS, and a `debian/changelog` bullet under `0.23 UNRELEASED` (append). Never touch other stamps on the demo instances: mailing 24, tryout-1015, live-test, OOMT, OOMM, g1015, ag1015, t2-1309, t2b1015, t3-1705, t4-2017, t5-0510, t6-1016, t7-1016, t9-1016, m5r-1016, m4guide, oomR*, oomA*, r3p*, p8d*, HR Demo. `t8-1016` only to close the one run.
