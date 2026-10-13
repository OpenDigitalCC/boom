# Plan: libodoo-oom-perl as the one way Perl apps reach Odoo

Written 2026-10-13 from the tree at `f140f00` (branch
`feat/ops-framework`, 23 commits ahead of `main`, 605 tests green, 41
modules) and the nine filings in `inbox/`. Outcome: a deb that
lazysite and other internal Perl apps install and build against,
carrying the mapper and the operations layer, with a stable, versioned
surface.

## 0.02 — the deb lazysite was told to assume (first)

1. Merge `feat/ops-framework` into `main`; the deb is built from main.
2. Version 0.02 everywhere lazysite reads it: `debian/changelog`,
   `$Odoo::Client::VERSION`, `$Odoo::Ops::VERSION`.
3. `debian/control`: add `libtemplate-perl` and `libtext-csv-xs-perl`
   to Depends and Build-Depends (Source.pm, Comms/Render.pm load them;
   the Registry requires every pack module, so they are not optional).
4. Prove the package on a clean host, which this one cannot: install
   the deb in a throwaway Debian trixie container, load all 41
   modules, run `oom-ops --help` and a Registry scan. That is the test
   the 2026-10-12 filing could not run.
5. Contract items small enough to ride in 0.02 (each with tests and a
   changelog line naming the version that first carries it):
   - `portable_type` on `Profile->descriptor(s)` (inbox Option A: one
     table in OOM, profile per-field override; absent when no
     portable reading); key name `portable_type`, `values`, `digits`,
     `places` as the filing lists.
   - Report shape for display reads: `rows` + `fields` (descriptors
     keyed by row key), starting with `crm.inspect`/`crm.export`.
   - Result honesty: `not_verified` beside `verified`; `call`-action
     read-back for `crm.activity` so `verified == done` when it landed.
6. Publish to `/srv/projects/packages/`; record the stable surface in
   `debian/changelog` discipline (constructor args, config keys,
   registry discovery, plan seal, runner refusals, error kinds, audit
   fields: any change is named in the changelog).

## 0.03 — the session transport (the per-user path lazysite waits on)

`Odoo::Transport::Session`: `/web/session/authenticate` once (db +
login + password; whether 16 accepts an API key there is probe V-new,
answered live, recorded in MAPPER-SPEC §9), opaque session value the
caller carries, calls through `/web/dataset/call_kw` presented as the
same `call('object','execute_kw', …)` surface so Guard, scopes,
plan/apply, journal and audit run unchanged; `/web/session/destroy`
on logout; expiry → `Odoo::Error` category `session`, refused login →
`credential`, neither retried; identity at acquisition (uid, login,
name, groups, company, allowed companies, lang, tz) via
`res.users.read` in the Guard's base scope; `Credential->resolve`
honours `session` from a run-time value, never from disk. Live
validation on a disposable Odoo (see Test Odoo below); no 2FA.

## 0.04 — CRM pack from live findings

`crm.activity` edit path (note, summary, due, assignee; done with
feedback; cancel) under plan/apply with before-images; default shape
one-line `note` + optional `brief` appended to the lead's Internal
Notes in the same plan (owner's rule of 2026-10-02).

## Later milestones

- **Stock pack** (`inbox/2026-10-13-a-stock-ops-pack…`): its own
  plan; order as filed (stock.inspect first, profile + FakeOdoo stock,
  net/relocate, dispatch, link-stranded). Lives on live Odoo 16.
- **Model behaviour layer** ("partner objects",
  `inbox/2026-10-02-model-behaviour…`, `…stock-model-behaviour…`):
  decide the seam after 0.02 — behaviour notes per logical model in
  the profile plus overlay classes, so each live lesson lands once.
- `/json/2` transport: gated on probe V5 as before.
- **`core.import`** (`docs/MIGRATION-TOOLS.md`): one keyed load
  operation over any model, a `dbi` Source reader, a few transforms
  and an `ldap` configure section, so the next migration runs as
  plans and journals and the old `odoo-manager`/`etl` tools retire.

## Test Odoo

The odoo-cluster on this host is a disposable Odoo: `demo.localhost`
on Odoo 19 today (write-capable, `allow_writes = 1` is safe there),
and an Odoo 16 stack once `build/odoo16` exists. TEST-PLAN P1–P5 can
start on it; the reference clone stays the read-only series-16 reference.

## Status 2026-10-13

0.02, 0.03, 0.04 and 0.05 shipped (`debian/changelog`); the use-case
suite and `core.configure` run live on 16 and 19 in the local
cluster. Every filing received up to 2026-10-13 is answered in place
and archived under `inbox/archive/2026-10-13-answered/`; the open
milestones they asked for (stock pack, model-behaviour layer) are the
"Later milestones" above, and SM747's brief is the reference for the
mapper seam, read from the archive.

## Filing hygiene

Each filing is answered in place (an "Answered" section naming the
version or the decision) and moved to `inbox/archive/` when done;
MAPPER-SPEC.md grows with every verified behaviour, and lazysite's
lint compares it.
