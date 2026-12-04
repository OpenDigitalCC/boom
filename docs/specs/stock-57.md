---
title: "stock-57: the picking in `created`, and an origin for stock.transfer"
subtitle: "Follow-up to stock-56 (04/12/2026). Two small gaps found when the BOOM Lab demo mover moved onto stock.transfer"
brand: plain
---

Read first:

- `docs/specs/README.md`, all of it;
- `docs/specs/stock-55.md` and `stock-56.md`;
- `lib/Odoo/Ops/Stock/Transfer.pm`, and how `Runner->apply` builds `created` and `custom` for the other verbs that create records;
- the note this answers: `inbox/2026-12-04-transfer-picking-id-and-origin.md`;
- in the BOOM Lab, `/srv/projects/odoo/boomlab/bin/Lab18Pick.pm`, which reads the id today from `custom->[0]{returned}{pickings}[0]{id}`.

# 1. The pickings a transfer creates are in `created`

- After `apply`, every picking that `stock.transfer` created is in `$result->created`, as `{ model => 'stock.picking', id, name, state }`: the shape the docs give `created`.
- This holds for every `stop`, `reserved` included, and for a transfer that makes more than one picking.
- `custom` keeps what it returns now, so no caller breaks.
- A transfer whose rows are all held creates nothing, and `created` is empty.
- Document it where `created` is documented, and in the `stock.transfer` docs.

# 2. An optional `origin` on stock.transfer

- `stock.transfer` takes an optional `origin` (text, at most 64 characters; a longer one is refused at plan time with a named error, never cut).
- Given, it is the picking's `origin`. Not given, the origin is the change key, as now.
- The change key still makes the change idempotent: the key is unchanged by `origin`, and a repeat of the same transfer with the same key finds the same picking whatever its origin. Find it by the key held where it is held for the idempotency check. If that check reads `origin` today, move the key to a field that keeps it, and say which. Do not read `origin` for the key once a caller can set it.
- `reason` still goes to the chatter note only.
- The plan shows the origin.

# Versions

16, 17, 18 and 19, as for stock-55 and stock-56. Where 16 holds a row (`needs-17`), it holds it as before. Both changes apply to what 16 does create.

# Tests

- Offline:
  - `created` for each stop;
  - several pickings;
  - all rows held;
  - `origin` given, not given, and too long;
  - a repeat with the same key and a different origin finds the same picking.
- Live, on each version the test cluster has, as stock-56 did:
  - one transfer with `stop: reserved` and an `origin`;
  - read the picking back, checking its `origin` and its id in `created`;
  - cancel it.
- Run the whole offline suite before the merge. Report the totals.

# Done

- One branch, `build/stock57`, in its own worktree (`scripts/worktree-add.sh stock57`).
- Commits end with `Assisted-by: Claude Sonnet 5.5`.
- Do not merge, release or push. Report the commits, the offline and live totals, and the doc places changed.
