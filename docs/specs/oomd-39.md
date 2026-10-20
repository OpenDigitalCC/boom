---
title: "oomd-39: a running oomd takes a changed pack list without a restart"
subtitle: "From inbox/2026-10-20-lazysite-oomd-cannot-take-a-new-pack-without-a-restart.md (lazysite SM1211, the OOM Lab's oom-pick L-4)"
brand: plain
---

Read first: the filing; `docs/PURPOSE.md`; `docs/specs/README.md`; `docs/specs/oomd-1.md`, `oomd-2.md`, `packs-1.md`, `packs-2.md`; `lib/Odoo/Ops/Daemon.pm` (`_reload`, the worker pool, health), `lib/Odoo/Ops/Registry.pm` (`new`: namespaces from `ODOO_OPS_NAMESPACES`, packs from `pack_dirs`), `lib/Odoo/Ops/Config.pm`; `docs/OPS.md` "oomd" (Signals).

# Why

lazysite restarts oomd when a site's pack list changes, because oomd reads `ODOO_OPS_NAMESPACES` from its own environment at start. Until the new daemon answers ready, a call for the newly installed app's operation reaches the old one, which answers "no operation". SIGHUP already reloads the config and replaces the workers, keeping the socket. But it cannot see a changed environment, and a request arriving mid-swap may be served by an old worker.

# D-1: the namespaces in the config

- An ops config key `namespaces` holds a comma-separated list of extra operation namespaces, as `ODOO_OPS_NAMESPACES` does.
- The registry takes the config's list, then the environment's.
- oomd reads it at start and on every reload. A namespace whose modules do not load is refused in the log, and the old registry stays.
- `pack_dirs` and `pack` are re-read on reload, as today.

# D-2: a reload with no gap

- On SIGHUP, or on the new verb below, oomd builds the new registry and starts the new workers.
- Only when every new worker answers does it stop handing requests to the old ones. An old worker finishes the request in hand and exits.
- A request that arrives after the reload began is served by a new worker, or waits for one, never by an old one.
- A reload that fails (the config does not load, a namespace does not load, a pack is refused) leaves the old workers serving, and says so in the log and in the verb's answer.

# D-3: a `reload` verb and a generation

- A `reload` request on the socket, held to the same peer-uid rule as every request, does what SIGHUP does. It answers when the new workers serve, with `generation` (a counter that rises by one on each successful reload), `namespaces` and `packs` (name and version).
- The health answer carries the same `generation`, `namespaces` and `packs`.
- `Odoo::Ops::Client::Daemon->reload` returns that answer. `oom-ops --daemon NAME reload` prints it.
- A caller writes the config, calls `reload` and gets its answer only once the new operations are served. That ends lazysite's restart.

# Tests and documentation

- Offline (`t/72-oomd.t` style): the config's namespaces, and a reload that adds a pack namespace. Requests sent continuously across a reload all succeed, and none reaches an old worker after the swap: each worker stamps its generation in the answer, and a test option exposes it. Also a failed reload keeping the old workers, the verb's answer, and the health fields.
- Live: on demo16, a daemon with one pack, then a second pack added by reload under continuous requests.
- `docs/OPS.md` "oomd" (Signals, the verb), `debian/changelog` under the open 0.39 entry. Write `docs/AGENT-GUIDE.md` only if t/47 requires it; the guide is at its cap.
