---
title: "perf-61: oomd workers start warm"
subtitle: "From the BOOM Lab shop measurements of 07/12/2026. Answers inbox/2026-12-07-from-odoo-boomlab-shop-call-latency.md, item 3"
brand: plain
---

Read first:

- `docs/specs/README.md`, all of it;
- `docs/specs/perf-2.md` (oomd and its memory) and the "Speed" section of `docs/OPS.md`, including the perf-50 to perf-53 bullets;
- `lib/Odoo/Ops/Daemon.pm` (`_worker_main`, `_spawn_worker`, the Config section, reload), `lib/Odoo/Ops/Service.pm` (`new`, `_context`, `_shared_args`, `_stamp_source`);
- the note this answers: `inbox/2026-12-07-from-odoo-boomlab-shop-call-latency.md`;
- the measurements: `/srv/projects/odoo/boomlab/docs/notes/rig-1/SPLIT-2026-12-07.md`.

# The problem

A worker is forked cold and says `READY` at once. The first request it serves pays everything the worker would otherwise keep: the sign-in of each credential it uses (the connection's and the `act_as` service credential's), the version probe, the state of `ir.model.fields` or the refusal to read it, and every `fields_get` the operation needs that the cache directory does not already hold. Measured on the BOOM Lab shop (Odoo 18, boom 0.60, four workers): the first `shop.catalogue` on a worker took 2.4 to 6.6 s against about 0.9 s warm. A shop page sends two calls at once, so after a start two workers pay it, and a worker replaced after `max_requests` pays it again.

# What to build

1. **A warm-up before `READY`.** In `_worker_main`, after the `Odoo::Ops::Service` is made and the worker check passes, and before the worker writes `READY`, the worker warms itself (a new method on the service, for example `$svc->warm`):
   - for the connection credential (`conn`) and for the `act_as` credential when the config names one: build the context and the client the way a request with that credential would, and make the calls that prime what a worker keeps: the uid (the sign-in), the server version, and the state of `ir.model.fields` (or its refusal), through the same code paths a request takes, so what is primed is exactly what a request later reads (`stamp_memory`, the shared HTTP handle, the uid and fields files of the cache directory);
   - for each model named in a new config key `warm_models` (a comma list, default empty), that client's `fields_get` through `Odoo::Model::fields`, so the cache directory holds them for that login.
   A session credential (a person) is never warmed: there is none at start.
2. **Bounded and harmless.** The warm-up has a time limit (`warm_timeout`, seconds, default 20). It never stops a worker: a failure (Odoo down, a refused key, the limit reached) is swallowed and the worker says `READY` as before; the first request then meets the real error in its own words. Nothing the warm-up does is logged with a value; the worker's STDERR stays `/dev/null`.
3. **On or off.** A config key `warm` (`1` or `0`, default `1`). `0` is today's behaviour exactly: no call before `READY`. Add `warm`, `warm_models` and `warm_timeout` to the daemon's known keys and to the Config POD; refuse a bad value the way the other keys are refused.
4. **Reload and replacement.** A reload's new generation and a worker that replaces one retired by `max_requests` take the same path, so they are warm before they take requests. Check that the reload's wait (`$RELOAD_WAIT`, 30 s) still holds with the default `warm_timeout`; if it cannot, say so in the report rather than change the wait.
5. **The master.** The socket accepts as it does today; a request that arrives before any worker is `READY` waits in the queue as it does today. Check that `oomd`'s ready line and lazysite's supervisor (which waits for it) are not delayed by more than the warm-up of the first worker; if the master now waits for all workers, say so.

# Tests

- Offline, `t/199-oomd-warm.t` (the number is yours; the shop-61 build uses `packs/shop/t/18-*` and `t/26`-free numbers only): with the fake Odoo (or the HTTP-counting helper the oomd tests use, `t/lib/Odoo/Test/HttpCount.pm` if it serves), a worker with `warm = 1` signs in each credential once before its first request, and the first request then makes no sign-in; with `warm = 0` nothing is called before the first request; a warm-up against an unreachable Odoo still gives `READY` and the first request reports the transport error; `warm_models` primes those models' fields files; a bad `warm` value is refused naming the key.
- Live, gated like `packs/shop/t/30-shop-latency-live.t` (`ODOO_OOM_LIVE_SHOP_LATENCY=1`), on shop18 and shop16: a private daemon with one worker and `warm = 1` against one with `warm = 0`; the first `shop.catalogue` of each, timed, and its HTTP requests counted. Record both in `docs/TEST-RESULTS.md`. The figure is what it is on the day: write it with the load average.

# Documents

- `docs/OPS.md`, the oomd section: the three keys, what is warmed, that a failure never stops a worker, and the trade (a start takes up to `warm_timeout` longer per worker).
- `lib/Odoo/Ops/Daemon.pm` POD (Config).
- `debian/changelog`: a bullet under the open `0.61 UNRELEASED` entry.

# Out of scope

- The shop pack's own trips (`docs/specs/shop-61.md`, built in parallel: do not touch `packs/shop/`).
- `Odoo::Transport`, already changed on main for 0.61 (TCP_NODELAY).
- What lazysite writes into the oomd config it generates; report what a site would need to set.

# Done

- One branch, `build/perf61`, in its own worktree (`scripts/worktree-add.sh perf61`).
- Commits end with `Assisted-by: Claude Sonnet 5.5`; messages through `tmp/commit-msg.txt` in the worktree.
- Do not merge, release or push. Report the commits, the offline and live totals, the timings, and the doc places changed.
