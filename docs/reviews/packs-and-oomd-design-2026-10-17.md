---
title: "OOM core, packs and oomd: the design"
subtitle: "From the owner's answers of 2026-10-17 on the lab filings: base OOM stays generic, app packs are modular libraries behind oomd that can be replaced and updated without altering OOM, and everything stays in one project"
brand: plain
---

# The three layers

| Layer | What it holds | Changes when | Ships as |
|---|---|---|---|
| **OOM core** | The mapper, the guard, plans, the runner, the journal, the audit, the session and key transports, and the generic primitives (`core.*`, including the one-record ops below). The packs that are generic across Odoo users (documents, stock, mailing, HR behaviour files). | OOM is released | `libodoo-oom-perl`, `odoo-oom-tools` (as now) |
| **Packs** | Operations composed for a kind of app or a customer: the warehouse app's rules, a shop pack, a page-shaped CRM pack, the lab's `LzLab::Ops::Crm`. Each pack is Perl modules plus its behaviour files and profiles, with a manifest. | The pack is released, on its own | a directory, versioned, loaded at run time |
| **oomd** | A resident host for core and packs. It holds the registry, the clients per credential and the profiles in memory, and serves requests over a unix socket. | OOM is released | in `odoo-oom-tools`, with a systemd unit |

Workflow stays with the caller (`docs/PURPOSE.md`). A pack composes primitives for a kind of work. It never changes core behaviour, and core never imports a pack.

# A pack

```text
packs/<name>/
  pack.yaml          name, version, oom_min, series, what it is for
  lib/Odoo/Pack/<Name>/*.pm      its operations (Odoo::Ops::Operation subclasses)
  behaviours/<model>/<series>.yaml   only what core does not already list
  profiles/<pack>/<series>.yaml
  t/                 its offline tests (OOM's fake) and live tests (gated)
  CHANGES            its own history
```

- **The contract** is the public operation interface: `Odoo::Ops::Operation`, the plan's change kinds, the primitives, and the behaviour and profile formats. A pack uses that interface and nothing else. A lint in OOM's tests checks that a pack calls only public modules, so a core release that keeps the contract cannot break a pack silently. The contract's version is `oom_min` in the manifest. The registry refuses a pack whose `oom_min` is newer than the OOM running it, by name.
- **Loading.** A config names its pack directories: `pack_dirs = /path/a:/path/b`, and lazysite's extension passes the site's. The registry reads each `pack.yaml` and indexes its operations by name. A name two packs share is refused, naming both.
- **Replacing and updating.** A pack is a directory, so it is replaced by a new directory and a version bump. oomd sees the version change on its next request and reloads that pack alone. Nothing in OOM core is touched, and no OOM release is needed.
- **Testing.** A pack's tests run with OOM's harness (`run-tests.sh --pack <name>`) against the fake Odoo, and live against a named instance, as core's do.

# One project, not many

