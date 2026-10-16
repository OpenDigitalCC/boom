---
title: "A revert counts a created record that is already gone as undone"
subtitle: "Owner ruling, 2026-10-16: option 2. From the eighth try-out's leftover: a partly-applied subscribe run whose list cleanup had already deleted, left open for good"
brand: plain
---

# Withdrawn 2026-10-16

Withdrawn before it was built, under the owner's purpose ruling (`docs/PURPOSE.md`): counting a gone record as undone is OOM deciding for the caller. The plan already says the record is gone. What replaces it is a plain way for the caller to close a run with a reason (`runs close`), in the next spec. The text below is kept for the record.

# Where this comes from

The eighth try-out's mailing operator ran `prepare`. It made list 186 and failed part way, so its run `20261016170511-mailing.subscribe` reads `partly-applied`. A later `cleanup` deleted list 186 outright. When an administrator reverted the run (0.22, runner-4), its one undo, "delete list 186", was held `changed-since: mailing.list 186 is already gone`. The revert closed as `nothing`, and the original still reads `partly-applied`. Nothing can close it: a revert finds nothing to do, and `withdraw` is only for runs that were never applied.

The owner ruled for option 2: an undo-create whose record is already gone counts as undone. Every other undo whose record is gone stays a hold.

# The rule

When a revert plans the undo of a change, and the record is gone:
- **Undo of a create** (the undo is a delete): the change is satisfied, not held. It goes in a bucket such as `already-gone` (declared, t/99), with a note: `mailing.list 186 already gone`. Add `(deleted by run <id>)` when the run registry has an applied run whose journal deleted that record (`runs --record`). Otherwise add `(removed outside this registry)`.
- **Undo of a write** (the undo puts old values back): it stays held, as today. The old values cannot be restored to a record that no longer exists. Say so in the reason.

A revert whose changes are all satisfied, or applied, marks the original `reverted`. When any change is still held, the original reads `partly-reverted`. A revert with nothing to apply and every change `already-gone` is not left as `nothing`: it is recorded as applied with no writes, so the original can read `reverted`. Choose how in `Runs.pm` and say which in OPS.md. `resume` of such a revert does the same.

# Read first

- `docs/specs/README.md`;
- `docs/specs/runner-4.md`;
- `lib/Odoo/Ops/Runner.pm` (`revert_plan`, the `changed-since` hold for a gone record);
- `lib/Odoo/Ops/Runs.pm` (states, `touched`, how `reverted` and `partly-reverted` are set);
- `t/50-runner-3.t`, `t/50-runner-4.t`, `t/34`.

# Tests and the leftover

Offline:
- a run that created two records, both since deleted by another run: the revert is satisfied and the original reads `reverted`, with notes naming the deleting run;
- one deleted outside the registry: the note says so;
- a run that wrote a field on a record since deleted: still held, and the original reads `partly-reverted` when another change was undone;
- the bucket is declared.

Live on 16: add a block to an existing runner live test. Create a record under the test's stamp, delete it by another run, revert the first, and check the original reads `reverted`.

Then revert the leftover run `20261016170511-mailing.subscribe` with `/srv/projects/odoo/oom/tmp/ops-local16.conf` (you may touch `t8-1016` for this only). Use `--check` first, then approve and apply, and report that it reads `reverted`.

# Documentation

- OPS.md: the rule.
- The guide, section 6: one sentence. A record your run made that is already gone counts as undone, and the plan says who removed it.
- TEST-RESULTS.
- `debian/changelog` under the open entry: append a bullet.

Never touch other stamps on the demo instances: mailing 24, tryout-1015, live-test, OOMT, OOMM, g1015, ag1015, t2-1309, t2b1015, t3-1705, t4-2017, t5-0510, t6-1016, t7-1016, t9-1016, m5r-1016, m4guide, oomR*, oomA*, r3p*, p8d*, HR Demo.
