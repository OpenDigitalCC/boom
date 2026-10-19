---
title: "perf-2: a person's call makes only the round trips its queries need"
subtitle: "From inbox/2026-10-19-oom-adds-a-second-round-trip-per-model-for-a-person.md (the OOM Lab, on 0.34): O-20, O-21, O-22 and the test that holds them"
brand: plain
---

Read first: the filing; `docs/PURPOSE.md`; `docs/specs/README.md`; `docs/specs/perf-1.md`, `oomd-1.md`, `oomd-2.md`, `cache-2.md`; `lib/Odoo/Client.pm` (`fields_cached`, `_stamp_for`, `stamp_memory`); `lib/Odoo/Transport.pm`, `Transport/Session.pm`; `lib/Odoo/Ops/Service.pm` and `bin/oomd`; `docs/reviews/caching-options-2026-10.md` with the owner's rulings.

# Why

The owner's requirement: **lazysite and OOM add minimal latency to Odoo.** The lab measured a page read as a signed-in person (a session credential, not an administrator) at 456 ms through `oomd` against 213 ms for the same four queries over raw JSON-RPC. OOM's Perl is a few milliseconds; the rest is four extra round trips and a TLS handshake per call. The target: **through `oomd`, OOM adds at most about 20 ms to the Odoo queries an operation makes** (oomd median minus raw JSON-RPC median for the same queries, same host, same moment).

Nothing in this spec changes what an operation reports or refuses.

# P-1 (O-20): a person's field definitions are cached

Today `fields_cached` needs the state ("stamp") of `ir.model.fields`, which an ordinary user cannot read, so a person's every model costs a `fields_get` per call.

- **The stamp is a fact about the server, not about the person.** Where a client cannot read it, it is read through a login that can: in `oomd`, the daemon's own connection credential (it has one); in the library, a `stamp_conf` (or the config key the code's neighbours suggest) naming a config whose login may read `ir.model.fields`. Without one, the behaviour is today's (no cache for that login), stated in `doctor`.
- **The definitions stay per login** (the owner's ruling: held in files, per login). A person's `fields_get` answer is kept under their login and checked against the shared stamp, exactly as an administrator's is today. A person never sees another login's definitions.
- The stamp read through the other login is the same three reads as today, shared by `cache_ttl_fields_stamp` and, in `oomd`, by `stamp_memory`.
- `doctor` reports for a person's config whether their definitions are cached and through which login the stamp is read (by config name, never a credential).

# P-2 (O-21): who the session is, remembered for a short time

`session.get_session_info` is asked before the first query of every run, also in `oomd`.

- In `oomd`, remember a session's identity (uid, login, the series facts the transport needs) for `cache_ttl_session` seconds (default 60; 0 asks every time), keyed by a SHA-256 of the session id, never the id itself, in the worker's memory only (never on disk).
- A call that Odoo refuses as a session fault (expired, logged out) forgets the entry and is reported as today; it is not retried silently.
- In the library outside `oomd`, keep today's behaviour unless a remembered identity is as cheap and as safe there; say which you chose and why.

# P-3 (O-22): one kept-alive connection per worker per Odoo URL

The client, and so its connection, is new for every run, so keep-alive never carries over and every call pays a TLS handshake.

- In `oomd`, a worker keeps one `HTTP::Tiny` (or the transport's handle) per Odoo URL and TLS settings, and every request it serves reuses it, whoever the request runs as.
- **The identity is per request, never per connection.** Cookies (the session id, a sticky cookie, `td_id`) stay in each request's own transport object, as today; the shared handle holds no cookie jar and no credential. Prove it with an offline test: two requests as two people on one worker, each sends only its own cookies, and a third with no session sends none.
- A connection Odoo or the proxy closed is reopened once, transparently, for an idempotent read; a write is never re-sent on a reopened connection (the runner's journal decides, as today).

# P-4: the test that holds it

- A live test (`t/NN-latency-live.t`, gated `ODOO_OOM_LIVE_LATENCY=1`, wired into `live-proof.sh`) on demo16, 18 and 19: a fixed read operation of four queries as an ordinary (non-admin) login made under a stamp (`Odoo::Test::GroupOperator`), through `oomd` (started by the test on a private socket, stopped at the end) and as raw JSON-RPC on one kept-alive connection; 20 runs each after 3 warm-ups; it records both medians and the round-trip count per run (from the transaction-level audit or a counter), and fails when OOM's round trips exceed the queries' or the median gap exceeds a margin (start at 40 ms; record what was seen, so the owner can tighten it).
- The live instances are on a shared, busy host: run live tests one series at a time.

# Not in this spec

O-23 (independent reads at once) is later, by ruling ("plain Perl fan-out" when it comes). Do not build it.

# Tests and documentation

- Offline: P-1 (a person's definitions cached against a stamp read through another config; none without one; never another login's), P-2 (remembered, forgotten on a session fault, keyed by digest), P-3 (cookies per request on a shared handle; reopen on a read only).
- Live: P-4 on 16, 18 and 19; the full live set on 16 after (`./scripts/live-series.sh 16` and `./scripts/live-proof.sh 16 t/*live*.t`).
- `docs/OPS.md` ("oomd" and the cache sections), `docs/TEST-RESULTS.md` with the lab's table re-measured, `debian/changelog` bullets under the open 0.35 entry, no `docs/AGENT-GUIDE.md` line. State behaviour as it stands.