The owner does not want separate projects to maintain. So:
- **Packs live in the OOM repository** under `packs/`, beside core, with the same scripts, test harness and release tooling. Each pack has its own version and `CHANGES`. A pack release is a tagged directory and does not need a new core release.
- **A pack that belongs to one customer's app** may instead live in that app's own tree (the warehouse app's site, for example), loaded by the same mechanism. The rule: a pack stays in OOM's `packs/` when it is meant for more than one app. It stays with the app when it encodes one customer's rules. Moving a pack between the two is copying a directory.
- **Packaging.** `packs/` ships as one optional package, `odoo-oom-packs`, holding every pack in the repository, each in its own directory. A site that wants only one pack points `pack_dirs` at just that one.

# The first packs, from what is known

| Pack | From | Holds |
|---|---|---|
| `crm-page` | the lab (O-1): the CRM app's needs | one lead, the pipeline, move stage, notes, new lead, by id and plain fields (replacing `LzLab::Ops::Crm`) |
| `warehouse` | the warehouse app brief, section 4.1 | the reads and writes there (a client's rules; stays with the app if it is client-only) |
| `shop` | the e-commerce brief | catalogue, availability bands, basket, checkout, payment recording |

Generic needs go to core, not to a pack. For example, "read one record by id with plain parameters" is a core primitive (below), and packs and pages use it.

# Core primitives for pages (O-1, the generic half)

These are one-record operations with plain parameters, typed from `fields_get`, which a lazysite binding can feed from a request:
- **`core.get`:** `model`, `id`, `fields`. Every many2one carries its label with `portable_type: text` (O-2).
- **`core.set`:** `model`, `id`, and one `field=value` per field, each value typed and checked from `fields_get`. A state field is refused as today.
- **`core.make`:** `model` and `field=value` pairs, for one record. It names the record made.

These run through plans, journals and the audit like every write.

# oomd

- **One process group per instance user** (site or agent), running as that user, so its secrets stay readable by that user only.
- **Protocol:** JSON lines over an owner-only unix socket. In: `{op, params, credential, actor, phase: run|apply, plan}`. Out: the same report, plan or result as in-process.
- **Prefork workers,** each synchronous and running the existing code unchanged. They recycle after N requests, and a health verb answers. Async is a later step, if measurement shows a page needs several Odoo calls at once.
- **Credentials:**
  - **Key users:** a client per (url, db, login, key fingerprint), with its uid, keep-alive connection and `fields_get` answers.
  - **A person's session:** used for that request only.
  - **Isolation:** no data is held across logins, and the caching paper's rules apply to any cache it keeps.
- **Packs** are loaded from `pack_dirs`. A changed version reloads that pack on the next request.
- **Fallback:** every caller can run in-process when oomd is down. That is today's path, made fast by the quick wins.
- **Packaging:** in `odoo-oom-tools`, with a systemd user unit and a `oomd status` verb.


## Starting oomd, and several on one instance (the owner, 2026-10-17)

**Every daemon has a name, and the name keys everything.** `oomd --name <name> --config <file>`.
- **Its own config:** the instance, the credentials it may hold, `pack_dirs`, the worker count and the audit. One daemon serves one Odoo database. It refuses requests for any other instance, naming both.
- **Its own socket and files,** all keyed by the name and owner-only:
  - socket `$XDG_RUNTIME_DIR/oomd/<name>.sock`, or a `socket =` path in its config;
  - pid file;
  - log;
  - cache directory.
- **Several on one instance.** As many daemons as are wanted can serve the same Odoo instance side by side. For example, one per lazysite site, one for the crm-ops and one for a scheduled job. Each runs as its own Unix user with its own credentials and packs. Nothing is shared between them except Odoo. A daemon never assumes it is the only one: it holds no lock on the instance and no state another daemon needs, so two daemons on one instance behave exactly as two in-process callers do today. Odoo's own concurrency rules, and OOM's stale-plan check, are the arbiters.
- **Discovery is by name, never by scanning.** A caller is configured with the daemon's name or socket path.

**How the lazysite extension starts it.** lazysite already supervises long-lived services for its extensions. The extension declares oomd as one, per site:
- **Started in the foreground** by lazysite's supervisor, as the site's own user: `oomd --name <site> --config <site's odoo.conf-derived oomd.conf> --foreground`. It does not daemonise itself under a supervisor.
- **Readiness:** oomd prints one line, `oomd <name> ready <socket>`, when the socket accepts. The supervisor waits for it. A `--check` form answers the health verb and exits.
- **Stop:** SIGTERM finishes the requests in hand, removes the socket and exits 0. SIGHUP reloads the config and the packs without dropping the socket.
- **Restart** is the supervisor's (crash, upgrade). oomd reports its version on the health verb, so the extension can see an OOM upgrade and ask for a restart.
- **Fallback:** when the socket is absent or the health verb fails, the extension runs the call in-process as today and records that it did.
- **Config:**
  - **Generated** by the extension from its own config: the connection, the connection user's key path, the session binding's needs and the site's `pack_dirs`. It is written 0600 beside the extension's other secrets.
  - **What oomd refuses:** a key value written inline (it takes the path only, as `oom-ops` does).
  - **Sessions:** a person's session id is never in the config. It comes with each request.

**Outside lazysite,** the same binary runs under a systemd user unit, `oomd@<name>.service`, shipped as a template. Two instances of the template are two daemons. `oomd status [--name]` lists the running daemons of the user by their sockets.

This needs a lazysite filing, L7 (the supervised-service declaration and the fallback), when oomd is specified in 0.31.

# Order

1. **0.29 (no daemon):**
   - the quick wins: lazy registry (O-5 and Q1), a remembered uid (Q2), cached version and `fields_get` (Q3), and a guide note on keeping one client (Q4);
   - the lab's defects: O-2 (many2one label type), O-3 (stale check normalisation), O-4 (an invariant judges only its own pack's writes);
   - `core.get`, `core.set`, `core.make`;
   - the credential operation (O-6): password change and two-factor, applied at once, storing and echoing nothing, audited by name and outcome only.
2. **0.30:** `pack_dirs`, `pack.yaml`, the lint and `odoo-oom-packs`. The lab's pack moves in as `crm-page`.
3. **0.31:** oomd, measured against the lab's timing scripts before and after.
