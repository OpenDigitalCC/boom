---
title: "runs-38: a change whose answer never came is unknown, not failed"
subtitle: "From inbox/2026-10-20-a-timed-out-call-is-reported-failed-though-odoo-did-it.md (the OOM Lab on 0.36, hr18; lazysite 0.15.11 row Z7, G-1)"
brand: plain
---

Read first: the filing; `docs/PURPOSE.md`; `docs/specs/README.md`; `lib/Odoo/Ops/Runner.pm` (apply, resume, `failed_changes`, the read-back and `verify`); `lib/Odoo/Ops/Journal.pm`; `lib/Odoo/Transport.pm` and `Transport/*.pm` (how a timeout and a closed connection are raised); `lib/Odoo/Client.pm` (the retry ladder and which calls it retries); `docs/specs/perf-2.md` P-3 (reopen on a read only).

# Why

A `call` change (`action_timesheet_confirm`) was sent; Odoo did it, but the answer did not come back before the 30 s timeout. OOM marked the change `failed`. "Failed" tells a caller the change did not happen, so a page tells the person to try again, and a queue may drop a change that is in Odoo. For a change that is not idempotent, trying again does it twice.

# R-1: the outcome `unknown`

- **When.** A write change (`create`, `write`, `unlink`, `call`, `custom`, `route`) whose request was sent and whose answer never came: a read timeout after sending, or a connection closed after sending (the transport knows whether the request left; find where, and make the transport say which). A failure *before* sending (connect refused, DNS, TLS) stays `failed`, as nothing reached Odoo.
- **What is recorded.** The journal entry's `outcome` is `unknown`, with `error.kind` `transport`, the transport's words, and a `reason`: `the request was sent and no answer came; Odoo may have made this change`. The run stops there, as for a failure.
- **What is answered.** `failed_changes` is unchanged in shape; an `unknown` change goes in a sibling list `unknown_changes` (same fields, plus `reason`). The counts carry `unknown` beside `failed`. The run's state is `incomplete` as today. In `--json` and over `oomd` the same.
- **Odoo's own refusal stays `failed`.** An answer Odoo gave (a fault, a refusal) is never `unknown`.
- **No silent retry of a write.** The client's retry ladder never resends a write whose request may have left (check that it does not today; if it does, stop it, and say so).

# R-2: resume reads before it repeats

`oom-ops resume` (and `Runner->resume_plan`) on a run whose stop was an `unknown` change:
- reads back first, by the change's own evidence: a `create` with `unique_by` looks for the record; a `write` compares the fields written against the plan's after; a `call` or `custom` with `verify` reads the verify fields; a `route` with `verify` the same;
- if the read shows the change made, the journal records it `done` (`found made on resume`) and resume carries on with the next change;
- if the read shows it not made, it is applied as normal;
- if the change has no way to tell (a `call` with no `verify`, a custom without a read-back), resume refuses `refused/unknown-outcome`, naming the change and saying a person must look in Odoo, and offers `--assume-done KEY` or `--assume-not-done KEY` for the operator's decision, journalled with the actor.

# Tests and documentation

- Offline: a fake transport that does the write and then times out (and one that closes after sending, and one that refuses to connect); `unknown` vs `failed`; the counts and both lists in every answer form; resume finding it made, finding it not made, and refusing with no evidence; `--assume-*`.
- Live on demo16 and demo18: a `call` change through a transport with a very short read timeout against a slow method (find a public one that takes a second or more on the demos, or a `custom` change that sleeps after its write), proving `unknown`, then resume finding it made.
- `docs/OPS.md` (apply and resume), `debian/changelog` under the open 0.38 entry, `docs/AGENT-GUIDE.md` only if a row is required by t/47 (it is at its cap: join lines). State behaviour as it stands.
