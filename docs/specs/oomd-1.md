---
title: "oomd-1: a resident OOM, named, several to an instance, started by lazysite or systemd"
subtitle: "The owner's rulings of 2026-10-17 (docs/reviews/packs-and-oomd-design-2026-10-17.md, sections 'oomd' and 'Starting oomd, and several on one instance')"
brand: plain
---

Read first:
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- the design review, in full;
- the lab's filing `inbox/2026-10-17-making-oom-fast-enough-for-a-web-page.md` and its timing scripts (`/srv/projects/odoo/oom/lazysite-oom-dev/bin/`, read-only);
- `lib/Odoo/Ops/Context.pm`, `Registry.pm`, `Runner.pm`, `Credential.pm`, `Trail.pm`;
- `bin/oom-ops`.

# What oomd is

oomd is a host for the operations that exist. It adds no behaviour. Requests produce exactly the report, plan or result `oom-ops` and the library produce in-process: the same guard, plans, journals, audit and refusals.

# Shape

- **The program:** `bin/oomd`, in `odoo-oom-tools`.
- **Start:** `oomd --name <name> --config <file> [--foreground]`.
- **The config (key = value, unknown keys refused):**
  - an ops config's keys (the one instance, `pack_dirs`, `audit_*`, `cache_*`, `runs_dir`);
  - `workers` (default 4);
  - `max_requests` per worker (default 500);
  - `socket` (default `$XDG_RUNTIME_DIR/oomd/<name>.sock`, else `/tmp/oomd-<uid>/<name>.sock` in a 0700 directory);
  - `credentials`: the key files a request may name, by label. A request names a label, never a path.
- **Everything is keyed by the name and owner-only:** the socket (0600, in a 0700 directory), the pid file, the log and the cache directory. Starting a second daemon with a name already running is refused, naming the pid.
- **Several on one instance.** Any number of daemons with different names may serve the same Odoo instance, each with its own config and Unix user. A daemon holds no lock or state about the instance that another daemon needs. A test runs two at once on one instance.
- **Workers:**
  - a prefork pool;
  - each worker synchronous, running the existing code;
  - one client kept per (credential label) for key users, with uid, keep-alive and `fields_get`;
  - recycled after `max_requests`;
  - a crashed worker is replaced, and its request answered with a `transport` fault naming the daemon.

# Protocol

JSON lines over the socket, one request and one response per line.

**Requests:**
- `{"v":1, "op":"<name>", "phase":"run"|"check"|"apply"|"revert"|"approve", "params":{...}, "credential":{"label":"conn"} | {"session":"<id>"}, "actor":"...", "plan":<path or plan id>, "id":"<caller's request id>"}`;
- `{"v":1, "verb":"health"}`: answers the daemon's name, OOM version, pack versions, workers, uptime and instance.

**The response:** `{"id", "ok", "result" | "error": {kind, code, message, fix}}`, the same structures the library returns.

**Credentials in requests:**
- A session id is used for that request only and kept nowhere.
- A key is never sent over the socket; requests name a label.
- Secret parameters (`core.credential`) are passed in the request and never logged. The daemon's log records request id, op, outcome and milliseconds only.

A request for another instance (`url`/`db` in params) is refused.

# Signals and life cycle

- **`--foreground`** for a supervisor. Without it, oomd forks into the background and writes its pid file.
- **Ready:** one line on stdout, `oomd <name> ready <socket>`, when the socket accepts.
- **SIGTERM:** finish the requests in hand (up to a deadline, default 30 s), remove the socket, exit 0.
- **SIGHUP:** reload the config and the packs, keeping the socket.
- **Pack updates:** a pack whose version changed is reloaded on the next request that uses it (workers recycle).
- **OOM upgrades:** the health verb reports the version, and a caller seeing a new installed version may ask for a restart.
- **Commands:**
  - `oomd --check --name <name>` asks the health verb and exits 0 or 1;
  - `oomd status` lists the user's running daemons by their sockets and health.

# Clients

- **Library:** `Odoo::Ops::Client::Daemon->new(name => ...)` or `(socket => ...)`. It gives `run`, `apply` and the rest with the same signatures as in-process, and falls back to in-process when the socket is absent or the health check fails, recording `via: in-process` in its answer.
- **`oom-ops --daemon <name>`** sends its command to the daemon. That is the measure of equivalence: the suite's CLI tests run once through it.
- **lazysite** uses the library client (L7).

# systemd

Ship `debian/oomd@.service` as a user unit template: `ExecStart=/usr/bin/oomd --name %i --config %h/.config/oomd/%i.conf --foreground`, `Type=notify` if the ready line can drive `sd_notify` without a new dependency, else `Type=simple`. Two instances of the template are two daemons. Document it, but do not enable any unit.

# Tests

- **Offline:**
  - protocol;
  - equivalence: a set of `oom-ops` tests run through the daemon against the fake;
  - two daemons side by side;
  - names and sockets;
  - modes;
  - signals;
  - worker recycle and crash;
  - fallback;
  - no secret in the log;
  - refusal of a second instance's request.
- **Live on 16, 18, 19 and hr18:** a read and a plan/apply/revert through oomd, timed cold against warm. Re-run the lab's timing scripts (copied and adapted) through oomd. Two daemons on demo16 at once. Do not use `lzs16`.
- **Packaging:** three debs, lintian clean, and the smoke test starts oomd in the container, asks health, and stops it.

# Documentation

- `docs/OPS.md`: an "oomd" section.
- `docs/AGENT-GUIDE.md`: at most one line, joined.
- A man page for `oomd`.
- `debian/changelog` bullets under the open 0.31 entry.
- State the behaviour as it stands.
