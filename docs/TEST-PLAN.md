# OOM cross-version test plan (Odoo 16 → 20)

Plan for validating the library against a disposable test Odoo, per
series. The permanent baseline is the reference clone (16, read-only,
restricted user); the disposable instance is where write paths, auth
policy and the newer series get proven. Nothing in this plan runs
against a production database, ever.

Status: PLANNED — awaiting the disposable instance. Record results in
`docs/TEST-RESULTS.md` (one section per run: date, series, build,
transport, cell outcomes, findings ref'd back to this plan).

## 1. The matrix

One full pass per cell. Suites S1–S5 below; expected series deltas in
§4.

| Series | xmlrpc | jsonrpc | Notes |
|--------|--------|---------|-------|
| 16     | S1–S5  | S1–S5   | baseline; read side already proven on reference clone |
| 17     | S1–S5  | S1–S5   | first `name_get`-free series (V1) |
| 18     | S1–S5  | S1–S5   | |
| 19     | S1–S5  | S1–S5   | RPC auth policy change expected (V4); `/json/2` appears (V5) |
| 20     | S1–S5  | S1–S5   | releases ~Oct 2026; re-check every V-probe against release notes first |

Community edition is the target. If an Enterprise instance is what's
available, note it in the results — `server_version` strings differ
(`17.0+e`) and some models exist only there; `server_series` must
parse both (V10 covers this).

## 2. Instance provisioning (per series)

- P1 — Disposable database, demo data ON (demo data provides
  partners, products, and a chart of accounts to exercise reads
  against without building fixtures).
- P2 — Two users: `oom-full` (Settings/admin rights; exercises
  everything) and `oom-restricted` (Internal User only, stock rights
  at most — reproduces the access-error findings that shaped
  `default_fields`).
- P3 — API key for each user; for the password-auth probes (V4) note
  each user's password too. 2FA enabled on `oom-restricted` for the
  2FA auth probe (A4).
- P4 — A config file per user per transport under `tmp/`
  (`live-<series>-<transport>.conf`), `allow_writes = 1` **only** on
  the disposable instance's configs.
- P5 — Confirm disposability before the first write suite: the
  database name must contain `test` or be confirmed throwaway by the
  operator in the session where the run happens.

## 3. Suites

- **S1 — offline units.** `prove -l t/0*.t` on the dev host. Version
  independent; must be green before any live cell.
- **S2 — live read.** `ODOO_OOM_TEST_CONF=<conf> prove -l
  t/99-integration.t`. Covers session, discovery, read path, record
  objects, labels, defaults.
- **S3 — live write.** Same for `t/98-integration-write.t` (needs
  `allow_writes = 1`). Covers create with nested x2m_create, write,
  x2m_set detach, copy, unlink, cleanup-on-failure.
- **S4 — auth.** With the full user's config as the service
  connection:
  - A1: `verify_credentials(login, api_key)` → uid, both users.
  - A2: `verify_credentials(login, password)` → uid on ≤ 18; on 19+
    record the actual behaviour (V4).
  - A3: wrong secret → undef (not an exception).
  - A4: 2FA user + password → undef; 2FA user + API key → uid.
  - A5: service connection built with `password =>` instead of
    `api_key =>` — works on ≤ 18, expected refused on 19+.
- **S5 — version probes.** The table below; each probe is a small
  scripted check (grow `t/97-version-probes.t` as they are written —
  probes assert *documented* behaviour where we handle a delta, and
  merely *record* behaviour where we are scouting).

| Ref | Probe | Suspect series | Expected handling |
|-----|-------|----------------|-------------------|
| V1  | `name_get` on res.partner | 17+ removed it | fallback engages transparently; `[id,label]` shape identical; one failed attempt max per client (already unit-tested, prove live) |
| V2  | `read_group` basic aggregate | 18+ deprecation churn | passthrough keeps working; if signature drifts, pin kwargs accordingly |
| V3  | `properties` field type in `fields_get` | 17+ | metadata and values pass through both codecs as plain data; excluded from nothing (stored scalar) — verify reads don't fault. **Done 2026-10-13 (16, 18, 19; 17 not probed):** no fault, no code change; see MAPPER-SPEC 9, TEST-RESULTS |
| V4  | password RPC login policy | 19+ | document actual server response; adjust `verify_credentials` POD/USAGE if refusal shape differs from wrong-password refusal |
| V5  | `/json/2/` endpoint present | 19+ | availability recorded; implementing a third transport is its own later milestone, gated on this probe. **Done 2026-10-13:** present on 19 only (16, 18 absent; 17 not probed); `Odoo::Transport::JSON2` implemented and live on 19 (t/93); 18 bearer behaviour not probed |
| V6  | `fields_get` with `attributes` filter | all | filtered attribute set honoured; unknown attribute names ignored silently |
| V7  | x2many command triplets on write | all | all seven commands accepted (S3 covers 0/3/4/6; probe adds 1/2/5) |
| V8  | `search`/`search_read` offset+limit+order | all | paging stable; `all()` id-walk returns every row exactly once while a concurrent insert happens (manual two-session check, once per series) |
| V9  | datetime wire format | all | `%Y-%m-%d %H:%M:%S` UTC unchanged; `dt()` parses every datetime the demo data offers |
| V10 | `common.version` string parse | all + Enterprise | `server_series` parses CE and EE strings for the series |
| V11 | fault shape for access errors | all | `Odoo::Error` fault kind, message carries the server's group hint; restricted user's lean default read still succeeds (the two milestone-3 findings hold on every series) |
| V12 | `copy` semantics | 18+ | single-id copy returns one id; if multi-copy semantics change, `copy()` stays single-record by contract |
| V13 | crm profile (`core.check --set pack=crm`) | all | zero missing fields, or a new `profiles/crm/<n>.yaml` naming the renames (e.g. `mobile`, `is_blacklisted`) |
| V14 | `read_group` row count key | 17+ | `<field>_count` on 16, `__count` later — `crm.inspect` reads both; confirm. **Done 2026-10-13 (16, 18, 19; 17 not probed):** `<field>_count` lazy, `__count` for lazy=false on every series; nothing to fix |
| V15 | composer send on one crm.lead (`comms.send`, test first) | all | 16: mass_mail composer, lead history keeps a copy; 17+: composer fields changed (`res_ids`) — implement a sender per series only after probing. **Done 2026-10-13:** sender for 18 and 19 live (t/91), 17 the same shape graded source (not probed); 16 unchanged; other series refused |
| V16 | `mail.message` search by model/res_id/subject for a restricted user | all | readable for leads the user can read (used to refuse a second send) |

## 4. Expected deltas by series (write results against these)

- **16** — everything native; password RPC works; no `properties`
  fields in core demo models.
- **17** — V1 fires (fallback path live-proven here first); V3
  appears.
- **18** — V2 under watch; otherwise expect parity with 17.
- **19** — V4 and V5; XML-RPC still expected present (deprecation
  announced, removal not landed) — if a cell fails wholesale on a
  transport, that finding outranks the rest of the run.
- **20** — unreleased at time of writing. Before the run: read the
  19→20 release notes against every V-probe, then execute the same
  matrix. Treat any new deprecation as a new V-ref in this table.

## 5. Pass criteria

- Every S1–S3 cell green (S3 cleanup assertions included), both
  transports, per series.
- S4 outcomes match the auth table for the series, and USAGE.md's
  auth section stays accurate (amend it in the same commit as the
  finding).
- Every V-probe has a recorded outcome per series: `as expected`, or
  a finding ref + follow-up (code fix, doc fix, or accepted
  limitation) — absence of a result is itself a finding, so a cell
  never reads as "worked" merely because nothing was written down.
- the reference clone S2 run stays green after any code change the matrix
  provokes (regression guard for the proven baseline).

## 6. Out of scope

Load/soak testing, Odoo.sh peculiarities and multi-database routing.
The `/json/2` transport shipped in 0.08 (V5); the matrix above does not yet
run its cells, only the live checks named in TEST-RESULTS.
