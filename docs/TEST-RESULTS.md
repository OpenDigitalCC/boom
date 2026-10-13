# Test results

One section per run (TEST-PLAN).

## 2026-10-13 — Odoo 19.0, local odoo-cluster (demo.localhost, writes allowed)

Target: the odoo-cluster dev instance on this host, Odoo 19.0 (OCB
19.0 at 2026-09-23, doodba image), behind Caddy with an internal CA
(`ssl_ca_file`), JSON-RPC, `admin` by password in the key file,
`allow_writes = 1`. Config: `tmp/live-local19.conf`. OOM 0.02 at the
commit that follows this entry.

- S1 read path (t/99): PASS after making the test schema-aware:
  `res.partner.date` does not exist on 19 (V-new).
- S2 write path (t/98): PASS after two findings: `copy` returns a
  list of ids on 19 (library now returns one id for one id on every
  series); writing plain text to the html field `comment` reads back
  as `<p>updated</p>` (the test now writes the char field `ref` and
  only checks the html text survives).
- `/jsonrpc` is still served on 19; `common.version` reports 19.0.
- Not covered here: the crm profile and packs (the CRM module is not
  installed on the demo database); series 16 remains the reference clone,
  read-only.

## 2026-10-13 — Odoo 19.0, session transport (0.03)

Same target and config. t/97-integration-session.t: 17/17 - wrong
password is a credential fault; authenticate returns identity and a
session id; a resumed session answers the same uid and identity;
version_info, res.users.read of self, search_read and fields_get over
call_kw; a create is attributed to the session user (create_uid);
destroy, after which the carried id is refused as a session fault.
- Probe, API key as the session password on 19: refused (credential).
  The minted key (scope rpc, no expiry) was refused at common.authenticate
  too, so what 19 expects of an API key over RPC is still open; the
  password path works on both routes. Recorded in MAPPER-SPEC section 9.

## 2026-10-13 — crm.activity actions (0.04), offline only

Verified against the fake Odoo (t/14): brief appended once to the lead
body as a supporting change; edit by summary with before-image and
read-back; done through action_feedback (reported not_verified because
the activity is gone); cancel by summary; holds for no or several
matches; unknown edit fields refused by name. Live on 16 pending: the
CRM module is not on the local 19 demo and the live CRM is the
crm-ops's production instance.

## 2026-10-13 — Odoo 19.0, headless-ERP use cases (t/95-usecases.t)

Modules installed on the demo through the cluster's instance tool: crm,
sale_management, account, hr_expense, contacts, portal (hr, product,
sale, payment came along). `usecases = 1` in the live config. All data
created by the test through the mapper: 7/7 subtests, 44 checks.

- Seed: generic chart of accounts loaded on the fresh company; two
  products (consumable, service); a customer company.
- CRM: lead from an event with contact details, a PNG business card as
  ir.attachment (image, counted by Odoo), an internal note on the
  chatter, record accessors.
- E-commerce: draft order as the basket, lines added with the x2many
  command grammar, action_confirm, invoice through the sale advance
  payment wizard, posted, payment registered: invoice paid. Payment
  providers (online checkout) are a separate consideration: the
  headless flow records what an external PSP confirmed.
- Expenses: employee for the user, expense with a receipt PNG, submit.
  Series finding: 19 has no expense sheet; `action_submit` on the
  expense, approval in `approval_state` (auto-approved for an
  approver).
- Portal: a portal user created with a password, signs in over the
  session transport, reads their contact; a direct RPC write on it is
  refused (access), the app checks `partner_id` in the session identity
  and applies the change through the service connection; the person
  reads it back; crm.lead is refused to them; portal rules decide what
  else they see; sign out.

## 2026-10-13 — Odoo 16.0, local odoo-cluster stack odoo16 (demo16, writes allowed)

A 16 stack added to the local cluster (`build/odoo16`, OCB 16.0 at
2026-10-13), instance demo16.localhost aliased to the host name,
modules installed through the cluster's instance tool. Config
`tmp/live-local16.conf`.

- t/99 read path, t/98 write path, t/97 session transport: all PASS
  unchanged (the series-aware checks took the 16 branches).
- t/95 use cases: 7/7, 47 checks. Differences from 19, all recorded in
  MAPPER-SPEC section 9: the generic chart is a module on 16 (installed
  over RPC by the seed, which loads the chart); expenses travel in a
  report (`hr.expense.sheet`, `action_submit_sheet`); the portal user
  is refused a direct write on their contact on 16 exactly as on 19.
- Finding: after an external `odoo -i`, the serving slot did not know
  the new models until restarted; the instance tool's module-install
  now restarts the owning slot.
