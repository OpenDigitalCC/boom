---
title: "perf-1: a cold OOM process made fast (lazy registry, remembered uid, cached version and fields)"
subtitle: "The owner's ruling of 2026-10-17 on the lab filing 2026-10-17-making-oom-fast-enough-for-a-web-page.md: the quick wins first, with no daemon (docs/reviews/packs-and-oomd-design-2026-10-17.md)"
brand: plain
---

# Where this comes from

The lab measured one cold page read through OOM 0.27 at about 970 ms with an API key, against Odoo's own 55 to 85 ms. The cold costs were:
- loading OOM, about 120 ms;
- `Odoo::Ops::Registry->new`, which loads every operation module, about 240 ms;
- the version probe, about 100 ms;
- `authenticate` with a key, about 620 ms;
- TLS, about 50 ms;
- `fields_get`, about 50 ms.

The measuring scripts are in `/srv/projects/odoo/oom/lazysite-oom-dev/bin/` (`timing-warm.pl`, `timing-auth.pl`). Read the filing, `docs/PURPOSE.md` and `docs/specs/README.md` first.

# What to build

| Ref | Change |
|---|---|
| Q1 | **Lazy registry.** An index of operation name to module and namespace: written at install (a build step that writes `lib/Odoo/Ops/registry-index.json`, shipped in the deb), and rebuilt into a 0600 cache file under the user's cache directory when a namespace not in the shipped index is configured. `class_for($name)` and `run` load only that module. `list`, `describe` and `matrix` still load everything, since they need it. A name missing from the index falls back to a full scan, and that is said once on stderr. |
| Q2 | **A remembered uid.** The uid is kept per (url, db, login, a fingerprint of the key: a SHA-256 of the key, never the key) in a 0600 file under the user's cache directory. A new client uses it and skips `authenticate`. The first call that Odoo refuses for credentials or access with a remembered uid authenticates once, rewrites the file and retries that call once. A wrong key is still refused, in Odoo's words. Only RPC key transports do this; the session transport already carries its own identity. |
| Q3 | **Cached version and `fields_get`.** The server version and series are cached per url for a short life (default 300 s, config `cache_ttl_version`). `fields_get` is cached per (url, db, model, login) in the same cache directory (0600), checked against the model's `ir.model.fields` `write_date` maximum once per process (one cheap read). A module install or upgrade changes it, so the cache refills. |
| Q4 | **The guide says** a long-running caller keeps one client (keep-alive, one sign-in) rather than one per call: one sentence in `docs/AGENT-GUIDE.md` (cap 990) and a paragraph in `docs/OPS.md`. |

- **Config.** `cache_dir` (default `$XDG_CACHE_HOME/oom` or `~/.cache/oom`); `cache = 0` turns Q2 and Q3 off for a config. `doctor` reports the cache directory, its mode and what it holds, by name only.
- **Security.** The cache never holds a key, a password, a session id or a field value. Q3 holds field definitions only, which are the same for every login of that model in practice but are keyed by login all the same (the caching paper's rights rule).

# Measure

Re-run the lab's `timing-warm.pl` and `timing-auth.pl` (copy them into `scripts/` as `perf-cold.pl` if they need adapting; no network beyond the test instance) on demo16. Record before and after in `docs/TEST-RESULTS.md`:
- a cold read with an API key;
- a cold read with a session;
- a warm read.

The target is a cold API-key read of about 200 ms on a quiet host. Do not use `lzs16`: it belongs to the lab.

# Tests

- **Offline:**
  - the index, and its fallback;
  - the remembered-uid flow (hit; refused then re-authenticated once; wrong key still refused);
  - the cache files' modes and contents (no secrets);
  - `cache = 0`;
  - the `fields_get` refill when the write date moves.
- **Live:** the usual files on 16, 18 and 19, and hr18, all still green. One new live check per series shows the remembered uid in use and the refill after a module upgrade, if an upgrade can be triggered cheaply. Otherwise, after a touch of a field's write date, which the offline test covers.

# Documentation

- `docs/OPS.md`: "Speed: what a cold process pays", the cache directory, `cache = 0`.
- `debian/changelog`: bullets under the open 0.29 entry.
- State the behaviour as it stands.
