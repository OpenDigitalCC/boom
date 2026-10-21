---
title: "small-42: an unknown run is refused, and slice grouping is complete"
subtitle: "Two leftovers: the kind of a missing run, and the 100-row cap behind oom-mailshot status of a sliced part"
brand: plain
---

Read first: `docs/specs/README.md`; `docs/AGENT-GUIDE.md` section 5 (error kinds and the code table t/47 checks); `lib/Odoo/Ops/Runs.pm`; `lib/Odoo/Tools/Mailshot.pm` (`status` of a slice); `lib/Odoo/Ops/Mailing/Status.pm` (`limit`).

# K-1: an unknown run is `refused/unknown-run`

`Odoo::Ops::Runs` throws `kind => 'usage'` with "no run 'ID' in DIR" at five places (lines about 180, 214, 396, 417, 443). A run id that does not exist is an unknown record, which the house rule (primitives-3) makes `refused` with a code, as `unknown-record` is elsewhere. Make all five `kind => 'refused', code => 'unknown-run'`, keeping the message and the fix. Find every caller and test that matched on the usage kind or its exit code, and update them; add `unknown-run` wherever the code inventories list refusal codes (t/47 says where).

# K-2: `oom-mailshot status` of a slice sees every slice

`status` of a slice finds the slices of its part through `mailing.status subject=...`, and `mailing.status` reads at most 100 rows when a filter is given. More than 100 mailings of one subject would drop slices from the group silently. Give `mailing.status` a `limit` parameter (default as now; a whole number of at least 1, else `usage`), and have the tool's slice grouping read with a limit above what it can meet, or page with `offset` until a short page. When the group is cut by a limit anyway, the answer says so in a note. Offline test with more than 100 same-subject mailings in the fake.

# Tests and documentation

- Offline for both; the full suite passes (`./scripts/run-tests.sh --summary`), t/47 included.
- Live: `./scripts/live-proof.sh 16` with the runs live test(s) that reach an unknown run, if any (`grep -l 'no run' t/*live*.t`), and `t/158-mail41-live.t` on 16.
- `docs/OPS.md`, `docs/AGENT-GUIDE.md` only where an existing line changes (it is at its cap), `debian/changelog` under the open 0.42 entry.
