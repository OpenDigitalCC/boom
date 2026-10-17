---
title: "oomd-2: what lazysite asked before building against oomd (four questions), and O-8"
subtitle: "From inbox/2026-10-18-lazysite-on-oomd-four-questions.md (the lazysite developer) and O-8 of inbox/2026-10-17-oom-lab-expense-app-findings.md; for 0.31, before it is released"
brand: plain
---

Read first: the two filings, `docs/PURPOSE.md`, `docs/specs/README.md`, `docs/specs/oomd-1.md`, `bin/oomd`, `lib/Odoo/Ops/Daemon.pm`, `lib/Odoo/Ops/Client/Daemon.pm`.

# Q1: an explicit socket everywhere

lazysite gives each site `socket =` under the site's own directory and a daemon name unique to the site (its domain). Several sites may share one Unix user (`www-data`).

Make an explicit socket a first-class citizen:
- **`oomd --check`** takes `--socket PATH` as well as `--name`.
- **`oomd status`** lists daemons started with an explicit socket. Each running daemon writes a small 0600 record (name, pid, socket) into the user's runtime directory (`$XDG_RUNTIME_DIR/oomd/`, or the 0700 `/tmp/oomd-<uid>/`) and removes it on exit. `status` reads those records, removes a record whose pid is gone, and asks each daemon's health.
- **`Odoo::Ops::Client::Daemon->new( socket => $path )`** is tested with a socket outside the default directory.

**The boundary.** Write it in `docs/OPS.md` as a fact. A socket is guarded by its file mode and its directory: anyone running as the same Unix user can open it, and can equally read the key files the daemon reads. So a peer check or a per-socket token adds nothing between sites that share a user. Sites that must be kept apart run as different users (lazysite's pooled sites).

oomd also checks the connecting peer's uid (`SO_PEERCRED`, through `Socket`'s `unpack_sockaddr`-style call or `getsockopt`, core Perl only) and refuses a peer whose uid differs from its own. This defends against a mode mistake, not against the same user. If core Perl cannot read `SO_PEERCRED` portably, write that and skip it.

# Q2: a light client

`Odoo::Ops::Client::Daemon` loads only what talking to the socket needs: JSON, `IO::Socket::UNIX`, `Odoo::Error`. It must not load `Odoo::Ops::Service`, `Odoo::Ops::Daemon`'s server side, or the registry and the rest of OOM.
- Split the socket-path rules and the health request into a small module (for example `Odoo::Ops::Daemon::Path`), which both sides use.
- The in-process tree is `require`d only when a call falls back.
- Prove it with a test that loads the client and checks `%INC` holds no `Odoo::Ops::Service`, `Odoo::Ops::Registry`, `Odoo::Client` or `Odoo::Ops::Context`.
- Measure the client's load time before and after, and record both in `docs/TEST-RESULTS.md`.

# Q3: no fallback

`fallback => 0` exists (the default without `config`). Document it as the way to refuse rather than fall back. A call with the socket absent or unhealthy then dies with `transport`, category `daemon-down`, naming the daemon and its socket, with a `fix:` line. Test it.

# Q4: the installed version, cheaply

- **A module that loads nothing else:** `Odoo::Ops::Version`, containing only `our $VERSION = '0.31';`, which `release.sh` keeps in step with the other modules' versions.
- **A file:** `/usr/share/odoo-oom/VERSION`, holding one line with the version, installed by `libodoo-oom-perl`.

`docs/OPS.md` names both, and the health verb's `version` is the same string.

# O-8: `unique_by` checked when the change is added

`Odoo::Ops::Plan->add` refuses a `unique_by` that is not a string or a hash. Today a list passes and fails at apply inside Odoo (`unhashable type: 'list'`). The refusal is `usage`, naming the change's key and the forms allowed. Test it.

# Tests and documentation

- **Offline:** each item above.
- **Live:** the oomd live file on 16 with an explicit socket.
- **Docs:** `docs/OPS.md` for Q1 to Q4; `docs/AGENT-GUIDE.md` no new line; `debian/changelog` bullets under the open 0.31 entry.
- **Registry index:** rebuild it if modules were added.
- State the behaviour as it stands.
