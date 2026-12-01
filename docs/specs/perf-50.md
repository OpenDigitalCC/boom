---
title: "perf-50: a read pays for its data, not for Odoo's metadata"
subtitle: "From inbox/2026-11-17-field-cache-bypassed-and-session-identity-per-call.md (an in-process read on Odoo 18 made 5 round trips, 4 of them metadata). The owner, 01/12/2026: performance is a priority for boom and Odoo"
brand: plain
---

Read first: `docs/specs/README.md`; `docs/PURPOSE.md`; `docs/specs/perf-1.md`, `perf-2.md`, `cache-2.md`; `lib/Odoo/Client.pm` (`execute_kw`, `_empties_as_undef`, `fields_cached`, `_stamp_for`, `_stamp_via`, `_fields_stamp`); `lib/Odoo/Ops/Acting.pm` (`person`); `lib/Odoo/Ops/Registry.pm`; `lib/Odoo/Transport/JSONRPC.pm`, `Transport/Session.pm`; `lib/Odoo/Cache.pm`.

# Why

Measured by an embedding program (lazysite's Odoo extension, OOM in-process, one new perl per call) on Odoo 18, medians of 8 runs: a public read of 4 rows made 5 RPCs every time.

| RPC | ms | why it happens |
|---|---:|---|
| `hr.job.search_read` | 147–233 | the data |
| `ir.model.fields.search_read` | 37–58 | the stamp; **AccessError** for this login, asked again by every process |
| `hr.job.fields_get` | 52 | `_empties_as_undef` needs field types; with no stamp, never cached |
| `res.partner.search_read` | 57–61 | `Acting::person` reads the person's `commercial_partner_id` on every call |
| `res.partner.fields_get` | 55–74 (57 KB) | the same `_empties_as_undef`, for that read |

Four of five RPCs (190–230 ms of 400) are not the data. perf-2's answer, a stamp read through a login that may (`cache_stamp_conf`, `stamp_source`), works only where the embedding program configures it; this spec makes the default path fast with no configuration, and closes the other costs the filing found.

# P-1: no stamp is no reason to fetch every time

In `Odoo::Client`:

1. **A refused stamp is remembered.** When `_fields_stamp` answers undef (the login may not read `ir.model.fields`), `_stamp_via` keeps `{ at, denied => 1 }` in the stamp file, and a later reading within `cache_ttl_stamp_denied` seconds (new constructor argument and config key, default 300; 0 = ask every time) answers undef without asking Odoo. `stamp_memory` holds the refusal the same way. `forget_fields` forgets it.
2. **Definitions without a stamp are kept by time.** When the stamp is undef, `fields_cached` keeps the `fields_get` answer (same per-login file name) with `stamp => ''` and `at`, and uses it while it is younger than `cache_ttl_fields_unstamped` seconds (new argument and config key, default 300; 0 = today's behaviour, fetch every time). A kept answer with a real stamp is never taken for an unstamped one, nor the reverse.
3. A changed schema is seen within `cache_ttl_fields_unstamped`, at once after `forget_fields`, and at once where a stamp source is configured (perf-2, unchanged, still preferred). Document this trade in `docs/OPS.md` beside the other cache keys, and in the POD.
4. `oom-ops doctor` reports, per config, which path the definitions take: `stamped`, `stamped via <config name>`, or `by time (<n> s; this login may not read ir.model.fields)`.

# P-2: who the person is costs nothing after the first call

`Acting::person` reads `commercial_partner_id` of the person's partner on every in-process call (oomd already remembers it with the session). Keep it in the cache directory, keyed by url, db, uid and partner id, for `cache_ttl_version` seconds; a read that is refused or answers another partner is not kept. The answer is Odoo's, read as that person, never a parameter (as today).

# P-3: a session the caller already knows is not asked who it is

`Odoo::Transport::Session->new( identity => {...} )` exists. Establish (live, on lab18 or shop18) and document in the POD and `docs/OPS.md`:
- the least identity an embedding program may pass (`uid` and `login`, or more) so that `Odoo::Client` makes no `get_session_info` call;
- that a session Odoo no longer accepts still fails as category `session` on the first real call (no stale identity is trusted beyond that);
- a test that counts the RPCs of one read with a given identity: no `get_session_info`.

Change code only if the existing argument does not already give this.

# P-4: JSON at C speed where it is installed

`Odoo::Transport::JSONRPC`, `Odoo::Cache` and `Odoo::Ops::Registry` use `JSON::PP`. Add `Odoo::JSON` (one small module): `Cpanel::JSON::XS` when it loads, else `JSON::PP`, with the same settings everywhere they are used today (canonical where the code relies on it, utf8 as today, booleans as `JSON::PP::Boolean` either way: `Cpanel::JSON::XS` decodes true and false into that class). Every place that compares to `JSON::PP::true`/`false` or checks `JSON::PP::Boolean` must behave the same; the whole offline suite passes with each backend (`ODOO_OOM_JSON=pp` forces `JSON::PP`, for the test). `debian/control`: `libcpanel-json-xs-perl` in Recommends of the library.

# P-5: measure, find the rest, record

1. A bench script `scripts/bench-inprocess.pl` (no network beyond the given config): for a config and an operation with params, runs N fresh perl processes and reports per stage (load, registry, client, each RPC by model and method, total) as medians, and the RPC count. It is the instrument for this spec and the next.
2. Before and after on lab18 (`/srv/projects/odoo/boomlab/sites/lab18.conf`; Odoo `lab18.localhost`; logins and keys under `/srv/projects/odoo/boomlab/tmp/odoo-lab18/`, read the key, never print it): the filing's shape, a public read as the connection login (`lzlab-connection@lab18.local`, which may not read `ir.model.fields`) of `hr.job` or `hr.department`, and a session read as `owner@lab18.local`. Expected after P-1 and P-2: one RPC for the public read when warm.
3. The registry: measure the in-process cost of building the registry with extra namespaces named (as an embedding program's `odoo_packs` does) with and without a cache directory. If extra namespaces are scanned (every module compiled) when the cache is absent or cold, say so and propose (do not build) the fix in `docs/TEST-RESULTS.md`.
4. Record every measure in `docs/TEST-RESULTS.md` (before, after, the RPC counts) and list what else costs time in-process, largest first, with a proposal for each. Do not build those.

# Tests

- Offline (FakeOdoo, a counting transport): P-1 (a refused stamp asked once within its ttl; definitions kept by time and refetched after it; a stamped answer and an unstamped one never mixed; `forget_fields` clears both; ttl 0 keeps today's behaviour), P-2 (asked once, then from the cache; not kept when refused), P-3 (no `get_session_info` with a given identity), P-4 (the suite under both backends; booleans and canonical output equal).
- Live: P-5's bench on lab18 as above, recorded.
- The full offline suite passes; `./scripts/run-tests.sh`.

# Documentation

`docs/OPS.md` (the cache keys and the trade of P-1, P-3's identity), the POD of each module touched, `docs/MAPPER-SPEC.md` if a series fact is found, `debian/changelog` (0.50 entry, which is open), `docs/TEST-RESULTS.md`.

# Out of scope

The registry fix itself (P-5.3 proposes it), oomd, lazysite's own costs (the CGI start, its registry rebuild), and anything that writes to Odoo.
