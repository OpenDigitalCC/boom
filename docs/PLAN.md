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
6. Publish to `dist/` under the project (every deb and its build
   artefacts live there, git-ignored); record the stable surface in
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

## 0.08 — the filed items, built from docs/specs/

Five specifications (`docs/specs/`), each built by an implementing
agent on its own branch and merged on 2026-10-13: `stock.dispatch`
and `stock.link-stranded` (live on 16, 18, 19); the behaviour layer's
second half (files for every series, invariants around apply, routes
consulted, res.partner learned); the migration leftovers (dbi reader,
transforms, `require:` holds, `ldap` section, parameter unset,
`mapping-skeleton`); the series probes (json2 transport on 19,
properties, read_group, the 17+ sender, crm profiles 18/19); a
Source for lazysite data tables. Every live suite passes on 16 and
19 together after the merges; 18 per piece; 17 unreachable.

## 0.09 — the core functions the workflow needs

Four specifications, built the same way on 2026-10-13: the run
registry and approval (`Odoo::Ops::Runs`, `oom-ops runs/show/approve`,
apply refuses an unapproved, expired or approval-stale plan); revert
for custom changes (`undo_custom`) with `resume`, `--continue-on-error`
that tells a refused row from a dead connection, `--stop-after`,
`--only`; `core.user`, `core.attach`, `core.fetch` (users and portal
users through Odoo's own flows, API keys minted as the user, files
in and out with checksums); `oom-ops doctor`. The vocabulary each
exposes settles in use; what they give the user interface is the
run as a record and every write behind approval.

## 0.10 — accounts

`oom-accounts` (provision, probe, rotate, handover, list over one
accounts file; secrets to 0600 files, every stage a `core.user` plan
through the approval gate), two-factor through Odoo's own wizard with
the TOTP code computed in Perl, `core.whoami`/`session_groups`, and
`is_no_session` (category `second_factor`) - lazysite's two asks of
2026-10-13. Live on 16, 18, 19.

## 0.11 - roles

`core.access` (an app's groups, model access and record rules from a
role file it ships) and `oom-accounts` stage 0, `upgrade`, probe against the
role's table, handover and list of roles (docs/specs/roles.md). Live on
16, 18, 19.

## 0.12 - mailing

A mailing pack over Odoo's own mass mailing (docs/specs/mailing.md):
lists and contacts (`mailing.lists`, `mailing.contacts`,
`mailing.subscribe`, `mailing.blacklist`), the mailshot
(`mailing.create`, `mailing.test`, `mailing.send`, `mailing.process`,
`mailing.cancel`) and the progress read (`mailing.status`), first on
16 against the cluster's mail catcher. The owner's try-out: an agent
orchestrating these through `oom-ops` alone, to find what OOM and a
later MCP consumer need. Built on 16 (`profiles/mailing/16.yaml`, ten
operations, `t/42-mailing.t`, live `t/85-mailing-live.t`, run-book
`docs/use-cases/mailshot.md`); 17 to 19 are refused by name until probed.

## Later milestones

- **Stock pack** (`inbox/archive/…/2026-10-13-a-stock-ops-pack…`):
  DONE in 0.07 for the first two steps - the stock profile (16, 17+,
  19) with a FakeOdoo stock fixture, `stock.inspect`, `stock.net`
  (with reverse) and the shared transfer helper, live on 16 and 19.
  Still to come in the filed order: `stock.relocate` (the transfer
  helper makes it small), `stock.dispatch` (the queue's buckets and
  the owner's rulings as parameters; needs the dispatch project's
  source and a seeded sale/pick/delivery chain), `stock.link-stranded`.
- **Model behaviour layer**: DONE in 0.07 as `Odoo::Ops::Behaviour`
  and `behaviours/<model>/<series>.yaml` (crm.lead, mail.activity,
  stock.move.line 16; stock.picking 16 and 19), plan annotation and
  `core.check` probes. Next: invariant checks before and after apply
  (start with probability-manual), routes consulted by the crm
  operations instead of hard-coded, a second model taken through the
  learning sequence (res.partner or sale.order).
- **Batch apply**: DONE in 0.07 (`apply --batch N`).
- **Series 17 and 18**: images built from `hosting/build/odoo17` and
  `odoo18` (pins of 2026-10-13); the full live suite to run on each
  (t/94-t/99). **Series 20**: the build project exists
  (`hosting/build/odoo20`; `rpc` server-wide, no `dbfilter_from_header`
  or `helpdesk_mgmt` on 20.0 yet) and waits for disk on this host.
- `/json/2` transport: gated on probe V5 as before.
- **Migration leftovers** (`docs/MIGRATION-TOOLS.md`): `core.import`
  shipped in 0.06 with the middleware case first (`records`
  in-process); still open and small: a `dbi` Source reader, a few
  transforms, an `ldap` configure section, `mapping-skeleton`.

## Test Odoo

The odoo-cluster on this host is a disposable Odoo: `demo.localhost`
on Odoo 19 today (write-capable, `allow_writes = 1` is safe there),
and an Odoo 16 stack once `build/odoo16` exists. TEST-PLAN P1–P5 can
start on it; the reference clone stays the read-only series-16 reference.

## Status 2026-10-13

0.02 to 0.06 shipped (`debian/changelog`); the use-case suite,
`core.configure` and `core.import` run live on 16 and 19 in the local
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
