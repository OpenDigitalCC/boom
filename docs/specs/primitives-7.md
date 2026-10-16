---
title: "The seventh try-out's core items: doctor on a series a pack does not cover, the bound report, side effects in the plan, the inbound note"
subtitle: "From the seventh try-out (docs/use-cases/mailshot.md, 'Seventh try-out', items 1, 3, 6, 8 and 10), 0.20 on demo18"
brand: plain
---

# Where this comes from

The seventh try-out ran the documents walk on Odoo 18 for the first time and found no blocking bug. This spec holds the core items that need code. The mailing pack's items are in docs/specs/mailing-6.md and the wording in docs/specs/guide-8.md, both built beside this one: do not edit `docs/AGENT-GUIDE.md` or `lib/Odoo/Ops/Mailing/` or `lib/Odoo/Tools/Mailshot.pm` here.

Read first:
- `docs/specs/README.md`;
- the seventh try-out section of `docs/use-cases/mailshot.md`, every item;
- `lib/Odoo/Ops/Core/Doctor.pm`;
- `lib/Odoo/Ops/Core/Reports.pm` and `Report.pm`;
- `lib/Odoo/Ops/Plan.pm` and wherever the `side effects: N standing` line is printed (`bin/oom-ops`, `lib/Odoo/Ops/Runner.pm`);
- the code that writes `inbound references not counted (this user cannot read)` (grep for it);
- `bin/oom-ops`, for the fields hint on stderr;
- `t/47`, `t/48`, `t/50`, and the doctor tests.

# 1. doctor on a series a pack does not cover

On 18, `doctor` prints `fail profile.mailing series 16, 14 model(s) ... missing on the server` and exits 2. The mailing pack's operations are refused by name on 18 (`refused/series`), so nothing is broken. When an operation pack is refused for the instance's series (find the code that refuses `refused/series` and use the same test), `doctor` reports that pack's profile line as `info`, for example `info profile.mailing not covered on 18: the mailing pack has a profile for 16 only; its operations are refused by name`. It also skips the pack's behaviour lines (`warn behaviour.mailing.* no ... for series 18; using 16`), or reports them as `info` the same way. A healthy 18 then exits 0 or 1.

Keep `warn profile.stock no stock profile for series 18; using 17` as a warning: the confirms make stock moves, so it is a real one.

Test it offline with the fake on series 18. Live, `doctor` on demo18 exits 0 or 1 (add the check to an existing 18 live test, or to `t/48-core-report-live.t`).

# 2. core.reports says which report the Print menu uses

On 18, `core.reports --set model=account.move` lists `account.report_invoice_with_payments` (binding false), `account.report_original_vendor_bill` and `account.report_invoice` (binding true). A reader cannot tell which one to print. Each row gains:
- `stores_copy`: a boolean, true when the report's `attachment` is set;
- a `note` on the bound row that Odoo's Print menu offers first for the model (`binding_model_id` set; the lowest `sequence` or id among those bound, as Odoo orders the menu: check the source of `ir.actions.report` for the series).

When `core.report` refuses `no-stored-copy`, its fix also names any report of the same model that does store one, for example `account.report_original_vendor_bill stores a copy for vendor bills`.

Test it offline in `t/48`. Live on 16, 18 and 19 in `t/48-core-report-live.t`.

# 3. The side effects in the plan

The plans of `sale.confirm`, `purchase.confirm`, `account.post` (and the other state operations with standing side effects) print only `side effects: 2 standing, 0 suppressed by context (oom-ops show lists them)`. Print each standing effect's one-line text under that line in the plan summary, as `show` does, for example `  standing: the sequence is consumed for good`. Put them in `--json` as they are now. Keep `show` as it is.

Test it in `t/49` (offline) or the state-operation test.

# 4. The inbound-references note

The revert's plan note `inbound references not counted (this user cannot read): account.automatic.entry.wizard` (and `stock.warn.insufficient.qty`, `hr.employee.base`) appeared for an administrator. Those models are transient or abstract, and no stored row can point at a record from them. Leave transient models (`ir.model` `transient`), abstract models and models with no table out of the inbound-reference walk altogether. When a real model is unreadable, keep the note, and say why (`access refused`, or the error kind).

Test it offline with the fake, with a transient model and a refused model.

# 5. The fields hint

`fields (what each row key means): oom-ops run <op> --schema --conf ...` goes to stderr on every read. Print it once per run directory or config, or add `--quiet` to `oom-ops run` that drops it. Choose the simpler one, and say which in OPS.md. With `--json` the hint is never printed.

# Documentation and checks

- OPS.md: each of the five.
- TEST-RESULTS.
- `debian/changelog` under `0.21 UNRELEASED`: append a bullet, keep the others.
- Live: `./scripts/live-proof.sh 18 t/48-core-report-live.t t/49-documents-pack-live.t`, and the same on 16 and 19.
- The offline suite: `./scripts/run-tests.sh --summary`. Section 5's table must match every `code =>` literal, as t/47 checks.

Never touch other stamps on the demo instances: mailing 24, tryout-1015, live-test, OOMT, OOMM, g1015, ag1015, t2-1309, t2b1015, t3-1705, t4-2017, t5-0510, t6-1016, t7-1016, m5r-1016, m4guide, oomR*, oomA*, r3p*, HR Demo. Buckets and holds declared (t/99).
