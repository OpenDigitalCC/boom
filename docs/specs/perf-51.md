---
title: "perf-51: a fresh process loads only what its call needs, and the Odoo side is measured"
subtitle: "From perf-50's findings (docs/TEST-RESULTS.md, 2026-12-01): module loading, the registry's extra namespaces, the person of a key credential, and where Odoo's own time goes"
brand: plain
---

Read first: `docs/specs/README.md`; `docs/PURPOSE.md`; `docs/specs/perf-1.md`, `perf-2.md`, `perf-50.md`; the perf-50 entry of `docs/TEST-RESULTS.md` (2026-12-01: the measures and proposals this spec builds on); `scripts/bench-inprocess.pl`; `lib/Odoo/Ops/Registry.pm`, `scripts/build-registry-index.pl`; `lib/Odoo/Ops/Core/Read.pm`, `OneRecord.pm`, `Core/Import.pm`, `Source.pm`, `Zone.pm`; `lib/Odoo/Ops/Context.pm`, `Profile.pm`; `lib/Odoo/Ops/Acting.pm`.

# Why

The owner, 01/12/2026: performance is a priority for boom and Odoo. After perf-50, a fresh process's public read makes one request to Odoo. The process itself is now the cost. A warm `core.read` as the connection key spends:
- about 400 ms on the first `require` of the operation, 250 ms of it `DateTime`, which a read never uses;
- 160–200 ms loading the service, context, client and profile;
- 46–190 ms building the registry;
- then the request itself.

An embedding program that starts a process per call (lazysite's in-process path) pays all of it every time. This spec removes what a call does not need, and measures the Odoo side so the next step is chosen on facts.

**Target:** a fresh process's public `core.read` (one `search_read`) with a warm cache directory spends under 250 ms in boom, excluding the request. Measure it with `scripts/bench-inprocess.pl` on lab18 before and after, and record both.

# Q-1: a read loads no import, source or date machinery

- `Odoo::Ops::Core::Read` loads `OneRecord`, which loads `Core::Import`, `Source` and `Zone`; `Zone` loads `DateTime`.
- Find what a read actually uses of these, and change the code so that `require Odoo::Ops::Core::Read` loads none of `Core::Import`, `Source`, `Zone` or `DateTime`. Load them where an import or a date conversion first needs them, or move the shared helpers into a small module of their own.
- Do the same survey for the other core reads that pages call most: `core.group`, `core.check`, `core.me` if present, and `core.report`'s read side. Report each operation's load set before and after. Change only what is clear.
- Behaviour is unchanged. The suite proves it.
- **Guard test.** A new test (`t/1NN-load-set.t`) requires each of those operations in a fresh perl (a subprocess per operation) and fails if `%INC` holds `DateTime`, `YAML::PP` (see Q-2) or `Odoo::Ops::Core::Import`. This stops a later change from bringing them back silently.

# Q-2: the context does not load YAML until a profile is used

`Profile` (`YAML::PP`, about 75 ms) is loaded when the context is built. Load it when a profile is first asked for. Keep the same errors at the same moment for a call that uses a profile. The guard test of Q-1 covers it for a read that uses none.

# Q-3: an extra namespace costs nothing on a cold or read-only cache

Today an extra namespace (an embedding program's `odoo_packs`) is scanned when the cache directory is absent, empty or unwritable, and the scan compiles every module: about 130 ms for 21 modules, on every call.

1. **A program-shipped index.** `scripts/build-registry-index.pl` writes an index for a named namespace and library directory into a file the program ships beside its modules: `<lib>/<Namespace path>/registry-index.json`, the same shape as the package's own. The registry reads that file before scanning, checked against the same signature (module names, sizes and times) so a stale index is never used. It is documented for embedding programs in `docs/OPS.md`, with the BOOM Lab's `apps/*/lib` as the example. Do not write into `/srv/projects/odoo/boomlab`; the lab adopts it itself.
2. **A scan without compiling.** Where a module declares its operation name as a literal (`sub op_name { 'x.y' }` or the repository's current form; check which forms exist), `scan_namespace` reads it from the source text and does not compile the module. A module that does not declare it that way is compiled as today. The tests cover both forms, and a module whose text deceives the reader (a name in a comment or heredoc) must not be mis-indexed: prefer to compile when unsure.

# Q-4: the person of a key credential is read once

For a key credential, `Acting::person` reads `res.users` (`login`, `name`, `partner_id`) once per process; a session carries these. Keep them beside the commercial partner in perf-50's `person-<digest>.json`:
- keyed by url, db, uid and a digest of the key, never the key itself;
- for `cache_ttl_version` seconds;
- not kept when the read is refused;
- forgotten when the key's uid changes.

Offline test: the second process asks nothing.

# Q-5: where Odoo's own time goes (measure and report; build nothing in Odoo)

On lab18, with the connection key and with a session, for the same four-row `search_read`:

1. **Split a key call's time.** Separate Odoo's credential check from the read itself. Read the 18.0 source:
   - `res.users.apikeys` `_check_credentials`;
   - the key's hashing scheme and rounds;
   - how `/json/2` and `/jsonrpc` reach it.

   Time each, for example with Odoo's own log at debug level for one worker, or a timed `odoo shell` call of the check alone. Record the facts as `docs/MAPPER-SPEC.md` section 9 rows. Explain the spread perf-50 saw (70–900 ms for the same rows): key check, worker queue, cold cache or pool restart. Measure, don't guess: run a series at a quiet moment and a series under the lab's normal load.
2. **The same for a session read**, as the comparison.
3. **The pool.** Record the lab18 pool's worker count, `limit_time_*`, `db_maxconn` and the pgbouncer mode, from the cluster's configuration files only, read-only. Note what each implies for a page that makes several calls at once.
4. **Write it up** in `docs/TEST-RESULTS.md`, with a list of Odoo-side and cluster-side changes in order of expected gain. For each, name who owns it: boom, lazysite, or the cluster in `/srv/projects/odoo/hosting/odoo-cluster`. Also say whether a known fault is part of the same picture: payslip PDFs rendered at once can deadlock a pool, because wkhtmltopdf fetches its assets back from the same busy workers (`report.url` is `http://localhost:8069`). Change nothing in the cluster or in Odoo.

# Tests and proof

- Offline: Q-1's guard test; Q-2 (a profile still loads and errors as before when used); Q-3 (a shipped index used when it agrees, ignored when stale, the literal reader and its fallback); Q-4 (kept, keyed by a key digest, not kept on refusal).
- The full offline suite passes with each JSON encoder (`ODOO_OOM_JSON=pp` for the second run).
- The bench on lab18, before (`--lib` of the merge commit) and after, for the public read, the session read and a read through an extra namespace with a cold cache. Record the stage medians and the target's outcome.

# Documentation

- `docs/OPS.md`: the extra-namespace index for embedding programs, and any setting added.
- The POD of each module touched.
- `docs/MAPPER-SPEC.md` section 9: Q-5's series facts.
- `docs/TEST-RESULTS.md`: the measures and Q-5's report.
- `debian/changelog`: a new 0.51 UNRELEASED entry.

# Out of scope

- oomd (already resident).
- lazysite's own costs.
- Any change to Odoo, the cluster or the BOOM Lab.
- Anything that writes to Odoo beyond what a test already makes on lab18.