- Probe, corrected: API keys minted AS THE USER authenticate over RPC
  on 16 and 19; `/web/session/authenticate` refuses a key on both. The
  earlier "refused over RPC" was a key minted as the superuser.

## 2026-10-13 — core.configure (0.05), live on 16 and 19 through oom-ops

`docs/examples/configure.yaml` planned and applied with the CLI against
both local instances (`tmp/ops-local16.conf`, `tmp/ops-local19.conf`).

- 19: plan 5 changes (module base_geolocalize, 2 parameters, company,
  user) + 5 unchanged; apply done 5, verified 5; second plan: 10
  unchanged.
- 16: first apply refused the currency change because journal items
  existed (Odoo validation) and stopped; the pre-check was added
  (`currency-locked` hold with the reason); re-plan: company, language
  en_GB, user, currency held; apply done 3, held 1; second plan: 10
  unchanged + the held currency.
- Offline: t/16-core-configure.t, 30 checks against the fake Odoo.

## 2026-10-13 — core.import (0.06), live on 16 and 19

t/96-core-import-live.t (gated: an ops config with `allow_writes = 1`
plus `ODOO_OOM_LIVE_IMPORT=1`), 31 checks on each series, in-process
records first (the middleware case), then the CLI from a CSV.

- res.partner keyed by `ref`: four records in - two created (country
  by code, case-insensitive; a tag created as a support row then
  linked; boolean; html paragraphs), one held by the caller with its
  reason, one held `unresolved` (country `ZZ`). Apply: every done
  change read back. Re-run: 2 unchanged + the two holds. Overwrite:
  one update with the live name as before-image.
- product.template keyed by `default_code`: two created (price,
  category by name, `type: consu`, `sale_ok`); re-run unchanged. Then
  product.product by the same key: two updates writing the barcode,
  which lives on the variant.
- `oom-ops run core.import --set rows=partners.csv`: one create, one
  unchanged; `oom-ops apply`: done 1.
- Finding (MAPPER-SPEC §9): the root product category is `All` on 16
  and `Goods` on 19 - a category named in a mapping must be the
  series' own.
- Finding: related fields with an inverse (`product.product.name`,
  `type`) report `store: false, readonly: false` and are writable;
  the refusal is for read-only non-stored fields only.
- Offline: t/17-core-import.t, 54 checks against the fake Odoo.

## 2026-10-13 — stock pack (stock.inspect, stock.net), live on 16 and 19

stock and product_expiry installed on both local instances for this.
t/94-stock-live.t seeds its own anomalies under a fresh stamp (quants
created directly with their quantity - an administrator may, as the
live site's "location unknown" sweep did; an inventory adjustment is
a move and Odoo refuses a package in two places through a move),
then runs inspect, net, re-plan, reverse and redo: 24/24 on each.

- Profiles: 16 validates (12 models, 88 fields); 19 needs its own file
  (`stock.quant.package` is `stock.package`, `stock.move.name` is
  gone): 11 models, 85 fields.
- inspect classified the seed identically on both: mirror, partial,
  neg-only and other packages; negatives matched same-package,
  same-package, same-place, none; 8 units stranded in output.
- net: the mirror pallet moved whole (package kept) and the loose
  units netted into their package without leaving the location; lot
  totals over internal locations unchanged; re-plan found nothing;
  the `unknown` kind held the partial pallet `split-package`.
- Finding: reversing the mirror netting (a transfer putting the
  package back in two places) is refused by Odoo 16's package rule
  and accepted by 19. A repair's undo is not always a transfer; the
  test reverses the same-place netting instead.
- Finding: a one-step warehouse archives its internal picking type;
  a picking of an archived type is still a valid transfer (the
  transfer helper searches archived included).
- Finding: valuation reads `manual_periodic` on 16 and `periodic` on
  19 (`product.category.property_valuation`).
- Finding: the 19 demo's administrator has no email address
  (`core.check` probe `acting_user_email` 0); a validation that posts
  a message would fail there (SA1). The netted transfers posted none
  because their quantities matched demand.
- Offline: t/18 (30 checks), t/19 (28 checks) on the stock fixture.

## 2026-10-13 — behaviour layer and batch apply

- `core.check --set pack=crm` on 16: crm.lead behaviour known (5
  effects); probes `acting_user_email` 1, modules readable once the
  check's scope named `ir.module.module`.
- `stock.net` plans on both series carry the picking's validation
  effects on every transfer, one requiring the acting user's email.
