---
title: "The eighth try-out's core items: doctor for a user without admin rights, core.user in one plan, the report before the file, a doubled word"
subtitle: "From the eighth try-out (docs/use-cases/mailshot.md, 'Eighth try-out', items 2, 4, 5, 10 and 11), 0.21 on demo19 and demo16"
brand: plain
---

# Where this comes from

The eighth try-out ran the documents walk on 19 and a mailshot as a mailing operator on 16. This spec holds the core items. The mailing pack and tool items are in docs/specs/mailing-7.md and the wording in docs/specs/guide-9.md, both built beside this one: do not edit `docs/AGENT-GUIDE.md`, `lib/Odoo/Ops/Mailing/` or `lib/Odoo/Tools/Mailshot.pm` here.

Read first:
- `docs/specs/README.md`;
- the eighth try-out section of `docs/use-cases/mailshot.md`;
- `lib/Odoo/Ops/Core/Doctor.pm`;
- `lib/Odoo/Ops/Core/User.pm`, or wherever `core.user` lives;
- `lib/Odoo/Ops/Core/Report.pm`;
- `lib/Odoo/Ops/Runner.pm`, for the `referenced` hold text;
- `bin/oom-ops` (`matrix`);
- `t/37`, `t/35`, `t/48`, `t/45`.

# 1. doctor for a user without an administrator's rights

As a mailing operator, `doctor` printed nine `warn` lines and exit 1 on a healthy instance:
- six `probe.module:*` lines, "unreadable";
- `modules`, "ir.module.module is not readable by this user";
- `write.base_url`.

`write.catchall` was skipped. When a probe cannot be made because this user may not read the model, the line is `info` and names the model and the group that would read it, the way the `probe.rights:*` lines already do. A probe that read something and found it wrong stays `warn`. A mailing operator's `doctor` on a healthy instance then exits 0, or 1 only for a real warning such as `tls.chain`. Tests: `t/37` with the fake refusing those models. Live: the mailing-operator block of `t/85` runs `doctor` as the operator and checks there is no `warn` but `tls.chain`. Add the check there, or in a doctor live test.

# 2. core.user: create and password in one plan

A `create` row and a `password` row for the same login, in one file, held the password row as `unknown-user`, because the user did not exist at plan time. Let a later row of the same plan name a user an earlier `create` row makes. The `password` change then depends on the create, as a line depends on its header in `core.import`, and is resolved at apply. If that is too much for this spec, refuse the file at plan time instead: `refused/two-plans: the password row names a user this plan creates; apply the create first, then plan the password`. Choose one and say which in OPS.md. Also add a `deactivate` example to `describe core.user`.

Tests: `t/35` offline and live.

# 3. core.report looks at the report before the file

`core.report --set source=attachment` into a directory that already holds the file printed `refused/exists` before it looked at the report. So `no-stored-copy` and `needs-session` only showed with a fresh `dir`. Check the report, the record, the source and the session first, and the target file last. Tests: `t/48`.

# 4. The doubled word

`revert --check` of a product import printed `referenced: referenced: 3 stock.move row(s) point at ...`. The reason carries its code and the printer adds it again. Find which, fix it, and check every hold code for the same doubling with a test that prints each declared hold's line (`t/45` or `t/99`).

# 5. matrix: the tool's operations on a series the pack does not cover

On 19, `matrix --series 19` lists `mailshot.*` as `-` (not probed) and `mailing.*` as `ref`. The tool runs on the mailing pack, so its operations are refused there too. Show them as `ref`, with the same reason.

# Documentation and checks

- OPS.md: each of the five.
- TEST-RESULTS.
- `debian/changelog` under `0.22 UNRELEASED`: append a bullet, keep the others.
- Live: `./scripts/live-proof.sh 19 t/48-core-report-live.t t/49-documents-pack-live.t`, the same on 16 and 18, and `./scripts/live-proof.sh 16 t/35-core-user-live.t`.
- The offline suite: `./scripts/run-tests.sh --summary`. `t/47` must still match every `code =>` literal.

Never touch other stamps on the demo instances: mailing 24, tryout-1015, live-test, OOMT, OOMM, g1015, ag1015, t2-1309, t2b1015, t3-1705, t4-2017, t5-0510, t6-1016, t7-1016, t8-1016, m5r-1016, m4guide, oomR*, oomA*, r3p*, HR Demo. Buckets and holds declared (t/99).
