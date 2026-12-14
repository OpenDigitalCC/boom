---
title: "core-67: one request for an immediate write (phase run-apply)"
subtitle: "Answers lazysite's 'run-and-apply for immediate' (7/12/2026). An apply: immediate binding's write is one oomd request, not three"
brand: plain
---

Read first:

- `docs/specs/README.md`, all of it;
- `lib/Odoo/Ops/Service.pm`: the phase dispatch (`%PHASE`, the `idem` check), `_run`, `_approve`, `_apply`, `_idem_bind` and `_idem_answer`;
- `Odoo::Ops::Runs->approve_plan` and `Odoo::Ops::Trail->resolve_actor`;
- the note this answers: `inbox/archive/2026-12-07-from-lazysite-run-and-apply-for-immediate.md`, the four things it must keep;
- the daemon protocol as documented for lazysite (`docs/USAGE.md` or wherever `phase` and `idem` are described).

# Why

An `apply: immediate` binding in lazysite writes through three oomd requests: `run`, `approve` (actor `binding:<id>`, the caller's idempotency key), `apply` (the same key). Each request pays the daemon's fixed cost: a socket round trip, the request's context, the trail. One request does the same work with the cost paid once. The basket and checkout writes on a shop are the gain.

# 1. phase run-apply

A new phase `run-apply`, with the fields of a `run` (`op`, `params`, the actor fields) plus `note` (the approval note), `idem` (required) and `options` (the same as `apply`'s). In one request, oomd:

1. plans as `run` does, and writes the plan to its run directory, so the run is inspectable and revertible as now;
2. approves it as `approve` does: the same `approve_plan` record, the same actor (resolved as `approve` resolves it) and note, against the plan's fingerprint, with the same instance check;
3. applies it as `apply` does, with `options`, and saves `result.json`.

A plan with nothing to do answers `kind: nothing` after step 1, as `run` does. A plan refused at step 1 or 2 answers that refusal and applies nothing.

# 2. One idempotency key for the whole write

- `idem` is required on `run-apply` (refused without it, kind `usage`).
- The key binds the whole request: a repeat with the same key returns the first request's answer and plans, approves and applies nothing again, whichever step the first request reached.
- A repeat while the first is still running answers as a repeat of `apply` does today.
- A key first used with another phase (a `run` or `approve` of the three-request path) is refused for `run-apply`, naming the phase it was bound to, so the two paths never mix on one key.

# 3. The answer

- Success: the answer of `apply` (`kind: result`, `result`, `path`, `dir`, `idem`), plus `run_id` and `approval` (the record's id, state and expiry), so the caller has what its three answers carried before.
- The plan's fingerprint is in the answer, as `run`'s answer has it.

# 4. What stays

- `run`, `approve` and `apply` are unchanged, and the confirm flow (a plan made earlier, approved later by a person) keeps its separate `approve`.
- `run-apply` is only for a caller that would approve its own plan at once. It grants nothing the caller's grants did not already allow: the same guard and scope as `run` then `approve` then `apply` from the same caller. A caller whose config cannot approve cannot `run-apply`.
- The trail records one command `run-apply` with the run id, the actor and the key.
- A `version` (or capabilities) answer lists `run-apply`, so lazysite can tell whether an oomd offers it and keep the three-request path for one that does not.

# Tests

- Offline (FakeOdoo, the daemon in process):
  - `run-apply` writes the plan, the approval record and `result.json` in one run directory, with the same contents a `run`, `approve`, `apply` sequence produces for the same request;
  - a repeat with the same key returns the first answer and writes nothing;
  - a missing key is refused;
  - a key bound by a `run` is refused for `run-apply`;
  - a nothing plan answers `nothing` and leaves no approval;
  - a caller that may not approve is refused before anything is written;
  - the plan reverts like any applied plan.
- Live on 16 and 19 (the shop's basket write): one `run-apply` makes the same order line as the three-request path.
- The daemon's timing: one `run-apply` against `run` + `approve` + `apply` on the same write, the median of 20 each, recorded in TEST-RESULTS.md.

# When it ships

Send lazysite the request's shape (phase name, fields, answer, how to tell it is offered) to `/srv/projects/lazysite/inbox/`, as the note asked.