- Batch apply on 19: a six-record `core.import` applied with
  `--batch 10` made one `create`, one `read` and one `search_read` for
  the unique-key check (the audit file counts them); six journal lines
  in plan order, done 6, verified 6.
- Offline: t/20 (30 checks); t/17 batch cases (9 checks).

## 2026-10-13 — series 17 and 18 join the live record

Images `odoo17:2026-10-13-288f5fe` and `odoo18:2026-10-13-c6ab03a`
(pins of 2026-10-13: OCB, server-tools, web, helpdesk) built from
`hosting/build/odoo17` and `odoo18`, derived from the 16 project; the
server-wide module list stays `base,web,dbfilter_from_header` (the
`rpc` module exists from 19 only - the first build with it answered
500 on both). Instances `demo17.localhost` and `demo18.localhost` on
the local cluster with crm, sale_management, account, hr_expense,
contacts, portal, stock, sale_stock, product_expiry, stock_account;
reached through the one spare resolvable local name (`ai-dev.local`),
moved from the 17 instance to the 18 one between the runs.

- 17: crm profile 16 validates (8 models, 43 fields; the loader warns
  it is the 16 file); stock profile 17 validates (11 models, 86
  fields). t/99 33, t/98 12, t/97 17, t/95 7, t/96 31, t/94 31 - all
  pass. No series branch of the use cases fired differently from 19
  except the expense sheet (present on 17, as on 16).
- 18: crm profile 16 validates; stock profile 17 validates. First run:
  t/99 and t/98 died on the harness's default context `lang =>
  'en_GB'` - Odoo 18 refuses every call whose context names a
  language that is not installed ("Invalid language code"); 16 accepts
  any code silently, 19 refuses too (probed with `fr_FR` and `xx_XX`
  on each). The harness now sends a lang only when the config names
  one. Then t/99 33, t/98 12, t/97 17, t/95 7, t/96 31, t/94 31 - all
  pass. The expense sheet is present on 18, as on 16 and 17.
- 20: `hosting/build/odoo20` derived (`rpc` server-wide; no
  `dbfilter_from_header` on server-tools 20.0 and no `helpdesk_mgmt` on
  helpdesk 20.0 yet, so both are left out); the build waits for disk on
  this host (four series images of ~4.8 GB each are already present).

## 2026-10-13 — migration leftovers (0.08): dbi reader, transforms, holds, ldap, skeleton

Offline: the suite is 31 files (7 gated, skipped), 1,009 checks, green. New: t/22
(58 checks: the six transforms, `require`, the dbi reader on DBD::SQLite
and on a fake handle), t/23 (28: the skeleton), additions to t/16
(64 checks now: `update_list`, parameter unset, ldap) and t/17 (a
`require` hold arriving as `held-rule`).

Live: t/24-migration-leftovers-live.t (gated like t/96: an ops config
with `allow_writes = 1` plus `ODOO_OOM_LIVE_IMPORT=1`; `auth_ldap`
installed with `odoo-instance.sh module-install <domain> auth_ldap`),
39 checks on each of 16, 18 and 19, all passing; 17 not probed. t/96
re-run on 16 and 19 after the Source change: 31/31 each.

- skeleton: `res.partner` on each series lists the relations with
  their comodel and lookup, the selection values and no magic
  columns; with `pack=crm` the logical names; `oom-ops mapping-skeleton`
  prints it.
- core.configure: `auth_ldap` already installed is `unchanged`; a
  missing addon name drives one `update_list` and is then held
  `unknown-module`; a parameter created, then `~` plans `param-unset`
  (applied, gone in Odoo), an absent one `unchanged`.
- ldap: a server planned `ldap-create`, applied and read back (port
  389, filter, template user resolved by login, `create_user` on, the
  stored password equal to the file); the password is not in the plan;
  a second run `unchanged`; a changed port plans `ldap-write`; an absent
  template login is held `unknown-template`. The host is a `.invalid`
  name: Odoo stores the record without contacting it.
- dbi into core.import: a SQLite file of three customers read through a
  `dsn` credential file; one created (title-cased name, lower-cased
  email, `+447700900123` phone, stripped HTML, country by code), one held
  `rule:vat invalid:vat`, one held `rule:email email failed`; a re-run
  is `unchanged` for the one that landed and the same two holds.

Findings: the server model is `res.company.ldap` on all three series
(MAPPER-SPEC section 9), not the `ldap.server` the old tool's notes
name, and it has no name field. The GB VAT rule is the old
`validate_vat` one (check digits equal 97 minus the weighted sum mod
97). HMRC documents a second variant (remainder 55) that this rule does
not accept; that was not probed here, against Odoo or otherwise.
