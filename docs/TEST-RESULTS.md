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

Live: t/89-migration-leftovers-live.t (gated like t/96: an ops config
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
## 2026-10-13 — series probes V3, V5, V14, V15 and the crm checks (16, 18, 19; 17 not probed)

Local cluster, writes allowed, configs `tmp/live-local{16,18,19}.conf`
and `ops-local{16,18,19}.conf`. Seeded under fresh stamps (two tagged
leads with `.invalid` addresses per series; teams, leads and mail
rows from the live tests are removed by them).

- V5 `/json/2`: present on 19 only. 16 answers a 404 HTML page; 18
  redirects (303) the unauthenticated request to the login page and
  its source has no `json/2`. On 19: API key as a bearer works (the
  password as bearer, no header and the web session cookie are each a
  401); the database comes from `X-Odoo-Database` (optional with one
  database); errors are an HTTP status plus `{name, message,
  arguments, context, debug}`; the body is keyword arguments by name
  plus `ids` and `context`. 18 was not probed with a key: minting one
  there was not permitted in this run, so the bearer behaviour on 18
  is not probed (the route is absent, which the redirect shows
  without a credential). Implemented `Odoo::Transport::JSON2`.
  Offline: t/26, 47 checks on a fake HTTP. Live: t/93 18/18 on 19
  (a wrong key refused, create/write/read/copy/count/read_group/unlink,
  missing record, bad domain, unknown model, no traceback in a
  message), 1/1 on 16 and on 18 (refused by name, series). The
  existing live suites over `transport = json2` on 19: t/99 + t/98
  45/45 and t/95 7/7 (t/95 needed one bare-integer id accepted as a
  list of one); `crm.inspect` and `comms.send` (t/91 16/16) through
  `oom-ops` over json2 pass.
- V3 `properties`: `crm.lead.lead_properties` exists on 16, 18 and 19
  (type `properties`, stored; the definition is on
  `crm.team.lead_properties_definition`, type `properties_definition`).
  Nothing faulted anywhere: `Portable::describe` returns no type, the
  default read keeps the field, `search_read`, `find` and a Record
  return a list of definition hashes each with its `value`. A domain
  on `lead_properties.<name>` faults on 16 and works on 18 and 19;
  writing a dict replaces the whole set. No code change was needed;
  `default_fields` documents the decision. Offline: t/27, 12 checks
  (the fake declares both types). Live: t/92 11/11 on 16, 18 and 19.
  `project.task` is not installed on any of them.
- V14 `read_group`: all three series return `<field>_count` for a
  lazy grouping and `__count` for `lazy=false` (crm.lead by type, tag,
  stage). The key is not a series difference; `crm.inspect` already
  read both and now has a test against each shape (the fake's
  `count_key`). `crm.inspect` live: 16 (9 leads), 18 (6), 19 (12), tags
  counted, no fault.
- V15 `comms.send`: composer fields recorded per series
  (MAPPER-SPEC 9). Implemented for 17 (source), 18 and 19; 16 as it
  was; any other series refused by name. Finding: the re-render guard
  `sent_before` searched `message_type = 'email'`, which is
  `email_outgoing` on 17+, so a campaign could have been sent twice on
  18 and 19 - fixed. Live t/91 16/16 on 16, 18 and 19: render, test
  send to the user's own contact (queued as a `mail.mail` against
  `res.partner`, nothing in the leads' history), send to two leads
  (a `mail.mail` per lead, a copy in each history, re-plan all
  `already-sent`). 16's mail is in state `exception` (it sends at
  once and the instance has no outgoing server); 18 and 19 leave it
  `outgoing` in the queue. 19's administrator has no email address
  (as noted before); the test gave it one.
- crm checks: `core.check --set pack=crm` 16: 43/43; 18: 43/43 with
  the 16 profile; 19: `crm.lead.mobile` missing, `profiles/crm/19.yaml`
  added, 42/42. `crm.export` returns rows plus descriptors with
  portable types on all three (31, 31 and 30 fields; 12 fields with no
  portable type on each: the relations and html).
- Offline suite: `./scripts/run-tests.sh` 1009 checks in 33 files, all
  green (live files skip without a config).
## 2026-10-13 — behaviour layer, second half (0.08), live on 16, 18 and 19

Series 17 was not probed: the instance shares the host's one spare
name with 18, which holds it now. Source for 17 was read from OCB
`origin/17.0` (and 19 from OCB `19.0`; both are readable with `git
show` although only 19.0 is checked out). Offline: 963 checks in 30
files (`./scripts/run-tests.sh`), of which t/25 (invariants) is 47,
t/20 (behaviour files, every shipped series loading its own file) 35,
and t/14 (153) gains the route cases for crm.note, crm.activity and
comms.send.

- `core.check --set pack=crm` and `pack=stock`, 16, 18, 19: every
  known behaviour loads its own series' file, no "using" warning on
  any behaviour. The crm profile validates with `res.partner` mapped:
  16 9 models / 50 fields, 18 the same, 19 9 / 49 (`crm.lead.mobile`
  is absent on 19, so `profiles/crm/19.yaml` maps it to `~`; before
  that file the 19 check reported it missing). The stock profile on
  18 is still the 17 file (the loader says so; no 18 file was asked).
  `profiles/crm/18.yaml` was added so the crm loader stops saying
  "using 16" there.
- `tmp/probe-noemail.pl` (admin's email cleared, then restored):
  `message_post` of a note on a lead and a lead created for another
  salesperson are REFUSED on 16 and 18 ("Unable to send message,
  please configure the sender's email address") and ACCEPTED on 19;
  under `mail_auto_subscribe_no_notify` the create is accepted on
  all three. The earlier stock.picking 19 file had assumed 16's rule.
- t/92 (gated, `ODOO_OOM_TEST_CONF`, `usecases = 1`): res.partner
  behaviour, 28 checks on each of 16, 18, 19 - all pass. `base_vat`
  was installed on the local 16 and 18 instances for it (it was on
  19). Findings, each in `behaviours/res.partner/*.yaml`: on 19 a
  vat written on a contact and a contact's address travel up to the
  company (not on 16 or 18); on 19 a partner with no country is not
  Tax-ID-checked at all (an invalid BE number accepted, refused with
  a country; 16 and 18 refuse it either way); sync down to children
  of type contact and non-company children is the same on all three;
  `company_type`, `commercial_partner_id`, `display_name`, the website
  scheme and `email_normalized` behave alike on all three. The spec
  said a Tax ID refusal had been met on 19 by core.import on
  2026-10-13; the core.import entry above holds no record of one, so
  the refusal was met here.
- Invariants live: `crm.tag` applied on each of 16, 18, 19 with the
  probability invariant read around it: it reports 10, 10 and 17 open
  leads whose probability equals their automated score before and
  after (`preexisting`, not failed; the shipped CRM leaves them
  automatic). t/94 (stock.net, relocate, reverse) carries the lot-total
  invariant on every apply: 31/31 on 16, 31/31 on 18, 31/31 on 19 -
  but only on the third run on 19: the first two failed one apply
  each because the sum is instance-wide and another session moved
  stock of a product that is not the test's between the two reads (the
  journal footer named the group, `41/48`, 40 to 30, and no product of
  the plan). That is the limit of an unscoped sum on a shared instance
  and is written in docs/OPS.md.
- Routes live (19): `crm.note` with a one-file behaviours directory
  (`ODOO_OOM_BEHAVIOURS`) naming `log_note: message_post` applied, done
  1, verified 1 (the message id Odoo returned, read back as a comment
  on the lead). `crm.activity` and `comms.send` routes are proven
  offline only (t/14); `comms.send` composer mode `comment` has not
  met an Odoo.
- t/96 core.import: 31/31 on 16, 18, 19 (res.partner effects now
  annotate its plans).
## 2026-10-13 — stock.dispatch and stock.link-stranded (0.08)

Targets: the local cluster instances 16 (`demo16.localhost`), 18
(`demo18.localhost`) and 19 (`demo.localhost`), `ops-local16/18/19.conf`,
`allow_writes = 1`. Series 17 not probed: it shares the host's one
spare name with 18 and was not reachable. t/88-stock-dispatch-live.t
seeds its own data under a fresh stamp (warehouse set to
`pick_ship`, a lot-tracked product, four lots, stock in the bay by
direct quant create, a customer, confirmed sale orders) and passes
46/46 on 16, 18 and 19, each about 27 seconds.

- What the test proves, on each of the three series: a paper whose lot
  differs from Odoo's reservation dispatches (the pick and the delivery
  done, the remainder closed through the backorder wizard with no
  backorder left, `qty_delivered` equal to the paper, both transfers,
  their moves and lines dated to the paper date, an internal note on
  each); a second order's paper beyond the stock is held `shortfall` and
  a paper for a lot that second order reserves is held `reserved`,
  naming its pick; an expired lot is held, then dispatches when allowed
  through the expiry wizard; a lot made with `expiration_time` 0
  (expiration equal to creation) is not held but dispatches only
  because the plan answers Odoo's expiry wizard for it; an order with a
  draft invoice is held `invoiced` (SA4); a line added by hand to the
  done pick makes a done move with no sale line, no onward move and an
  unmoved `qty_delivered` (SA3), `stock.link-stranded` plans one link,
  applies it, `qty_delivered` rises by exactly the stranded quantity
  (60 to 70), the stranded move gains its onward move and a re-plan
  finds nothing.
- Finding (18 and 19): confirming a sale order in a two-step warehouse
  makes only the pick (`sale.order.picking_ids` holds one picking, the
  move has no `move_dest_ids`); the delivery is made when the pick is
  validated, by the route's push rule `Output -> Customers`
  (`stock.rule` action `push`, listed on 19). On 16 both pickings exist
  at confirmation. A plan that needs the delivery cannot be made before
  the pick is validated: `stock.dispatch` plans an order with one open
  pick and no delivery through the pick (`delivery.pending`) and apply
  finds the delivery through the pick moves' `move_dest_ids`.
- Finding (16): the reserved lines of a pick are created by user 1 and
  written by the confirming user in the same second. "A line changed by
  a user other than its creator since the paper date" held every
  freshly confirmed order `staff-edit`; the check ignores a write within
  120 seconds of the line's creation.
- Finding (16): the domain term `product_id != 0` matches no record
  (a search with it answered 0 rows where lines existed); name the
  product instead.
- Finding (16, 18, 19): a lot created for a product with
  `use_expiration_date` and `expiration_time` 0 has `expiration_date`
  equal to `create_date` (SC4). On 16 validating a pick that draws such a
  lot opened `expiry.picking.confirmation` as soon as the clock passed
  it, although the lot is not expired in the owner's sense: the plan
  now carries `allow_expired` for a placeholder lot.
- Finding (19): the expiry wizard was asked for a lot whose
  `expiration_date` was 2030-01-01 and `product_expiry_alert` 0, with its
  `removal_date` (and `use_date`, `alert_date`) at the creation time. In
  the same state the picks of the second and third orders stayed
  `confirmed` with nothing reserved (the first order, made right after the
  lots, was `assigned`); writing all four dates to 2030 gave `assigned` with
  the reservation, and no wizard. Observed together, not isolated further.
  A stock.dispatch run meets such a wizard as a fault naming what was
  done (nothing is rolled back).
- Finding (19): validating a pick drawn from such a lot answered the
  backorder confirmation first and the expiry confirmation only after
  `process_cancel_backorder` (its answer is the next action, probed by hand
  on a staged pick). The loop answers whatever comes, one wizard after
  another, at most four rounds. The order on 16 was not observed.
- Finding (18): writing `delivery_steps` back to `ship_only` is refused
  while the output location holds stock ("You can't disable locations
  WH/Output because they still contain products"); the test leaves the
  warehouse at `pick_ship` and says so.
- Not exercised live: a take from another order's reservation applied
  (the `reserved` allowance), staging on the delivery because the pick
  is done (`stage-out` allowed), the `blocker` hold (the acting user had
  an email address on all three), `staff-edit` on a real person's edit,
  `multi-out`, `over-delivery`, `not-free`, `already-linked`. These run
  offline only.
- Offline: t/23 (99 checks) and t/24 (41 checks) on the extended stock
  fixture; the whole suite 1027 checks, 31 files.

## 2026-10-13 — run registry and approval (0.09), live on 16, 18 and 19

The approval gate is on for every live run: the ops configs do not set
`approval`, so it is `required`, and each live test approves through
`Odoo::Ops::Runs->approve_plan` before `Runner->apply`; `t/96` also
drives `oom-ops apply` (refused `unapproved`), `oom-ops approve`, then
`oom-ops apply` (one create done) against the instance.

- Offline: t/31 (56 checks: the registry over a temp runs dir with
  planned, approved, applied, failed, expired and superseded runs on an
  injected clock, filters, every refusal code, `run.json` rebuilt from
  the files, `plan_ttl`) and t/32 (22 checks: `oom-ops runs`, `show`,
  `approve`, and `apply` refused `unapproved`, by invoking the script);
  the whole suite 1480 checks, 44 files.
- Live, approval required: t/96 33 checks on 16, 18 and 19; t/94 and
  t/88 (stock) on 19, 77 checks; t/89 (migration leftovers) 39 checks on
  19; t/91 (comms) 16 checks on 19. 17 not probed (unreachable).
- The offline tests that apply set `approval = none` in the test config;
  the live tests do not.
## 2026-10-13 - oom-ops doctor (core.doctor, 0.09), live on 16 and 19

`oom-ops doctor --conf ops-local16.conf` and `ops-local19.conf` on the
local cluster (17 not probed: unreachable; 18 not run). Offline: t/37
(109 checks); the whole suite 1510 checks, 43 files. The output below was
searched for both key files' contents before it was pasted: neither
appears.

Series 16 (`demo16`), exit 1:

```
ok      config.file                loaded /srv/projects/odoo/oom/tmp/ops-local16.conf
ok      config.keys                every key is known
ok      config.url                 https://ai-dev:8443
ok      config.fields              db demo16, login admin
ok      config.transport           jsonrpc
ok      config.runs_dir            /srv/projects/odoo/oom/tmp/runs16 exists and is writable
ok      config.writes              allow_writes = 1: apply is permitted on this instance
ok      credential.key_file        /srv/projects/odoo/oom/tmp/live-admin16.key, mode 0600
ok      tls.ca                     /srv/projects/odoo/oom/tmp/proxy-ca.pem, /CN=Caddy Local Authority - 2026 ECC Root
warn    tls.chain                  verifies; expires 2026-10-13T23:57:58Z (0 days)
ok      reach.version              server_version 16.0, series 16
ok      reach.login_page           /web/login answers 200
ok      reach.clock                server clock ahead of this host by 0 s
ok      db.list                    db/list is refused: LIST_DB is closed (the good case)
ok      auth.transport             jsonrpc on series 16
ok      auth.login                 'admin' authenticates as uid 2
ok      auth.user                  Administrator, email admin@example.com
ok      auth.groups                system yes, user yes, portal no
ok      db.served                  database demo16 is the one served; 1 company record(s) readable
ok      profile.crm                series 16, 9 model(s), 50 field(s); every mapped field exists
ok      behaviour.crm.lead         series 16, 5 effect(s), 1 invariant(s)
ok      behaviour.res.partner      series 16, 15 effect(s), 0 invariant(s)
ok      profile.stock              series 16, 12 model(s), 88 field(s); every mapped field exists
ok      behaviour.stock.move.line  series 16, 2 effect(s), 0 invariant(s)
ok      behaviour.stock.picking    series 16, 9 effect(s), 0 invariant(s)
ok      behaviour.stock.quant      series 16, 0 effect(s), 1 invariant(s)
ok      behaviour.unfiled          no behaviour file, so nothing is claimed, for: crm.stage, crm.tag, crm.team, res.country, sale.order, sale.order.line, stock.backorder.confirmation, stock.immediate.transfer, stock.location, stock.lot, stock.move, stock.picking.type, stock.quant.package, utm.campaign, utm.medium, utm.source
ok      probe.acting_user_email    the acting user has an email address
ok      probe.module:base_install_request module base_install_request: uninstalled (a behaviour effect depends on it)
ok      probe.module:base_vat      module base_vat: installed (a behaviour effect depends on it)
ok      probe.module:contacts      module contacts: installed (a behaviour effect depends on it)
ok      probe.module:crm_iap_mine  module crm_iap_mine: uninstalled (a behaviour effect depends on it)
ok      probe.module:product_expiry module product_expiry: installed (a behaviour effect depends on it)
ok      probe.module:stock_account module stock_account: installed (a behaviour effect depends on it)
ok      modules                    crm installed; sale_management installed; account installed; stock installed; hr_expense installed; portal installed; product_expiry installed; base_vat installed; mail installed
ok      write.base_url             web.base.url https://ai-dev:8443 is this config's host
ok      write.catchall             mail.catchall.domain example.com
warn    write.mail_server          no outgoing mail server: a message the apply queues is not sent
ok      write.notification_type    the acting user's notification_type is email
ok      runs                       newest run 20261013162934-core.doctor: report; no plan in it to compare the instance
summary: 38 ok, 2 warn, 0 fail, 0 skipped, series 16, uid 2, exit 1
```

Series 19 (`demo19__202610061502`), exit 1:

```
ok      config.file                loaded /srv/projects/odoo/oom/tmp/ops-local19.conf
ok      config.keys                every key is known
ok      config.url                 https://localhost:8443
ok      config.fields              db demo19__202610061502, login admin
ok      config.transport           jsonrpc
ok      config.runs_dir            /srv/projects/odoo/oom/tmp/runs19 exists and is writable
ok      config.writes              allow_writes = 1: apply is permitted on this instance
ok      credential.key_file        /srv/projects/odoo/oom/tmp/live-admin.key, mode 0600
ok      tls.ca                     /srv/projects/odoo/oom/tmp/proxy-ca.pem, /CN=Caddy Local Authority - 2026 ECC Root
warn    tls.chain                  verifies; expires 2026-10-13T21:49:38Z (0 days)
ok      reach.version              server_version 19.0, series 19
ok      reach.login_page           /web/login answers 200
ok      reach.clock                server clock ahead of this host by 0 s
ok      db.list                    db/list is refused: LIST_DB is closed (the good case)
ok      auth.transport             jsonrpc on series 19
ok      auth.login                 'admin' authenticates as uid 2
ok      auth.user                  Administrator, email admin@oom-probe.invalid
ok      auth.groups                system yes, user yes, portal no
ok      db.served                  database demo19__202610061502 is the one served; 1 company record(s) readable
ok      profile.crm                series 19, 9 model(s), 49 field(s); every mapped field exists
ok      behaviour.crm.lead         series 19, 5 effect(s), 1 invariant(s)
ok      behaviour.res.partner      series 19, 12 effect(s), 0 invariant(s)
ok      profile.stock              series 19, 11 model(s), 85 field(s); every mapped field exists
ok      behaviour.stock.move.line  series 19, 2 effect(s), 0 invariant(s)
ok      behaviour.stock.picking    series 19, 8 effect(s), 0 invariant(s)
ok      behaviour.stock.quant      series 19, 0 effect(s), 1 invariant(s)
ok      behaviour.unfiled          no behaviour file, so nothing is claimed, for: crm.stage, crm.tag, crm.team, res.country, sale.order, sale.order.line, stock.backorder.confirmation, stock.location, stock.lot, stock.move, stock.package, stock.picking.type, utm.campaign, utm.medium, utm.source
ok      probe.acting_user_email    the acting user has an email address
ok      probe.module:base_install_request module base_install_request: uninstalled (a behaviour effect depends on it)
ok      probe.module:base_vat      module base_vat: installed (a behaviour effect depends on it)
ok      probe.module:contacts      module contacts: installed (a behaviour effect depends on it)
ok      probe.module:crm_iap_mine  module crm_iap_mine: uninstalled (a behaviour effect depends on it)
ok      probe.module:product_expiry module product_expiry: installed (a behaviour effect depends on it)
ok      probe.module:stock_account module stock_account: installed (a behaviour effect depends on it)
ok      modules                    crm installed; sale_management installed; account installed; stock installed; hr_expense installed; portal installed; product_expiry installed; base_vat installed; mail installed
ok      write.base_url             web.base.url https://localhost:8443 is this config's host
ok      write.catchall             mail.catchall.domain example.com
ok      write.mail_server          1 outgoing mail server(s)
ok      write.notification_type    the acting user's notification_type is email
ok      runs                       newest run 20261013162940-revert: applied; same instance as this config
summary: 39 ok, 1 warn, 0 fail, 0 skipped, series 19, uid 2, exit 1
```

- Finding (16, 19): the proxy's certificate expires within the day
  (the local CA issues short-lived leaf certificates), so `tls.chain`
  warns on both. The chain verifies against `tmp/proxy-ca.pem`.
- Finding (16): no outgoing mail server is configured, so
  `write.mail_server` warns; on 19 one exists.
- Finding (16, 19): `db/list` is refused on both (LIST_DB closed).
- Finding (16, 19): the behaviour probes report `crm_iap_mine` and
  `base_install_request` uninstalled; they are informational, not
  warnings.
- Finding: `res.users.has_group` is a model method on 16 (called with the
  group only) and a record method on 19 (called with the uid in ids); the
  check tries the first form and then the second (MAPPER-SPEC section 9).
- `oom-ops run core.doctor --conf ops-local16.conf` ran under its declared
  scope and produced the same 40 checks.
- Not run live: a failing key file, a CA that does not verify, an open
  `db/list`, a clock skew, `json2` on a series before 19: these run
  offline in t/37 against stubs.
## 2026-10-13 — revert for custom changes, resume, queue options (0.09)

Targets: the local cluster instances 16 (`demo16.localhost`) and 19
(`demo.localhost`), `ops-local16.conf` and `ops-local19.conf`,
`allow_writes = 1`; series 17 and 18 not probed for this piece.
t/94-stock-live.t (now 38 checks) passes on 16 and on 19, each about
35 seconds.

- What the live test adds: the `stock.relocate` journal of the pallet
  stranded in output is undone through the front door, `oom-ops revert
  --journal J` then `oom-ops apply --plan P`, with no `reverse=`
  parameter. The revert plan has one `reverse` change of handler
  `stock.relocate`, carries `params.reverts` (the journal), applies with
  one change done and read back, the pallet is in output again with
  quantity 8, and the lot totals over internal locations are unchanged.
  The `stock.net reverse=<journal>` step of the same test still runs
  (thin wrapper over the same code).
- Finding (19, observed, not isolated): after a transfer into
  `WH/Output` the pallet's quant read `reserved_quantity` 8 of 8, where
  the seeded quant (created directly) was free. `stock.relocate` from
  output therefore held it `reserved`. 16 did not show this in the same
  test. The first revert test written for this piece relocated the
  returned pallet a second time and found nothing to move on 19 for that
  reason; the test now reverts the first relocation instead.
- Finding (19): the first run of this test on 19 failed 7 checks,
  among them the two `stock.net` applies (C40 and P30) that precede the
  new step; the three later runs on 19 (two on the edited test) showed
  those two applies passing, and the final run passed 38/38, with
  nothing in the library changed in between. The failure output of that
  first run was not kept, so the cause is not known.
- Offline: t/33-revert-custom.t (37 checks: a net's undo through
  `revert_plan` on the stock fixture, the mirror undo refused by the
  package rule at apply, the loose-units undo applied and read back,
  relocate, dispatch / link / configure / unknown handler held with
  their reasons, `reverse=` planning the same changes) and
  t/34-resume.t (38 checks: the resume plan's shape, a stale row held,
  `unique_by` kept, a `$ref` replaced by its id, a transport fault
  stopping where a refused row continues, `stop_after`, `only`); the
  whole suite 1476 checks, 44 files.
## 2026-10-13 — core.user, core.attach and core.fetch (0.09)

Targets: the local cluster instances 16 (`demo16`), 18 and 19,
`ops-local16/18/19.conf`, `allow_writes = 1`, through the guard and the
runner (plan, apply, journal). Series 17 not probed: it shares the host's
one spare name with 18 and was not reachable. Each run seeds under a
fresh stamp and asserts on that.

- t/35-core-user-live.t: 40 of 40 on 16, 40 of 40 on 18, 40 of 40 on 19.
  An internal user, a portal user on an existing partner and a portal
  user on a partner made from the row are created (the portal ones by
  `portal.wizard` and `portal.wizard.user.action_grant_access`; `share`
  is true, the portal group held, the partner kept). Passwords are set
  from 0600 files; neither the plan nor the journal holds one, the
  journal records the file name and `verified` 1; a re-plan is
  `unchanged`; the portal user signs in over the web session and its
  session identity names its contact. An API key is minted for the
  internal user as that user, written to a 0600 file, not in the
  journal, accepted over RPC as that user; the portal user is held
  `not-internal`; a re-plan is `unchanged`. A user with no email is
  held `no-email` for a reset. Deactivate makes the user fail to
  authenticate, activate restores it; a group is added and removed with
  a before-image of the groups.
- t/36-core-attach-live.t: 37 of 37 on 16, 37 of 37 on 18, 37 of 37 on
  19. A PNG and a text file are attached to a partner; Odoo's
  `checksum` equals the file's SHA-1 and `file_size` its length; the
  files come back through `core.fetch` byte for byte (0600, checksum
  compared); a re-run is `unchanged`; changed content under the same
  name is held `exists`; `replace` leaves one attachment with the new
  checksum; a file over `max_bytes` is held `too-large`; a file changed
  between plan and apply is refused and nothing is created. An internal
  user holding only the internal-user group reads an attachment on a
  partner but not one on a `crm.lead`; `core.fetch` as that user is
  refused by Odoo and writes nothing.
- Finding (16): a user created without groups holds the template
  user's groups; on the demo 16 these include Sales, Inventory,
  Invoicing and Expenses administrators. A restricted user is made by
  naming `groups_id` `(6, 0, [base.group_user])`. On 19 the same
  creation gave "Role / User".
- Finding (16): `action_reset_password` fails with "Unable to connect to
  SMTP Server" when no outgoing server exists; on 18 and 19 it applied.
  The portal wizard's invitation is left as a `mail.mail` in state
  `exception` on all three and the grant succeeds.
- Finding (18, 19): a key minted by a user who is not an administrator
  expires on the day after its creation; on 16 a key has no expiry.
  The identity check reads the password from the wizard's field on 16
  and 18 and from the call's context on 19 (source 19.0; live).
- Finding (16, 19): an attachment on a record the reader cannot read is
  refused on `read` (16: "You are not allowed to access
  'Lead/Opportunity' (crm.lead) records"; 19: "Uh-oh! Looks like you
  have stumbled upon some top-secret records."), absent from a search,
  and 404 at `/web/content/<id>`.
- Regression: t/96-core-import-live.t 31 of 31 on 19 after the row
  readers moved to `Odoo::Ops::Rows`; t/97-integration-session.t 17 of
  17 on 16.
- Offline: t/35-core-user.t 52, t/36-core-attach.t 56; the whole suite
  1513 checks in 46 files.

## 2026-10-13 — oom-accounts, core.user totp, the two session asks (0.10), live on 16, 18 and 19

Targets: the local cluster's demo16, demo18 and demo19__202610061502,
`allow_writes = 1`, the approval gate on (every stage approved with
`Odoo::Ops::Runs` before the Runner applied it). Series 17: not probed
(`ops-local17.conf` reaches a database that fails with "column
res_users.tour_enabled does not exist"; the live test skips itself on
it). Each run used a fresh stamp, its own secrets directory under the
runs directory and its own logins.

- t/87-accounts-live.t: 63 of 63 on 16, 63 of 63 on 18, 63 of 63 on 19.
  Provision of four accounts (key with duration 90, person, two-factor
  person, archived person) in two stages: 4 created; then api-key 1,
  deactivate 1, password 4, totp 1 and three groups rows unchanged, all
  verified. A re-run: stage 1 nothing to do, stage 2 all unchanged, no
  run written. Probe exit 0: the key connects as a non-administrator
  (product.product read only; sale.order read, create, write;
  sale.order.line all four; res.partner read, create, write), the person
  signs in, the two-factor account is refused as `second_factor`, the
  archived one as `credential`. A file that says the person should have
  two-factor makes probe exit 1 with the mismatch named. Rotation of the
  password and the key: new files, `.previous` kept, the new key
  connects, the old key is refused by `common.authenticate`, one key of
  that description left; `--forget` removes the `.previous` files. The
  hand-over sheet names the rights and the files and holds no secret. No
  secret value appeared in the printed output, the plans, the journals or
  the audit files of any run. Two-factor turned off through the action
  and the password then signs in.
- The two session asks on the same instances. `session_groups_report`
  for the test person: 7 groups on 16, 4 on 18, 1 on 19 (the same
  single assignment; 19's `group_ids` holds only the assigned group),
  names readable, sorted, no `xmlid` (a person may not read
  `ir.model.data`). For a portal user: the read of `res.groups` is
  refused on all three, so `groups_readable` is 0 and the list empty,
  no fault. `core.whoami` as the administrator: groups with xml ids.
  `is_no_session` is true, category `second_factor`, for the two-factor
  account's password sign-in on 16, 18 and 19, and false for a wrong
  password (`credential`) and for the archived account (`credential`).
- Against the lazysite hand-over's `lazysite-totp@oom.example` (a
  one-off read of its password file, nothing printed): 16 and 19 both
  `is_no_session` 1, category `second_factor`; a wrong password for the
  same login `credential`.
- Findings: `totp_secret` is NO_ACCESS (absent from `fields_get`);
  the whole enable flow works as the user over the web session on
  all three, with the code in the wizard's `code` field on 16 and 18 and
  in the call's context on 19; `action_totp_disable` works as an
  administrator over the administrator's own web session with the
  identity check, not over `/jsonrpc`; an API key is refused as the
  password of `/web/session/authenticate` on all three (the cluster's
  admin secret is a password, which is why the disable works there); an
  administrator's `unlink` of another user's key is refused on 16, 18 and
  19, the owner's `remove` over a web session works. A key minted with
  `duration` 90 expires on 2027-01-11 on 18 and 19 and never on 16.
  Details are in MAPPER-SPEC section 9.
- Offline: t/38-accounts.t 38 checks (275 counting the per-series subtests; 16, 18, 19, declined, keep and
  file:), t/39-totp.t 28 (RFC 6238 vectors, the wizard flow, revoke),
  t/40-session-groups.t 16; the whole suite is green (1858 checks in 55 files, the live files skipping).

## 2026-10-14 — roles: core.access and oom-accounts stage 0 (0.11), live on 16, 18 and 19

Targets: the local cluster's demo16, demo18 and demo19__202610061502,
`allow_writes = 1`, the approval gate on (stage 0 of every provision and
upgrade approved with `Odoo::Ops::Runs` before the Runner applied it; the
revert of the upgrade approved the same way). Series 17: not probed (the
host's spare name is shared with 18; `ops-local17.conf` is not reachable).
Each run used a fresh stamp (`oomr<digits>`), its own role id
(`<stamp>-connection`), its own secrets directory under the runs directory
and its own logins; the lazysite hand-over accounts and their secret files
were not touched.

- t/86-roles-live.t: 62 of 62 on 16, 62 of 62 on 18, 65 of 65 on 19 (19 adds
  the privilege checks). The example role (`docs/examples/roles/lazysite-connection.yaml`
  under the stamp) and two connection users holding it: stage 0 made the
  group, five access rows and two rules (verified), stage 1 the users,
  stage 2 their passwords and keys. A re-run and an `upgrade` of the same
  file: every row unchanged, nothing applied. The probe held the users to the
  table: product.product read only, sale.order read, create, write,
  sale.order.line all four, res.partner read only, res.users create refused;
  exit 0. The rights used for real as the connection user: reads products and
  a partner; creates a draft quotation and a line on it and edits the quotation;
  the other user does not find it (search empty), cannot read nor write it; the
  owner cannot delete it; creating a product is refused (access denied). The
  file then changed (res.partner dropped, unlink given on sale.order): `upgrade`
  planned access-remove 1 and access-update 1, applied, the xml id of the
  dropped row went, the probe agreed with the new file and the owner then
  deleted its draft quotation; a second upgrade was quiet. The upgrade was
  reverted through `Odoo::Ops::Runner->revert_plan`, approved and applied
  (undo-remove 1, undo-write 1): the res.partner row came back with its xml id,
  the first file proved again (quotations unlink refused, partners read only)
  and an upgrade with the first file was quiet. `list` showed the role and no
  orphan. The unreadable domain was held at planning (`invalid-domain`) with
  nothing written. No secret value appeared in the printed output, the plans,
  the journals or the audit files. Cleaned up: the rules, access rows and
  group removed (Odoo took their xml ids with them), users archived.
- Findings (details in MAPPER-SPEC section 9): groups are grouped by
  `category_id` on 16 and 18 and by `privilege_id` on 19; an administrator's
  `ir.model.data` create is accepted on all three; an administrator cannot
  create an `ir.module.category` on any of them (19: "You are not allowed to
  create 'Application' (ir.module.category) records"), so the groups are made
  with no category, and on 19 in a privilege made without one; Odoo refuses
  an unreadable rule domain at create with "Invalid domain: ..." (messages per
  series in section 9); a quotation line on 16 needs `product_id`.
- t/87-accounts-live.t re-run with the changed library: 63 of 63 on each of
  16, 18 and 19.
- Offline: t/41-core-access.t (215 checks counting subtests: the role file,
  the domain screen, every bucket on 16, 18 and 19, the removal of a row the
  file dropped, the hand-made row left alone, holds, quiet re-run, revert
  recreating a removed row, revert of a whole run, an administrator who may
  not create a category, a directory of roles), t/38-accounts.t extended
  (432 checks counting subtests: the roles stage, probe against the table
  with both kinds of mismatch, the upgrade alias, list with an orphan,
  handover with the role's table); the whole suite is green (1931 checks in
  57 files, the live files skipping).

## 2026-10-15 — runner fixes: exact unique_by, held reverts, changed-since, inbound references (0.13), live on 16

Target: demo16 on the local odoo-cluster (Odoo 16.0), `admin` by key,
`allow_writes = 1`, config `tmp/ops-local16.conf`. 17, 18 and 19 not probed
for this piece.

- `t/84-runner-fixes-live.t` (ODOO_OOM_OPS_CONF plus ODOO_OOM_LIVE_RUNNER=1),
  22 checks, all passing. Under a fresh stamp: `=ilike` treats `_`
  and `%` as wildcards and a backslash escapes them while case still folds;
  a `unique_by` with `fold` reuses the other-case real address and not the
  lookalike, a plain one is exact; a run made a tag and two partners; leads
  and another contact were added; the revert plan held the renamed partner as
  `changed-since` (field named), counted the two leads through
  `ir.model.fields` (`crm.lead.partner_id`, set null) and the tag's one other
  holder, and the apply verified both unlinks by reading back absence
  (`verified: 2, not_verified: 0`); the leads lost their partner as the effect
  said. Cleaned up: nothing under the stamp was left (checked).
- Findings (MAPPER-SPEC section 9): the LIKE escape; `ir.model.fields` shape
  and the `many2one_reference` gap; `read` of a deleted id with `['id']`
  answers a row, so the absence read-back asks for `display_name`. The
  revert plan could not count `hr.employee.base` (an abstract model that
  lists stored fields but cannot be read); it is named unknown in the plan
  note.
- Offline: `t/45-runner-fixes.t`, 44 checks on the fake taught the LIKE
  escape, `ir.model.fields`, restrict and set null; the whole suite is green
  (2262 checks in 62 files, the live files skipping).

## 2026-10-15 — mailing: lists, contacts, a mailshot, its test, send and progress (0.12), live on 16

Target: demo16 on the local odoo-cluster (Odoo 16.0, OCB 16.0 source read
from the container), `mass_mailing` installed, one outgoing mail server
(`mailcatcher`, Mailpit, inbox and API at `http://127.0.0.1:8025`), through
the TLS proxy (`ssl_ca_file`), `admin` by key, `allow_writes = 1`. Config
`tmp/ops-local16.conf`. 17, 18 and 19 were not probed: the operations refuse
them by name.

- t/85-mailing-live.t: 95 of 95 (about 100 seconds, most of it deliberate
  waits for the cron worker). Under the stamp `OOMM<n>`: five contacts typed
  in capitals subscribed to a new list with a new tag by `mailing.subscribe`
  (list-create 1, contact-create 5; the same rows again planned
  already-subscribed 5); `mailing.lists` 5/5/0/5 and `mailing.contacts` found
  them; `mailing.create` from `docs/examples/mailing/newsletter.html` made a
  draft (`email_from` left unset: Odoo filled it; Odoo's `total` 5,
  `expected` 0) and the same command again held `exists`, a body without the
  anchor held `no-unsubscribe-link`, an unknown list held `unknown-list`;
  `mailing.send` was refused `untested`; `mailing.test` to a stamped address
  and its message found in the catcher (own subject, link rewritten to
  `/mailing/<id>/confirm_unsubscribe?...`, no trace made); `mailing.send
  now=1` (note: "tested by run ...") left the mailing `done`, `sent` 5,
  `expected` 5, five `sent` traces, no mail left in the queue, five messages
  in the catcher (six with the test) and a second send refused `not-draft`;
  the tracking image fetched through the instance answered 200 and `opened`
  became 1, the tracked link answered 301 and `clicked` became 1, on the right
  trace; one contact was opted out (`mailing.contacts opted_out=1` showed it,
  with `since`; the list counts became 5/4/1/4) and another blacklisted
  (reason on the row's thread; subscribing it held `blacklisted`); a second
  mailing to the same list read `sent` 3, `canceled` 2, `expected` 5 with
  `mail_optout` and `mail_bl` on the two cancelled traces and four messages in
  the catcher; a mailing queued without `now` was `done` within 30 s (Odoo's
  cron worker) with three messages and none twice; a mailing scheduled five
  days ahead stayed `in_queue` with its trigger listed in `queue_due`, was
  cancelled (verified, back to `draft`), and cancelling a draft was refused
  `not-queued`; a second queued mailing whose schedule was moved into the
  past stayed `in_queue` for five seconds, then `mailing.process` left it
  `done` with `sent` 3 as the call returned (`method_direct_trigger` runs
  in the request); the blacklist add was reverted (row archived, contact
  reads not blacklisted). Cleaned up: mailings, their mail rows, contacts,
  lists, blacklist rows, tags, the cron triggers the stamp made and the
  catcher's copies; a check afterwards found nothing under the stamp.
- Findings (details in MAPPER-SPEC section 9): the test wizard sends at once
  under the mailing's own subject, makes no trace and logs its outcome on the
  mailing; `method_direct_trigger` runs in the request; queueing makes a
  one-off cron trigger due at once, so a running cron worker sends a queued
  mailing within seconds whatever the cron's daily interval; **queueing and
  sending directly in one request races that worker** (observed once while
  building: one recipient mailed twice, a serialisation error in Odoo's log),
  so `mailing.send now=1` sends the draft directly; `expected` is 0 on a
  draft and `total` counts opted-out and blacklisted contacts, so the
  audience is worked out from the subscriptions; an administrator and an Email
  Marketing user may create, write and delete `mail.blacklist` rows; the
  unsubscribe anchor is rewritten at send time and a `List-Unsubscribe` header
  added; `email_from` may be left unset (the creating user's email fills it).
- Offline: t/42-mailing.t, 196 checks on `t/lib/Odoo/Test/MailingFixture.pm`
  (every bucket of `mailing.subscribe` in all three modes and the support
  update, the blacklist, every `mailing.create` hold and the update path,
  `mailing.test` and a failing address, every `mailing.send` refusal, the
  order of Odoo's calls on the now path and the queue path, `mailing.process`,
  `mailing.cancel`, `mailing.status` with traces and queue, the reverts, the
  stale send, and the refusal of series 17, 18 and 19); the whole suite is
  green (2139 checks in 59 files, the live files skipping). t/37-doctor.t
  and t/00-load.t were extended for the new pack.

## 2026-10-15 - mailing, second pass: primitives, email=, preview, delete and archive (0.13), live on 16

Target: demo16 as above (Odoo 16.0, `mass_mailing`, Mailpit at
`http://127.0.0.1:8025`, `tmp/ops-local16.conf`, `allow_writes = 1`). 17, 18
and 19 were not probed: the operations refuse them by name. Mailing 24 (the
try-out's) was not touched.

- t/85-mailing-live.t: 142 of 142 (about 135 seconds, most of it deliberate
  waits for the cron worker), run twice with the same result. New against the
  first pass: `mailing.send` plans with no test run (the rule left the pack;
  `Odoo::Ops::Runs->find` then finds the applied `mailing.test` run of the
  mailing); `mailing.preview` before the send (rendered by Odoo for a named
  contact and for the default recipient, subject and HTML, the unsubscribe
  anchor rewritten to the real shape, the text part keeping the raw
  `/unsubscribe_from_list` URL, no trace and no `link.tracker` row made) and
  after it (the previewed HTML equals the caught mail's HTML but for the
  unsubscribe token, the tracked link and the tracking image; the
  recipient's trace is named; the delivered mail is gone, so no `mail_id`;
  one tracked link with its `short_url`); the click path built from the
  preview's `short_url` and the status read's trace id equals the link in
  the caught mail, answers 301 and moves `clicked` to 1 and the link's count
  to 1, with no catcher regular expression; `mailing.status traces=1` carries
  `id` and `contact_id` on each of five traces and holds them inside the
  mailing's row, `queue` empty as a list; `mailing.subscribe email=` opts a
  contact out by an upper-cased address alone; a stamped draft deleted by
  `mailing.delete` (verified absent) and recreated by the revert with a new
  id and its body; the sent mailing held `sent-kept` naming a trace and its
  contact; the sent mailing archived (verified), out of the default status
  list, read with `archived=1` with its counters and its five traces, refused
  by name without it, restored. Cleaned up as before; a check afterwards
  found nothing under the stamp or the probe stamp.
- Findings (details in MAPPER-SPEC section 9): the composer's
  `mail.compose.message.get_mail_values` is public and renders one
  recipient's mass mail without making a mail, a trace or a link tracker,
  while `_render_field` and `_get_unsubscribe_url` answer "Private methods
  cannot be called remotely"; the unsubscribe and tracking tokens are HMACs
  under `database.secret`, so a preview cannot carry them; the plain-text
  part keeps the raw unsubscribe URL; `get_base_url` is public; a `done`
  mailing can be unlinked and its traces go with it (ondelete cascade);
  `active` can be written at any state and an archived mailing keeps its
  traces; a delivered mass mail clears the trace's `mail_mail_id`; the sender
  of the caught mail is the system's notification address, not the mailing's
  `email_from`, so the preview's `from` (the mailing's) is not compared.
- Offline: t/42-mailing.t, 298 checks (email= in the three modes and its
  refusals, the create note, preview with both recipient paths and the
  after-send trace and link, delete and `sent-kept` and its revert, archive
  and restore and its revert, the new status shape, `Runs->find` and the
  removal of `untested`); the whole suite is green (2323 checks in 60 files,
  the live files skipping).

## 2026-10-15 - the tools package: oom-mailshot (0.13), live on 16

Target: demo16 as above (Odoo 16.0, `mass_mailing`, Mailpit at
`http://127.0.0.1:8025`, `tmp/ops-local16.conf`, `allow_writes = 1`). 17, 18
and 19 were not probed: the mailing operations refuse them by name, and
`oom-mailshot` composes them. Mailing 24, `tryout-1015` and the `live-test`
records were not touched.

- t/83-mailshot-tool-live.t: 74 of 74 (about 105 seconds, most of it waits
  for the catcher and for Odoo's cron worker), run twice with the same
  result (the first run found one wrong expectation of the test's own, a
  count of the catcher's messages that forgot its second test mail). Under
  a fresh stamp, through `Odoo::Tools::Mailshot` with `approval = self` and
  `mailcatcher` set in memory and once through `bin/oom-mailshot` with a
  config file: `audience` of a list that does not exist is a usage error with
  a fix; `prepare` makes the list, five contacts and the draft (ids printed,
  five reachable, the subscribe run in the registry approved by the actor
  with a note naming the command); a second `prepare` finds the draft by the
  `exists` hold and updates it (a changed reply-to, still one mailing);
  `audience` prints the counts and the five addresses; `send` of the untested
  mailing is refused `untested` with the `oom-mailshot test` command as its
  fix, nothing is sent and no send run exists; `test` shows the caught mail
  (the mailing's own subject, the text part, the unsubscribe link Odoo
  rewrote with its token left out) and, with no `mailcatcher` in the config,
  says it used `mailing.preview` instead; `send` over `--max` is refused;
  `send --now` after the test names the test run, prints the audience from the
  plan's notes and leaves the mailing `done` with `sent` 5 and seven messages
  in the catcher (five recipients and the test twice); `status --traces
  --queue` shows five traces and an empty mail queue; `open-check` fetches
  one recipient's tracking image through the instance and `opened` goes 0 to
  1 with that trace `open`; a second mailing sent with `--force-untested`
  says so and its approval note records the override; a third queued without
  `--now` is followed by `watch --until done` until Odoo's cron worker has
  sent it; the bin prints `status --json` as one object and an unknown
  mailing as `usage` with a `fix:` line and exit 2; `cleanup` deletes the
  stamped draft, removes the blacklist row's effect, reverts the list and the
  contacts, archives the three sent mailings (their traces kept) and reports
  why they stay; a second `cleanup` is quiet. The test then removes the
  archived stamped mailings itself, which the tool keeps on purpose, and a
  check afterwards found nothing under the stamp.
- Findings: a `mailing.test` run counts for a send straight after it: its
  applied time is not earlier than the mailing's `write_date` once the test
  has gone, so `Odoo::Ops::Runs->find(..., since => write_date)` finds it
  (proved by the send above; the tool reads the date in a read-only scope of
  its own, since no operation returns it). A later write to the mailing
  (offline, a changed reply-to) voids the test. The caught mail's `From` is
  the system's notification address, as in the second pass.
- Offline: t/46-mailshot-tool.t, 156 checks on the mailing fixture (help and
  the error shapes of the bin without a config; the two config keys; `prepare`
  and its second run finding the draft with no orphan run folders;
  `audience` text and `--json`; `test` with a catcher and without; the
  `untested` refusal, `--force-untested` and its note, `over-max`, a test
  voided by a later write; the three approvals: `approval = self`, `--yes`
  against `approval = required`, none, and the stop that prints the `oom-ops
  approve` and `apply` lines; `watch` reaching `done` on a fixture whose queue
  moves, timing out, and `--until sent`; `status`; `open-check` against a fake
  catcher and instance; `cleanup` keeping a sent mailing, refusing without
  approval, and `--keep-sent`; the `Odoo::Accounts` stub warning once).
  t/31 and t/44 gain checks that `approval = self` is the required gate for
  the Runner and `oom-ops`. The whole offline suite: 66 files, 2903 tests.

## 2026-10-15 - mailing, third pass: write_date, the blacklist read, deleting contacts and lists (0.13), live on 16

Target: demo16 (Odoo 16.0, `mass_mailing`, Mailpit at `http://127.0.0.1:8025`),
fresh stamps (`OOMM`, `OOMS` and a digit run), the gate on (every plan approved
before it was applied). Series 17, 18 and 19 were not probed: the mailing
operations refuse them by name, and `mailing.blacklisted` is refused 17 to 20
in `matrix.yaml`.

- Run: `ODOO_OOM_OPS_CONF=<ops-local16> ODOO_OOM_LIVE_MAILING=1 prove -Ilib -It/lib
  t/85-mailing-live.t t/83-mailshot-tool-live.t`: 282 checks, all passing
 . The third-pass block of t/85 reads `write_date` and
  `create_date` through `mailing.status` and compares them with Odoo's;
  blacklists an address that no contact has and finds it with
  `mailing.blacklisted` (contacts `[]`, the reason, `created`), reads a
  removed row with `archived=1` and the contact that has its address; deletes
  a contact that traces point at and checks the subscription cascaded, the
  traces stayed with the old id and the address, and a revert brought the
  membership back; deletes a contact on two lists (opted out of one) by
  address and checks the revert restored both memberships with the opt-out;
  holds a list a draft names (`in-use`), deletes it with `force=1`, checks the
  contacts stayed and the draft lost the list, and checks the revert
  recreated the list with its two subscriptions (the draft does not regain
  it, as the plan said); and the three unknown holds. t/83's cleanup now
  removes a stamped blacklist row with no contact, a stamped contact and a
  stamped list no `mailing.subscribe` run made, and reports each as deleted
  outright. Everything the stamps made was removed; a check afterwards found
  nothing under them.
- Findings (details in MAPPER-SPEC section 9): the blacklist reason lives only
  as a `comment` `mail.message` on the row's thread (the row has no reason
  field), beside Odoo's own "Mail Blacklist created" notification; unlinking a
  contact cascades its subscriptions and leaves its traces with the old
  `res_id` and the address; unlinking a list cascades its subscriptions, keeps
  the contacts and takes the list out of a mailing's `contact_list_ids`; the
  runner holds a plain `unlink` as irreversible (so the spec's "plain unlink
  changes already revert" did not hold and the deletes are `custom` changes
  with `undo_custom`, as `mailing.delete` of a draft already was); a revert
  restores memberships because the before-image carries them as create
  commands; a many2one to a list reads back as its display name with the
  member count appended.
- Offline: t/42-mailing.t 373 checks (status dates; the blacklist read with
  and without a contact, archived, filters, reason and a cut-off; the
  one-of-four rule; contacts with traces, by id and address, holds, apply and
  the revert restoring memberships; lists in use, forced, unknown, ambiguous,
  and their revert); t/46-mailshot-tool.t 161 (cleanup finding a blacklist
  row with no contact and deleting an orphan contact and list outright). The
  whole offline suite is green: 66 files, 2988 tests (the live files
  skipping).

## 2026-10-15 - after the second try-out: the ten items and the seven sentences (0.14), live on 16

- Run: `ODOO_OOM_OPS_CONF=<ops-local16> ODOO_OOM_LIVE_MAILING=1 prove -Ilib -It/lib
  t/83-mailshot-tool-live.t t/85-mailing-live.t` on demo16 with the catcher at
  127.0.0.1:8025: 295 checks, all passing (t/83 92, t/85 203). Series 17 not
  probed (it shares the host's one spare name with 18); 18 and 19 not run for
  this piece. The new t/83 checks: `doctor` reports `config.mailcatcher` as
  `info` on the config given and `ok` on a copy with the key appended (the same
  exit code both ways); a `prepare` after a send makes a new draft and prints
  `sent before: mailing N (done, <date>) ...`; `audience` of the used list ends
  with `status --mailing N`; `status` of an unknown mailing fixes with
  `oom-ops run mailing.status --conf C lists the mailings`; `cleanup` prints a
  revert's counts (`ok, undone 5, verified 5, not verified 0 (undo-create 5)`);
  and after a cleanup the sent mailing reads `recipients_now: 0` beside `sent: 5`.
  A hand run under the stamp `t2b1015` (prepare, test, send, a second prepare,
  audience, status of a bad id, cleanup) gave the output the guide quotes; its
  archived mailing and the catcher's mails were removed afterwards.
- Findings: the mailing's `recipients` (Odoo's `total`) and `recipients_now`
  both read 0 once the lists are reverted, while `sent` and `expected` keep the
  count (MAPPER-SPEC section 9, graded as read from the try-out and now
  asserted by t/83). The effect the runner prints for a revert of a contact is
  generic ("N mailing.trace rows point here (res_id, with model = this model):
  Odoo does not clear this pointer: they keep this record's id after it is
  gone"); the sentence naming the mailing and the email is `mailing.delete`'s.
  The fake Odoo's mailing fixture now fills `list_ids` on a contact and
  defaults `active` to true, as Odoo does.
- Offline: t/37 122 (the catcher line, three outcomes, the `info` status),
  t/42 381 (the sent-before note, `recipients_now`, the no-mailing fix), t/44
  190 (usage code, a read with `--check` and with `record_reads = 0`, hints
  once, approve's streams), t/46 181 (the fix lines parsed and checked, the
  sent-before note, audience's then, a revert's counts), t/47 173 (every
  `fix:` line the guide quotes names a command that exists; the guide's cap is
  now 640 lines, from 600, for the stream table and the corrected sentences).
  The whole offline suite is green: 67 files, 3220 tests (the live files
  skipping).

## 2026-10-15 — the third try-out, OOM side (0.15), live on 16

Target: demo16 (`demo16.localhost`, Odoo 16.0, `allow_writes = 1`) with its Mailpit catcher, ops config `tmp/ops-local16.conf`, run as `./scripts/live-proof.sh 16 t/85-mailing-live.t` under a fresh stamp (OOMM plus five digits). 17 not probed (it shares the host's one spare name with 18); 18 and 19 not run for this piece (the mailing pack is 16 only).

- Result: t/85 216 tests, all pass; the stamp's records were removed by the test's cleanup (a search for the stamp's mailings and lists afterwards found none; the catcher keeps its mails). No record of another stamp was touched.
- What it proves new: `mailing.preview`'s `sent_from` equals the `From` of the mail in the catcher (address and display name), for a mass mail and for the test mail's address. On demo16 the one outgoing server `mailcatcher` has no `from_filter`, `mail.default.from` is `notifications` and `mail.catchall.domain` is `example.com`, so the author (`"Administrator" <admin@example.com>`) is replaced by the default sender and the mail reads `"Administrator" <notifications@example.com>`; `from_note` says which case applied. `html=0` leaves the html string out and `html=inner` returns the mailing body without the layout. An id 100000 above the highest mailing is refused `unknown-mailing` by `mailing.status` and `mailing.preview`, a list id with no row `unknown-list` by `mailing.contacts`, and an archived mailing read without `archived=1` is `refused/archived` (kind `refused`, not `usage`).
- Findings: the rewrite rule (MAPPER-SPEC section 9) is Odoo 16's `ir.mail_server._find_mail_server` plus `_prepare_email_message`, read from the source in the container and checked on the demo's own servers and parameters; the cases with a `from_filter` and a server-less instance are read from the source and proved only offline on the fake (`t/42`). `Reply-To` is not touched by the rewrite.
- Offline: the whole suite 67 files, 3321 tests, with one failure, t/46 test 127 (181 tests): the mailshot tool's test asserts that `mailing.status` of an unknown id is a `usage` error, and the primitive now refuses it (`refused/unknown-mailing`, as the specification asks); t/46 and `lib/Odoo/Tools/` belong to the parallel `mailshot-4` piece and were not touched. Every other file passes: t/42 417 (the kinds and codes for unknown and archived, `sent_from` in six cases, `html=0`, `html=inner`, the exclusive-parameter fixes), t/44 245 (the one-line hint, the role filters of `runs`, a describe fix on a usage error of every registered operation).
## 2026-10-15 - after the third try-out: the tool and the guide, ten items and seven sentences (0.15), live on 16

- Run: `./scripts/live-proof.sh 16 t/83-mailshot-tool-live.t` (that is
  `ODOO_OOM_OPS_CONF=<ops-local16> ODOO_OOM_LIVE_MAILING=1 prove -Ilib -It/lib
  t/83-mailshot-tool-live.t`) on demo16 with the catcher at 127.0.0.1:8025: 124
  checks, all passing (the 0.14 file had 92). Series 17 not probed (it shares
  the host's one spare name with 18); 18 and 19 not run for this piece. The new
  t/83 checks, under a fresh stamp each run: `click-check` of an address never
  mailed is `refused/not-recipient` (and so is `open-check`, before the catcher
  is asked); `click-check` of a recipient exits 0, follows
  `https://example.com/autumn` through the proxy with the config's CA (HTTP 301),
  moves `clicked` 0 to 1 and, as Odoo does, `opened` by one, and says so; a
  second click of the same recipient does not move it (exit 1); an approved
  `prepare` after a send is refused `sent-before` with the fix naming
  `--new-draft` and `status`, makes no second mailing and records no planned
  run, and `--new-draft` makes the draft; the bin prints a missing mailing as
  `refused/unknown-mailing: send: no mailing 99999999` (exit 1), a missing
  `--to` as one usage line (exit 2) and `--mailing abc` as `usage: test:
  mailing must be a number, got abc`; `cleanup --check` lists the draft it would
  delete, the sent mailing it would archive, the blacklist row with no contact,
  the revert with the list, five contacts and the stamped tag by id and name, the
  contact deleted outright and the number of the catcher's mails of the stamp,
  and then changes nothing (the draft is still there, no run recorded, the
  catcher still holds them); the real `cleanup` prints the same records in
  `removed:`, says `catcher: removed N` with N the number the check gave, and a
  search of the catcher for the stamp then finds none.
  A hand run under the stamp `m4guide` (prepare twice, test with no `--to`, with
  `--to me` and to a named address, send, watch, open-check and click-check of an
  address never mailed, click-check of a recipient, a repeat prepare, cleanup
  with `--check`, cleanup, status with and without `--archived`) gave the
  output the guide quotes; its archived mailing was removed afterwards.
- Findings: (1) listing the records a revert would undo read the plan's
  before-image through a hash slice under `grep`, which adds the missing keys to
  the image (`email` on a list); the apply then read `email` on `mailing.list` and
  Odoo refused. The offline fake accepted the field, so the first live run found
  it; t/46 now compares the plan before and after the listing and was shown to fail
  with the slice put back. (2) Odoo's `/r/<code>/m/<trace id>` answers 301 to the
  tracked address and counts the click on the link tracker; `clicked` and the
  trace's `opened` move together, as MAPPER-SPEC section 9 says for a click.
  (3) Mailpit 1.21.8 matches a quoted `subject:` or `to:` as a substring, in either
  case, and `DELETE /api/v1/messages` with `{"IDs": [...]}` removes exactly the
  ids named; the tool lists by subject and by recipient and deletes by id, never
  by search. (4) t/83's own END block searches with `like`, which is case-sensitive in
  Odoo, and the stamped addresses are lower-case: the blacklist rows the file's
  earlier runs made (ids 10 to 37) are still on the instance and were left alone.
  The contacts and blacklist rows of this piece's runs, four of which stopped at
  finding 1, were removed by id afterwards.
- Offline: t/46 329 (the named test address and `--to me`, the one-line Getopt
  errors for every numeric option, `cleanup --check` and `removed:` with records,
  the catcher's mails listed and deleted by id, `--keep-mail`, no catcher said
  nothing, `sent-before` and `--new-draft`, `ids:` with contacts applied earlier,
  `click-check`, `not-recipient`, a cancelled trace, `watch` already, `--archived`,
  the command-named errors), t/47 230 (the code inventory of `lib/Odoo/Ops/`,
  `lib/Odoo/Tools/` and `bin/` against the error table, shown to fail when a row
  is removed; the guide's cap is now 780 lines, from 660). The whole offline
  suite is green: 67 files, 3425 tests (the live files skipping).

## 2026-10-15 - documents: core.reports, core.report and the password credential (0.16), live on 16, 18 and 19

Target: the local odoo-cluster stacks 16 (demo16.localhost), 18 (demo18.localhost)
and 19 (demo.localhost), through the TLS proxy. Config shape for the run: two
configs of the same instance per series, both kept under the main checkout's `tmp/`
and never committed: the API-key ops config (`ODOO_OOM_OPS_CONF`, which seeds and
cleans up and is what `needs-session` and `source=attachment` are shown over) and a
copy of it with `credential = password`, `login = admin` and `password_file` pointing
at the cluster's owner-only admin password file (`ODOO_OOM_LIVE_REPORT_CONF`; every
render and the doctor line ran over this one). 17 is not probed: it shares the host's
one spare name with 18. OOM 0.16 at the commit that follows this entry.

`t/48-core-report-live.t` (gated by `ODOO_OOM_LIVE_REPORT=1`): 50/50 on 16, 50/50 on 18,
50/50 on 19. It seeds under a fresh stamp (`oomR<digits>`) a partner, a draft
`sale.order` and two report actions of its own for `res.partner`, and removes them (a
sweep of all three instances for the stamp's partner, reports, views and attachments
found none). It checks:

- `core.reports` lists sale's quotation report with its type and binding, and the two
  made for the run by `name`.
- `core.report` of `sale.report_saleorder` for the draft order, as pdf: the file starts
  `%PDF-`, 25,108 bytes on 16, 28,224 on 18, 27,715 on 19; one page counted; mode 0600;
  size and sha1 equal to what was written; as html; as text refused before a request
  (a pdf report). The quotation report stores no copy.
- A report of its own that stores a copy under a plain name with `attachment_use` on: no
  copy yet is `refused/no-stored-copy`; `source=auto` renders and reports `stored`, the
  attachment Odoo made on the record under the expression's name; the next `auto` reads
  that copy (`checksum_ok` 1); the same copy is read over the API-key config with
  `source=attachment`; `source=render` over the API-key config is `refused/needs-session`;
  a second render reloads and names the same attachment. A report whose expression is
  Python stores too, and `source=attachment` takes the newest PDF and says so in `note`.
- A session signed out at Odoo through a second handle just before the route is asked:
  the document still arrives through a new session, and the audit shows
  `answered`, `fault`, `answered`. One signed out between RPC calls: the call is sent
  again on a new session.
- An unknown report and an id with no row are refused by name.
- `oom-ops doctor`: `transport.session` ok with the login, `server.wkhtmltopdf` ok
  (state `ok` on all three), `credential.password_file` ok; on the API-key config
  `transport.session` is `info`.

Findings:

- A report with `attachment` set whose template lacks `data-oe-model` and `data-oe-id` on
  the div of class `article` is answered with HTTP 400 and Odoo's error page; the message
  is in the page, and `core.report` quotes it. Found building the test (the first report
  of its own had no such div).
- A session Odoo no longer knows is met first by an RPC call (the report's lookup runs
  before the route), as the fault `odoo.http.SessionExpiredException`; the route's own
  answer for it is a 303 to `/web/login`. Both are now opened again once.
- The route, the private render method and the public `get_wkhtmltopdf_state` are as the
  specification read them in the 16 source; the same on 18 and 19 by source and by run.
  17's source was read in its container and not run against.
- Not probed: `format=text` (the instances hold no qweb-text report), a session store on
  another host (the cluster is one host), a stored copy whose bytes live on a filestore
  not shared with the host that serves the read.

Offline, whole suite: 69 files, 3711 tests, green (the live files skipping). New:
`t/48-core-report.t` 145 (a fake web session with a session cookie and a sticky cookie
that must come back, the report route answering pdf, html and text, a login redirect, an
HTML login page, a 500 carrying Odoo's message, a timeout, bytes that are no pdf; the
fake Odoo's reports and attachments: the stored copy, `auto`, the checksum, the plain
name, `stored` on a render and on a reload; every refusal; `session-lost` after exactly
one login and one retry, a caller-held session refused without a retry; the password
nowhere), `t/15` 48 (every cookie kept and sent, expired ones dropped, a new login
starting clean, `get` and its timeout put back), `t/37` 156 (the two doctor lines, the
states `workers`, `broken`, `install`, a refusing series, the password credential's
three outcomes), `t/47` and `t/43` green with the new error rows and matrix rows.

## 2026-10-15 - documents proved on an invoice, a sale order, a purchase order (0.16), live on 16, 18 and 19

Target and config shape as the entry above (API-key ops config seeds and cleans up; the
`credential = password` copy renders). 17 is not probed. `purchase` was installed on 18 and 19
and, after the run began, on 16 (by the coordinator; a first 16 run, before it, skipped the
purchase block with `purchase not installed on 16: module-install purchase`, found through
`core.reports`; the run recorded here is the one after). `t/48-core-report-live.t` now seeds,
under a fresh stamp, a service product, a confirmed `sale.order` (`action_confirm`), a customer
invoice posted with `action_post` on the company's sales journal, and a `purchase.order` printed
as a request for quotation then confirmed (`button_confirm`); it removes them.

Live: 130/130 on 16, 141/141 on 18, 125/125 on 19. Each document: a PDF, mode 0600, `pages` at
least 1, `sha1` equal to the file's, the row's `id` and `display_name` the record's, a second
print without `overwrite` refused ("it exists; overwrite=1 replaces it") with the file
untouched, `overwrite=1` rewriting it (after two seconds the SHA-1 differs: a render carries its
creation date), then the stored-copy path the report's row in `core.reports` calls for.

```datatable
columns: Series | Document (report) | Bytes | Pages | Stored copy
widths: 1.4cm | X | 1.8cm | 1.4cm | X
bold: 1
---
16 | sale order (`sale.report_saleorder`) | 25,749 | 1 | none
16 | invoice (`account.report_invoice_with_payments`) | 32,364 | 1 | `INV_2026_00005.pdf` on the move; kept on a second render
16 | RFQ (`purchase.report_purchasequotation`) | 28,059 | 1 | none
16 | purchase order (`purchase.report_purchaseorder`) | 31,668 | 1 | none
18 | sale order | 29,496 | 1 | none
18 | invoice (`account.report_invoice_with_payments`, and the bound `account.report_invoice`) | 29,628 each | 1 | none
18 | RFQ | 28,566 | 1 | none
18 | purchase order | 30,876 | 1 | none
19 | sale order | 29,542 | 1 | none
19 | invoice (`account.report_invoice_with_payments`) | 28,881 | 1 | none
19 | RFQ | 28,699 | 1 | none
19 | purchase order | 30,725 | 1 | none
```

On 16 the invoice report stores, so the test also checked `stored` on the first render, the
copy on the move, `source=attachment` with `checksum_ok` 1 and `auto` reading it; on the
others `source=attachment` is `refused/no-stored-copy` saying the report stores none and
`auto` renders. Printed titles: `Quotation # S...` becomes `Order # S...` after `action_confirm`;
`Request for Quotation P...` becomes `Purchase Order # P...` after `button_confirm` (all three
series).

Findings:

- A report with `attachment` set and `attachment_use` off (the invoice on 16) stores its copy
  on the first render only; Odoo makes none while one exists and does not refresh it, so a
  second render's row has no `stored` and `source=attachment` returns the first print. OPS.md
  and the guide say so; `Report.pm` is unchanged.
- 18 binds `account.report_invoice` to the Print menu and not `account.report_invoice_with_payments`;
  the test prints both there.
- `sale.order.action_cancel` of a confirmed order returns Odoo's cancel wizard and cancels nothing unless the context has `disable_cancel_warning` (seen on 16 and 18). The two earlier runs (a first 16 run that failed on a test bug, and the first 18 run) therefore left a confirmed order each; the test now passes the context, and the leftovers were removed by hand, with their stamped partners and products: 16 sale order 76, partner 158, product 63; 18 sale order 17, partner 63, product 21.
- A posted invoice put back to draft, cancelled and unlinked is deleted on 16, 18 and 19.

What stays: nothing. Each final run printed `LEFT <series>: nothing`: the posted invoice was cancelled and then deleted, so no cancelled invoice, archived partner or attachment remains on 16, 18 or 19 (sequence numbers consumed stay consumed).

Offline: `t/48-core-report.t` 162 (a posted invoice on the fake, its report storing under a
name from the record, found by name, the second render naming none), whole suite recorded below.
Whole offline suite after this piece: 69 files, 3728 tests, green (the live files skipping).

## 2026-10-15 - after the fourth try-out: the guide, the tool and the package (0.17), offline

`docs/specs/guide-5.md`. No live run: the piece is the guide, one tool change and the package; the operations the guide
names for the documents (`sale.confirm` and the rest) are the other piece's and are proved by its own file.

- `oom-mailshot cleanup` with nothing to do (a stamp that matches nothing, no catcher mail): `--check` and the plain form
  alike print `would do nothing`, no `then:`, `result.then` empty, exit 0, and the plain form is not refused
  `needs-approval`. With something to do both are unchanged (`t/46`: the plain form still refuses, now on seeded data).
- `t/47` follows the guide: the cap rose to 860 lines (the guide is about 800), the six hold rows are tabled by the other
  specs' names (`hold/already`, `hold/state`, `hold/state-field`, `hold/unknown-sale`, `hold/unknown-purchase`,
  `hold/unknown-move`; taken on trust until the merge), the packaging lines name the use case's install line and the
  compress exclusion, and the guide's sentences on the shipped path, the composite key, the state operations, the draft's
  stored copy, the actor, the revert order and doctor's paths are asserted.
- Packaging: `./scripts/build-deb.sh` then `./scripts/check-deb.sh` (see the report of the piece for the result).

Offline: `t/46` 337, `t/47` 334; whole suite 69 files, 3839 tests, green (the live files skipping).
## 2026-10-15 — primitives-4 (0.17): kinds and fixes, failed-apply lines, notes, names=, draft copy, composite key

Target: the local odoo-cluster instances demo16 (Odoo 16) and demo (Odoo 19), through their TLS proxy, with the
`tmp/ops-local<S>.conf` configs of the main checkout (writes allowed). 17 is not reachable (it shares the host's one
spare name with 18); 18 was not run for this piece. Stamps: fresh per run (`OOMI...` for t/96, `OOMM...` for t/85,
`oomR...` for t/48); every run removed what it made (t/48 printed `LEFT 16: nothing`; t/96 leaves its partners and
products by design, which were removed by hand afterwards on 16 and 19 and verified gone).

Offline: whole suite 69 files, 3771 tests, green. New or extended: `t/17-core-import.t` 80 (the usage kinds and fixes,
a composite key on the fake: two lines of one order, the scoped `existing records considered`, `unique_by` re-check at
apply, `no-key` naming the empty field), `t/44-cli-ergonomics.t` 255 (a failed change: the `failed:` line, one line of the
message, the `fix:` naming `resume`, the cancel-first sentence, `failed_changes` in `--json`; a test operation
`test.fail` in `t/lib/Odoo/Test/Ops/Fail.pm`), `t/42-mailing.t` 427 (the two plan notes, `names=` and its refusals),
`t/48-core-report.t` 172 (the draft note, `stored_at`).

Live:

```datatable
columns: Series | file | tests | result
widths: 1.5cm | X | 2cm | 2cm
bold: 1
---
16 | `t/85-mailing-live.t` (the untested-send note, the own-mailbox note, `names=` on real contacts) | 226 | pass
16 | `t/48-core-report-live.t` (a draft invoice's stored copy, `stored_at`, the note, posting) | 139 | pass
19 | `t/48-core-report-live.t` (the draft block skips: the invoice report stores no copy on 19) | 126 | pass
16 | `t/96-core-import-live.t` (sale order lines by `order_id,product_id`) | 40 | pass
19 | `t/96-core-import-live.t` | 40 | pass
```

Findings:

- A draft invoice rendered on 16 stored a copy (`stored_at` on the row); after `action_post`, `source=auto` returned
  that same attachment, created three seconds before the record's last write: Odoo does not refresh the copy after
  posting (MAPPER-SPEC section 9). On 18 and 19 the invoice report stores nothing, so there is no copy to be the
  draft's.
- The composite key was half there: the plan already joined a composite key for the existence index, but a row's many2one
  part was compared as a name against Odoo's id (a many2one key never matched), the existence search read every record of
  the model, and `unique_by` carried only a single char key. All three are made in this piece.
- `t/96` had one failing check before this piece (`oom-ops approve` prints a hint line before the record unless
  `--json`; the test decoded the whole output): the test now passes `--json`.
- t/96 does not clean up its partners, products and tag; the stamp is `OOMI<digits>`.
## 2026-10-15 - documents: confirm, cancel, post and the state holds (0.17), live on 16, 18 and 19

`docs/specs/documents-pack.md`: sale.confirm, sale.cancel, purchase.confirm, purchase.cancel,
account.post, account.cancel and account.draft; the `state` hold on the revert of a create; the
`state-field` hold of core.import. A state is changed through Odoo's own action, never written.

Offline: `t/49-documents-pack.t` 474 tests on a fake 16, 18 and 19 that keeps the state rules of the
source (`t/lib/Odoo/Test/DocumentsFixture.pm`). Whole offline suite: 71 files, 4239 tests, green (the live
files skipping).

Live: `t/49-documents-pack-live.t` through the API-key configs (an action needs no web session),
`./scripts/live-proof.sh <S> t/49-documents-pack-live.t t/48-core-report-live.t`, each series on its own
fresh stamp (`oomD<n>` for t/49, `oomR<n>` for t/48):

Series | t/49-documents-pack-live.t | t/48-core-report-live.t | LEFT
--- | --- | --- | ---
16 | 108/108 | 133/133 | nothing
18 | 110/110 | 144/144 | nothing
19 | 111/111 | 128/128 | nothing

17 is not probed (it shares the host's one spare name with 18). `t/48-core-report-live.t` confirms its
sale order and purchase order and posts its invoice through `sale.confirm`, `purchase.confirm` and
`account.post`, so it proves them beside the reports.

What t/49 proved on each series (facts with their evidence are in MAPPER-SPEC section 9):

- Each operation's transition with the state read back (`verified`), by id and by `name=`; the plan
  writes no state (its only change is the action); the plan carries the effects of the model.
- Holds: `already` for each operation, `state` naming the state and the operation that gets there,
  `posted` for `account.cancel` of a posted move, `unknown-<model>` for a name nobody has; `locked` on
  18 and 19 (sale) and 19 (purchase) holds `state` before Odoo is asked, and Odoo's own refusal was
  seen. `ambiguous` and `to approve` are offline only.
- Effects: a sale confirm made the deliveries (16: a pick and an out; 18 and 19: one), none for the
  service line, no invoice; a purchase confirm made a receipt and added the vendor's price line, which
  stays after the undo; a post took the number; the cancel of an order cancelled its deliveries and
  receipts.
- Undo by `Runner->revert_plan`: a confirm returns to draft (its deliveries cancelled, not restored), a
  cancel returns to draft, a post returns to draft keeping the number, `account.draft` of a posted move is
  undone by posting again under the same number, and of a cancelled move by cancelling again.
- The wizard: 16 and 18 return `sale.order.cancel` and cancel nothing without
  `disable_cancel_warning`; 19 has no wizard.
- The revert hold: a purchase order a `core.import` run created and `purchase.confirm` confirmed is held
  `state` with `purchase.order N is in state purchase; Odoo deletes an order only from cancel: oom-ops
  run purchase.cancel --set order=N`, no delete planned; after `purchase.cancel` the revert deletes it.
- The import hold: a `core.import` row that sets `state` on `sale.order`, `purchase.order` or
  `account.move` is held `state-field` naming `sale.confirm`, `purchase.confirm`, `account.post`; the
  same row without `state` is a create.

Findings:

- The spec says a sale order is deleted from `cancel`; the source (16, 18, 19) deletes from `draft` or
  `cancel`, so the sale.order behaviour says `draft`, `cancel` and the revert of a created draft order
  deletes without a hold. Purchase deletes from `cancel` only; an account move from `draft` or `cancel`.
- 18 and 19 keep a sale order's lock in the `locked` flag (no `done` state on 18 either); only 16 has the
  `done` state. 19 purchase orders have `locked`; 16 and 18 purchase keep `done`.
- A purchase order's receipt, and a sale order's deliveries, stay (cancelled) after the order is deleted,
  and they hold the product: it cannot be deleted while a stock move of it exists
  (`stock_move_product_id_fkey`). The test deletes the cancelled pickings first.
- The spec names the change bucket and one hold both `state`; `t/99-declared-buckets.t` refuses a name
  that is a bucket in one plan and a hold in another, so the change bucket is `transition` and the hold
  stays `state`.
- A killed run (my own, on 16) left a t/48 partner and its documents; they were removed by hand with a
  script under tmp/ (stamp `oomR2094227`).

What stays: nothing. Each run printed `LEFT <series>: nothing` (orders cancelled before they were
deleted, their cancelled pickings deleted, invoices put back to draft and deleted, the stamped products
and partner deleted). Sequence numbers an invoice consumed stay consumed. The accidental leftovers of the
early runs of this piece (archived products with a stock move) were deleted with their cancelled moves
and pickings.

## 2026-10-16 - after the fifth try-out: the guide and the use case (0.18), offline

`docs/specs/guide-6.md`. No live run: the piece is the guide, the documents use case and `t/47`; the behaviour it
describes is built by `runner-3` and `primitives-5` and proved by their own files.

- Guide: the revert walk (lines with the parent's `state` hold, headers, then product and partner archived with
  `core.archive`, the archived end state said plainly), the run states `failed`, `partly-applied` and `nothing`, the
  resume marking the original `reverted`, `withdraw` of several runs, the volatile counters, `core.read`, the
  transition line, `core.skeleton` with `out=`, `stored_name`, the clause on `existing records considered`, the
  duplicate product, the state operations as live on 16, 18 and 19, doctor's `tls.chain` on an internal CA.
- `t/47`: the line cap rose to 880; the rows `hold/unknown-record`, `hold/no-active-field` and `refused/exists` are
  tabled on the other specs' names (taken on trust until the merge); eleven sentences of the new text are asserted.
## 2026-10-16 - after the fifth try-out: the runner and the registry (0.18), live on 16, 18 and 19

Spec: `docs/specs/runner-3.md` (items 1, 2, 3, 4, 8). Offline: `t/50-runner-3.t` (44 checks: the parent hold on the three line models, the volatile counters, `failed` and `partly-applied`, the resume marking the original, the `nothing` state), `t/31`, `t/32` (several withdrawals, `--all`, approve and apply of a nothing run), `t/44`; the whole suite green. Live: `t/49-documents-pack-live.t` gained the line reverts and the partner revert, run by `./scripts/live-proof.sh <S> t/49-documents-pack-live.t`.

```datatable
columns: Series | Checks | Result | Left on the instance
widths: 1.5cm | 2cm | 2cm | X
bold: 1
---
16 | 127 | pass | nothing
17 | - | not probed (unreachable) | -
18 | 129 | pass | nothing
19 | 130 | pass | nothing
```

What the live run showed, on each series:

- A line a run created on an order or move: the revert holds `state` while the parent is confirmed or posted, with `<model> <id>: its <noun> <name> (<parent id>) is <state>; Odoo deletes a line only from ...: oom-ops run <op> --set <noun>=<parent id>`; Odoo itself refuses the raw delete (16: "You can not remove an order line once the sales order is confirmed", "Cannot delete a purchase order line which is in state 'Purchase Order'", "You cannot delete an item linked to a posted entry."; 18 and 19: "Once a sales order is confirmed, you can't remove one of its lines ...", the same purchase text, "You can't delete a posted journal item ..."). After `sale.cancel`, `purchase.cancel` or `account.draft` the revert plans the delete and it applies.
- A partner an invoice was posted to has `customer_rank` 1 (0 when made); its revert is no longer held `changed-since` on it, and with the cancelled invoice deleted the revert deletes the partner.
- A probe on a stamped partner (not a test file) read every stored scalar field of the partner and of a goods product before and after a sale confirm, a purchase confirm, an invoice creation and an invoice post: the only change on the partner was `customer_rank` 0 to 1 at the post (plus `write_date` on 19); the product changed only in `write_date` after a purchase confirm. The fifth try-out put the rank bump on `sale.confirm`; the source (`account_move._post` -> `_increase_rank`) and the probe put it on posting.

What stays: nothing on any series (`LEFT <series>: nothing`). The probe's goods products on 16, 18 and 19 first stayed because their cancelled pickings held them (`stock_move_product_id_fkey`); they were deleted with those pickings by a cleanup script, and the probe partners were deleted.
## 2026-10-16 — core.archive, core.unarchive, core.read, stored_name, the transition line (0.18), live on 16, 18 and 19

Target: the local odoo-cluster demo instances for 16, 18 and 19 through the API-key configs (`./scripts/live-proof.sh <series> t/50-core-archive-read-live.t t/48-core-report-live.t t/49-documents-pack-live.t`). 17 is not probed (it shares its name with 18). Offline: t/50-core-archive-read.t (67), additions to t/23, t/36, t/43, t/44, t/48 and t/49.

- t/50-core-archive-read-live.t: 27/27 on 16, 27/27 on 18, 27/27 on 19, under a fresh stamp (`oomA` and six digits). Two partners (one the contact of the other) archived through `action_archive` (verified by the read-back of `active`, no write of `active` in the audit), read with `archived=1`, held `already` and `unknown-record`, brought back through `action_unarchive`, archived again and reverted (`undo-unarchive`, through `action_unarchive`); `core.read` by domain, by ids and by fields, a many2one as id and `<field>_name`, an unknown field and an unknown model refused by name. The partners were deleted at the end; nothing without the stamp was touched.
- FACT, 16, 18, 19: archiving a partner that has a contact through `action_archive` leaves the contact active (the contact is archived by its own change; the plan holds nothing back for it).
- FACT, 16, 18, 19: `res.country` has no `active` field, so `core.archive` holds it `no-active-field`.
- t/48-core-report-live.t: `stored_name` equals the stored attachment's name on 16, 18 and 19 (one added assertion; the run passes on all three).
- t/49-documents-pack-live.t passes on 16, 18 and 19 with the transition line in the plan (offline asserts the line; live runs the unchanged operations).
- Whole-run totals (the three files in one prove): 278 checks on 16, 283 on 18, 268 on 19, all passing.
## 2026-10-16 - a password-reset link becomes a credential: core.user reset-take and oom-accounts take-reset (0.18), live on 16, 18 and 19

Offline: `t/35-core-user.t` 111 (the plan from a fake reset page, GET and POST, csrf, the invalid-token page, the 19 form that names no user, the holds, the file, the journal), `t/38-accounts.t` 136 + the command block (config written, completed and refused, the then line, nothing printed), `t/47` the new rows, `t/99` the buckets and holds. The whole offline suite is green.

Live, `./scripts/live-proof.sh <series> t/35-core-user-live.t t/87-accounts-live.t`, gates `ODOO_OOM_LIVE_USER=1` and `ODOO_OOM_LIVE_ACCOUNTS=1` (set by the script):

```datatable
columns: Series | Result | Evidence
widths: 1.5cm | 3cm | X
bold: 1
---
16 | 152 of 152 | the reset link from `signup_url` and from the caught mail (the same token); taken under the key connection; second use held `invalid-token`; scratch config proved by the doctor (`auth.login` ok, uid of the user)
17 | not probed | the host's spare name is shared with 18
18 | 152 of 152 | no `signup_url` field: the link is the mail's (a server to the catcher made for the run); the rest as 16
19 | 150 of 150 | no `signup_url` field; the form names no user: `needs-login` without `--login`, the row's login proved by the sign-in; the rest as 16
```

Each run made a user under a fresh stamp (`core.user create`, an internal user with an email), sent Odoo's reset mail (`core.user reset`), took the link, and then deactivated and deleted the user and its partner.

Findings:

- `res.partner.signup_url` exists on 16 only. On 18 and 19 the field is gone (`Invalid field 'signup_url' on model 'res.partner'`; the source has the private `_get_signup_url` only), so the mail is the only carrier of the link there. The spec's "read the link from signup_url" holds on 16; the test reads the caught mail on 18 and 19.
- 19's reset form asks for the passwords alone: it does not name the user. `reset-take` therefore holds `needs-login` on 19 without a `login`, and the login is proved by the sign-in after the post. 16 and 18 name the user (read-only `login` and `name`).
- 18 and 19 of the local cluster had no usable outgoing mail server (18 none, 19 `smtp.example.invalid`). The tests add a server to `mailcatcher:1025` (lower sequence on 19) for the run and remove it; nothing stays.
- 16 consumes a token by clearing `signup_token`; 18 and 19 clear `signup_type`, and their token is a signed payload that also stops matching when the user signs in. Every series answers a used token `Invalid signup token` at the GET, so a used link is held `invalid-token` on all three. An expired token on 16 opens the form and is refused at the post, quoting the token (scrubbed in the journal).
- The doctor run on the scratch config reports the login over the user's password session on all three; its own exit is 2 on 18 and 19 because the mailing pack's profile is for 16 only. `take-reset` judges the take by the doctor's `auth.login` check, not that exit.
- `handover` prints no reset link, so the sentence the specification asked for in its output is in `perldoc oom-accounts` (take-reset) and the guide; no output of `handover` changed.

What stays: nothing (users and partners deleted, the test mail server removed, the caught mails deleted).
## 2026-10-16 - mailing as a mailing operator: named reads, a queue lookup that degrades, strict UTF-8 JSON, one pair per --set (0.19), live on 16

Offline: the whole suite is green, 4961 checks in 75 files. New or extended: `t/51-reads-name-fields.t` (2: the source of the operation layer, the tools and `bin/oom-ops` has 276 model calls and none without a field list; it fails when `Status` is made to pass `undef`), `t/42-mailing.t` (446: the fixture's fake refuses a field-less read and faults for `sale_invoiced_amount`; `mailing.status` reads beside it, by id, with traces and queue; `queue_due`, `queue` and `sent_from` degrade with the group named; the entities decode), `t/46-mailshot-tool.t` (351: prepare, test, send, watch, status, open-check as a user refused `ir.model.data`, `ir.cron`, `ir.cron.trigger`, `ir.mail_server`, `ir.config_parameter` and `mail.mail`), `t/44-cli-ergonomics.t` (313: a body with a middle dot, an e acute, a no-break space, a tab, a form feed, an em dash and an astral character round-trips through `--json`; the second pair after one `--set`), `t/37-doctor.t` (166: `probe.rights:<model>`). Sabotage runs: `Status` reading with no field list fails t/51 and t/42; `ordered_json` without `utf8` fails t/44 (Wide character); the `queue_due` call without its degradation fails t/46.

Live, `./scripts/live-proof.sh 16 t/85-mailing-live.t t/83-mailshot-tool-live.t` on demo16 (`mass_mailing`, `mass_mailing_sale` and `mass_mailing_crm` installed, Mailpit catcher), under fresh stamps:

```datatable
columns: Series | Result | Evidence
widths: 1.5cm | 3cm | X
bold: 1
---
16 | 391 of 391 | t/85 249 and t/83 142, including the operator blocks: a user made through `core.user` with `mass_mailing.group_mass_mailing_user` only, signed in by password, ran `mailing.status`, `mailing.status mailing=`, `mailing.preview`, `oom-ops run mailing.preview --json`, `core.doctor` and `oom-mailshot` test, send (queued), watch, status with traces and queue, open-check and the bin with `--json`; the user, its partner and the config copy were removed
17 | not probed | the host's spare name is shared with 18
18 | not run | the mailing pack has a profile for 16 only
19 | not run | the mailing pack has a profile for 16 only
```

Findings:

- The first run of the operator block faulted on `mail.mail` (`Administration/Settings`): `mailing.status queue=1` and the preview's check that the delivered mail still exists read it. Both now degrade like `queue_due` (a null and a note); the run then passed. A mailing operator reads `mailing.mailing`, `mailing.list`, `mailing.contact`, `mailing.trace`, `mail.blacklist`, `link.tracker`, `mailing.mailing.test` and `ir.mail_server`, and is refused `ir.model.data`, `ir.cron`, `ir.cron.trigger`, `ir.config_parameter`, `mail.mail` and `account.move`.
- The filing's first fault was not reproduced on demo16: a `search_read` of `mailing.mailing` with no field list, and one naming `sale_invoiced_amount` and `crm_lead_count`, both answered for the operator, because the computes of `mass_mailing_sale` and `mass_mailing_crm` run their reads as sudo in that build (source read in the container). The fault the marketing session saw is on 16.0-20250909 at office.example.com, which the build does not touch; the change is the one the filing asked for (named fields), tested offline against a fake that does fault there.
- The preview's `�` is the printer's: the rendered HTML carries U+00B7 and U+00A0, and `ordered_json` printed them with no UTF-8 layer. Fixed with `utf8` on the encoder; the entity decoding in the derived text is a second, separate gap: the old derivation decoded five entities by hand and left `&middot;` as written.

What stays: nothing on demo16 (the operator user and its partner deleted, the stamped records removed by the tests' own cleanup, the config copy and the password file removed).

## 2026-10-16 - a read refused on a field's compute names the field and reads the rest (0.20), live on 16

Reproduced first on demo16 (`tmp/repro-total.pl`, a user with only `mass_mailing.group_mass_mailing_user`, a draft mailing stamped `m5r-1016` on `res.partner` with the domain `[('invoice_ids.state', '=', 'posted')]`, both removed afterwards): reading `total` of that mailing faults with `You are not allowed to access 'Journal Entry' (account.move) records.`, alone and among the latest 20; of the 99 fields of `mailing.mailing`, each read on its own, `total` is the only one that faults; `search_read` of `subject,state,total` over 20 rows faults as a whole. So the filing's first guess was the cause. MAPPER-SPEC section 9 has the row.

Offline: the whole suite is green, 4989 checks in 75 files (`t/42-mailing.t` 480: three mailings with `total` refused on one, three rows, that one `recipients` null with `unreadable` and `unreadable_fields`, the other two with their total, a refused `subject` still faulting with the fix, `fields` on every read line of the audit and `refused_fields` on exactly the first, refused one, lists, contacts and the send plan beside a refused computed field, an access fault from any operation with a fix, the fix of an access fault the guard never saw, none made up for another fault, one a caller set standing).

Live, `./scripts/live-proof.sh 16 t/85-mailing-live.t t/83-mailshot-tool-live.t` on demo16:

```datatable
columns: Series | Result | Evidence
widths: 1.5cm | 3cm | X
bold: 1
---
16 | 398 of 398 | t/85 256 and t/83 142; the operator block makes a stamped partner-domain mailing, `mailing.status` with no filter as the operator returns it among its rows with `recipients` null, `unreadable.recipients` naming `account.move` and its groups, `unreadable_fields` `["recipients"]`, `recipients_now` given, and `mailing.status mailing=<id>` reads it; the mailing, the operator user, its partner and the config copy were removed
17 | not probed | the host's spare name is shared with 18
18 | not run | the mailing pack has a profile for 16 only
19 | not run | the mailing pack has a profile for 16 only
```

Findings:

- The fault is `total` and only `total`: `_compute_total` searches the mailing's target model with its domain as the reading user.
- Stored fields are never refused on their compute, so the helper tries only the non-stored fields asked, once each; a read refused for any other reason (a required field, a refusal no computed field explains) stays the fault, with the fix line.
- The audit line of the refused read is held until the helper has found which fields were refused, so it is written after the retry lines; its `ts` is the time of the read.

What stays: nothing on demo16.

## 2026-10-16 - a hold reads as English, the stored copy's row names its file (0.20), live on 16, 18 and 19

From the sixth try-out (docs/specs/primitives-6.md, items 9 and 3).

Offline: the state hold chose "an" for every noun and read "an move"; it now takes the article from the noun (`_with_article`). `t/50-runner-3.t` renders the hold of every behaviour file with an `unlink_requires` (header and line text, all series) and checks no `an` before a consonant and no `a` before a vowel, and that the noun is named. `t/48-core-report.t` checks `stored` and `stored_name` on the attachment row (a plain expression, a Python expression, the invoice) and the reworded note. Suite: 4858 checks in 75 files run; `t/46-mailshot-tool.t` check 101 fails on main as well (a plan made under that test's fixed clock of 2026-10-15 passes the 24-hour expiry of the real clock), unrelated to this change; every other file passes.

Live, `./scripts/live-proof.sh <S> t/48-core-report-live.t t/49-documents-pack-live.t`:

```datatable
columns: Series | Result | Evidence
widths: 1.5cm | 3cm | X
bold: 1
---
16 | 276 of 276 | t/48 report live and t/49: the attachment row carries `stored` and `stored_name` equal to the render row's, on the plain-name report, the expression report and the invoice
17 | not probed | the host's spare name is shared with 18
18 | 279 of 279 | the same
19 | 264 of 264 | the same
```

Findings:

- The unlink states in the behaviour files match the source of 16, 18 and 19; none changed. The sale header's "draft or cancel" and its lines' "draft or sent or cancel" are both right, because the two rules differ (MAPPER-SPEC section 9).
- The nouns in use are `move` and `order`; no file gave a noun that reads wrong.

What stays: nothing on the demo instances beyond the tests' own stamps (removed by the tests).

## 2026-10-16 - the seventh try-out's mailing items (0.21), live on 16

From the seventh try-out (docs/specs/mailing-6.md, items 12, 13 and 14).

Offline: `t/46-mailshot-tool.t` prepares a list whose contacts file holds a blacklisted address (exit 0, the `held:` line before `ids:`, `held` in `--json`, no line when nothing was held) and cleans up a stamp whose subscribe run named its list by id (the run is found by the records it touched and reverted, the contact it made is not deleted outright, a hand-made contact says `no mailing.subscribe run in this registry touched it`). `t/42-mailing.t` checks that an add reports the made row under `created` and an archived row made active again under `written`, and that a removal names its row under `written`.

Live, `./scripts/live-proof.sh 16 t/85-mailing-live.t t/83-mailshot-tool-live.t`: both files pass (405 checks), including the blacklist row under `created` (add), `written` (re-add of an archived row, removal) and a stamp cleanup that reverts a by-id subscribe run. Series 17 not probed (the host's spare name is shared with 18); 18 and 19 refuse the mailing pack by name.

Findings: the runner printed a `custom` change's id only under `custom:`; it now files it under `created` or `written` when the handler returns `reported`. Nothing on demo16 beyond the tests' own stamps.
## 2026-10-16 - the seventh try-out's core items: doctor on an uncovered series, the bound report, effects in the plan, the inbound note, the fields hint (0.21), live on 16, 18 and 19

From docs/specs/primitives-7.md, items 1 to 5.

Offline: `t/37-doctor.t` runs the fake on series 18 (the profiles of 18 for the packs that have them): `profile.mailing` is `info` (`not covered on 18: the mailing pack has a profile for 16 only; its operations are refused by name`), no `behaviour.mailing.*` line, no `fail`, exit below 2, `profile.stock` still a warning (`using 17`); on 16 the mailing pack is checked as before. `t/48-core-report.t` checks `stores_copy`, the single `note` (lowest action id among the bound) and the fix of `no-stored-copy` naming the storing reports of the model. `t/44-cli-ergonomics.t` checks the `standing:` line under the side-effects note, `--quiet` and `--json` against the fields hint. `t/45-runner-fixes.t` checks the revert's inbound walk with a transient model, an abstract one (no access rule), a refused real model (`access refused`) and a model that faults otherwise (`UserError`). Suite: see the commit; all files pass.

Live, `./scripts/live-proof.sh <S> t/48-core-report-live.t t/49-documents-pack-live.t` (and `t/84-runner-fixes-live.t` on 16):

```datatable
columns: Series | Result | Evidence
widths: 1.5cm | 3cm | X
bold: 1
---
16 | t/48 158, t/49 131, t/84 22: all pass | doctor checks the mailing pack; `account.move` reports: `report_invoice_with_payments` bound, stores, first; `report_invoice` bound, stores; `report_original_vendor_bill` bound, stores
17 | not probed | the host's spare name is shared with 18
18 | t/48 162, t/49 133: all pass | doctor: profile.mailing `info`, no behaviour.mailing lines, 0 fail (44 ok, 4 warn, 3 info), exit 1; `account.move`: `report_original_vendor_bill` bound, stores, first by id; `report_invoice` bound, stores nothing; `report_invoice_with_payments` unbound; no unreadable-model note on a partner revert
19 | t/48 145, t/49 134: all pass | doctor: profile.mailing `info` (the pack's profile is 16 only), 0 fail; `account.move`: `report_invoice_with_payments` bound, stores nothing, first; `report_invoice` bound, stores nothing; `report_original_vendor_bill` bound, stores
```

Findings:

- On 18 the revert of a partner named `hr.employee.base` unreadable, as an administrator, with the refusal `access refused`: it is abstract, and 16 and 18 carry no `abstract` flag on `ir.model` (19 does). The first build, which filtered only on `transient` and the flag, failed `t/49-documents-pack-live.t` on 18 for that reason. The walk now also leaves out a model whose read is refused and for which no `ir.model.access` rule exists at all. On 16, 18 and 19 the partner revert now carries no such note.
- Odoo orders a model's bindings by action id and a report has no `sequence`, so the report the Print menu offers first is the lowest id among the bound. For `account.move` that is not the same report on every series (see the table).
- `t/84-runner-fixes-live.t` check 11 expected `changed-since:` ahead of the hold's reason; the reason text has not carried that prefix since the hold wording changed, and the expectation is now the text itself. Not part of this item.

What stays: nothing on the demo instances beyond the tests' own stamps (removed by the tests; the live runs print `LEFT <S>: nothing`).

## 2026-10-16 - the eighth try-out's core items: doctor for a user without an administrator's rights, core.user create and password in one plan, the report before the file, the doubled word, mailshot in the matrix (0.22), live on 16, 18 and 19

From docs/specs/primitives-8.md, items 1 to 5.

Offline: the suite passes (76 files, 5359 tests). `t/37-doctor.t` refuses `ir.module.module`, `ir.config_parameter` and `ir.mail_server` to the fake: the module probes, `modules`, `write.base_url` and `write.mail_server` are `info` naming the model and `Administration/Settings`, `write.catchall` stays `skipped`, nothing else warns and the exit is 0. `t/35-core-user.t` plans a create and a password row for one login in one file (`create` 1, `password` 1; the password change carries `id_ref`, no id), applies it and the password authenticates, a re-run is `exists` and `unchanged`, other actions on the new login are held `unknown-user` saying to plan after the apply, and a plan refuses an `id_ref` nothing makes. `t/48-core-report.t` puts the file there first and still gets `no-stored-copy` (a report that stores none, a record with none) and `needs-session`; `refused/exists` comes last. `t/45-runner-fixes.t` scans every hold in the source for a reason that opens with its own bucket and a colon, and `t/99-declared-buckets.t` prints each hold the suite plans as `<bucket>: <reason>` and checks the same; both caught `referenced` and `stale`, now fixed. `t/43-matrix.t` holds each `mailshot.*` cell on 17 to 20 to the grade of the mailing pack (`refused`, with its reason).

Choice for item 2: the password row depends on the create (plan-time dependency resolved at apply), not a refusal. A refusal would have needed a new `refused/two-plans` code, and `t/47` would then have wanted a row for it in the guide's error table, which this branch does not edit. A plan change carries `id_ref` (a custom change on a record an earlier change makes); `ref` may now be carried by a custom change that makes a record.

Live, `./scripts/live-proof.sh <S> t/48-core-report-live.t t/49-documents-pack-live.t t/35-core-user-live.t`, and the new `t/37-doctor-operator-live.t` where the instance has `mass_mailing`:

```datatable
columns: Series | Result | Evidence
widths: 1.5cm | 3cm | X
bold: 1
---
16 | t/48, t/49, t/35: 355 checks, all pass; t/37-doctor-operator-live.t 18 | t/35 plans the internal user's create and password in one plan and the new user authenticates; doctor as a user with the mass-mailing group only: 44 ok, 1 warn (tls.chain), 0 fail, 1 skipped, 12 info, exit 1; every other line is ok or info
17 | not probed | the host's spare name is shared with 18
18 | t/48, t/49, t/35: 361 checks, all pass | t/37-doctor-operator-live.t skipped: no mass_mailing group on this instance
19 | t/48, t/49, t/35: 343 checks, all pass | t/37-doctor-operator-live.t skipped: no mass_mailing group on this instance
```

Findings:

- The doctor test makes its operator with `t/lib/Odoo/Test/MailOperator.pm` under its own stamp (`p8d...`), writes the config copy beside the ops config as `ops-p8-doctor16.conf`, and removes the user, its partner and both files; the run prints the user and the config as removed.
- The only warn left for the operator is `tls.chain` (the local cluster's proxy certificate), which is the line the spec names.
- `t/35-core-user-live.t` expected the password row of a create plan to be held `unknown-user`; it is now a `password` change in the same plan, and the later password plan has one fewer change (`password` 1, `unchanged` 1).

What stays: nothing on the demo instances beyond the tests' own stamps (removed by the tests).
## 2026-10-16 - the eighth try-out's mailing items (0.22), live on 16

From docs/specs/mailing-7.md, items 1 to 5. Series 16 (demo16) only; 17, 18 and 19 are not probed for the mailing pack.

Offline, `./scripts/run-tests.sh --summary`: 75 files, 5193 checks, all pass. `t/42-mailing.t` (498) runs `mailing.send` with `now=1` against the fake that refuses `mail.mail` to the operator: applied, not failed, not verified, the note names `mail.mail` and `Administration/Settings`, the after-image is still read; the same send for a user who may read it is verified with no note; a send Odoo refuses (`action_send_mail`) still fails the change; `mailing.subscribe` holds the row that needs a new tag `tag-not-allowed` for the operator and plans `tag-create` for a user who may. `t/46-mailshot-tool.t` (423) covers `test` ending in `send` alone for the operator, `send --now` as the operator (exit 0, `note:` line, run `applied`), the FAILED apply's `fix:` and `then: oom-ops resume` lines, a prepare whose tags column is held, the `standing:` lines under `side effects:`, cleanup finding a `partly-applied` subscribe run, `--check` predicting `would hold list` and `would delete list ... named only by mailing ...`, and the run of another login kept with its owner named.

Live, `./scripts/live-proof.sh 16 t/85-mailing-live.t t/83-mailshot-tool-live.t`: both pass (429 checks: t/85 266, t/83 163). As a user with only the mass-mailing group, `mailing.send now=1` and `oom-mailshot send --now` are applied with exit 0 (verified 0, not verified 1, `note:` naming `mail.mail needs Administration/Settings`), the mailing is `done` with every reachable address sent, the run reads `applied`; `oom-mailshot test` ends in `send` without `--now`; `prepare` with a new tag in the tags column is held `tag-not-allowed`, exit 0, no tag and no contact made.

The try-out's leftovers (stamp `t8-1016`, the admin config, `oom-mailshot cleanup --stamp t8-1016 --check`, then `--yes`): the check no longer says list 186 is untouched; it names the `partly-applied` run `20261016170511-mailing.subscribe` as made by `t8-1016-op@example.com`, whose journal an administrator's config cannot revert, and says `would delete list 186 (t8-1016 List) outright (... named only by mailing 429, 430, stamped ...)`. `--yes` deleted list 186 (`mailing.delete`, `force_for` 429 430: applied, verified 1); mailings 429 and 430 stayed archived and lost the list; the run stays `partly-applied`. Nothing else of the stamp was left to remove.

Findings:

- `send --now` read `mail.mail` in `Odoo::Ops::Mailing::Send::apply_custom`, in the `search_read` of the mailing's outgoing mails that precedes `process_email_queue`, not in the read-back (the read-back reads `mailing.mailing`). The push is wrapped in the pack's `denied` helper, so only an access refusal is dropped.
- A journal is bound to the login that wrote it (`Runner::revert_plan` compares url, db and login), so an administrator's cleanup cannot revert an operator's run. The tool says so and removes the stamped list outright instead; reverting the run itself needs the operator's login, or a decision that a revert may cross logins on one server (left open).
- Odoo 16's `contact_list_ids` is a plain many2many (`mail_mass_mailing_list_rel`), whose rows cascade, and `mailing.list` has no `unlink` guard (source 16.0): deleting a list a mailing names is allowed and the mailing keeps its subject, body and traces.

What stays: nothing on demo16 beyond the tests' own stamps and the archived mailings 429 and 430 of `t8-1016`.

## 2026-10-16 - an administrator may undo another user's run on the same instance (0.22), live on 16

From docs/specs/runner-4.md (owner ruling 2026-10-16: "yes, admin can reverse user change"). Series 16 (demo16) only; 17, 18 and 19 are not probed for it.

Offline, `./scripts/run-tests.sh --summary`: 77 files, 5488 checks, all pass. `t/50-runner-4.t` (33, new) runs on the fake: a journal of login A reverted by login B with `base.group_system` is planned with the note `this run was applied by alice; you revert it as an administrator (bob)`, applied, the original reads `reverted`, the revert's run record carries `reverted_for`, and each unlink's audit line names `login` bob and `for_login` alice; the same by a login without the group is `refused/instance` with the fix line that says an administrator's config may revert it, and an answer from `has_group` that cannot be had counts as no; a different db or url is refused for an administrator (who is not even asked) on `revert` and `resume`; `resume` of another login's ordinary apply is refused, administrator or not; `resume` of another login's revert is planned by an administrator (with the note) and refused to a login without the group. The fake's `has_group` answers only for `base.group_system`, so a wrong argument shape fails the test. `t/46-mailshot-tool.t` (435) gains the case of an administrator's `cleanup` of an operator's `partly-applied` subscribe run: `--check` says `would revert`, not `would keep revert`, and does not delete the list outright; `cleanup` reverts it, the run reads `reverted`, the revert's record carries `reverted_for`; the existing case (no group: kept with the owner's name) is unchanged.

Live, `./scripts/live-proof.sh 16 t/85-mailing-live.t t/83-mailshot-tool-live.t`: both pass (441 checks: t/85 274, t/83 167). In `t/85` the mailing operator makes a `mailing.subscribe` run under the stamp, the admin config plans its revert with the note naming the operator's login, applies it, the operator's run reads `reverted`, the revert's record carries `reverted_for` (the operator's login) and the list is gone. In `t/83` the operator makes a stamped subscribe run and the admin's `oom-mailshot cleanup --check` says `would revert` for it (three revert lines, none kept), and `cleanup` reverts it, prints the note, and the operator's list is gone.

The try-out's leftover (`/srv/projects/odoo/oom/tmp/ops-local16.conf`, run `20261016170511-mailing.subscribe`, stamp `t8-1016`): `oom-ops revert --check` as the admin config was planned (it was `refused/instance` before) with the note `this run was applied by t8-1016-op@example.com; you revert it as an administrator (admin)`, and holds its one change, `changed-since: mailing.list 186 is already gone` (the 0.22 cleanup had deleted the list outright). The run has nothing to undo, so `revert` recorded `20261016183835-revert` as `nothing` (closed, nothing written, nothing applied) and the subscribe run still reads `partly-applied`, not `reverted`.

Findings:

- The first live try of the check on the leftover was refused: `has_group` was sent its argument wrapped one list too deep, which the fake had accepted. The fake now answers only for `base.group_system` as a bare string, as Odoo 16 takes it.
- A revert whose every change is held because the record is already gone leaves the original run `partly-applied` for good. Left open: whether "already gone" should count as undone.

What stays: nothing on demo16 beyond the tests' own stamps; the leftover's records were already gone and none was touched.

## 2026-10-16 - the mailing pack and oom-mailshot held to their purpose (mailing-8), live on 16

From docs/specs/mailing-8.md. Series 16 (demo16) only; 17, 18 and 19 are not probed for it.

Offline, `./scripts/run-tests.sh --summary`: 77 files, 5495 checks, all pass. `t/42-mailing.t` (499) pins the subscribe plan's `input_count` as the rows of the file with the new list a support change, the `tag-not-allowed` reason without group names, and a refused computed field as null on every row with Odoo's text on every row (`mailing.status`, `mailing.lists`). `t/46-mailshot-tool.t` (438) pins `test` always ending with `then: ... send` and no `send_now` in `--json`, `prepare`'s `held:` line with each reason as the hold wrote it, `cleanup --check` planning the deletion of a stamped list with no prediction, `cleanup` carrying on past `mailing.delete`'s `in-use` hold and the runner's `refused/instance` for a run of another login, printing each with its `fix:` and exiting 1.

Live, `./scripts/live-proof.sh 16 t/85-mailing-live.t t/83-mailshot-tool-live.t`: both pass (440 checks: t/85 274, t/83 166). As a user with only the mass-mailing group the tests still send with `--now` (applied, not verified, with the note), hold the new tag as `tag-not-allowed` and read `mailing.status` with a null and a note; as an administrator `cleanup` reverts the operator's subscribe run and removes everything of the stamp.

Findings:

- Items 11 to 14 of the ninth try-out are facts the output already states correctly: a held row makes no contact (11), a send whose push is unread is `not verified 1` beside `applied` (12), a cancel trace carries `mail_id` (13), an unfiltered `mailing.status` reads every mailing (14). The guide sentences are guide-10's.
- A run already reverted is not offered to `cleanup` again: its revert plan would hold every row `changed-since` (already gone), so the second cleanup stays quiet.

What stays: nothing on demo16 beyond the tests' own stamps.
## 2026-10-16 - core held to its purpose: facts instead of guesses, runs close, the ninth try-out's core facts (0.23), live on 16, 18 and 19

From docs/specs/primitives-9.md. Series 16, 18 and 19; 17 is not probed.

Offline, `./scripts/run-tests.sh --summary`: 77 files, 5513 checks, all pass. Changed or added: `t/50-runner-3.t` (a line's revert states its parent's state in a note and plans the delete; Odoo's refusal at apply fails the run and `resume` finishes it; a closed run is refused by `resume`, `revert` and a second `close_run`), `t/49-documents-pack.t` (the same for a purchase order and a sale order), `t/45-runner-fixes.t` (a refused model is named with Odoo's reason; a many2many reference names the records that hold it), `t/48-core-report.t` (no `stores_copy` or `note`; `attachment` is null when empty; `no-stored-copy` says what was found and its fix names `source=render` and no other report; an HTTP 400 and a 500 with Odoo's message are faults with that message and no fix, a 502 without one stays `transport`), `t/37-doctor.t` (`probe.rights:<model>` carries Odoo's refusal text; the mailing pack on 18 is `info` through its own `ready`), `t/36-core-attach.t` (the revert hold of an attachment names its cause), `t/32-cli-runs.t` (`withdraw` takes `--run` only; `runs close` from `failed`, `partly-applied` and `partly-reverted`, refused from `planned` and `applied` with the fix, `usage` for an empty reason or an unknown run, a closed run left out of `runs` and shown by `--state closed` and `--all`, `apply` of it refused `closed`), `t/47-agent-guide.t` and `t/99-declared-buckets.t` pass.

Live, `./scripts/live-proof.sh <series> t/48-core-report-live.t t/49-documents-pack-live.t t/50-core-archive-read-live.t`, and on 16 also `t/84-runner-fixes-live.t` and `t/37-doctor-operator-live.t`: 16 passes (370 checks in five files), 18 passes (328 in three), 19 passes (312 in three).

- `t/49-documents-pack-live.t`, the line walk on 16, 18 and 19: the revert of a line of a confirmed sale or purchase order and of a posted move plans the delete with the note naming the parent's state; Odoo refuses it at apply (the words are in MAPPER-SPEC section 9); the run reads failed; `sale.cancel`, `purchase.cancel` or `account.draft`, then `resume`, deletes the line. The same for a confirmed purchase order created by `core.import`.
- `t/48-core-report-live.t`: a report with `attachment` set and a template that lacks the article attributes answers HTTP 400 on 18 (16 the same as 2026-10-15) and HTTP 422 on 19; `core.report` raises a fault carrying Odoo's message, with no fix. `core.reports` rows carry `binding`, `attachment` (null when empty) and `attachment_use`.
- `t/37-doctor-operator-live.t` on 16: as a mass-mailing operator `doctor` prints one `probe.rights:<model>` line for each of its four models, three `info` with Odoo's text and one `ok`, and exits 1 for `tls.chain` only.
- The inbound-reference walk on 16 and 18 names `hr.employee.base (access refused)`, a model Odoo has no flag for and this user may not read; 19 flags it abstract and the walk skips it.

The eighth try-out's leftover run `20261016170511-mailing.subscribe` on demo16 (stamp `t8-1016`) was `partly-applied`; `oom-ops runs close` with the reason `list 186 was deleted by cleanup; nothing left to undo` records it `closed` (`was: partly-applied`). Its folder, journal and touched record are unchanged and nothing went to Odoo.

What stays: nothing on the demo instances beyond the tests' own stamps.

## 2026-10-16 - the HR survey's wrong facts: empty values, ambiguous lookups, booleans, rights, keys (primitives-10), live on 16, 18 and hr18

From docs/specs/primitives-10.md. Series 16 and 18, and hr18 (Odoo 18 with the HR modules); 17 and 19 are not probed.

Offline, `./scripts/run-tests.sh --summary`: 80 files, 5683 checks, all pass. New: `t/52-empty-and-ambiguous.t` (106: an empty value reads undef through the model, a record and `core.read`, a string "0" and a number 0 do not; a revert writes an empty char, html, date and selection back empty and reads the 0 of an old journal as empty; a looked-up name matching several records is held `ambiguous` with the ids; a JSON true or false is a boolean and a wrong-typed value names the type; a datetime and a date are keys) and `t/53-core-rights.t` (6: the chains by group name). Changed: `t/06`, `t/13` and `t/17` pinned `0` for an empty value and now pin undef; `t/15` and `t/26` prime the field types so the read is the last request; `t/21` reads a lot with `// 0`; `t/23` (a required field with a default is not `REQUIRED`), `t/43` (the not-probed example is `crm.assign`), `t/50` (the journal labels `archive` and `unarchive`). The fake stores a number written to a char as its text and clears a char or date only for false or null, as Odoo does, so a test that wrote `0` for an empty field now fails.

Live, `./scripts/live-proof.sh <series> t/96-core-import-live.t t/50-core-archive-read-live.t t/54-empty-values-live.t`: 16 passes (108 checks: t/96 40, t/50 27, t/54 41), 18 passes (103: t/96 40, t/50 27, t/54 36). `./scripts/live-proof.sh hr18 t/54-empty-values-live.t` passes (59). `t/54-empty-values-live.t` is new: a stamped (`p10-1016`) partner is made with a JSON true for `is_company`, its empty `function`, `phone`, `comment`, `parent_id` (and `date` on 16) read null through `core.read` and the model, a write over them is reverted and they read null again, a string "0" reads "0" and its revert leaves the field null, `core.archive` and `core.unarchive` journal `archive` and `unarchive`, `core.rights` prints no Perl reference and `core.whoami` answers, and the partner's create is reverted (deleted). On hr18 a stamped `hr.employee` has `mobile_phone`, `departure_description` and `birthday` filled and reverted (null again), the skeleton marks `resource_id` `REQUIRED` and none of the four required fields that have a default, `hr.employee.skill` with `skill_level_id` `Expert` is held `ambiguous` (ids 11 and 15), an `hr.attendance` is made keyed on `employee_id,check_in` and a re-run is all `unchanged` (also with a `T` separator), and the attendance and the employee are reverted.

Findings:

- The survey's `0` for an empty field was the transports' decoding of `false` (a boolean decodes as `0` or `1`); every read passes `Odoo::Client::execute_kw`, which now reads a result of `read` or `search_read` by the field types and gives undef. Before, `core.import` and a dozen operations each guarded against a `"0"` of their own; those guards remain and are harmless except that a real "0" in a char reads as empty there (not changed here).
- The undo needed no change for a new journal (a before-image of null is written back as false); it reads a `0` as empty only for a journal written earlier. The live test would pass without that change, so the offline `t/52` pins it with a journal rewritten to hold `0`.
- `res.partner` has no `date` field on 18 (`core.read` refuses it by name); on 16 it does.
- The revert of a new `hr.employee` with no leave and no user deleted it on hr18. Odoo made a work contact `res.partner` named as the employee; it stays after the revert and the test removes it.
- hr.skill.level names: `Expert` is ids 11 and 15, `Advanced` 10 and 14 on hr18.
- Another agent ran `t/97-hr-actions-live.t` on hr18 during the last run; the two used different stamps and both passed.

What stays: nothing on 16, 18 or hr18 beyond the tests' own reverted stamps (checked on hr18 by name: no employee, attendance or partner with `p10-1016` remains).
## 2026-10-16 - Odoo's actions through core.action and core.wizard, with the HR behaviour files (actions-1), live on hr18, 16 and 18

From docs/specs/actions-1.md. Odoo 18 with the HR modules (hr18, the screenshot demo) for the HR methods; 16 and 18 for the sale, purchase and account path, which the change did not touch; 17 and 19 are not probed.

Offline, `./scripts/run-tests.sh --summary`: 79 files, 5883 checks, all pass. Added: `t/52-core-action.t` (297) on a fake: a listed method planned and applied with the state before and after, no write of the state, the apply scope; an unlisted, a private and a module-less method refused by name with the file in the fix; a window answer reported and not followed, with the wizard named; nothing and true; Odoo's refusal failing the change in its words; a stale plan refused; revert with an undo and without one; the same for `core.wizard` (values, context with `default_leave_id`, an undo of the target, `context_from_record` and several records); `describe` with and without a connection; the `state-field` hold for `state.field`, `state.also` and not for `written_by: write`; the 21 HR files, each with its module, state, actions, wizards and evidence. `t/47` and `t/99` pass (the error table has the three new codes, the guide stays under its length).

Live, `./scripts/live-proof.sh hr18 t/97-hr-actions-live.t`: 96 of 96, every record made under the stamp `act-1016` and removed (reverted, cancelled, deleted) except what Odoo keeps: the posted vendor bill and its reversal for each expense report posted, and the archived contact of the employee they were made for. `./scripts/live-proof.sh 18 t/97-hr-actions-live.t t/49-documents-pack-live.t`: 4 of 4 (a plain 18: `hr.expense.sheet` `action_cancel` refused `module-not-installed`, `hr_expense_cancel` not being installed) and 137 of 137. `./scripts/live-proof.sh 16 t/49-documents-pack-live.t`: 135 of 135.

Findings on hr18 (FACT lines of the run):

- `hr.leave` `action_approve`: confirm to validate, with the meeting and the first approver set; a second approve is refused `Time off request must be confirmed ("To Approve") in order to approve it.` and nothing changes. The revert plans `action_refuse` (the file's undo): validate to refuse. `action_reset_confirm`: refuse to confirm; it has no undo in the file, so its revert is held `irreversible`. `action_cancel` answers with the `hr.holidays.cancel.leave` window and the line says to use `core.wizard`; `core.wizard` creates the wizard and calls `action_cancel_leave`, and Odoo refuses `This time off cannot be cancelled.` because `can_cancel` needs the leave's employee to be the acting user (the acting user is the demo admin, whose own employee is another).
- `hr.leave.allocation`: `action_approve` confirm to validate, `action_refuse` (the revert), `action_set_to_confirm`.
- Expense: `hr.expense` `action_submit_expenses` draft to reported, answering with a window on the new report. The report: `action_submit_sheet` (approval_state none to submit, state draft to submit), `action_approve_expense_sheets`, `action_sheet_move_post` (state post: Odoo made and posted `BILL/2026/10/0004`), then the revert of the post, whose undo is `action_reset_expense_sheets`: state draft; Odoo posted a reversal and kept the bill and the reversal. `action_refuse_expense_sheets` answers with the `hr.expense.refuse.wizard` window; the wizard's `action_refuse` makes approval_state cancel and its revert resets the report.
- Payslip: `compute_sheet` draft to verify (a number taken from the sequence, 6 lines on the salaried structure), `action_payslip_cancel` from verify, `action_payslip_draft`, `action_payslip_done`; `action_payslip_cancel` of a done payslip is refused `Cannot cancel a payslip that is done.`; the revert of the confirm runs `action_payslip_draft`. The batch wizard `hr.payslip.employees` made one payslip for the employee in the batch; `close_payslip_run` and its revert `draft_payslip_run`.
- Appraisal `action_confirm` 1_new to 2_pending, reverted by `action_back`; timesheet sheet `action_timesheet_confirm`, `action_timesheet_done` and the revert `action_timesheet_draft`; applicant `create_employee_from_applicant` made an employee (the application stayed `ongoing`), `archive_applicant` answered with the `applicant.get.refuse.reason` window, the wizard with `send_mail` and no template was refused `Email template must be selected to send a mail` and with `send_mail` false refused and archived the application.
- `core.import` of `state` on `hr.leave`, of `approval_state` on `hr.expense.sheet`, of `state` on `hr_timesheet.sheet` and `hr.payslip` is held `state-field` and names `core.action`; nothing is written.
- A server boolean arrives as 1 or 0 on the JSON transports; `Odoo answered with true` is how a result of 1 is worded.
- A read of `id` alone answers for an id that was deleted; the test tells a record gone by reading `display_name`.

The survey's leave 100 (`hrs-1016 leave auto`, validate): `core.wizard` `hr.holidays.cancel.leave` was refused by Odoo `This time off cannot be cancelled.` (employee 26 has no login, so `can_cancel` is false). Its revert plan carried the note `hr.leave 100 is in state validate; Odoo deletes a time off only from confirm or cancel; state operations for hr.leave: core.action`. `core.action` `action_refuse` and `action_reset_confirm` took it to confirm and the revert of the survey's import run `20261016205227-core.import` deleted it, with its resource leave. The calendar event 124 that approving it made stays archived, as the survey left it.

What stays on hr18: the vendor bills and their reversals the expense reports posted (`BILL/2026/10/0001` to `0004` and `RBILL/2026/10/0001` to `0004`; Odoo keeps a posted entry and its reversal, and a number taken is taken), and their employees' contacts archived; the survey's other `hrs-1016` records as the survey left them.

## 2026-10-16 - the installed modules decide what applies (modules-1), live on hr18, 16 and 18

From docs/specs/modules-1.md. hr18 (Odoo 18 with the HR modules; no `mass_mailing`, `fleet` or `product_expiry`), the local 16 (`mass_mailing` and `product_expiry`, no `fleet`) and the local 18 (`product_expiry`, no `mass_mailing` or `fleet`); 17 and 19 are not probed.

Offline, `./scripts/run-tests.sh --summary`: 84 files, 6128 checks, all pass. Added: `t/55-modules.t` (128) on a fake with a module list: the six items (a model of an absent module in `core.read`, `core.import`, `core.skeleton`, `core.archive`, `core.action` and `describe`; a profile field of an absent module in `core.check` and `doctor`; a pack's own module before the series check; the pack OOM does not have; `list`, `describe` and `matrix` with `--conf` through the CLI; `doctor`'s `module.<name>` lines), the module table read once and only when asked, and the string "0" read as a value by the mailing, documents, CRM and comms code. The fake gained `no_such_model`: a model of a module the server lacks fails with a KeyError, not an access fault.

Live, read-only, `./scripts/live-proof.sh hr18 t/56-modules-live.t`: 35 of 35. `./scripts/live-proof.sh 18 t/56-modules-live.t t/48-core-report-live.t t/49-documents-pack-live.t t/50-core-archive-read-live.t t/97-hr-actions-live.t`: 367 of 367. `./scripts/live-proof.sh 16 t/56-modules-live.t t/48-core-report-live.t t/49-documents-pack-live.t t/85-mailing-live.t t/37-doctor-operator-live.t t/83-mailshot-tool-live.t t/91-comms-live.t t/54-empty-values-live.t t/50-core-archive-read-live.t`: 853 of 853; `t/95-usecases.t`, `t/92-partner-behaviour-live.t` and `t/50-core-archive-read-live.t` on 16 with the live config: 63 of 63. Nothing was written to hr18; the writing tests ran on 16 and 18 under their own stamps, and their LEFT lines say what stays.

Findings (FACT lines of the runs):

- hr18, `oom-ops doctor`: 68 ok, 4 warn, 0 fail, 10 info. `profile.stock` no longer fails: `profile.stock.lot.expiration  lot.expiration: not applicable here, module product_expiry is not installed` is `info` and the pack line counts it (`1 not applicable here`). `profile.mailing` is `info` `not applicable here: module mass_mailing is not installed`, in place of `not covered on 18`. The `module.<name>` lines replace the `modules` line and the `probe.module:*` lines: `module.fleet`, `module.mass_mailing` and `module.product_expiry` are `info` and name what makes them matter (`fleet.vehicle`; the mailing profile; the stock profile and `stock.picking`); the HR modules the behaviour files name (`hr_holidays`, `hr_expense`, `hr_expense_cancel`, `payroll` and the rest) are `ok`. The warnings are `tls.chain` (the proxy certificate expires within a day), `write.catchall` and `write.mail_server`.
- hr18, `core.read model=fleet.vehicle`: `refused/not-applicable`, exit 1, `core.read: model fleet.vehicle is not on this server: module fleet is not installed`. Over JSON-RPC Odoo answers `fields_get` of a model it does not have with a 404 `werkzeug.exceptions.NotFound`, which is not an access fault, so the refusal can say the model is absent. A model that nothing names (`no.such.model.mod1016`) is `refused/not-applicable` too: `no model 'no.such.model.mod1016' on this server (no installed module provides it, or this user may not read it)`.
- hr18, `mailing.lists`: `refused/not-applicable`, `the mailing pack is not applicable here: module mass_mailing is not installed`; no word of the series. On the local 18 the same; on 16 the pack answers.
- hr18, `oom-ops list --conf`: every `mailing.*` operation reads `not applicable here (module mass_mailing)`; `crm.inspect`, `stock.inspect`, `sale.confirm`, the `core.*` operations apply; then the `core.action` methods, with the five `hr.leave` actions and the rest of the HR files `applies`. On the local 18, which has no `hr_holidays`, the `hr.leave` actions read `not applicable here (module hr_holidays)`. `describe mailing.lists --conf` carries `here` and `module`; `matrix --conf` has a last column `here`.
- Plain 18 (`t/97-hr-actions-live.t`): `hr.expense.sheet` `action_cancel` is `refused/not-applicable` naming `hr_expense_cancel`, and `describe` says `not applicable here (module hr_expense_cancel)`.
- `core.check pack=hr` on hr18: `usage`, `no hr pack: OOM has no profile for hr; core.read, core.import and core.action reach its models`, exit 2.
- The old guards that read a string "0" as empty are gone from the CRM, mailing, documents and comms code; `read_group` now gives the group of an empty char, selection, many2one, many2many or one2many field as null (the CRM tag count's `(none)` group). `t/54-empty-values-live.t`, `t/85`, `t/83`, `t/49`, `t/91` and `t/95` pass on 16 as before.
- Three live tests held the old wording and were changed with the code: `t/48-core-report-live.t` (a server without `mass_mailing` says the module, not the series), `t/50-core-archive-read-live.t` and `t/97-hr-actions-live.t`.

Left on the instances by this run's own test: nothing.

## 2026-10-16 - the guide and the HR use case (guide-11), commands run on hr18

From docs/specs/guide-11.md. No new test; the quotes in `docs/AGENT-GUIDE.md` (section 4 and 4.1, the sentences of 1, 3, 5 and 6) and in `docs/use-cases/hr.md` are the output of these commands on hr18 (Odoo 18, the HR modules), stamp `g11-1016`, run through the worktree's `bin/oom-ops` with a copy of `ops-hr18.conf` (its own `runs_dir`, `actor = g11-1016`) and the plain 18 config `ops-local18.conf` for the refusals of a server without the HR modules. Approved and applied with `oom-ops approve` and `oom-ops apply`, each a plan read first.

- Reads: `core.read` of `hr.employee`, `hr.leave.type`, `hr.leave`, `hr.leave.allocation`, `hr.attendance`, `hr.contract`, `hr.payslip`, `hr.expense.sheet`, `hr.applicant`, `hr.employee.skill`, `hr.course.schedule`, `document.page.history`; `core.reports model=hr.payslip`; `doctor`, `list` and `describe core.action|core.wizard` for 28 models and wizards.
- Imports (all with keys and lookups that worked): employee (create, rerun unchanged, overwrite), leave and allocation (date key `employee_id,request_date_from`, rerun `unchanged: 2`), attendance (`employee_id,check_in`), timesheet sheet (`employee_id,date_start`), expense, candidate, applicant (create and a stage move), contract (create and `state` open), payslip (`employee_id,date_from`), appraisal, employee skill, course schedule, document page, badge. `--check`: the `state-field` hold on `hr.leave`, the `ambiguous` hold for the skill level `Expert` (11, 15), a JSON `true` for a boolean and `'maybe'` and `true` for a char refused `invalid` with the type named.
- Actions: leave `action_approve`, a second `action_approve` (Odoo: `Time off request must be confirmed ("To Approve") in order to approve it.`, the run closed with `runs close`), `action_refuse`, `action_reset_confirm`, `action_cancel` (window naming `core.wizard`); `core.wizard` `hr.holidays.cancel.leave` on a leave of the acting user's own employee (validate to cancel) and its revert (`action_reset_confirm`); the revert of an approve (`action_refuse`) and a revert refused `stale`; allocation `action_approve`; attendance `action_approve_overtime`; timesheet sheet confirm, done, draft; expense `action_submit_expenses` (window on report 16), sheet submit and approve (stopped there: `account_move_ids` empty) and the revert (`action_reset_expense_sheets`, draft); payslip `compute_sheet` (6 lines, `SLIP/044` taken) and `action_payslip_draft`; appraisal confirm and back; course `draft2waiting` and `back2draft`. Refused by name: `unlisted-action` for `write` and `_action_validate`, `unlisted-wizard` for `unlink`, `not-applicable` for `fleet.vehicle`, `mailing.lists` (`mass_mailing`), an unknown model, `hr.leave` on the plain 18 (`hr_holidays`); `core.check pack=hr` as `usage`. Checked and not applied (they mail, hire, or archive an application): `create_employee_from_applicant`, the applicant refuse wizard, the badge grant, the departure wizard; the `irreversible` hold of the revert of `action_reset_confirm`; the `unknown-record` hold.
- Reverts: every import run of the stamp, in reverse order; each deleted its records clean except the employee import (held `referenced`, below); leave 114 and allocation 41 were taken to `confirm` and `refuse` first, as their plan notes said.

Findings:

- A record an action makes is in no journal. `action_submit_expenses` opened report 16, and the revert of the expense import removed the expense and left the report; with the report standing, the revert of the employee import was held `referenced` (`1 hr.expense.sheet row(s) point at hr.employee 46 through employee_id with ondelete restrict`). `hr.expense.sheet` has no `active` field, so `core.archive` holds it. OOM has no operation that deletes a record an action made.
- The contact Odoo makes with an employee and with a candidate stays after the revert of the import, and so does the calendar event of an approved leave (archived by the refuse).
- On the plain 18 `doctor` says `info profile.mailing not applicable here: module mass_mailing is not installed`; the series refusal `not covered on 18` is read from the code and was not reached on any instance of the cluster.

Left on hr18 by this run: hr.employee 46 `g11-1016 Employee` (active; the `core.archive` of it was refused by this session's permission check), res.partner 98 and 99 (the contacts of the employee and the candidate), hr.expense.sheet 16 (draft, empty), calendar.event 137, 138 and 139 (archived), mail.mail 210 (outgoing, the appraisal mail; hr18 has no outgoing mail server), and the numbers `SLIP/044` and `EX0016` taken from their sequences.

## 2026-10-17 - the audit trail (audit-1), live on hr18, 16, 18 and 19

From docs/specs/audit-1.md. `t/58-audit-live.t` copies the ops config with `audit_log` (mode 0600, removed at the end) and runs a read, a plan, an approve, an apply, a revert and, where `hr_holidays` is installed, two `core.action` calls through it; it asserts the lines and their counts and that nothing from the rows appears in the file; a second copy at `audit_level = transaction` asserts a line per RPC call. Syslog is not tested live (the host's syslog is not a target); the offline `t/57-audit.t` mocks `Sys::Syslog`.

```datatable
columns: Instance | t/58 | Other files run | Result
widths: 2cm | 2cm | X | 2cm
bold: 1
---
hr18 (18) | 40 | t/97-hr-actions-live.t (93) | pass
16 | 31 | t/83 and t/85 (440), t/84, t/96, t/50 (90) | pass
18 | 31 | t/84, t/96, t/50 (68) | pass
19 | 31 | t/84, t/96, t/50 (68) | pass
17 | not probed | the host's one spare name is shared with 18 | not probed
```

- Core level on hr18 (session credential, `admin`, uid 2): the import wrote two partners and the apply line named both as `res.partner:ID`; the revert line named the same two; one plan line each for the import and the revert; no line per call. Who: `actor` is the config's (`actor_from: config`), `os_user` is the process's Unix user, `login`, `uid`, `host`, `pid`, `instance` (the config's `name`) and `db` are present.
- hr18: `core.action` `action_approve` then `action_refuse` on a leave made under the stamp: two `action` lines, the first with `state_before` `confirm`, `state_after` `validate` and the answer `hr.leave 122 (...): action_approve; state confirm -> validate; Odoo answered with true`. On 16, 18 and 19 `hr_holidays` is not installed and that part is not run.
- Transaction level: a read of `res.partner` is a `call` line with `service`, `model`, `method`, `op`, `outcome`, `ms` and `fields`, and the uid; the core `read` line is written as well.
- From the command line on hr18: `oom-ops --actor "Ann Lee" run core.read` wrote the `read` line and a `command` line with `actor_from: option`, 3 calls, exit 0; a usage error wrote its `command` line (`outcome: usage`, exit 2); `doctor` wrote its `read` line and a `command` line with 46 calls.

Findings:

- `oom-ops runs --actor X` is a filter that existed before the global option. The global `--actor` is taken before the command for `runs` (and anywhere for every other command), so `runs --actor X` still filters.
- At the `core` level a plain apply writes its first line at the end, so with `audit_required` a destination that fails during the apply is noticed at the next line written: at the `transaction` level at the next call, at the `core` level at the next event (an `action` change writes one as it is applied). The runner checks between changes, so the change that began is finished and read back.
- `t/83` and `t/85` on 18 and 19 print `skipped: mass_mailing is not installed` and then fail with `Bad plan. You planned 0 tests but ran 1`: they call `skip_all` after a test has run. Not part of this piece.

Left on the instances by this run's own test: nothing (the partners were reverted; the leave, its type, the employee and the login were deleted).
## 2026-10-17 - the records an action made (actions-2), live on hr18 and the plain 18

From docs/specs/actions-2.md. Offline: `./scripts/run-tests.sh --summary` passes (85 files, 6735 tests; `t/53-action-creates.t` is new, 49 checks).

Live, `./scripts/live-proof.sh hr18 t/97-hr-actions-live.t` passes (120 checks, among them the new ones on the made records of the leave approve, the expense submit and approve, the payslip compute and the batch wizard, the hire, and a hire from a candidate with no contact), left on the instance: nothing. `./scripts/live-proof.sh 18 t/97-hr-actions-live.t t/49-documents-pack-live.t t/96-core-import-live.t t/50-core-archive-read-live.t t/54-empty-values-live.t` passes (252 checks; on the plain 18 `t/97` runs its one block, 11 checks: submit, approve and reset of an expense report, left: nothing). 16 passes `t/49`, `t/96`, `t/50` and `t/54`; 19 passes `t/49`, `t/96` and `t/50` (`t/54` stops after its 30 checks at `Invalid field 'groups_id' on 'res.users'`, a 19 field the test names; not touched by this piece). 17 is not probed.

Findings (FACT lines and the probes, each the output of a scan of every stored model for `create_uid` = the acting user and `create_date` since the call):

- `hr.expense` `action_submit_expenses` made `hr.expense.sheet 20 (EX0020, draft)` on hr18 and a sheet on the plain 18; the revert plan holds `irreversible` and names it.
- `hr.applicant` `create_employee_from_applicant` made the employee only (the candidate had a contact); `hr.candidate` `create_employee_from_candidate` on a candidate with its contact taken off made the employee and `res.partner 136`. The employee's resource, resume line and calendar come with it and are not listed.
- `hr.leave` `action_approve` made `resource.calendar.leaves` and an `account.analytic.line` as the acting user. The calendar event named by `meeting_id` was made by the employee's own login (create_uid 32, the acting user is 2), so it is reported linked, not made in this call.
- `hr.expense.sheet` `action_approve_expense_sheets` made no journal entry on hr18, where the OCA `hr_expense_invoice` is installed and leaves it to the post; on the plain 18 it made one draft `account.move` (named by `account_move_ids`) and the reset deleted it. A company-paid report was refused by the plain 18 at approve (no payment method), so `account.payment` is not listed. The post was not run: posting stays behind `ODOO_OOM_LIVE_POSTS`; its entry rests on the source and the 0.24 run.
- `hr.payslip` `compute_sheet` made 6 `hr.payslip.line` rows; `action_payslip_done` made them again; the batch wizard made the payslip (`slip_ids`), its lines and a worked-days row.
- `hr.leave.allocation` approve, `hr.appraisal` confirm, `hr_timesheet.sheet` confirm and done, `hr.payslip.run` close made nothing beyond messages, activities and mail, so they list no `creates:`.
- The scan sees records of any process that works as the same login: a sibling test on hr18 added rows in the same seconds, which is why the line says "made by this login ... while the action ran" and no more.

Left on hr18 and the plain 18 by this run's own tests: nothing. An interrupted probe left stamped `act-1016` records on hr18 (a leave, contract, employee, login, two leave types, a contact), removed by hand through Odoo's own actions and deletes.

## 2026-10-17 - HR coverage on 18, part B: contracts, public holidays, bookings, timers, autodraft, attendance and the functions not yet tried (actions-3), live on hr18

From docs/specs/actions-3.md. Offline: `./scripts/run-tests.sh --summary` passes (89 files, 7265 tests; `t/60-hr-coverage.t` is new, 61 checks: the shipped behaviour files load and list what they say, every entry added here cites its live run, the refusals name the file or the module, the `creates:` words print, and `core.configure` reads a company-related setting from the company).

Live, `./scripts/live-proof.sh hr18 t/60-hr-coverage-live.t` passes (177 checks, stamp `hx2-1017`), left on the instance: nothing (the test sweeps the models it wrote to by the stamp and by the keys it used, and the two settings it changed are read first and set back). `./scripts/live-proof.sh hr18 t/97-hr-actions-live.t` still passes (120 checks) with the new `hr.applicant` entries and the `core.configure` change. `./scripts/live-proof.sh 16`, `18` and `19` with `t/89-migration-leftovers-live.t t/96-core-import-live.t` (the live files that run `core.configure` and `core.import`) pass, 79 checks on each; `core.configure`'s settings read was also probed on 16, 18, 19 and hr18 (`onchange` answers on each; the related field `company_name` came back from it).

Rows of the table and what each gave (FACT lines of the run; each is a row of MAPPER-SPEC section 9):

- Contracts: Odoo 18 moves the state by a write and by the cron `update_state`, so `state.written_by` stays `write` (an import wrote `open` -> `close` -> `open`, no hold). `action_update_overtime` and the renew wizard are listed; the wizard made a draft contract, named in the result. A write of `close` gave a contract with no end date the end date 2031-01-01.
- Public holidays: the model on 18 is `calendar.public.holiday` (`hr.holidays.public` is absent) and it has no validate method; the next-year wizard made the year, two lines and two calendar events, and refused a template with a 29 February line and a duplicate year in Odoo's words. The lines must be deleted before the year or their events stay (1120 stamped events were found and removed after the first runs of this test).
- Resource booking: four methods listed (`action_schedule` answers with a window; confirm, unschedule and cancel move the computed state); a booking is scheduled by writing `start`, inside the type's calendar hours (15:00 UTC is inside America/New_York hours, 10:00 UTC was refused).
- Timers: start and resume answer with the `hr.timesheet.switch` window; the wizard's `action_switch` made the running line. On hr18 it is refused while the acting user's employee has two placeholder timers (`2 running timers found`) unless `running_timer_id` is false, and with no line to copy `hr_timesheet_time_control_begin_end` makes Odoo answer `unsupported operand type(s) for +: 'dict_keys' and 'list'`. These two are Odoo's and the OCA's answers; OOM reports them.
- Timesheet autodraft: `action_autodraft_timesheet_sheets` made one draft sheet for two lines when the company setting is on and nothing when it is off.
- Attendance: no public state-changing method that `core.action` can call. Core's is private; the OCA `register_attendance` is a model-level method (the ids it is given as first argument make it fail: `takes 2 positional arguments but 3 were given`), which checked an employee in and out when called with the card code alone. Not listed; the file says why.
- Not tried before and now run: resume lines, shift planning (key `year,week_number`), candidate skills, a job's interview survey and the applicant's two survey methods, a leave type's settings, an accrual plan with its level and an accrual allocation, public holidays, two HR settings through `core.configure`, a `dms.file`, an employee's documents through `core.attach`, and an employee's DMS directory with `hr_dms_field`.
- Finding fixed (a wrong fact): `core.configure` planned `timesheet_sheets_autodraft: false` as `unchanged` while the company had it on, because `res.config.settings.default_get` leaves a field related to the company out. The plan now reads such a field from a new unsaved settings record (`onchange`); the first live run left the company's setting on, which the test then found and set back.
- Findings for the owner (not built): `core.action` cannot call a model-level (`@api.model`) method, so `register_attendance` and `dms.field.template.create_dms_directory` have no primitive; and `hr_dms_field` makes a directory for every employee anyone creates while a template for `hr.employee` exists.

Left on hr18 by this run's own tests: nothing. Removed by hand, through Odoo's own deletes, after interrupted runs: 1120 stamped `calendar.event` rows from the public-holiday lines, three stamped contacts, a stamped `dms.field.template` that was left for a few minutes (it makes a directory for every employee created while it exists, which a sibling run could have met), and a stamped CLI-documentation employee and its contact.

## 2026-10-17 - core.action calls a listed model-level method (actions-4), live on hr18

From docs/specs/actions-4.md. Offline: `./scripts/run-tests.sh --summary` passes (92 files, 7652 tests; `t/61-action-model-level.t` is new, 62 checks: the `on` and `params` keys and their config refusals, the refusals of `record`, `records`, a wrong count and a wrong type, a plan with no record, the `execute_kw` shape with no ids, the `made:` lines and the `no record made` and `nothing read back` lines, a dict and a list answer kept whole, a revert held `irreversible` naming what was made, a revert that plans the `undo` with the same arguments, and the audit line with `ids: []`, `args_count` and no argument value; `t/60-hr-coverage.t` checks the shipped `hr.employee` entry).

Live, `./scripts/live-proof.sh hr18 t/60-hr-coverage-live.t t/97-hr-actions-live.t t/59-hr-expense-flow-live.t` passes (417 checks, 204 of them in `t/60`, which has the new model-level checks under the stamp `ac4-1017`), left on the instance: nothing (`LEFT 18: nothing` in each file). `./scripts/live-proof.sh 16`, `18` and `19` with `t/89-migration-leftovers-live.t t/96-core-import-live.t` pass (79 checks on each) and with `t/48-core-report-live.t t/49-documents-pack-live.t t/50-core-archive-read-live.t` pass (323 on 16, 329 on 18, 313 on 19). 17 is not probed.

- `hr.employee` `register_attendance(card_code)` (OCA `hr_attendance_rfid`, `@api.model`, defined on `hr.employee.base`): `core.action` with `args=["<card code>"]` and no record checked a stamped employee in (`check_in`, `hr.attendance 379` made and named by the `made:` line) and, the second call, out (`check_out`, none made: `no record made in hr.attendance by this login while it ran`). A card no employee holds is answered by Odoo with `logged` false and `No employee found with card ...`, not refused. The same call with the ids first is Odoo's `takes 2 positional arguments but 3 were given`. The revert is held `irreversible`, naming the method and the attendance.
- `dms.field.template` `create_dms_directory` (OCA dms `dms_field`, `@api.model`, no arguments): `core.action` with `context={"res_model":"hr.employee","res_id":N}` made the employee's directory (`made: dms.directory 40`); Odoo answered the recordset as `dms.directory(40,)`. The template was created with `install_mode` (it then makes its own root directory, which the method copies; without one Odoo refused `A root directory has to have a storage.`), for an employee made before it, and deleted straight after the two calls. The second call for the same employee was Odoo's `There is already a linked directory created.`
- Refusals proved live: `record` for a model-level entry (`usage`, `takes no records`), a missing card code (`takes 1 argument (card_code: str), got 0`), a number for the card code (`argument 1 (card_code) must be str, got int`), an argument for `create_dms_directory` (`takes no arguments, got 1`).
- Not built: a model-level method of a module other than the two listed; no source showed another that the HR coverage needs.

## 2026-10-17 - Odoo's two-factor step through the session transport (session-2), live on 16, 18, 19 and hr18

From docs/specs/session-2.md. Offline: `./scripts/run-tests.sh --summary` passes (94 files, 7702 tests; `t/62-session-totp.t` is new, 49 checks against a fake HTTP server in the shape of `auth_totp`'s route: the pending answer, a call while pending, a wrong code then the right one, Odoo's rate-limit words passed through with every try reaching Odoo, remember and the trusted-device cookie on a later sign-in, a device Odoo does not trust, `resume_pending`, an expired pending session, a wrong password staying `credential`, the Context fault with its `fix:` line, and the audit lines with no password, code or device value in them).

Live, `./scripts/live-proof.sh <16|18|19|hr18> t/62-session-totp-live.t` passes on each (27 checks, stamp `s2-1017`): a stamped internal user is given two-factor through `auth_totp`'s own wizard (the secret went to a 0600 file under the runs directory and was removed), and the test signs in to `second_factor`, calls while pending (`second-factor-required`), gives a wrong code (`second-factor`, the pending sign-in stays open), completes through a resumed pending transport, reads as that user, signs out, signs in with `remember` (the `td_id` cookie returned and not kept), signs in again with the trusted device and no code, has the user revoke their devices (`revoke_all_devices`, with the identity check) and is asked for a code again, then checks the Context fault and `Context->complete_totp`. 17 not probed.

- Route and fields as found, all four: `/web/session/authenticate` answers `{uid: null}` with a `session_id` cookie for a right password with two-factor on; `GET /web/login/totp` serves the form with `csrf_token`; the POST takes `csrf_token`, `totp_token`, `remember` and answers 303 with a new `session_id`; a wrong code answers 200 with the form and `Verification failed, please double-check the 6-digit code`; the trusted-device cookie is `td_id`, read by Odoo at the GET of the form.
- Finding (a wrong fact fixed): on 16 a POST with `remember=1` and a User-Agent Odoo cannot place is HTTP 500 (`user_agent.browser.capitalize()` on None, in `auth_totp/controllers/home.py`); the transport posts a browser User-Agent with `remember`, the caller's own when it passes `user_agent`.
- Finding: removing the user fails on 16 while it has a trusted device (`auth_totp_device_user_id_fkey`: "another model requires the record being deleted"); an administrator cannot remove another user's devices. The user revokes them with `revoke_all_devices`, then the delete works. 18 and 19 deleted the user without that step.
- Finding: the sign-in without a code used to be a fault; callers that read it as one changed: `core.user` (reset-take proof, key mint, two-factor on) and `own_web_session` now die `second-factor-required` through `Odoo::Transport::Session::require_signed_in`, and `oom-accounts probe` reads the pending answer as before (`refused (second_factor)` in its report). `t/40-session-groups.t` and `t/87-accounts-live.t` assert the new answer.
- Also run with the new file: `t/35-core-user-live.t`, `t/83`, `t/85` (skipped: `mass_mailing` not installed on 18 and 19; it ran on 16), `t/87-accounts-live.t` and `t/48-core-report-live.t` on 16, 18 and 19; `t/97-integration-session.t` on 16.

Left on the instances: nothing (the stamped users were deleted; one archived user from the first run on 16 was removed by hand through Odoo's own calls).
## 2026-10-17 - API keys per person and for scheduled work (keys-1), live on 16, 18, 19 and hr18

From docs/specs/keys-1.md. Offline: `./scripts/run-tests.sh --summary` passes (94 files, 7671 tests; `t/62-keys.t` is new, 19 checks: the credential fault's `fix:`, a key in memory on 16 and 19 (never in the audit, run folder or report; the audit's `login` is that person), `core.whoami`'s `credential` and `keys` on 16, 18 and 19 with values absent and `keys_readable` 0 where Odoo refuses, and what `oom-accounts probe` reads of an archived login, an expired key and a deleted key).

Live, `./scripts/live-proof.sh S t/62-keys-live.t` (new, stamp `k1-1017-<n>`, seven users made with `oom-accounts` and removed with their keys and partners at the end) passes on 16 (75 checks), the local 18 (81), 19 (80) and hr18 (82). With it, `t/87-accounts-live.t t/58-audit-live.t` pass on 16 (with `t/83` and `t/85`: 633 checks in five files), 18 (199 in three files) and 19 (198 in three files). On hr18 `t/58` passes; `t/87-accounts-live.t` stops at its first line ("one of api_key, password, api_key_file required") because it builds its own client from the config's `api_key_file`, which hr18 (a password config) does not have, so it was not run there. 17 is not probed.

The seven facts (each a row of MAPPER-SPEC section 9; the FACT lines of the run):

- Archived: the login call answers false (`credential` fault, "authentication failed ... Odoo answered false and gave no reason"); a client already signed in is answered `Access Denied` on its next call, on twelve calls in a row. Active again: the same key works again.
- Groups removed: the key authenticates (same uid) and every model refuses it as access (`You are not allowed to access 'Contact' (res.partner) records.`), its own key rows included; `core.whoami` answers with `keys_readable` 0.
- Two-factor on: the key works for RPC; the same user's password opens no web session (`second_factor`).
- Expiry: no `expiration_date` on 16 (17 by source); from 18 the column is there and the one-day key made on 2026-10-17 expires `2026-10-18 00:00:00`; an expired key (made already past by a stamped system user) is refused as an archived login is. The daily cron "Base: Auto-vacuum internal data" is active; no key that expired before its last call was left on 18 or 19; on hr18 `ir.cron.method_direct_trigger` on it (no other expired key present) deleted the expired key; on the local 18 and 19 it was not triggered because other expired keys (8 and 9) would have gone with it.
- Revocation: `unlink` over RPC is refused for an administrator; the removal is `res.users.apikeys.remove` over a web session with the identity check, made here by a stamped system user for the administrator case and by the user for the other. A new sign-in is refused at once on all four. A client already signed in is refused on every call on 19. On 16 and on 18 and hr18 it is answered by any worker that checked the key before, until Odoo's caches clear (Odoo's `remove` clears none before 19): twelve of twelve calls answered right after on the local 18, on hr18 and on 16 in this run, none in an earlier 16 run; an eight-trial race on 16 gave five all-answered and three mixed, and a persistence run on 16 gave ten of ten at 0 s and 20 s and none at 40 s. Archiving the user clears them (twelve of twelve refused). A session open by password goes on answering on all four.
- What is readable: a user reads their own rows (`name`, `scope`, `create_date`, and `expiration_date` from 18), not others'; an administrator reads all; no field holds the key; a user cannot unlink a key over RPC.
- Scheduled shape: a stamped login with a key file, `approval = none`, `audit_log` and `audit_required = 1` plans, applies and reverts a `core.import` of two partners through `oom-ops --actor scheduled:<stamp>-nightly`; the audit's `plan`, `apply` and `revert` lines carry that actor (`actor_from` option) and the login, and no key; `runs --state applied` lists the run. With the key then removed, the next command exits 1 with the `credential` fault and the `fix:` line naming `oom-accounts probe`.

Findings:

- Fixed (a wrong fact): a login call answered false was an uncategorised fault; it is a `credential` fault now, and every `credential` fault carries a `fix:` line naming `oom-accounts probe`. `oom-accounts probe` of a refused key says what the config can read.
- Fixed (a wrong fact): a credential given to `Context->new` in memory left the audit's `login` as the config's; it is the credential's.
- For the owner (not built): on 16, 17 and 18 deleting a key does not stop a client that is already signed in until Odoo's caches clear; archiving the login does. OOM reports this and does not choose between them for the caller (docs/OPS.md, "What a key does when its account changes").

Left on the instances: nothing of this run's (users, keys and partners deleted; `tmp/k1-cleanup.pl` swept the interrupted first runs on 16: thirteen stamped users and their partners, through a throwaway administrator of the same stamp). The cron trigger on hr18 ran Odoo's whole vacuum once. `t/58` left on hr18, as its own report says: `hr.leave` 149, `hr.leave.type` 69, `hr.employee` 181 and `res.users` 121, archived.

## 2026-10-17 - the six follow-ups F1 to F6 (cleanup-1), live on 16, 18, 19 and hr18

Offline, `./scripts/run-tests.sh --summary`: 97 files, 7789 checks, all pass. New: `t/63-cleanup.t` (47 checks) on a fake: the shipped files for `project.project`, `hr.expense` and the payroll send wizard load and cite their live runs; a wizard entry with `on: model` is read, a bad `on`, `context_from_record` and `undo` on it are refused as config; `core.wizard` for it plans one change with no records and no `active_*` context, refuses `records` as `usage`, applies with the values and no `active_ids`, names what was made or says `nothing read back`, and its revert is held `irreversible`; an `on: records` wizard without `records` is refused `usage`; `core.doctor`'s `runs` check says `partly-applied (done 1, failed 1, not attempted 5)`, `failed (...)`, `applied`, the registry's own state when `run.json` has one, and warns only for `failed` and `partly-applied`.

Live, `./scripts/live-proof.sh hr18 t/58-audit-live.t t/59-hr-expense-flow-live.t t/60-hr-coverage-live.t t/97-hr-actions-live.t t/35-core-user-live.t t/87-accounts-live.t`: 483 checks, all pass (t/58 40, t/59 108, t/60 215, t/97 120); `LEFT 18: nothing` in each of the four that make records; t/35 and t/87 skip with their reason (`the config has no api_key_file (a password config)`).

- F1: `project.project` has `button_start_work` (a window on `hr.timesheet.switch`, asking for no task) and `button_end_work`; `button_resume_work` is the line's only (`refused/unlisted-action` on a project). The wizard run for a project with a line to copy and `running_timer_id` false made one running line with no task, named in the result; `button_end_work` with `stop_dt` gave it 2.5 hours; with none running Odoo refused in its words.
- F2: `action_approve_duplicates` posted one message on each of two similar draft expenses (author OdooBot, `create_uid` the acting user), state still draft, the two messages named as made. `action_split_wizard` answered with a window on `hr.expense.split.wizard`; `action_split_expense` through `core.wizard` wrote 10 onto a 30 expense and made one copy of 20, named as made. A split line without `expense_id` makes Odoo answer `Expected singleton: res.currency()`. No login may delete the wizard or its lines (no unlink rule): Odoo removes them, and the test does not list them as left.
- F3: searched on hr18: 123 `target` `new` window actions, 110 on a transient model, 66 of those unbound, 11 opened by a menu with no record (MAPPER-SPEC section 9 names them). None is in stock, sale or account. `payroll.management.wizard` is the entry built (`on: model`): it ran with no records, two payroll attachments, the payroll record and the mail made, and with `records` given the plan is refused `usage`.
- F4: `t/35` and `t/87` skip with a reason on hr18. Both run on 16, 18 and 19 and pass.
- F5: `t/58` now ends `LEFT 18: nothing`: the refused leave is reset through `action_reset_confirm`, then the leave, type, employee, user and the two partners are deleted. Seven earlier runs' leftovers were removed by their stamps (`aud-1017-219167`, `-219185`, `-219251`, `-220741`, `-226950`, `-231341`, `-232208`: seven leaves, types, employees, users and fourteen partners); a search of `aud-` afterwards finds none.
- F6: see the offline entry.

Live on the other series, `./scripts/live-proof.sh <S> t/89-migration-leftovers-live.t t/96-core-import-live.t t/48-core-report-live.t t/49-documents-pack-live.t t/50-core-archive-read-live.t t/58-audit-live.t t/87-accounts-live.t t/35-core-user-live.t t/60-hr-coverage-live.t`: 16 passes (587 checks), 18 passes in every file (594; `t/60` skips there, `hr_contract` is not installed), 19 passes (575). 17 is not probed.

Findings: `t/60` called `ok` before its `plan skip_all` and reported a bad plan on a server without `hr_contract`; the `ok` now follows the skips. The transient `hr.expense.split.wizard` row 5 on hr18 is a probe of this build (a create on expense 1 to learn that a login cannot delete it); Odoo's vacuum removes it.
## 2026-10-17 - Discuss through OOM, first on 16 (discuss-1), live on 16

From docs/specs/discuss-1.md. Offline: `./scripts/run-tests.sh --summary` passes (98 files, 7926 tests); `t/64-discuss.t` (new, 165 checks) runs the five operations as four logins on `t/lib/Odoo/Test/DiscussFixture.pm`, a fake that does Odoo 16's Discuss as its source does (post, parent dropped across channels, seen forward only, the two web routes with their 404s). `t/37-doctor.t` names the new pack among the profiles it fakes.

Live, `./scripts/live-proof.sh 16 t/64-discuss-live.t` (new, stamp `d1-1018`, three internal users with only `base.group_user` and a stamped channel on demo16, all removed at the end) passes on 16 with 74 checks. Not run on 17, 18 or 19: the operations refuse those series by name (`refused/series`), as the offline test checks. The usual 16 files, `t/83-mailshot-tool-live.t` and `t/85-mailing-live.t`, ran in the same call and pass (514 checks over the three files).

What the run proves (each a row of MAPPER-SPEC section 9): ann posts a comment, bob reads it as its author's with the text and the HTML, bob replies with a file and a mention of ann (threaded under the first message, ann a recipient, the file on the channel with its size), ann reads the reply with its parent and the attachment name, marks the channel read over her own web session (`seen_message_id` is the newest message, unread 0, read back), and asks for it again and for an earlier message (both `already-seen`). Odoo's route asked for an earlier message leaves the seen message where it was. Delete: ann, who did not write bob's reply, is answered `404: Not Found`, and so is cy, who is no member; bob deletes it: the record stays on the channel with its author and parent, the body reads empty, the attachment record is deleted; a second delete is `already-empty`; an administrator over the key config empties ann's message (a web session opened from the login and the key); a system notification is refused in Odoo's words ("Only messages type comment can have their content updated"). A post is reverted by `discuss.delete` of the message it made; the revert of seen and of delete are held `irreversible`.

Findings:

- For the owner (not built): over plain RPC Odoo lets any internal user `unlink` or `write` a channel message, including one they did not write and in a channel they are not a member of (a `channel`-type channel is open to every internal user). Its own client's route keeps the author or Access Rights rule. `discuss.delete` uses the route; the RPC path is open to a caller with `core.action` or a config that reaches `mail.message` directly, and OOM does not close it.
- Shared code touched: `Runner.pm` (two one-line edits: the `action` audit line also covers `discuss.*` changes, and a revert that removes what a change made is not told that Odoo made it), `Transport/Session.pm` (`route`), `Registry.pm` (the namespace), `scripts/live-proof.sh` (the gate), `t/37-doctor.t` and `t/99-declared-buckets.t` (the new pack).
- Mentions: Odoo sends the notification the user's settings say; on demo16 every user has an email notification type, so a mention queues a mail to the catcher.
- A post by a login that is no member of a `chat` or `group` channel is refused by Odoo (offline fixture, from the source); only the public `channel` type was probed live.

Left on the instances: nothing (the three stamped users, their partners, the channel, the attachments and the config copies were removed; the first probe runs of the survey left a stamped chat and users, removed by hand through Odoo's own calls).

## 2026-10-17 - a credential change with nothing stored (cred-1), live on 16, 18, 19 and hr18

From docs/specs/cred-1.md. Offline: `./scripts/run-tests.sh --summary` passes (102 files, 8097 checks); `t/65-core-credential.t` (new, 40 checks) runs `core.credential` on the accounts fixture with a stamped ordinary user on 16, 18 and 19: each action, each refusal (wrong old password, a password the policy refuses, a wrong code, a wrong identity-check password, a missing secret named, an unknown action, `needs-session` over a key, `not-applicable` without `auth_totp`), the audit (one `credential` event for each attempt, outcome and fault category, no value and no length), and that nothing is written (the runs folder and the whole temporary tree hold only the audit file). The command line runs through `bin/oom-ops` against the same fake: the secrets on standard input, a `--set` secret refused by name, `--check` refused, no run folder, no secret in standard output, standard error or the audit.

Live, `./scripts/live-proof.sh <S> t/65-core-credential-live.t` (new, stamp `cr1-1018`, one internal user per run, deleted at the end; the TOTP secret in a 0600 file under the runs directory, removed): 47 of 47 on 16, 47 of 47 on 18, 47 of 47 on 19 and 47 of 47 on hr18. 17 not probed (it shares the host's one spare name with 18). `t/62-session-totp-live.t` and `t/58-audit-live.t` pass on 16 beside it (105 checks together). The run: the user changes their password (the new one signs in, the old one is a `credential` fault and Odoo's own authenticate refuses it), a wrong old password and a blank new one are refused in Odoo's words, a one-character password is accepted and changed back, two-factor goes on in Odoo's wizard (a wrong code first, then the computed one), the password alone then answers `second_factor`, the TOTP step opens the session, that session turns two-factor off, and `oom-ops run core.credential` changes the password once more with both passwords on standard input. Every secret, code and the URI is searched for in the audit and in every answer, error and output: none is there.

Findings:

- Odoo ends the session a password was changed on, on 16, 18, 19 and hr18: a second call on it is refused, and the Context's reopening finds no password to open one with (`refused/needs-session`). The person signs in again with the new password. OOM does not open it for them.
- Odoo's words: a wrong old password `Access Denied` (category `credential`); a blank new password `Setting empty passwords is not allowed for security reasons!`; a wrong enable code `Verification failed, please double-check the 6-digit code` (category `validation`); a wrong password at the identity check `Incorrect Password, try again or click on Forgot Password to reset your password.` (category `validation`). The same on all four.
- None of the instances has a password policy that refuses a one-character password (no `auth_password_policy`); a refusal by a policy is not probed.
- On 19 the enable code travels in the call's context, and a code used as a number was sent to Odoo as a number (`expected string or bytes-like object, got 'int'`); the operation now sends it as the string it is.

Left on the instances: nothing (each run's user was deleted by `unlink`; none was archived).
## 2026-10-17 - One-record primitives and the lab's defects (record-1), live on 16, 18, 19 and hr18

From docs/specs/record-1.md. Offline: `./scripts/run-tests.sh --summary` passes (102 files, 8187 tests); `t/65-core-one-record.t` (new, 119 checks) runs `core.get`, `core.set` and `core.make` on a fake: typing of every supported field type, the refusals by name, `state-field` and `unknown-record` holds, `missing` on a get, required fields without a default, revert, an audit trail with no value, the many2one label's `portable_type: text` in `core.read` and `core.get` (O-2), a before-image of the bare id and of `[id, label]` both applying and a wrong id still `stale` (O-3), and the CRM pack's `probability-manual` judging a `crm.update` write of a lead on its automated score but not a `core.make` of the same lead (O-4). The O-3 and O-4 checks fail on the code before the fix.

Live, `./scripts/live-proof.sh <S> t/65-core-one-record-live.t` (new, stamp `rc1-1018`, a partner pair and a lead per run, all removed at the end): 40/40 on 16, 18, 19 and hr18.

- Partner round trip on all four: made, named and read back; read by `core.get` with the many2one label's type `text`; `core.set` writes a char, an html, a boolean and a many2one in one change and reads them back; the same value again is `unchanged`; the revert puts the fields back; the make reverts away. An unknown field and a missing id are refused by name.
- Lead round trip on 16, 19 and hr18: a plain `core.make` of a lead applied with no invariant read (`invariants_failed 0`); `core.set` moved it to another stage and set priority, revenue and deadline; `core.get` read them; both reverted. On 16 the lab's O-4 case: the count of leads on their automated score went 18 to 19 around the create, the number `probability-manual` would have failed on; 19 went 1 to 2 and hr18 1 to 2.
- 18: a plain `crm.lead` create faults on the demo18 instance whatever sends it (`Odoo Server Error: county_id`; a direct client create, without OOM, answers the same; `county_id` is a field of no model in `ir.model.fields` there). The lead part is skipped there with that reason, and no lead exists on it to write, so the lead round trip is not proven on 18; the partner part is.
- Around the change: `t/50-core-archive-read-live.t`, `t/84-runner-fixes-live.t` and `t/96-core-import-live.t` pass on 16 (90 checks).

Findings:

- `core.make` of a `res.users` is refused at plan for `partner_id` as well as `login`: `partner_id` is required on `fields_get` and Odoo fills it through `_inherits`. The refusal is by the rule the spec gives (a required field with no default); the way to make a user is `core.user`.
- `oom-ops run` of a read prints its rows as JSON with or without `--json`; the plan of a write is text, and `--json` gives it as JSON. docs/OPS.md says so.
- Only `core.read` built a `<field>_name` schema; no other read in the packs declares one, so O-2 had no other pack to fix.
- The lab's pack sets `probability: 10` on a new lead to avoid the invariant; `core.make` needs no such workaround.

Left on the instances: nothing (two stamped partners from the first, failing runs on 18 and hr18 were removed by id).
## 2026-10-17 - a cold process made fast (perf-1), live on 16, 18, 19 and hr18

Offline, `./scripts/run-tests.sh --summary`: 102 files, 8160 checks, all pass. New: `t/70-perf-cache.t` (104 checks) on a fake: the shipped registry index agrees with the modules; names need no module loaded and `class_for` loads one; a namespace outside the index is scanned once and kept 0600 in a 0700 directory; a stale index falls back to a full scan said once on stderr; the remembered uid (used with no `authenticate`; a wrong remembered uid costs one `authenticate` and the call is made again; a refusal that was the call's own is raised as it came; a revoked key is refused by `authenticate`; a wrong key is refused); the version life; `fields_get` kept and read again when the newest row, the row count or the newest date moves; no key, password, digest of the key or record value in any file; `cache = 0`; `config.cache` of doctor.

Live, `t/71-perf-cache-live.t` (new, 25 checks) passes on 16, 18 and 19 (hr18 skips: its config is a password): a new client uses the remembered uid with no `authenticate`; a wrong remembered uid costs one; a wrong key is refused; a manual field made on `res.partner` refills the fields and holds it, and removing it refills them again (`LEFT: nothing`). The usual files, `./scripts/live-proof.sh <S> t/89 t/96 t/48 t/49 t/50 t/58 t/87 t/35 t/60 t/62-keys-live t/71`: 16 passes (t/62 after the finding below; 687 + 75 checks), 18 passes (700), 19 passes (680). hr18, `t/58 t/59 t/60 t/97 t/35 t/87`: 483 checks pass.

Timing on demo16 (this host: about 50 ms for each round trip to Odoo), `scripts/perf-cold.pl crm.export`, a fresh process each time, three runs, milliseconds for the registry, context and run (module loading, about 150, comes before):

| | before | after, empty cache | after, cache filled |
|---|---|---|---|
| cold, API key | 1770 to 1855 (registry 240 to 290, run 1510 to 1570) | 1520 to 1640 (registry 5) | 395 to 440 |
| cold, session (`credential = password`) | 1680 to 1800 (registry 220 to 300, sign-in 700, run 745 to 885) | 1450 to 1665 | 955 to 1030 |
| warm (same process) | 120 to 135 | the same | the same |

The key's `authenticate` (600 ms) and the version probe (100 ms) are gone from the filled run, as are ten `fields_get` calls (50 ms each) that are replaced by three reads of `ir.model.fields`. What remains of the 400 ms is the operation's own reads (installed modules 100 ms, the lead read, the tag read) and the state reads. A session pays its web sign-in (700 ms, Odoo's password hash) in every process.

Findings:

- `write_date` cannot stand alone as the signal the spec names: the rows a module loads have it empty (all rows on 16), and a descending order puts the empty ones first. The state is the newest row id, the row count and the newest dated row (three reads, once per process for every model). A read per model cost as much as the `fields_get` it saves (measured: 400 ms in 10 models), so the state is read once for all models.
- Odoo answers an unknown uid with a `MissingError` on `res.users`, not an `AccessDenied` (16, 18, 19), so that category also meets the `authenticate`-once path.
- A remembered uid is a client already signed in: on 16 a key deleted mid-schedule is still answered (Odoo's `check` cache), where a new process used to be refused at the sign-in. `t/62-keys-live.t` failed on 16 on this (the scheduled fact); the scheduled config now says `cache = 0`, and OPS.md says so under "What a key does when its account changes" and "Scheduled runs". For the owner: a lifetime on the remembered uid is the alternative (not built).
- The guard's base scope now allows `ir.model.fields` `search_read` and `search_count` (field definitions, no records).
- `Odoo::Tools::Accounts` relied on the registry having loaded `Core::Doctor`; it now requires it. Any other caller that used a class only because the registry loaded it would fail the same way: the suite found this one.

## 2026-10-17 - Packs and the first pack, crm-page (packs-1), live on 16, 18, 19 and hr18

From docs/specs/packs-1.md. Offline: `./scripts/run-tests.sh --summary` passes (109 files, 8521 tests, the pack's `t/` included). `t/66-packs.t` (new, 98 checks) holds the manifest checks, the loading and every refusal (oom_min, a bad `pack.yaml`, a name two directories share, a behaviour file or a profile core has, an operation outside `<pack>.`), the lazy load (a child process: with the scan kept, asking for `alpha.hello` loads that module and puts that `lib/` on `@INC` and nothing of the other pack), the kept index (0600 in a 0700 directory, no secret, a new module and a new version seen), `pack_dirs` and `pack` in a config and in `ODOO_OOM_PACK_DIRS`, `doctor`, `oom-ops list` and `describe` run as commands, `matrix`, the lint and `run-tests.sh --pack`. `packs/crm-page/t/10-crm-page.t` (new, 91 checks) runs the seven operations on the fake.

The lint's sabotage proof: a `use Odoo::Ops::Runner;` and a call `Odoo::Ops::Registry::_scan_all(1)` added to `packs/crm-page/lib/Odoo/Pack/CrmPage/Lead.pm` gave three violations (the `use`, the module named in code, the private sub) and failed `t/66-packs.t` at "every shipped pack calls only the public contract"; the file put back gave none. A sabotaged temporary pack in the test fails it for a `use`, a `require`, a fully qualified name, a private sub by `::` and by `->`, and `SUPER::_x`, and passes with comments, POD, the contract's modules and the pack's own namespace.

Packages: `./scripts/build-deb.sh` builds `libodoo-oom-perl_0.30_all.deb`, `odoo-oom-tools_0.30_all.deb` and `odoo-oom-packs_0.30_all.deb` and `lintian` is clean (no error, no warning); `./scripts/check-deb.sh` installs the three in a clean `debian:trixie` container: 118 modules load, the registry holds 74 operations, the library package owns no pack file, `odoo-oom-packs` owns `crm-page/pack.yaml` and ships no pack `t/`, and `oom-ops list` with no configuration lists `crm-page.create`, `.lead`, `.leads`, `.messages`, `.note`, `.stage` and `.stages` from `/usr/share/odoo-oom/packs`.

Live, `./scripts/live-proof.sh <S> packs/crm-page/t/20-crm-page-live.t` (new, stamp `pk1-1018`, a lead per run, all removed at the end; nothing on the lab's lzs16):

```datatable
columns: Series | Checks | Result
widths: 2.5cm | 2.5cm | X
bold: 1
---
16 | 43 | the lead made, read, found on the pipeline, moved and put back, noted and read back, the note and the lead reverted away
18 | 6 (1 subtest skipped) | the stages read; the lead round trip is not proven: a plain `crm.lead` create faults on the demo18 instance (`county_id`), as `t/65-core-one-record-live.t` recorded
19 | 43 | as 16
hr18 | 43 | as 16 (the HR 18 instance makes a lead; the lead round trip is proven on 18 there)
```

- Created by `crm-page.create`: an opportunity named by the stamp with probability 10, applied with `invariants_failed 0` and no invariant of the CRM pack read (the lab's O-4 case through the pack). Read back by `crm-page.lead` with the description as text, an empty date and website as the empty string, `stage_id_name` typed `text`, `expected_revenue` `decimal` with places.
- Found by `crm-page.leads` by its text and its stage, not among `kind=lead`; `mine` found it (Odoo assigns a new lead to the creator). `crm-page.stages` counted it in its stage and in the stage it was moved to; `crm-page.stage` is `unchanged` the second time, `no-stage` and `lead-gone` for a stage and a lead that are not there, and reverts.
- `crm-page.note` then `crm-page.messages` returned the note as text with subtype Note; the revert removed it.
- The core files around the change, `./scripts/live-proof.sh <S> t/65-core-one-record-live.t t/65-core-credential-live.t t/71-perf-cache-live.t t/50-core-archive-read-live.t t/96-core-import-live.t t/84-runner-fixes-live.t`: 202 checks on 16, 180 on 18, 180 on 19 (`t/84` is 16 only), all passing. On hr18 (a password credential) `t/65-core-one-record-live.t` (40) and `t/65-core-credential-live.t` (47) pass; the others need an API key and do not run on that config.

Findings:

- `message_post` on 19 escapes a body given as a string: the lab's note (`message_post` with `<p>...</p>`) read back as `<p>... &lt;Ann&gt; ...</p>`, its tags shown as text. On 16 and 18 the same call refuses a sender with no email address (recorded 2026-10-13). `crm-page.note` therefore creates a `mail.message` as `crm.note` does, which also makes it revertable. MAPPER-SPEC section 9 has both rows.
- Every `revert` prints `oom: operation index does not hold the name asked for; scanning every namespace (slow once)`: the revert plan's operation is named `revert`, which the registry does not hold, and `Odoo::Ops::Invariant` asks for it. It was so before packs and is noise only; a registry that answers "not an operation" for `revert` without the scan would remove it.
- A pack that fails its checks is refused and the others load, so one bad pack directory cannot take `oom-ops` down; the reason is printed by `list`, held by `doctor` and given again when its operation is asked for.
- The core `FakeOdoo` sorts `search_read` by any modelled field now (`create_date desc, id desc` was ignored before); an order on a field the fake does not model still leaves the ids as they are.

Left on the instances: nothing (checked on 16, 18, 19 and hr18 for a `crm.lead` or `res.partner` named `pk1-1018`).

## 2026-10-18 - oomd, a resident OOM (oomd-1), live on 16, 18, 19 and hr18

Offline, `./scripts/run-tests.sh --summary`: 112 files, 8,757 checks, all pass. New: `t/72-oomd.t` (names and places, modes, config refusals, the protocol, the instance and credential refusals, the log, workers recycled, crashed and run in parallel, SIGTERM, SIGHUP, pack reload, `NOTIFY_SOCKET`, the client and its fallback, two daemons on one instance, eight workers) and `t/73-oomd-equivalence.t` (50 `oom-ops` commands run in-process and with `--daemon`: stdout, stderr and exit status identical after run ids, times and paths are normalised). `t/70` gained the lent field state. Packages: `./scripts/build-deb.sh` (lintian clean) and `./scripts/check-deb.sh`, which now also starts `oomd` in the clean container, asks its health and stops it.

Live, `./scripts/live-proof.sh <S> t/74-oomd-live.t` (new, stamp `od1-1018`, all records removed): 40 checks on 16, 18 and 19, 39 on hr18 (password credential): a read through the daemon equals the library's rows and descriptors, and `oom-ops --daemon` prints what `oom-ops` prints; plan, approval by the request's actor, apply (verified), read, revert; a person's session id as the credential (`core.whoami` names the person); a second daemon on the instance reads what the first made, and the first's apply after the second changed the record is `refused/stale`; the log holds only request id, operation, outcome and milliseconds; the session id and the key are in no file the daemon wrote. With it, `t/71 t/65 (one record, credential) t/50 t/96`: 220 checks on each of 16, 18 and 19, 126 (`t/74 t/65 x2`) on hr18, all pass.

Timing (`scripts/perf-oomd.pl`, read of `res.partner` 1 as `check`, milliseconds, median of the repeats; the host's load average was about 8.5, so the numbers carry that noise):

```datatable
columns: Series | New process, key, empty cache | New process, key, remembered | New process, person signs in | oomd key, first | oomd key, warm | oomd session, first | oomd session, warm
widths: 1.6cm | 2.4cm | 2.4cm | 2.4cm | 2cm | 2cm | 2.2cm | 2.2cm
bold: 1
---
16 | 1038 | 529 | 1097 | 872 | 84 | 161 | 159
18 | 1192 | 563 | 1139 | 955 | 103 | 166 | 177
19 | 1210 | 583 | 1183 | 965 | 99 | 156 | 172
hr18 (password) | 1120 | 1176 | - | 1074 | 106 | - | -
```

A new CLI process asking the daemon (`oom-ops --daemon`) takes about 260-360 ms on 16, most of it Perl starting. Parallel: with `workers = 8` and a fake that holds each request for one second, one request takes 1.05 s, eight at once 1.07 s and nine at once 2.02 s (the ninth waits in the backlog and is served). Live on demo16 with `workers = 4`, five reads each: one client 491 ms, four at once 913 ms, eight at once 1087 ms (serial would be 1,964 and 3,928).

Findings:

- A session request asked `fields_get` every time: the session transport of a new client has not said who it is when the first model call needs the login that keys the cache. The client now asks first (the same call the request makes anyway), so a session's fields come from the cache. A session request still costs Odoo's `get_session_info`, about 58 ms, and a web `call_kw`.
- The state check of `ir.model.fields` (three reads, about 130 ms) was made once per client, so once per request in a daemon. A daemon lends the state from one client to the next per login for `cache_ttl_version` seconds (default 300): a module installed while it runs is seen within that time. Warm key reads fell from about 220 to about 85 ms.
- A password-credential config (hr18) signed in for each request (about 560 ms); the daemon keeps that connection's web session, opened again when Odoo ends it. Warm 658 to 106 ms.
- A worker has no standard error, so the line the registry prints once when its index lacks a name (every `revert`) is not seen through a daemon.
- `core.credential` through a daemon: the names of the secrets are tested (`needs-secrets`) and secrets among the params are taken and not logged; the full change of a password through the socket was not run live.

Left on the instances: nothing (checked on 16, 18, 19 and hr18 for a `res.partner` named `od1-1018`).

## 2026-10-18 - oomd-2: explicit sockets, a light client, no fallback, the installed version, unique_by (build/od2)

Offline, `./scripts/run-tests.sh --summary`: 113 files, 8,836 checks, all pass. New: `t/75-oomd-sockets.t` (74 checks: two daemons with sockets of their own in a site directory, their records, `oomd --check --socket`, `oomd status` listing them and removing the record of a killed one, the client with `socket => PATH`, the peer uid, the client's `%INC`, `fallback => 0` with an absent socket and a socket file nobody listens on, `Odoo::Ops::Version`, `unique_by`). `t/72` now reads the version from `Odoo::Ops::Version`.

Packages: `./scripts/build-deb.sh` (lintian clean) and `./scripts/check-deb.sh` (passes; the clean container also runs `oomd --check --socket`, compares `/usr/share/odoo-oom/VERSION` with `Odoo::Ops::Version` and checks the client's `%INC`).

Live, `./scripts/live-proof.sh <S> t/74-oomd-live.t t/71-perf-cache-live.t` (t/74 gained a daemon named for a site with a `socket =` in that site's directory: `--check --socket`, `status`, the client with `socket => PATH` reading the library's rows, the version string, the record and socket gone at SIGTERM, `daemon-down` afterwards; the stamp `od1-1018` records are removed): 74 checks on each of 16, 18 and 19 and 48 on hr18 (password credential), all pass. 17 not probed (not reachable).

Client load time (`require Odoo::Ops::Client::Daemon` in a fresh perl, 40 runs, the same host and load, before and after; bare perl 1.7 ms):

```datatable
columns: Build | Mean | Median | Min | Modules in %INC
widths: 3cm | 2cm | 2cm | 2cm | 3cm
bold: 1
---
before (oomd-1) | 104.8 ms | 105.1 ms | 101.4 ms | 99
after (oomd-2) | 27.7 ms | 27.4 ms | 26.4 ms | 35
```

The remaining time is Perl's own `JSON::PP` (about 12 ms) and `IO::Socket::UNIX` and its parents; `Odoo::Ops::Service`, `Odoo::Ops::Registry`, `Odoo::Client` and `Odoo::Ops::Context` are not in `%INC` (tested), and the five Odoo modules loaded are `Odoo::Error`, `Odoo::Ops::Calls`, `Odoo::Ops::Client::Daemon`, `Odoo::Ops::Daemon::Path` and `Odoo::Ops::Wire`.

Findings:

- `SO_PEERCRED` is readable with core Perl on Linux: `Socket` 2.038 exports `SO_PEERCRED`, and `getsockopt($sock, SOL_SOCKET, SO_PEERCRED)` unpacks as `iII` (pid, uid, gid). It is undefined elsewhere, where the daemon relies on the file mode alone. A mismatching peer is tested with a daemon object whose own uid is changed (the test cannot become another user).
- `oomd status` found a daemon with an explicit socket already, through the pid file; the file now holds the name as a third line and `status` removes a record whose pid is gone (it listed it as not answering before).
- The client's weight was the `use` of `Odoo::Ops::Service` (for `error_from_wire`, `from_wire` and the `Calls` base class) and of `Odoo::Ops::Daemon`: both moved to small modules.

Left on the instances: nothing (checked on 16, 18, 19 and hr18 for a `res.partner` named `od1-1018`).

## 2026-10-18 - A declared rows parameter, core.make lines and core.report inline (params-2), live on 16, 18, 19 and hr18

From docs/specs/params-2.md. Offline: `./scripts/run-tests.sh --summary` passes (115 files, 8980 tests). `t/76-rows-params.t` (new, 103 checks) runs every rows check with its row number and key, a bad declaration, `check_params`, `describe core.make`, `--rows`, and `core.make` with `lines.order_line` on the fake (typing, refusals, apply, revert); `t/48-core-report.t` gained the inline block (bytes, base64 round trip, name, html, stored copy, the cap, exclusivity, `Pack->read`, the audit holding the report and the bytes and no content).

Live, `./scripts/live-proof.sh <S> t/76-params-live.t` (new, stamp `pa2-1018`: a partner, two products, a quotation with two lines, all removed): 20/20 on 16, 18, 19 and hr18. A quotation made by `core.make` from `lines.order_line`, its two lines read back, an inline `sale.report_saleorder` whose bytes start `%PDF` (24001 bytes, one page on hr18), a bad row refused by row and key, and `revert` removing the order and its lines. `t/48-core-report-live.t` and `t/65-core-one-record-live.t` pass on 16, 18 and 19; `t/48` on hr18 exits at once (`one of api_key, password, api_key_file required`: that instance has only a password config, and it does the same without this change).

Findings:

- `core.make` refused `sale.order` for `partner_invoice_id`, `partner_shipping_id`, `pricelist_id` and `warehouse_id` as "required, and Odoo gives no default". They are stored, computed fields that Odoo fills at create (`fields_get` gives them `depends`). The plan no longer lists a field that has `depends`.
- The plain `str` parameter has no length or control-character rule; the rows type applies 4096 characters and no control character to a row's `str`.

Left on the instances: nothing.
## 2026-10-18 - a repeat-safe key and blob references (runs-6), live on 16, 18, 19 and hr18

Offline: `./scripts/run-tests.sh --summary` 9045 tests in 115 files, green (`t/76-idem.t`: each key case, the library, the daemon and its client, three requests at once; `t/77-blobs.t`: the blobs written, referenced, read back and checked, a changed and a missing blob, the revert of a large write and of an attachment, `runs close --purge`).

Live, `./scripts/live-proof.sh <S> t/78-runs6-live.t` (a stamped 200 KiB file, everything named `rn6-1018` and removed):

```datatable
columns: Series | Tests | Result
widths: 3cm | 3cm | 3cm
bold: 1
---
16 | 34 | pass
18 | 34 | pass
19 | 34 | pass
hr18 | 34 | pass
17 | - | not probed
```

- `core.attach` of the file: the plan is 1.5 KB (path, size, SHA-1; no bytes), the attachment is made and its bytes read back equal.
- An attachment created through `core.import` with its 273,068-character base64 value: `plan.json` is 2,003 bytes where it was 547,783 (the value sat in the change and in the params), `run.json` 1,104 where it was 273,994; one blob of the value's size is in `blobs/`; the bytes read back equal; the journal, `run.json`, the audit and `result.json` hold none of the content; a blob changed on disk is refused `refused/blob` and nothing is made; the revert is a delete and is planned with the run's blobs removed.
- `core.make` run twice with one key: one run, the second marked `repeat: 1`; applied once, a second apply and a third `run` are repeats with the first result; one record in Odoo; the key with other parameters is `refused/idem-mismatch`.

Findings:

- `core.import` sends a `many2one_reference` such as `res_id` of `ir.attachment` as a string; Odoo 19 refuses an attachment made so (`Sorry, you are not allowed to access this document`) where 16 and 18 accept it. The test makes an attachment with no record, and `core.attach` (which sends the id as a number) is unaffected.
- `core.attach` keeps the path, size and SHA-1 of a file and reads the file again at apply, so its plan never held bytes; the blob references serve the plans that do (`core.import`, and a program's own plan such as the lab's receipt create).

Left on the instances: nothing (checked on 16, 18, 19 and hr18 for a `res.partner` or `ir.attachment` named `rn6-1018`).

## 2026-10-17 - Discuss on Odoo 18 and 19 (discuss-2), live on 16, 18, 19 and hr18

From docs/specs/discuss-2.md. Offline: `t/64-discuss-series.t` (new, 8 subtests) runs the five operations on `t/lib/Odoo/Test/DiscussFixture.pm` as Odoo 18 and 19 do them (the models `discuss.channel` and `discuss.channel.member`, a text body escaped unless `body_is_html`, `/discuss/channel/mark_as_read` ignoring a login with no member row, the edited marker left as the body, 19's `update_data` shape, a list-of-ids answer and a cleared parent), and checks that 17 is refused by name; `t/64-discuss.t` keeps the 16 cases and its gate test now uses 17; `t/37-doctor.t` adds the discuss pack to the packs it covers on 18. `t/43-matrix.t` fails 4 checks about `crm-page.*` rows (the `packs/crm-page` operations have no matrix row), none about Discuss.

Live, `./scripts/live-proof.sh SERIES t/64-discuss-live.t` (stamp `d2-1018-N`, three internal users and a stamped channel, all removed at the end; checked after the runs on 16, 18, 19 and hr18: no user, partner or channel left): 16 passes with 76 checks (demo16), 18 with 77 (demo18, key config), 19 with 77 (demo19, key config), hr18 with 77 (a `credential = password` config, which also runs the administrator steps). 17 is not probed (no reachable instance).

What the runs prove (rows of MAPPER-SPEC section 9, columns 18 and 19): the same walk as 16 (post, a reply with a file and a mention, read as the other user, mark read, delete, revert of a post, a member and a non-member refused by Odoo in its words) on `discuss.channel`; the survey answers below.

Findings:

- 18 and 19 escape a text body in `message_post` (`<p>x</p>` read back as `<p>&lt;p&gt;x&lt;/p&gt;</p>`); the public way to send HTML is `body_is_html`, which the post now sends (profile `post_html_flag`; 16 has no such argument). Odoo logs a server warning for it. Odoo's own client posts through `/mail/message/post`, which wraps the body in Markup.
- 19 answers `message_post` over `/jsonrpc` as a list holding the id (`[8230]`); the pack read the list as an id and failed with `unhashable type: 'list'` until it took the first element.
- 18 and 19 leave Odoo's edited marker (`<span class="o-mail-Message-edited"></span>`) as the body of an emptied message; the check that the body is empty failed on 18 until the marker counted as empty. 19 also clears the message's `parent_id` (not found in the source read; probed with and without an attachment); apply now reads the parent and says so.
- 18 and 19 mark a channel read for a login with no member row without a word (16: 404 Not Found). The seen message still moves forward only. The source sets the new-message marker (what the unread counter counts from) to the id after the message asked for even when that message is older than the seen one; that was read in the source and not probed live.
- 19 takes `/mail/message/update_content` as `message_id` and `update_data` (the flat form is the source's error, not probed live); 18 takes the flat form as 16 does.
- `res.groups.users` is `user_ids` on 19, and `res.users.groups_id` is `group_ids`: the live test picks the field by what `fields_get` says.
- `docs/AGENT-GUIDE.md` line 12 still says "Discuss (Odoo 16 only)"; the spec leaves the guide unchanged, so the line is stale for the owner to rule on.

## 2026-10-18 - core.has_groups (groups-1), live on 16, 18, 19 and hr18

From docs/specs/groups-1.md. Offline: `t/79-core-has-groups.t` (8 subtests: the answer shape, the per-series call of `has_group`, an unknown id told from a group not held, a portal user refused the group itself, faults that are not the not-found answer, usage, the declared scope, the audit). Live, `./scripts/live-proof.sh SERIES t/79-core-has-groups-live.t` (stamp `gr1-1018-N`, a stamped internal user in `base.group_user` and `sales_team.group_sale_salesman` and a stamped portal user, each signing in with their own password over a web session; both removed at the end, checked after the runs on 16, 18, 19 and hr18: none left):

```datatable
columns: Series | Tests | Result
widths: 3cm | 3cm | 3cm
bold: 1
---
16 | 6 (26 assertions) | pass
18 | 6 (26 assertions) | pass
19 | 6 (26 assertions) | pass
hr18 | 6 (26 assertions) | pass
17 | - | not probed
```

Findings (MAPPER-SPEC section 9 rows):

- `res.users.has_group` is callable over RPC by an internal and a portal user on every series probed, over JSON-RPC and over the web session. It is a model method before 18 (`[xmlid]`) and a record method from 18 (`[[uid], xmlid]`); a portal user is refused another user's record on 18 and 19.
- Odoo answers false for an xml id that does not exist and does not raise (16 raises only for an id without a dot). The operation tells an unknown id from a group not held with `ir.model.data.check_object_reference`, which an internal and a portal user may call, for the ids answered 0.
- `has_groups` (18 and 19) answers one boolean for a list, so the operation makes one `has_group` call for each id: about 46 ms each, 4 ids in 0.25 to 0.34 s and 50 unknown ids in 4.7 to 4.9 s.
- `base.group_no_one` answers 0 on 18 and 19 outside debug mode.
## 2026-10-18 - Stock pieces the lab lacked (stock-6), live on 16, 18, 19 and hr18

From docs/specs/stock-6.md. Offline: `t/80-stock-6.t` (77 checks: numeric-string ids and the access-fault wording, the backorder choice through `Validate` and through the runner as a held change, a three-line `stock.transfer` with its revert and its row errors, the state read back after a call, the scope refused at plan, `revert: none`), a `--json` check in `t/44`; the whole suite 121 files, 9279 tests, PASS.

Live, `./scripts/live-proof.sh SERIES t/81-stock-6-live.t` (stamp `st6-1018-N`): 36/36 on 16, 36/36 on 18, 36/36 on 19, 36/36 on hr18. A string id read; the backorder choice both ways (no choice held with the move short named and the picking left staged; `create` leaves the picking done and a backorder of the four short; `cancel` leaves it done with none); a pallet of three quants moved by one `stock.transfer` (one picking, two moves, three lines, the quants read back as predicted) and put back by `revert`; `action_assign` read back by `state`; a call outside the scope refused at plan. The pre-existing `t/94-stock-live.t` and `t/88-stock-dispatch-live.t` (86 checks) pass on 16, 18 and 19 after the change to `Transfer->apply` and `Validate`.

Findings:

- On 16 a picking made with `immediate_transfer` true and six of ten done was validated with no backorder wizard and no backorder, so a staged picking for the choice is made without the flag.
- Validating a transfer with the `Odoo::Ops::Stock::Transfer` code never asks about a backorder: it stages the whole demand.
- The plan-time scope check refused nothing in the offline suite or in the live stock tests: every shipped operation declares what its changes call. The custom changes of other packs declare no `calls` yet, so they are checked at apply and the plan says so.

Left on the instances: the stamped products are archived, the stamped pickings are done or cancelled, the stamped package and quants remain in `WH/Stock` and `WH/Stock/Bay A`.

## 2026-10-18 - The opt-in data cache (cache-2), live on 16, 18 and 19

From docs/specs/cache-2.md. Offline: `t/72-data-cache.t` (125 checks: `max_age` absent, 0 and positive; a hit and its `age` and `checked`; a miss after a write, a create, an unlink and an archive; the bound being `max_age`; the 2-second settle; two logins apart; the pricelist in the key and its rules in the signal; the never-cached list, listed, and refusing to cache; the audit line; atomic writes under two processes; the size cap; the stamp's shared life; nothing cached with `data_cache` off; `doctor`). The whole offline suite: 127 files, 9,423 checks, pass.

Live, `./scripts/live-proof.sh SERIES t/72-data-cache-live.t` (stamp `ca2-1018-N`): 24/24 on 16, 24/24 on 18, 24/24 on 19; 17 not probed. A stamped product category read twice with `max_age=30` (the second is a hit, `checked: signal`); `core.get` the same; a write to the category, then a read that allows 1 second (a miss, the new name), then a hit again; a second login (made under the stamp, internal user) in the same cache directory missing on its first read and hitting on its second, with a directory of its own; `stock.quant` and `product.product` `qty_available` with `max_age=30` live both times with `live: required`; the data directory 0700 and every file 0600. The category, the second login and its partner were removed on every series (a search for `ca2-` on all three finds nothing). `t/71-perf-cache-live.t`, `t/65-core-one-record-live.t`, `t/50-core-archive-read-live.t` pass on 16, 18 and 19 and `t/74-oomd-live.t`, `t/76-params-live.t` on 18 with the change.

Bench, `scripts/cache-bench.pl --methods none,data --phases serial,conc --workloads shop --stamp ca2-1018 --iters 20 --levels 1,4,16 --secs 8` on 18 (80 products in one category, two attributes of three values, one product of nine variants; `data` is the shipped `Odoo::Cache::Data` with `max_age=2`; `none` is the same reads with the cache off):

```datatable
columns: Shop workload | cache off | cache on
widths: 6cm | 4cm | 4cm
bold: 1
---
one caller, median ms of a pass | 632 | 348
one caller, p95 ms of a pass | 675 | 478
Odoo calls per pass | 10.2 | 4.3
bytes per pass | 42,876 | 677
hit rate | - | 75%
1 caller, passes per second | 1.49 | 3.06
4 callers, passes per second (p95 pass ms) | 5.68 (1,127) | 19.08 (461)
16 callers, passes per second (p95 pass ms) | 11.25 (1,757) | 58.23 (532)
```

By read, median ms of cache off against cache on: countries and states 145 against 36, product list 87 against 17, taxes 55 against 1, product detail 231 against 219 (2.6 Odoo calls a read against 4.2), stock availability 55 against 67 (live in both: the quantities are never cached, so the figure is one live call).

Findings:

- `read_group` with `write_date:max` and an empty grouping answers one row with `__count` and `write_date` on 16, 18 and 19; the signal is one call per model.
- A cached answer is at most `max_age` behind Odoo. A caller's own write is not seen by a read that allows more than the time since the write; the live test shows it (a read with `max_age=30` straight after a write is a hit on the old name on 16, 18 and 19).
- Odoo gives `write_date` to the second and OOM compares it with its own clock: an answer filled within 2 seconds of the newest `write_date` is filled again by the next read. A host whose clock is more than a second ahead of Odoo's would trust an answer too early; the cache does not read Odoo's clock.
- A field computed from another model (`product.product.lst_price`, the price of a pricelist rule, the name of a related record) follows the signal of the model read only. The `pricelist` parameter adds the signals of the pricelist and its rules. Other computed fields are the caller's to read with `max_age=0`.
- `mass_mailing.group_mass_mailing_user`, the default group of the second-login helper, is not on 18 or 19 of these instances (no `mass_mailing`): the user is not made and the helper's uid is empty. The live test passes `base.group_user`.
## 2026-10-18 - Fast JSON, declared calls, hr18 on a key (tidy-34), live on 16, 18, 19 and hr18

From docs/specs/tidy-34.md. Offline: `./scripts/run-tests.sh` 9354 checks in 127 files (9299 in 125 before), the same under `ODOO_OOM_JSON=pp` and under `ODOO_OOM_JSON=cpanel` (the default with `libcpanel-json-xs-perl` installed). `t/100-json-encoders.t` (48 checks): the encoder chosen with each of Cpanel::JSON::XS and JSON::PP installed and with no XS encoder at all, the same bytes from both for a sample of awkward strings, numbers and booleans (canonical, pretty, indent two), the booleans, and no direct `JSON::PP->new` left in `lib/` and `bin/`. `t/lib/seal-probe.pl` seals a plan carrying awkward values (floats read from `5.0`, `-0.0`, `1E2`; non-Latin text; control characters) under each encoder and loads it under each: one fingerprint, every pair verifies. `t/99-undeclared-calls.t`: 47 places that plan a custom change in `lib/`, each with `calls`; no plan of the whole suite carries a custom change without them. `t/37-doctor.t` reads `config.json`.

JSON timings, demo16, 30 runs each (`tmp/json-bench.pl`): the `fields_get` of `product.template`, `product.product`, `stock.quant`, `stock.picking` and `stock.move.line`, 184,666 bytes.

```datatable
columns: Encoder | Decode, median | Encode, median
widths: 5cm | 4cm | 4cm
bold: 1
---
JSON::PP | 139.4 ms | 23.3 ms
Cpanel::JSON::XS | 2.8 ms | 1.1 ms
JSON::XS 4.04 (never chosen) | 1.5 ms | 1.1 ms
```

The Cpanel decode includes the walk that turns its Perl booleans into the 1 and 0 the transports read (1.3 ms). One cold `core.read` of 20 `product.product` rows on demo16 (`scripts/perf-cold.pl`, an empty cache directory, three runs each, run phase): JSON::PP 1056, 1031, 1007 ms; Cpanel::JSON::XS 981, 977, 990 ms. The cold read is mostly Odoo's own time (about 0.9 s), so the encoder saves about 50 ms of it, 5 percent.

Live, `./scripts/live-proof.sh SERIES` over every file that takes `ODOO_OOM_OPS_CONF` or `ODOO_OOM_TEST_CONF` (42 files), with `OOM_STRICT_CALLS=1` and Cpanel::JSON::XS installed:

```datatable
columns: Series | Checks | Result
widths: 3cm | 3cm | X
bold: 1
---
16 | 1897 | all pass but `t/91-comms-live.t` check 12 (the instance now has an outgoing mail server: the mail is `sent`, not `exception`; the same on the 0.33 code)
18 | 1370, and 164 of `t/48` run again | `t/36`, `t/90`, `t/91`, `t/95` stop at `Odoo Server Error: county_id` creating a partner (the same on the 0.33 code); `t/48` timed out once with four runs at once and passes alone
19 | 1430 | all pass
hr18 | 1658 | the key config (`td34-hr18-test`): `t/35`, `t/48`, `t/50`, `t/71`, `t/87`, `t/96` and the others that skipped or died on the password config run; `t/36` check 37, `t/48` checks 16 and 17 and `t/60` checks 153 to 160 fail and fail the same way on the 0.33 code with this login; `t/88` and `t/94` skip (no product_expiry)
```

No apply refused a call its change had not declared (`OOM_STRICT_CALLS=1`) and no plan was refused `refused/scope`, on any of the four.

Findings:

- `JSON::XS` 4.04 writes a number that has been printed once as a string (`"2"` for an id put in a message), which Perl 5.36's `created_as_number` lets JSON::PP and Cpanel::JSON::XS avoid. Run on it the suite fails in five files. It is not chosen.
- Cpanel::JSON::XS writes `5.0` back as `5.0` and negative zero as `-0.0`, where JSON::PP writes `5` and `0`; a seal over its text would not verify under JSON::PP, so every digest goes through JSON::PP (`Odoo::Ops::seal_json`).
- Cpanel::JSON::XS has no option to decode a boolean to a plain 1 or 0; its `unblessed_bool` gives Perl booleans, which an encoder writes back as `true` and `false`, and a plan then differs from one made on JSON::PP (`t/87` on hr18 refused a plan as stale, `true` against `1`). The transports walk the answer once instead.
- `core.configure`'s chart loading on 16 calls `ir.module.module` `search`, which its read scope did not list: declared in `calls`, it was refused at plan, so the scope now lists it.
- `oom-accounts provision` run with a password config cannot tell whether an existing key file's key authenticates (a session cannot answer for another login) and holds the row `key-file-exists`.
- A real API key opens no web session (Odoo's own login takes passwords). The hr18 test login's password is set to the same text as its key, which the files that open a session as the key login need.

The hr18 test login `td34-hr18-test@oom.example` stays (the key config needs it). Its key is in a 0600 file under the main checkout's `tmp/` and `tmp/ops-hr18-key.conf` (0600) names it. It holds `base.group_system` (so it creates users and fields), the contact-creation and invoicing groups, the manager group of sales, purchase, stock, products, projects, accounting, HR (employees, attendance, contracts, expenses, time off, timesheets, recruitment, shifts), payroll, resource booking, surveys, documents and exceptions, 64 groups with what they imply against the administrator's 72. It lacks nine of the administrator's (export, bank-account validation, the OCA appraisal, knowledge attachment, sale-line exclusion, MIS annotation and payment-order groups) and is not uid 2.

## 2026-10-19 - Pack names a lazysite binding accepts (packs-2), live on 16, 18 and 19

From docs/specs/packs-2.md. Offline: `./scripts/run-tests.sh --summary` passes (131 files, 9640 tests). `t/66-packs.t` holds the name rule (good names; a hyphen, a capital, a leading digit and an underscore start refused at load with the rule and the fix, the other packs loading), the lint of an `op_name` (a hyphen, a capital, a leading digit, an empty segment, another pack's prefix) and the check of core's names against `[a-z][a-z0-9_]*` per segment.

Live, `./scripts/live-proof.sh <S> packs/crm_page/t/20-crm_page-live.t` (the pack renamed `crm_page`, version 2.0.0): 16, 18 and 19 pass (6 tests each, as before the rename). 17 and hr18 are not probed.

Found: the core operation `stock.link-stranded` has a hyphen, so a lazysite binding cannot take it; `t/66-packs.t` lists it as the one known exception.
## 2026-10-19 - Live tests that depend on the instance (fixes-35), live on 16, 18 and hr18

Three failures left from the 0.33 and 0.34 live proofs. The cause of each was found from the error before anything changed.

- **F-1, `t/91` on demo16.** The instance now has one active outgoing mail server (the cluster's mail catcher), so Odoo 16 sends the composed mail at once and leaves it `sent`; the test expected `exception` ("no outgoing server"). The test reads the active `ir.mail_server` records and says how many it saw in a diag: with none, 16 expects `exception` and 17 and later `outgoing`; with a server, 16 expects `sent` or `exception` and 17 and later `outgoing` or `sent`. No mail server was added or removed. Live on 16: `t/91` 16 of 16.
- **F-2, a create on demo18 fails on `county_id`.** The failing create is a `crm.lead` (any lead, with any values), not a `res.partner`: `res.partner` creates pass (checked with and without address fields) and `ir.model.fields` holds no `county_id` on any model. The OCA module `l10n_us_crm_county` (in the cluster's `custom/odoo18/l10n-usa`) runs `PARTNER_ADDRESS_FIELDS_TO_SYNC.extend(["county_id"])` when its Python is imported, a change to a list `crm` owns in the server process; the module is `uninstalled` (as is `l10n_us_base_county`), so `crm.lead` has no such field and the lead's address sync raises `county_id`. The server process that imported the module holds the extended list until it restarts. This is an instance fault, not a module legitimately installed. Not fixed: the only way the instance script restarts the slot (`module-install`) was denied by the permission system in this run, and `module-upgrade` and `module-uninstall` run in another process or on a module that is not installed and cannot clear a list held in the serving process. Still failing on demo18: `t/36`, `t/90`, `t/91`, `t/95` (a `crm.lead` create). Nothing was written to demo18.
- **F-3, `t/36` and `t/48` on hr18 under `td34-hr18-test`.** Two causes, neither a right the login lacks. `t/48` check 16: hr18 has the website module, whose error page puts `data-oe-*` attributes on the `<strong>` and `<pre>` around `Error message:`; `core.report` matched the bare tags, found no message and said `HTTP 400 Bad Request` as a transport fault. That is OOM's, fixed (`Odoo::Ops::Core::Report::_odoo_message` matches the tags with attributes; offline `t/48-core-report.t` has a website-themed page). `t/36` check 37: the reader (internal-user group and what hr18's modules imply) is refused by the RPC read of a lead attachment, and `/web/content/<id>?download=true` answers HTTP 200 with the bytes; Odoo's own route, not something OOM reads, so on a 200 the test skips that one check and says so. `t/36` was also skipped under `live-proof.sh` because that wrapper did not set `ODOO_OOM_LIVE_ATTACH`; it does now. The login's rights are unchanged.

`live-series.sh` changed `cd` to the main checkout and so ran the main tree's tests from a worktree; it now runs the checkout it is in.

```datatable
columns: Run | Result
widths: 5cm | X
bold: 1
---
offline `./scripts/run-tests.sh --summary` | 131 files, 9613 tests, pass
`live-series.sh 16` | all pass, `t/91` 16 of 16, `t/36` 37 of 37
`live-proof.sh hr18 t/36 t/48` | `t/36` 37 of 37, `t/48` 164 of 164
`live-proof.sh 18 t/*live*.t` | all pass or skip but `t/36` (`county_id`)
`live-series.sh 18` | `t/90`, `t/91`, `t/95` and `t/36` stop at `county_id` creating a lead; the rest pass
```
## 2026-10-19 - e-commerce survey on Odoo 16 (shop-1), live on shop16

Target: `shop16.localhost`, Odoo 16.0 (`base` 16.0.1.3), a fresh database with no demo data, the shop modules and `l10n_uk`, through the cluster proxy; ops config `tmp/ops-shop16.conf` (the administrator, `credential = password`, `allow_writes = 1`), and two portal logins made by `core.user` for the probes of what a portal user may do. Not a test file: a survey run by `scripts/shop16-seed.pl` and the probe scripts in `docs/reviews/ecommerce-survey-16-2026-10-data/`, reported in `docs/reviews/ecommerce-survey-16-2026-10.md`. No payment provider was installed or probed.

- Seed: `scripts/shop16-seed.pl` through `core.configure`, `core.import`, `core.make`, `core.set` and `core.user`; the run before the last planned nothing (every step keyed or looked up), and a first run on a fresh database was not repeated (shop16 was seeded once, with three corrections made on the way, listed in the survey). Seven goods products and a tote bag with six variants, seven lots with expiry dates, sixteen quants over six bins of the shop warehouse `SHOP`, two pricelists and three rules, two delivery methods, a consumer and a business customer each with a portal user, addresses and (business) a credit limit.
- Probes 1 to 10 of the spec ran; the answers, the evidence and the grades are in the survey. Orders on shop16 at the end: 5 confirmed, 2 cancelled and 14 draft; two customer invoices, one paid and one posted; one portal user registered.
- Timings (password credential): one line change 2.3 to 2.6 s as two `oom-ops` processes, 0.2 to 0.25 s in one process with one context, 0.7 to 0.85 s through `oomd`.
- Findings that changed shipped files: the behaviour files `sale.order`, `sale.order.line` and `account.move` for 16 gained actions, wizards and effects, and `product.product`, `choose.delivery.carrier`, `sale.advance.payment.inv` and `account.payment.register` for 16 are new; `t/47-agent-guide.t` does not ask the guide to table `scripts/shop16-seed.pl`.
- Findings for the shop pack (the survey, section 7): `core.read` has no context for a per-warehouse `free_qty`; no operation returns a price for a partner and a quantity, receives stock or deletes a record; `sale.confirm` does not report what it reserved; a stock quant made with `core.make` is reported `failed` by the `stock.quant` invariant though it applied.
- Left on shop16: the probes' orders, the 100 kg of almonds in `WH`, the portal users and their 0600 configs in the main checkout's `tmp/` (`ops-shop16-consumer.conf`, `ops-shop16-business.conf`, and their password files).

## 2026-10-19 - A person's call makes only the round trips its queries need (perf-2), live on 16, 18 and 19

From docs/specs/perf-2.md. Offline: `./scripts/run-tests.sh --summary` passes (133 files, 9731 tests). `t/70-perf-2.t` (91 tests) holds: a person's field definitions kept against a state read through another login, and none without one; the definitions of two logins never mixed in a file or an answer; the state read once for many clients in `cache_ttl_version`; a session's identity remembered by the SHA-256 of its id, in memory only, absent from every file the worker wrote, forgotten on a session fault and not asked again silently; one shared handle with no cookie jar, three requests (two people and one with no session) each sending only its own cookies; a closed connection reopened once for a read and never for a write; `cache_stamp_conf`; the doctor line `config.fields_cache`.

Live, `t/70-latency-live.t` (gate `ODOO_OOM_LIVE_LATENCY=1`): a login made under the stamp `lat-1019` with `base.group_user` only (not an administrator), a fixed read of four queries (`Odoo::Test::Perf2Ops::Page`: three `search_read` of three models and a `read_group`) asked of a daemon the test starts (one worker, a private socket) with that login's session id, alternating with the same four calls as raw JSON-RPC on one kept-alive connection; 3 warm-ups, then 20 runs of each. Requests are counted at `HTTP::Tiny` (`Odoo::Test::HttpCount`, loaded into the daemon by `PERL5OPT`). The host was busy (load 30 to 40, the cluster is shared), so the absolute values are high and only the pairs within one run compare. Medians in ms, requests per run in brackets:

```datatable
columns: Series | oomd before | raw before | gap before | oomd after | raw after | gap after
widths: 1.5cm | X | X | X | X | X | X
bold: 1
---
16 | 416.2 (8) | 198.2 (4) | 218.0 | 203.8 (4) | 199.4 (4) | 4.4
18 | 447.6 (8) | 213.4 (4) | 234.2 | 213.0 (4) | 207.6 (4) | 5.4
19 | 442.0 (8) | 212.7 (4) | 229.3 | 215.3 (4) | 209.4 (4) | 5.9
```

"Before" is the same test on the code of 0.34 (the library files stashed; the test files unchanged): the test fails there, on both its round-trip check (8 requests for 4 queries: who the session is, the three `fields_get`) and its margin. "After" passes on all three. The load beside each pair is in the FACT lines of the run (1-minute load before and after the 40 runs: 16: 37.6 and 38.1 after, 38.9 and 40.2 before; 18: 39.8 and 39.2 after, 37.9 and 36.6 before; 19: 35.0 and 33.5 after, 31.4 and 29.7 before). The first request of a daemon, which pays the definitions, the state and the identity, is 12 requests (16: 1174 ms, 18: 3288 ms, 19: 1813 ms under that load). The margin of the test is 40 ms; the gaps seen are 4.4, 5.4 and 5.9 ms, so it can be tightened to about 15 ms (the spec's target is 20) once the host is quiet.

The full live set on 16 (`live-series.sh 16` run from the worktree, then `live-proof.sh 16 t/*live*.t`): every file passes except two that fail the same way on the code of 0.34 (the stash check, 2026-10-19): `t/91-comms-live.t` test 12 (the composer leaves a mail `sent`, not as expected; the instance's mail setup) and `t/37-doctor-operator-live.t` test 4 (`pack.crm-page` is a warning: an installed 0.34 package left `/usr/share/odoo-oom/packs/crm-page`, which the pack-name rule of packs-2 refuses; the instance is not the cause). The other 38 files of `live-proof.sh 16 t/*live*.t` pass (1649 tests in all), `t/70-latency-live.t` among them, and the files of `live-series.sh 16` pass; its doctor line reports the same pack warning and 10 info lines, `config.fields_cache` among them.

Found: the cold request of a person is 12 requests where the definitions of three models, the state (three reads) and the session are paid together; that is paid once per worker, not per call. 17 and hr18 are not probed.

## 2026-10-19 - A light rows check and the OOM Lab's HR-apps findings (lab-36), live on 16, 18, 19 and hr18

From docs/specs/lab-36.md. Offline: `./scripts/run-tests.sh --summary` passes (141 files, 9916 tests). New files: `t/76-rows-light.t` (L-1: `Odoo::Ops::Rows`, `Odoo::Ops::File` and `Odoo::Ops::Client::Daemon` each loaded in a fresh `perl`, and the `Odoo::` modules that end up in `%INC`: no registry, operation, plan, runner, guard, context, mapper or client; `check` and `check_rows` give the same errors and words), `t/123-ids-in-domains.t` (O-24, O-25 with strings, integers and a non-numeric string, and a plan's `ids`), `t/124-pack-compose.t` (O-27: a pack cancels a leave through `Odoo::Ops::Pack->wizard`, with journal, read-back and revert, and composes an action; O-29 `may` and `has_groups` on 18 and, for the other method, on 16), `t/125-route-change.t` (O-28), `t/126-failed-answer.t` (O-26 through the library, `oom-ops --json` and the `oomd` wire) and `t/127-cli-streams-registry.t` (O-30, O-31). `t/64-discuss.t`, `t/64-discuss-series.t` and `t/64-discuss-live.t` follow `discuss.seen` becoming a `route` change.

Live, one series at a time (gate `ODOO_OOM_LIVE_LAB36=1`, set by `live-proof.sh`):

- `t/128-lab36-live.t` on 16 (46 tests), 18 (46) and 19 (48): O-24; O-25 on stamped partners (a many2one, a one2many and a many2many found by a digit string, a refusal naming the field and the value, `core.read` with string ids in its domain, a change's ids); O-26 (a write of a selection value Odoo does not have, through the library, `oom-ops apply --json` and `oomd`, Odoo's own words in `message`); O-29 as an ordinary login (`base.group_user` only, made by `Odoo::Test::GroupOperator`): `Odoo::Ops::Pack->may` for read, write, create and unlink of four models, each answer compared with what Odoo does when that login tries, and `has_groups`. The tables the run read are in `docs/MAPPER-SPEC.md` section 9.
- `t/64-discuss-live.t` on 16 (81 tests), 18 (82) and 19 (82): O-28 through `discuss.seen`, whose change is now a `route` with a precondition and a verify; a plan made, then the member's seen message moved by another client of the login, is refused `stale` and the route is not called.
- `t/129-pack-compose-live.t` on hr18, as the administrator (`LIVE_AS_ADMIN=1`), 20 tests: O-27; one stamped leave for the administrator's own employee, approved, cancelled through the wizard of a pack's plan, reset by the revert and by a composed action, deleted at the end (no leave named `lab-36` is left).
- Regression, the same series one at a time: `t/99-integration.t`, `t/98-integration-write.t`, `t/95-usecases.t` (on 16 and 19; on 18 `t/95` fails at its CRM lead create on demo18's known `county_id` fault) and `t/84-runner-fixes-live.t`, `t/79-core-has-groups-live.t`, `t/96-core-import-live.t` (on 16, 18 and 19) pass.

Found: on 16, 18 and 19 a raw `search` with `id in ["12", "13"]` answers the rows (Odoo reads the strings as numbers) while `parent_id = "12"` answers no rows and no error; the access check is `check_access_rights` with `raise_exception=False` on 16 and `has_access` on the empty recordset on 18 and 19 (`check_access` is private there; `check_access_rights` is still answered); on 18 Odoo cancels a leave through the wizard only once it is validated (a leave in `confirm` is refused, "This time off cannot be cancelled.") and the undo `action_reset_confirm` leaves it in `confirm`; `hr.leave` has no `active` field on 18. 17 is not probed.
## 2026-10-19 - core.has_groups drops unknown; rows text holds lines and tabs (fixes-37), live on 16 and 18

From docs/specs/fixes-37.md. Offline: `t/79-core-has-groups.t` (8 subtests; the answer is `groups` only, an unknown id is 0, no `ir.model.data` call, the scope is `has_group`, three groups make three calls in the transaction audit), `t/76-rows-params.t` and `t/76-rows-light.t` (newline, carriage return and tab pass; chr 0 to 8, 11, 12, 14 to 31 and 127 are refused naming the row and key; a key declared `{ type => 'str?', max => N }` takes N and the refusal names N; a bad key max is `config`; `Rows->check` and `Operation->check_rows` agree; `%INC` unchanged). Live, `t/79-core-has-groups-live.t` (stamp `gr1-1019-N`, an internal and a portal user, 4 ids of which one is made up), transaction audit counted:

```datatable
columns: Series | Calls before | Calls after | 50 ids
widths: 2cm | 4cm | 4cm | X
bold: 1
---
16 internal | 6 (4 has_group, 2 check_object_reference) | 4 (has_group) | 2.4 to 3.3 s (4.8 s before)
16 portal | 7 (4 + 3) | 4 | 2.8 to 3.0 s
18 internal | 6 (4 + 2) | 4 | 2.4 s
18 portal | 7 (4 + 3) | 4 | 2.4 s
```

The "before" is the same test run against the code of `main` before the change. `t/128-lab36-live.t` (`Pack->has_groups` as an internal login) passed on 16 and 18 with the answer carrying `groups` only. 19, hr18 and 17 not probed (the owner's live runs are on 16 and 18 for this piece). Found: `core.make` types the keys of a `lines.<field>` row from `fields_get` as `str` with the default 4096; its text keys now take newlines (no key there declares a longer `max`).

## 2026-10-19 - The generic pieces a shop needs (core-36), live on 16, 18, 19 and shop16

From docs/specs/core-36.md. Offline: `./scripts/run-tests.sh --summary` passes (136 files, 9954 tests). `t/110-acting.t` (114 tests) holds C-1: no service credential refuses before any call; a key Odoo refuses, an unknown login and the service login itself are `no-person` (the service credential is not signed in for them); the person is Odoo's answer whatever `partner_id`, `login` and `uid` parameters say, and `Acting::person` reads no parameter; `own` returns the person's and the company's orders, refuses another customer's, a missing one and a mixed list as `not-yours` in words that name the model and the ids and nothing else; a plan carries the person and the service login in its seal (an edited person is `fingerprint`); another person's apply, revert and resume are `not-yours` with nothing written and no journal; the service credential makes the writes (`create_uid`); every audit line, at the transaction level and in the run folder, names the person, `via` and `acts_for` and each call its `client`; the scope binds the service client (twin guard); the daemon path with `act_as` (plan, refused apply, the service label as no person, the `refused` and `command` lines marked); `doctor`'s `act_as` line; the pack lint; no key in any file or warning. `t/111-core36.t` (97 tests) holds C-2 (every allowed key sent, the others refused naming the list, the pricelist parameter and `context.pricelist` one thing, the data cache keyed on the context), C-4 (`core.read`, `get`, `set` applied, `make` and `archive` on a model with no dot), C-3 on 16, 18 and 19 (demand, reserved, state, lot and location per line, `fully_reserved`, a cancelled move not counted, an order with no move, a server without `sale_stock`, a read that fails leaving the confirm done) and C-5 (counts, a quant made, the reason as the inventory name, unchanged and ambiguous rows, revert by counter-adjustment, a stale revert, a wizard, usage errors).

Live, `t/112-core36-live.t` (gate `ODOO_OOM_LIVE_CORE36=1`, one series at a time, `OOM_STRICT_CALLS=1`): a stamped storable product `C36<time>-P1` counted at 15 in the warehouse's stock location and 5.5 in a bay made under it, then read with and without context, then confirmed twice (12 and 20 units).

```datatable
columns: Instance | Tests | Skipped | What ran
widths: 3.2cm | 1.6cm | 1.6cm | X
bold: 1
---
shop16 (admin, consumer, business, service) | 78 | 0 | C-1 to C-5; the survey's almonds read 37.75 for SHOP and 137.75 with no context through `core.read`
local 16 | 41 | 1 | C-2 to C-5 (C-1 needs shop16's configs)
local 18 | 41 | 1 | the same
local 19 | 41 | 1 | the same
```

C-1 on shop16: the service login `svc.c36@shop.example` (an internal user in `sales_team.group_sale_salesman_all_leads`, `base.group_partner_manager` and, for the revert, `sales_team.group_sale_manager`), configs `ops-shop16-service.conf` and `ops-shop16-service-pw.conf` 0600 in the main checkout's `tmp/`. As the consumer (`alice.shp@consumer.example`, partner 7) `acting.basket` planned a draft quotation for her partner; she applied it and Odoo shows `create_uid` the service login; the same plan applied by the business contact is `not-yours` with nothing written; her `own` of the business customer's order is `not-yours` naming `sale.order <id>` and nothing of Bramble, an order id that does not exist the same; the business contact's own writes the company's order (the commercial partner); the revert of the quotation is refused for the business contact and applied by her (the service login unlinks the draft); the audit file holds the person's login and uid, `via` and `acts_for` on every line of the run, `client` `service` on the create and `person` on the person's own calls; neither person's password nor the service's is in any file of the run.

Found: (1) on 16 Sales/User (all documents) may create and write a `sale.order` but not delete one (Sales/Administrator only), so the revert of a made quotation failed until the service login held that group. (2) A plan made with one person's config is `refused/instance` for another person's config (the instance carries the login) before `not-yours` is reached; the person check is the wall where one config serves many credentials (oomd labels and sessions). (3) After `action_confirm` the order's move is `waiting` with nothing reserved on the 16 demo (warehouse `pick_ship`) and reserved at once on the 18 and 19 demos with the same route; in a one-step warehouse (shop16's SHOP) it is reserved at once; `sale.confirm` reports what the line's moves hold. (4) The demos have no model without a dot but `base` and `_unknown`, and `website` is not installed there and cannot be without a restart: C-4 is shown on shop16 (`website` read, set, reverted) and, on the demos, by Odoo's own answer for `base` (16 and 18 `has no field 'id'` from OOM's check after `fields_get`, 19 `You are not allowed to access 'Base' (base) records`). (5) The inventory move's name reads the reason on 16, 18 (`<reason> (Administrator)`) and 19. (6) `lot-totals-internal` is not applied to `stock.adjust` (a count changes a lot's total by its difference); the result says the totals before and after. (7) `oomd` with `act_as` was exercised through `Odoo::Ops::Service` in daemon mode on the offline fake and not on a live socket.

## 2026-10-19 - The shop pack on Odoo 16 (shop-2), live on shop16

From docs/specs/shop-2.md. Offline: `./scripts/run-tests.sh --summary` passes (147 files, 10440 tests). `packs/shop/t/10-shop.t` (306 tests, on the shop-shaped fake `packs/shop/t/lib/Odoo/Test/ShopFixture.pm`, which keeps the computations the pack asks of Odoo as shop16 gave them): the twelve operations load and use only the pack contract (lint), every one declares `acts_for`, takes no person among its parameters and only plain parameter types; Odoo 17 and a server without `website_sale_delivery` are `refused/not-applicable`; the bands at 0, 0.5, 10, 10.001, 49.999, 50 and 80 free against a low level of 10 and the greatest of two reorder rules (50) as the good level, read again at each call, the other warehouse's rule and stock not counted; out of stock cannot be ordered, an unpublished product and an archived variant are no longer available, a product that allows out-of-stock orders is none and orderable, a service is not stocked; the catalogue for the consumer, the business customer and the visitor (tea 5.90, 5.42 and 6.50; almonds at 12 kg 10.80; rice at 12 kg 3.20), its search, category, pages and ribbons (the product's own and its tag's); a product the customer cannot read is answered as no longer available with its alternatives; `shop.basket_from` (a basket made and followed, rows held with their reasons, a second call raising a line, the basket's own quantity counted against what is free), `shop.line` (add, change, remove, unchanged, every refusal and its words, a duplicate line removed), `shop.address` (a new address a child of the commercial partner, the company's addresses for the business contact, another customer's address refused), `shop.delivery_methods` and `shop.delivery` (published methods with the wizard's prices, a second method replacing the line, a method Odoo does not offer refused), `shop.confirm` (confirmed; short after a competing order took the stock, cancelled and its reservation released; a cancel Odoo did not carry out is a failed change; an empty basket held; the credit warning a note, never a block); the person never from a parameter, another customer's order refused `not-yours` for every write in the same words with nothing of the other customer, a plan applied by another person refused, no person for the service login itself; the audit naming the person and `via`, and no credential in any file.

Live, `packs/shop/t/20-shop-live.t` (gate `ODOO_OOM_LIVE_SHOP=1`, `OOM_STRICT_CALLS=1`) on shop16: 145 tests, 0 skipped, stamp `SH2<time>` (stocked products, a reorder rule and a website category are made under it; at the end the orders are cancelled, the products and the address archived, the stock counted back to 0 and the category deleted). Stock was brought to known figures with `stock.adjust`; the survey's leftover probe orders (23: S00001 to S00033 of Alice and Bramble, draft and confirmed) were cancelled first with `sale.cancel`, which gave the seeded stock back (almonds 37.75, rice 55.125, tea 40 free, as seeded), and the run's own orders are cancelled at its end.

```datatable
columns: What | Result on shop16
widths: 4.4cm | X
bold: 1
---
Bands | read by hand against the levels: free 0, 3, 5, 6, 29, 30 and 41 of a product with low level 5 and reorder maximum 30 gave none, low, low, available, available, good, good, each equal to the figure computed by hand from `free_qty`, the template's `available_threshold` and the rule's `product_max_qty`, and `free_qty` read live each time
Price equal to the line price | for the consumer (almonds 3.5 kg 14.40, tea x12 5.90, rice x12 4.80) and the business customer (10.80, 5.42, 3.20): `shop.product` and `shop.catalogue` give the `price_unit` and `price_total` of the line `shop.basket_from` made; across a quantity break the business rice at 5 kg and at 12 kg equals its line each time (4.00 and 3.20)
Consumer to confirm | `shop.basket_from` (almonds, tea, rice), `shop.line` (a stocked product added, rice removed, the same quantity unchanged), `shop.address` (an address added as a child contact and made the delivery address), `shop.delivery_methods` and `shop.delivery` (the by-weight method at the wizard's price, then a second method replacing the line), `shop.confirm`: `confirmed`, Odoo's state `sale`, each line's reserved quantity equal to the move lines read by hand, `shop.order` and `shop.orders` as the customer, and the business customer reads none of it (count 0)
Business customer short | P2 x10 with 12 free; a competing order took 8; `shop.confirm` answered `short` (wanted 10, reserved 4, short 6), the order is `cancel`, free stock read 4 before and after (the reservation released, the competitor's 8 the only ones held), the basket gone
Refusals | out of stock, no longer available (unpublished), quantity off the precision, more than free (`5 asked, 4 free`), basket_from's holds, a delivery method Odoo does not offer, a confirmed order is not a basket; the consumer naming the business customer's order for `shop.line`, `shop.address`, `shop.delivery` and `shop.confirm` is `refused/not-yours` (`sale.order N is not yours`, nothing of the customer), as is an address of another customer and a plan applied by the business customer
Audit | every line of the runs names the person (`login`, `uid`) and the service login in `via`; the service client's create of the order is a line of the customer; no password in the audit, a plan, a journal or a run file
Catalogue | by website category, search text, page, the visitor at the public pricelist (tea 6.50) and the consumer at 5.90, an unpublished product left out, the product's ribbon
```

Latency, `packs/shop/t/30-shop-latency-live.t` (gate `ODOO_OOM_LIVE_SHOP_LATENCY=1`; perf-2's method: a private `oomd` with one worker, the consumer's web session as the request's credential, the service login's API key as `act_as`, 3 warm-ups then 20 changes, the HTTP requests counted at HTTP::Tiny and a raw JSON-RPC call timed on a kept-alive connection with the same session) on shop16, with the host's load beside each figure:

```datatable
columns: What | Figure
widths: 6cm | X
bold: 1
---
First change (cold) | 2776 ms (plan 2427, apply 349), 24 + 6 requests (definitions, who the customer is, the service sign-in); load 6.78
A change of a quantity, plan then apply | median 658 ms (min 627, max 705) over 20 changes; load 6.78 before and 5.82 after
Its plan (`shop.line` run) and its apply | plan median 441 ms (413 to 481), apply median 220 ms (196 to 252)
One raw JSON-RPC call, kept alive, same session | median 45.8 ms (45 to 49)
HTTP requests per change | 12 each (10 on `/jsonrpc`, 2 `res.partner` reads with the session, which ask who the customer is); 12 raw calls would take 550 ms, so OOM adds 108 ms to the change
```

Found: (1) The service login (`sales_team.group_sale_manager`) cannot read `ir.module.module` (`Administration/Settings`), so the pack asks `fields_get` of the models it stands on instead of the modules. (2) Odoo's record rule hides an unpublished product from a portal login: `product.template` `read` faults `You are not allowed to access 'Product' (product.template) records` for it and `search_read` leaves it out, so `shop.product` answers a customer's reorder of an unpublished product from the service credential with its name and alternatives only. (3) `sale.order.action_cancel` of a confirmed order opens the `sale.order.cancel` wizard and cancels nothing unless the context carries `disable_cancel_warning`: the first live run of `shop.confirm` answered a short order cancelled while Odoo held it as `sale` with the reservation; the pack now sends the context and reads the state back, and a short order that is not cancelled is a failed change. (4) An operation that acts for a person refuses the service login itself as the request's person (`no-person`), so an anonymous visitor cannot be the service credential: the site signs the visitor in as a portal login whose partner has the public pricelist (the seed makes it). (5) Odoo's `sale.order` `onchange` prices the lines under the pricelist the order carries: asked once with only the partner, the lines were priced at the public pricelist (consumer tea 6.50, business almonds 14.40); the pack asks for the partner's pricelist and fiscal position first and gives them with the lines. (6) An operation is a read or a write, so the delivery methods and prices are `shop.delivery_methods` (a read) and `shop.delivery` sets one. (7) A `call` change cannot name a record an earlier change made (only a `custom` change can, `id_ref`), so the customer follows a new basket through `message_partner_ids` in the create's values, which the portal customer reads at once. (8) The `plan` audit line that `Runs->index_plan` writes after an `acts_for` operation has run carries the person's `login` but not `via` or `acts_for` (the lines of the run itself carry both). (9) The pack's `oom_min` is 0.35, the running OOM's version, because `lib/Odoo/Ops.pm` is still 0.35 while the open changelog entry is 0.36; the pack needs the 0.36 `acts_for`, so the release raises both. (10) `core.user api-key-revoke` keeps the newest key of a name, so a key a run mints cannot be taken back by it: the latency run keeps one 0600 key file beside the role configs, and two keys minted by its first attempts (`LAT422607`, `LAT422625` for `svc.c36@shop.example`, whose files are gone) are left on the disposable instance. 17, 18 and 19 are not probed (the pack is for 16).


## 2026-10-19 - A basket change in fewer requests, and the shop login that never deletes (shop-3), live on shop16

From docs/specs/shop-3.md. Offline: `./scripts/run-tests.sh --summary` passes (149 files, 10490 tests; two files are new: `t/111-acting-remembered.t`, 8 tests, and `packs/shop/t/12-shop-3.t`, 41). `t/111-acting-remembered.t`: the first request of a session asks Odoo for the commercial partner of their partner; the identity the daemon keeps holds it; a request that carries that identity makes no request at all to know the person; an identity for another partner is asked again; an identity without it is verified as before. `packs/shop/t/12-shop-3.t` (on the shop fixture, in which the shop login is refused the delete of a `sale.order` as Odoo refuses it): the revert of a run of `shop.basket_from` and of `shop.line` that made the basket cancels the order (the plan's change says `cancel the basket sale.order N (draft -> cancel); a quotation is cancelled, never deleted` and why), sends no unlink of an order, leaves the order in Odoo as `cancel` and no longer the customer's basket; a basket confirmed since is refused `stale`, not cancelled; quantity 0 unlinks the line and leaves the order a draft; the requests of a plan (from the transaction-level audit) are `website.search_read`, `sale.order.search_read`, `sale.order.line.search_read`, `product.product.read` and `uom.uom.read`, of an apply `sale.order.line.read`, `write`, `read`, of a removal's plan the first three only; an order named is read once; another customer's order is `refused/not-yours` in the same words. Against the code before this work 23 of the 41 tests of `12-shop-3.t` fail. The existing tests (`packs/shop/t/10-shop.t`, 306 tests; `t/110-acting.t`, `t/111-core36.t`, `t/70-perf-2.t`) pass unchanged.

The service login on shop16 (`svc.c36@shop.example`, uid 9) held `sales_team.group_sale_manager` (Sales: Administrator); it was taken off as the administrator with `core.user` (`{"action":"groups","login":...,"remove":["sales_team.group_sale_manager"]}`, plan `20261019165929-core.user`, applied and verified: 1 change, 1 verified). It then holds `sales_team.group_sale_salesman` and `group_sale_salesman_all_leads` (Sales: User) and the technical groups listed in `packs/shop/README.md`.

Live, `packs/shop/t/20-shop-live.t` as Sales User only: the code before this work, 145 tests, 0 failed (nothing in it reverted a basket); with this work, 161 tests, 0 failed, including the new block that has `shop.basket_from` make a basket of two lines and reverts it as the consumer through the service login: the order is `cancel`, its two lines unlinked, no order deleted; Odoo refuses the service login the delete of that cancelled quotation (`You are not allowed to delete 'Sales Order' (sale.order) records. This operation is allowed for the following groups: Sales/Administrator`); quantity 0 on a line unlinks it and the draft order stays. The new block run against the code before this work: 5 of 161 fail (the revert of a basket made by `shop.basket_from` unlinked its two lines, then failed on the order, leaving it a draft with no lines: `undo-create` done 2, failed 1).

Direct probe as the service login on shop16 (Sales User, `tmp/svc-rights.pl`): a line of a draft order unlinks (ok); a line's quantity written to 0 (ok, the line stays); a draft order unlinks (refused: Sales/Administrator only); `action_cancel` with `disable_cancel_warning` (ok, state `cancel`); the cancelled order unlinks (refused). `check_access_rights` for the login: `sale.order` read, create, write; `sale.order.line` read, create, write, unlink; `res.partner` read, create, write, unlink; `product.product`, `product.template`, `uom.uom`, `stock.warehouse.orderpoint`, `stock.quant`, `website`, `delivery.carrier`, `account.tax`, `product.pricelist`, `res.currency`, `product.ribbon`, `product.tag` read; `stock.move` read, create, write; `stock.move.line` read, create, write, unlink; `choose.delivery.carrier` read, create, write; `ir.module.module` none.

The requests of one `shop.line` change (quantity of the tea tin 2 to 3 and back, an existing basket), in order, as `packs/shop/t/30-shop-latency-live.t` names them (`Odoo::Test::HttpCount` writes the model and method of each JSON-RPC request, never an argument), before and after:

```datatable
columns: Phase | Before (12) | After (8)
widths: 1.6cm | X | X
bold: 1
---
plan | 1 `res.partner.read` as the customer (the person's commercial partner); 2 `website.search_read` (service: the website and its warehouse); 3 `sale.order.search_read` (service: the basket); 4 `sale.order.line.search_read` (service: its lines); 5 `product.product.read` (service: free stock for the warehouse); 6 `product.template.read` (service: sale_ok, published, thresholds, unit); 7 `stock.warehouse.orderpoint.search_read` (service: the reorder maximum, for a band `shop.line` does not use); 8 `uom.uom.read` (service: the unit's rounding) | 1 `website.search_read`; 2 `sale.order.search_read`; 3 `sale.order.line.search_read`; 4 `product.product.read` (the variant and its template's fields in one read); 5 `uom.uom.read`
apply | 9 `res.partner.read` as the customer (again); 10 `sale.order.line.read` (service: the stale check of the before-image); 11 `sale.order.line.write` (service); 12 `sale.order.line.read` (service: the read-back) | 6 `sale.order.line.read` (stale check); 7 `sale.order.line.write`; 8 `sale.order.line.read` (read-back)
```

Latency through a private `oomd` with one worker (the consumer's web session, the service login's API key as `act_as`, 3 warm-ups, 20 changes), with the host's load (`/proc/loadavg`, 1 minute) beside each figure. The wire time of a request is measured at HTTP::Tiny, so the sum of a change's requests is the time the same requests cost raw as OOM sent them, and OOM's share is the change's time less that sum:

```datatable
columns: What | Before | After
widths: 4.4cm | X | X
bold: 1
---
Requests per change | 12 (plan 8, apply 4) | 8 (plan 5, apply 3)
Change, plan then apply | median 669 ms (635 to 718); load 2.54 before, 2.53 after | median 467 ms (426 to 480); load 2.95 before, 2.80 after
Plan, apply | 446 ms, 232 ms | 287 ms, 181 ms
The same requests on the wire, summed | median 640 ms (607 to 689) | median 441 ms (400 to 451)
OOM adds | median 29 ms (27 to 36) | median 28 ms (24 to 34)
One raw JSON-RPC call, kept alive | median 45.7 ms | median 45.5 ms
First change (cold) | 24 + 6 requests, 2377 ms | 21 + 5 requests, 2896 ms
```

Earlier runs on the same code at a load of 7.7 to 10.8 (shared with other builds) gave 705 ms and 40 ms OOM share before, 663 to 496 ms and 34 ms after: the sum of the requests moves with the host, OOM's own share stays at about 30 ms. `t/30` now asserts 5 requests for the plan and 3 for the apply, at most 8 in all, and OOM's share at most 40 ms.

Found: (1) The shop pack's `pack.yaml` stays at 1.0.0 because `packs/shop/t/10-shop.t` asserts that version and the tests are to pass unchanged; the release names the pack version. (2) With `sales_team.group_sale_manager` off, the whole shop live test passed before any code change, because nothing in it undid a basket; the only delete in the pack was the generic revert's unlink of a made `sale.order`, which Odoo refuses to Sales User (the shop-2 entry's finding 1 is why the manager group was ever held). (3) `Odoo::Ops::Runner->revert_plan` of a run that made records through plain creates unlinks them; an operation that cannot delete says so by making the record through a `custom` change with `undo_custom`, which is how the basket is made now. (4) `30-shop-latency-live.t` still leaves two API keys on the disposable instance (the shop-2 entry's finding 10), and the live test's cleanup prints `stock.adjust: no product with default_code` because it archives the stamped products before it counts their stock back (the stock stays as the run left it; the code before this work prints the same). (5) Not built, by the spec's own caution: a basket and its lines in one read (a newer empty draft order would be passed over for an older order with lines), the website kept in the worker (a warehouse changed in Odoo would be read late), and plan and apply as one request (a protocol change to `oomd` that the caller's binding decides; with it the stale check read and one more request would go). 17, 18 and 19 are not probed (the pack is for 16).
## 2026-10-19 - A list mailing to one region of its lists (mail-37), live on demo16

From docs/specs/mail-37.md. Offline: `./scripts/run-tests.sh --summary` passes (150 files, 10664 tests). `t/137-mail37.t` (136 tests, on the mailing fixture, now with `mailing_domain`, `mailing.contact.country_id` and `res.country`): the domain texts and their reading; `mailing.contact_country` (every bucket, a lower-case code and an upper-case address, an address on contacts that disagree and on contacts that agree, the revert, a CSV, 17 and 18 refused); `mailing.create` with `country_in` and `country_not_in` (the domain, the plan notes, the read-back, a rewritten domain told as `read-back differs`, a new draft for another filter and `exists` for the same, `sent before` only for the same part, usage errors, an update and the lost filter on a change of lists); `mailing.send` counted over the part; `mailing.status` `domain`, `recipients_now` and `still_to_go` (admin and operator); `mailing.partition` (a partition, a blacklisted contact, a gap, an overlap, an address on contacts of two parts, a file, usage). `t/138-mail37-tool.t` (60 tests): `oom-mailshot partition` and its `--check`, `prepare` with a filter, with `--parts --part` (partition read first, a gap refused, no mailing made), with two lists, `watch` and `status` on a done mailing with mail to go.

Live, `t/139-mail37-live.t` (gate `ODOO_OOM_LIVE_MAILING=1`) on demo16 (Odoo 16.0, `mass_mailing` 16.0.2.5, the cluster's mail catcher), stamp `M37L<time>`: 96 tests, 0 skipped; `t/83` and `t/85` still pass there (440 tests).

```datatable
columns: What | Result on demo16
widths: 4.4cm | X
bold: 1
---
Contacts | ten contacts on two lists (one on both), eight with a country (AU, JP, US, GB, DE, SG, CA, BR) and two with none; `mailing.contact_country` planned eight `set`, one `invalid-row` (no country), one `unknown-country` (ZZ) and one `no-contact`, applied with eight verified writes; a second run planned `same` throughout
Partition | apac 3, americas 3, emea 4 contacts, whole 10, `ok`; Odoo's own counts for the same filters asked by hand through `country_id.code` were 3, 3 and 4 and sum to 10; `check=1` passed, a gap (two parts) was refused `not-a-partition` naming 4 contacts in no part, an overlap the contacts in more than one part
One mailing per part | the same subject and both lists, `country_in` or `country_not_in`; each `mailing_domain` read back as written (nothing rewritten, `not_verified` 0), each mailing's `total` equal to the partition's count; the same part again `exists`; a mailing with no filter has `[('list_ids', 'in', [A, B])]` and `total` 10; an update wrote only the domain and `total` followed (1 in Australia), a change of lists recomputed it, lists and a filter in one update kept the filter
Send | `mailing.send` counted 3, 3 and 4 addresses per part and noted the mailing's own domain; the catcher held ten mails, one for each contact, each trace list equal to its part's contacts, `recipients` equal to `sent` and to `recipients_now`, nothing still to go
Unsubscribe | the link of the apac mail of bob (one list) and the emea mail of fay (both lists), through `/mail/mailing/<id>/unsubscribe` on the instance: bob opted out of ListA, fay of ListA and ListB; ann (same part) and dan (another part) stayed subscribed; `mailing.contacts opted_out=1` read exactly bob and fay
Mail to go | on the done apac mailing one trace set `outgoing`, one `error` (`mail_smtp`) and a `mail.mail` made `exception`: `still_to_go` counted 1, 1 and 1 with the addresses, Odoo's own `scheduled` and `failed` read 1 and 1; `oom-mailshot watch --until done` timed out saying so (exit 1), reached once the trace was `sent` and told the one in error
Tool | `prepare --parts --part americas` read the partition, made the draft (Odoo's total 3, matching) and `partition --check` exited 0
```

What Odoo did with the domain. 16: `mailing_domain` is stored and writable; the default after a create is `[('list_ids', 'in', [ids])]` with no blacklist term (the term is added only for a model that has `is_blacklisted`, and the model named is `mailing.list`); writing `contact_list_ids` recomputes the domain, even to the same lists, and a domain given in the same create or write is kept; Python-literal and JSON texts read back verbatim; `total` and the send follow it. 18: read from the 18.0 source only (the same code, `mailing.contact.country_id` present); demo18 has no `mass_mailing` and the pack has a profile for 16 only, so nothing was run there (the new operations answer `refused/not-applicable` naming the module). 19: no `mass_mailing` here either, not probed.

Found: (1) the default domain has no blacklist term, unlike the spec's reading; (2) `mailing.send`, `mailing.preview` and `mailing.status` counted a filtered mailing over every contact of its lists (`over-max` would have refused a part of a large list, and a preview showed a contact of another part), so they follow the mailing's domain now; (3) three parts share subject and lists, so `exists` and `sent before` would have held the second part and `prepare` would have updated the first part's draft in place: both compare the domain; (4) a `mail.mail` made with no document (`model` and `res_id` empty) cannot be deleted even by the administrator (`Document type: Message, Operation: unlink`), so the live test makes its exception mail on the mailing's thread and one earlier run left a mail (3711) on demo16, which was attached to a throwaway mailing and deleted with it; (5) the runner's after-image was never compared with the plan, so a domain Odoo rewrote would have read as verified: a create or write that names `compare` fields now fails verification and lists `read-back differs`; (6) a `like` domain on an address is case-sensitive, so the test's own cleanup uses `ilike`; (7) the SMTP disconnect of the filing was not reproduced (Odoo 16's `_send` re-raising it is read from the source).
## 2026-10-19 — OCA helpdesk on Odoo 16 and 18 (helpdesk-1)

Targets: demo16 and demo18 of the local odoo-cluster, with the OCA/helpdesk 16.0 and 18.0 branches of 2026-10-19 (`helpdesk_mgmt`,
`helpdesk_mgmt_sla`, `helpdesk_mgmt_stage_validation`) installed. Stamped fixtures under a fresh stamp each run; three portal logins
in two companies and a helpdesk service login (Helpdesk "User") made once under the stamp `HD1a`. The mail catcher answered the
connection but not a request (Mailpit hung), so the runs sent Odoo's mail to a server that refuses at once and the catcher checks
were skipped: the mail that reaches the catcher is not proved in this run.

- `t/130-helpdesk-live.t` (operator operations): 133/133 on 16, 135/135 on 18. The reference lists; a ticket with a file, an unknown
  sender, a held team and a held non-member; update with the before-image refusing a stale plan; assign (unknown, non-member, member,
  unassign); a reply with a file naming the customer and a note with no recipient, the reply held irreversible by a revert;
  the stage rule (held with the module's own words and the same fields Odoo names when the write is made, then moved with the
  fields set); close mailing the stage's template (a `mail.mail` made), reopen leaving `closed_date`; a change of team (16 resets the
  stage and keeps the user, 18 keeps the stage and removes the user); the SLA deadline read against the rule (16 after the cron body,
  18 as a row in progress); three tickets made, assigned, moved and updated from rows and the four runs reverted last first; the
  Helpdesk "User" login's own login reading and posting a note.
- `t/131-helpdesk-customer-live.t` (customer operations): 58/58 on 16, 58/58 on 18. `helpdesk.my_tickets` for two logins of one
  company and one of another; `helpdesk.my_ticket` with the public conversation, no note and the file named; `helpdesk.raise` for the
  verified person with a file (a person is never a parameter; a plan applied by another person refused `not-yours`);
  `helpdesk.my_reply` with a file authored by the customer; `helpdesk.my_close` (not-yours for another company's ticket and for one
  only followed; reverted by the person only); the audit names the person and the service login; no password in any file.
- `t/132-helpdesk.t` (offline, 16 and 18): 225 checks on `t/lib/Odoo/Test/HelpdeskFixture.pm`, and the refusal of 17 and 19.

Findings: the portal rule reads followers by company, so a ticket another company's customer follows is seen by every login of the
follower's company (probed: with `message_partner_ids in [user.partner_id.id]` in its place the logins read exactly their company's
tickets and those they follow; the rule was written through `ir.rule` and put back); a portal login cannot post on 16 (`Access
Denied`), can on 18, and cannot attach a file on either; 18's `notes` field and `helpdesk.sla` read for a portal login; `/ticket/close`
checks no ownership; a team's membership is cached in a user's record rules; Odoo lower-cases a portal login; the follower field is
not in a portal login's `fields_get`. The operator user each run makes is archived, not deleted (Odoo keeps a user that has acted).

## 2026-10-20 - A change whose answer never came is unknown (runs-38), live on demo16 and demo18

`t/143-runs-38-live.t` (gated by `ODOO_OOM_OPS_CONF` and `ODOO_OOM_LIVE_RUNS=1`), 39 of 39 on demo16 (Odoo 16) and 39 of 39 on demo18
(Odoo 18), one series at a time, JSON-RPC, a read timeout of one second. Offline: `t/142-runs-38.t`, 98 tests.

- A thousand partners made by one `create` call (a batch of 1000 creates with `unique_by`): Odoo needs over a second, the answer does not come,
  and all 1000 changes are journalled `unknown` (`error.kind` `transport`, the reason), none `failed`; the apply returns in about a second while
  the retry ladder (0, 2 and 5 s of sleeps) would have taken seven. Odoo finishes the work after the client has gone: 1000 partners, and still
  1000 nine seconds later, so the write was sent once.
- `Runner->resume_plan` finds all 1000 made by their `unique_by`, appends `done` (`found made on resume`) for each and carries nothing; it makes
  nothing.
- A `call` change (`res.partner` `unlink` of 2500 written-to partners, no `verify`), applied with `oom-ops apply` on a half-second timeout after a quick
  write: exit 3, `unknown 1` in the counts, `unknown: res.partner drop-all: ... Timed out ... (the request was sent and no answer came; Odoo may have
  made this change)` and the `fix:` line, no `failed:` line. `oom-ops resume` refuses `refused/unknown-outcome` (exit 1) naming the change and
  nothing is journalled; `resume --assume-done drop-all` journals `done` with `assumed done by <actor>`.
- A fault Odoo answered (a field that does not exist) stays `failed`; a connection to a closed port is a transport error that was not sent.
- Before and after, one `create` of 600 partners on a one-second timeout with the default ladder (demo16): the client before this change sent it again
  after the timeout and the sleep, and Odoo held 1200 partners; now one send, `sent=1`, and Odoo holds 600.
- Finding: HTTP::Tiny's timeout did not fire on the first request of a fresh TLS connection. On demo18 a one-second timeout let a 2.9 s answer through
  (the same client over a connection already in use timed out at 1.0 s); on demo16 a half-second timeout did too, once. The test therefore puts
  the slow call after a quick request on the same connection. In these runs `timeout` held on a connection in use and not on a new one.
## 2026-10-20 — The helpdesk service login never deletes; a raised ticket gets the portal's acknowledgement (helpdesk-2)

Targets: demo16 and demo18 of the local odoo-cluster, one series at a time. The helpdesk service login (`HD1a`) was changed from
"User" to "User: Team tickets" through `core.user` as the administrator (a `groups` row removing `helpdesk_mgmt.group_helpdesk_user`;
it keeps `group_helpdesk_user_team` and `group_helpdesk_user_own`), on 16 (uid 891) and 18 (uid 552); each live run makes the teams
it uses and adds the login to them (the membership, then the same group written to the user again, for Odoo's rule cache). The mail
catcher (Mailpit v1.31.6) answered. demo18's company had no email and the instance set no `mail.catchall.domain`, so Odoo left a
stage template's mail in state `exception` (`You must either provide a sender address explicitly ...`); the company's email was set
to `hello@example.com` through `core.set` (demo16 had it), after which the mail is sent at once.

- `t/130-helpdesk-live.t`: 147/147 on 16, 149/149 on 18. New: the close mail (the stage's template) reaches the catcher; the reply
  mail reaches it (it ran: helpdesk-1 could not); the service login holds "User: Team tickets" and not "User"; it sees a team's
  tickets as a member; Odoo refuses it a delete of a ticket; a ticket it makes through `helpdesk.create` is closed by its revert, not
  deleted; the record-rule cache reproduced (a member added to a team saw nothing until the same group was written to the user again,
  16 and 18); the revert of the run that made three tickets closes them.
- `t/131-helpdesk-customer-live.t`: 70/70 on 16, 70/70 on 18. New: a team's first stage carries a template (a stage of the test, as
  the stock first stage has none), `helpdesk.raise` makes the ticket in it, and the acknowledgement reaches the catcher at the
  customer's address ("The ticket HT00158 stage has changed." on 16, "The ticket HT00126 stage has changed." on 18); the revert of the
  raise by the person closes the ticket, leaves it in Odoo and removes its file.
- Offline: `t/143-helpdesk-2.t` (58 checks, 16 and 18): the revert of `helpdesk.create` and `helpdesk.raise` plans no unlink of a
  ticket and closes it (in the team's own closed stage where it has one, in Done otherwise, left alone where it is closed),
  removes the file; the first stage at raise (a stage of another company is skipped; the plan line names the template, or says the
  stage has none); no team sends no stage; a category's default team on 16 only. `t/132-helpdesk.t` is unchanged apart from the
  plan's change kind.

Findings: Odoo's stock first stage has no mail template (only Done, Cancelled and Rejected carry one), so a portal ticket on a stock
instance mails nothing until a stage first in the team's order has a template; a stage template's mail needs a sender, which is the
company's email, and demo18 had none; on 18 the module sets the first stage itself when a team is given, so only 16 needed the stage
sent; `helpdesk.create` sends no stage (an operator-made ticket on 16 gets no acknowledgement; the spec asked for it on raise only).

## 2026-10-20 — `helpdesk.create` sends the team's first stage too (helpdesk-2 addendum)

Targets: demo16 and demo18, one series at a time, under a fresh stamp each run; the mail catcher answered and both companies had an email.

- `t/130-helpdesk-live.t`: 153/153 on 16, 155/155 on 18. New: a team of the test with a first stage that carries a mail template; the plan of an operator's `helpdesk.create` for that team sends the stage and names the template; Odoo makes the ticket in it; the acknowledgement reaches the catcher at the customer's address ("The ticket HT00170 stage has changed." on 16, "The ticket HT00130 stage has changed." on 18); a `stage` the caller names is sent instead. The test removes the team and the stage with the rest.
- Offline: `t/143-helpdesk-2.t` (74 checks, 16 and 18): the first stage at create (a stage of another company is skipped; the plan line names the template or says there is none); a named stage; an unknown stage held `unknown-stage`; no team sends no stage.
## 2026-10-20 - The mailing pack on Odoo 18, and a chunked send (mail-38), live on demo16 and demo18

Targets: demo16 and demo18 of the local odoo-cluster (`mass_mailing` installed on demo18 for this piece), with the cluster's mail
catcher (Mailpit v1.31.6) behind the outgoing mail server: every mail went to it, none to a real address. Each live file ran alone,
one series at a time, under its own stamp; every stamped record was removed (no mailing, contact, list, blacklist row, user or mail
server was left on either instance, checked after the runs) and the catcher's copies deleted.

- `t/85-mailing-live.t`: 279/279 on 16, 257/257 on 18. On 18 the same run-book with the 18 shapes: the subscription model
  `mailing.subscription`, the unsubscribe link `confirm_unsubscribe?document_id=&email=&hash_token=` in each caught mail, the test
  mail with the `[TEST]` subject and Odoo's generic link, `mailing.preview` answering `rendered_by: none` with the recipient, the
  tracking and the tracked links (the click path built from them equals the link in the caught mail), the mailing operator block,
  and a chunk of 2 as the operator (applied, not verified, the note naming `mail.mail`).
- `t/83-mailshot-tool-live.t`: 166/166 on 16, 167/167 on 18 (the whole run-book through `oom-mailshot`; on 18 the test mail's
  subject, the generic link and `none` for the preview fallback are asserted).
- `t/139-mail37-live.t`: 96/96 on 16, 96/96 on 18 (it skipped 18 before): the country in bulk, the partition, three parts of one
  message each mailing ten contacts once, a done mailing with mail still to go. The unsubscribe link of a part works on 18: the GET of
  `/mailing/<id>/unsubscribe` with the mail's query opts the contact out of the mailing's lists (two lists for the contact on both),
  and a contact of the same part who did not click and one of another part stayed subscribed.
- `t/37-doctor-operator-live.t`: 20/20 on 16, 20/20 on 18 (it skipped 18 before, for want of the group): doctor as a user with
  the mass-mailing group alone. On 18 the stock profile (standing in from 17) warns for any user; the test now names that and does
  not count it against the user's rights.
- `t/143-mail38-live.t` (new): 56/56 on 16, 56/56 on 18. A stamped mailing to 25 contacts: `mailing.send chunk=10` three times (10, 10,
  then the 5 that remain when 10 is asked). After each chunk the catcher holds 10, 20, 25 mails of the mailing, each address once, and
  the mailing has the same number of traces; `mailing.process` (the mass-mailing queue job run in the request, then the mail queue)
  ran after each chunk and the catcher and the traces were unchanged; the mailing is `done` between chunks and at the end, and
  `mailing.status remaining=1` reads 15, 5, 0. A further chunk is refused `nothing-remaining`; a mailing in the queue (scheduled a day ahead)
  is refused `queued`. A second mailing is sent by `oom-mailshot drip --chunk 10 --every 0.1` (three chunks, 6 s apart at least, a
  `--once` afterwards that finds none remain and sends nothing).
- Offline, `./scripts/run-tests.sh --summary`: 160 files, 11,346 tests, green. New: `t/140-mail38.t` (37; the profile and the
  behaviours of 18, and `t/42` 445, `t/137` 136, `t/138` 60 and `t/46` 438 run again against the 18 fake, which `MailingFixture`
  builds with `series => 18`), `t/141-mail38-chunk.t` (117, on the 16 and the 18 fake) and `t/142-mail38-drip.t` (141, both fakes).
  `t/42`, `t/46`, `t/137` and `t/138` also still pass on the 16 fake (494, 438, 136, 60).

Findings: (1) Odoo 18 has no public method that renders a mass mail for a recipient (`mail.compose.message.get_mail_values` is gone,
`_prepare_mail_values` and `_render_field` are private: "Private methods ... cannot be called remotely"), so `mailing.preview` cannot
render there and says so. (2) A cancelled recipient (opted out, blacklisted, repeated) has a `mail.mail` in state `cancel` on both
series, which the 16 behaviour file had called "no mail"; the wording is corrected. (3) A mailing sent in chunks is `done` between
them, not `sending`: Odoo ends every `action_send_mail` with `done`, and `sending` is a state the queue job takes, so the chunked path
leaves `done` and says so; the spec's "stays `sending`" cannot be had without writing the state or letting the job send the rest.
(4) On 18 a test mail keeps the generic unsubscribe link and the real links are in the sent mails. (5) `t/83`'s check that a
`cleanup --check` records no run counts the whole shared `runs_dir`: with another agent's tests running on the same instance it
failed once (4910 against 4929) and passed alone. (6) `mailing.process` warned on a `mail.mail` with no mailing (an undefined id
compared as a number); it compares 0 now. (7) The 16 and 18 instances have `mail.batch_size` and `mail.mail.force.send.limit` unset,
so the defaults apply (500 on 16; on 18 100 recipients to send at once, a batch of 50 when the parameter is 0).

## 2026-10-20 - A running oomd takes a changed pack list without a restart (oomd-39), live on demo16

Offline: `./scripts/run-tests.sh --summary`, 165 files, 11,626 checks, all pass. `t/150-oomd-reload.t` (105 checks): the config's `namespaces`, the `reload` verb and SIGHUP, the generation, five kinds of failed reload, a request that waits for slow new workers, and requests sent without pause across twelve reloads. In the last, 470 requests from 4 clients across 12 reloads: 0 failed, 0 sent after a reload answered were served by an older generation, slowest request 0.12 s, every generation served some. With the retire of the old workers taken out of the swap the same test fails (166 of 598 reached an older generation), so it tells the two apart.

Live, `t/151-oomd-reload-live.t` on demo16 (`ODOO_OOM_LIVE_OOMD_RELOAD=1`, reads only): a daemon with the `crm_page` pack, the `shop` pack copied into its pack directory, one `reload` verb (0.03 s to its answer, generation 2, both packs), then `shop.catalogue` answered the moment the verb did (before: `no operation`), the pack removed and a second reload (generation 3, its operation gone again). 56 `crm_page.stages` requests from 3 clients were sent across the two reloads: 0 failed, none sent after the first reload answered reached generation 1, slowest 0.33 s. 15 of 15 checks.

Findings: (1) A namespace named in `namespaces` that has no module on the daemon's `@INC` gave an empty list and no error; the registry now rejects it in the daemon (the reload is refused, a start is refused). The daemon's `PERL5LIB` is read when it starts, so a module installed into a directory not on it needs a daemon started with that directory. (2) `shop.catalogue` through a daemon with no `act_as` is `refused` (it acts for a person and names no service credential); the live test reads that as served. (3) A `reload` sent while another builds is run once afterwards, so its answer describes the config as it was then.
## 2026-10-20 — mail-39: the plain-text part as a recipient gets it, live on 16 and 18

Target: demo16 and demo18 of the local odoo-cluster, mail to the cluster's catcher (Mailpit) only, stamped contacts, everything
removed afterwards (the instances, the catcher and the outgoing servers were counted empty after each run).

- `t/146-mail39-live.t` (new): 111/111 on 16, 114/114 on 18 (one TODO each, below). Each fixture of `t/data/html2plaintext/` (24 bodies) is
  sent as the body of a `mail.mail`; Odoo makes the text part with its own `html2plaintext`, the catcher holds it, and the port gives
  the same text for 23 of 24 on each series. The 24th (`<![CDATA[ x <y> ]]>` in HTML) differs: the image's libxml2 reads it as a comment, this
  host's as text; it is a TODO in the test and the one known difference. A stamped mailing to three contacts: `mailing.preview`'s `text`
  lists `<base>/unsubscribe_from_list` and `<base>/view` and `text_links` calls them `unsubscribe-placeholder` and `view-placeholder`; the
  plans of `mailing.create` and `mailing.send` carry the one line. `mailing.test` without the catcher in the config says the read-back was
  not made; with it, it returns both parts, `List-Unsubscribe` and `List-Unsubscribe-Post`, and the verdicts (the test mail's text part
  holds both placeholders). The mailing is sent: each recipient's text part holds the placeholder, the `List-Unsubscribe` header holds that
  recipient's own one-click address (16 `/mail/mailing/<id>/unsubscribe_oneclick?res_id=&email=&token=`, 18
  `/mailing/<id>/unsubscribe_oneclick?document_id=&email=&hash_token=`), a GET of the unsubscribe page built from the header's query answers
  200, and a POST to the one-click address opts the stamped contact out and no other. The placeholder's own route: 404 on 16; on 18 a 301
  to `/mailing/my`, which sends an anonymous visitor to the login page.
- `t/85-mailing-live.t` 279/279 on 16 and `t/83-mailshot-tool-live.t` 166/166 on 16; t/85 and t/83 together 426/426 on 18 (t/85 changed: on 18 a
  preview now has a `text`).
- Offline, `./scripts/run-tests.sh --summary`: 166 files, 11,681 tests, green. New: `t/144-html2plaintext.t` (69; the port against the stored Odoo 16 and
  Odoo 18 output of the 24 fixtures, the verdicts, the line), `t/145-mail39.t` (87, on the 16 and the 18 fake: preview, the three plans, the
  test with and without a catcher and with a catcher that does not hold the mail). `t/42` and `t/140` changed (a no-break space stays one, as
  in Odoo; the create line; 18's `text`).

Findings: (1) On Odoo 18 the placeholder does not answer 404: `/unsubscribe_from_list` redirects (301) to `/mailing/my`, a page for a logged-in
user, so an anonymous recipient lands on the login page; `/view` redirects to the login page too. The fault note's "also in 18.0" holds for
the cause (the text part is made before the swap) and not for the answer; `answers` and the plan line say which series does what. (2) Odoo writes
`List-Unsubscribe` as RFC 2047 encoded words (the header is long); the catcher hands it over as written, so a reader must decode it, and a mail
program that does not decode encoded words in that header would not find the address (not probed). (3) The one-click route takes POST only: a
GET answers 405, so "the GET of the header's URL" is the unsubscribe page (`confirm_unsubscribe` with the header's query), which answers 200.
(4) A test mail carries a `List-Unsubscribe` header too, for `res_id=0` (16) or `document_id=1` (18). (5) The sent text part also lists the
tracking image last, as `blank [n]` (Odoo appends it to the body before making the text), which a preview cannot carry (it needs the mail's id
and token). (6) A `mail.mail` made through the API with no author cannot be removed afterwards, even by the administrator (Odoo allows deleting a
message only for its author or through its document); the live test sets `auto_delete` and the author, and moves a left-over mail onto a
document before removing it. (7) A stamped contact's address is lower case, so the clean-up looks it up with `ilike`.

## 2026-10-21 - Grouped reads, paging, reconcile actions and a templated mail (acct-40), live on demo16 and demo18

Target: demo16 and demo18 of the local odoo-cluster, as `admin` by password (`tmp/ops-session16.conf`, `tmp/ops-session18.conf`: the API key of `tmp/ops-local16.conf` is refused by demo16, `authentication failed for 'admin'`; the key of `ops-local18.conf` works), mail to the cluster's catcher (Mailpit) only, stamped records (`A40L<digits>`, addresses at example.invalid), everything removed afterwards (partners, invoices, payments counted zero on both instances; the outgoing server a run makes is removed at exit).

- `t/153-acct40-live.t` (new): 71/71 on 16 and 71/71 on 18. `core.group` by partner and month with `balance:sum` (one group, `__count`, `__range`, the group's own `__domain` drills into exactly its records through `core.read`); no `fields` gives the group and its size only on both; a field the model lacks and a granularity off the list are usage errors. `core.read` paged three at a time with `total`: every item once, none missed. `account.reconcile`: the holds in Odoo's words (`unknown-line`, `not-reconcilable` with `different-account`, `already-reconciled`), a full reconcile of an invoice and a payment read back (one partial for the whole amount, the full reconcile, `matching_number` `A17` on 16 and the full reconcile's id `9` on 18), the revert (items open, full reconcile gone), a payment against a larger invoice (partial, 40 left on 18, 46 on 16), a plan made stale by another reconcile (refused `stale`, naming the residuals). `account.unreconcile`: both partials named, removed and read back, the full reconcile dissolved, `not-reconciled` for an item with no partial, the revert reconciles the items again. `account.statement_undo`: the hold `unknown-line` against the server; the apply was not run (finding 1). `core.mail`: the invoice template on a stamped invoice with an extra recipient (and, on 18, the invoice report in `reports`), the holds (`unknown-record`, `unknown-template`, `template-model`, `unknown-report`, `unknown-partner`), the message read back with its notifications (`sent`), the catcher holds the mail to the customer with a PDF, the revert held `irreversible`, the rows form planning one mail and one hold.
- Offline, `./scripts/run-tests.sh --summary`: 173 files, 12,333 tests, green. New: `t/152-core-group-page.t` (90; group rows, aggregates, granularity, orderby, limit, offset, the usage errors, the paging of `core.read`), `t/154-acct40-recon.t` (222; the three operations on the 16 and the 18 fake of `t/lib/Odoo/Test/ReconFixture.pm`: plans, every hold, apply and read-back, the matching number of each series, the revert, stale plans, Odoo's refusal at apply, the statement undo), `t/155-acct40-mail.t` (138; `t/lib/Odoo/Test/MailFixture.pm` keeps the composer of each series), `t/156-acct40-pack.t` (54; a pack that calls `group`, `page`, `reconcile`, `unreconcile`, `statement_undo`, `mail` and `needs`, and passes the lint). `FakeOdoo` gained `read_group` with aggregates, several levels and a date granularity (the live row shape) and `>=`, `<=` with dates.

Findings: (1) Neither demo's `admin` may create a bank statement line (`You are not allowed to create 'Bank Statement Line'`): the ACL line is Odoo's Accountant group (`group_account_user` on 16, `group_account_basic` on 18), which the login does not hold. Granting it was not done (a permission change), so the `account.statement_undo` apply is proved offline and from the source only. (2) demo16's `ops-local16.conf` API key is refused; `ops-session16.conf` (the same login by password) works. (3) Odoo 16's `read_group` with no `fields` sums every numeric field of the model; 18 sums none. (4) `id:count` is `id` on 18 and absent on 16. (5) `reconcile()` answers record sets on 16 (read as text over JSON-RPC) and nothing on 18; over XML-RPC Odoo cannot marshal any method that answers `None`, so these operations are JSON-RPC only. (6) The invoice mail template attaches the invoice PDF on 16 and not on 18 (`report_template_ids` is empty): on 18 name the report in `reports`. (7) With an attachment, Odoo posts a second message (a note) after the mail, so the message read back is the comment with the rendered subject. (8) Odoo leaves no `mail.mail` after a template mail it sent (`auto_delete`), so the notification is the delivery evidence.

## 2026-10-21 - The credit pack: aged balances, follow-up, reminders, statements and notes (credit-1), live on demo16 and demo18

Target: demo16 and demo18 of the local odoo-cluster, as `admin` by password (`tmp/ops-session16.conf`, `tmp/ops-session18.conf`; `live-proof.sh` hands the session config to `ODOO_OOM_LIVE_REPORT_CONF`), OCA `partner_statement` installed (16.0.1.3.3 and 18.0.1.2.0), mail to the cluster's catcher (Mailpit) only, one run at a time. Stamped records (`CR1<digits>x<series>`, four customers at example.invalid, invoices dated 30 days before they fall due, a template on `res.partner` for the reminder and another for the statement); everything removed afterwards (partners, templates, activities and the outgoing server counted zero on both instances; the catcher's messages deleted).

- `packs/credit/t/20-credit-live.t` (new): 159/159 on 16 (2026-10-21) and 159/159 on 18. Figures worked out by hand before the run: A owes 100 not yet due, 200 due 10 days ago and 300 due 45 days ago less 100 paid (limit 250); B 400 at 75 days and 500 at 130; C 150 at exactly 30 days less an unapplied payment of 50; D paid in full. `credit.aged`: A `current 100, 1-30 200, 31-60 200`; B `61-90 400, over 90 500`; C `1-30 100` (the boundary item is in 1-30, the unapplied credit reduces it); totals 500, 900, 100, each equal to Odoo's own `credit` of the customer; D has no row; A's limit of 250 is used and the balance is over it by 250; as at 12 days ago the later payment is left out and A2 is not yet due; bounds `15,45` and paging (3 rows in 2 pages, the order of the names, none twice). `credit.items` for A: three items oldest due first, days past due 45, 10, 0, age 75, 40, 15, A3 300 less 100 paid with the payment (date, amount, journal) from the invoice's payments widget, totals 500 open and 400 past due, the invoice PDF's report; C's unapplied payment is a -50 item. `credit.followup`: A 400 overdue (the item not yet due is not counted), oldest 45 days, B 900 and 130 days, C 150 and 50 of unapplied credit, in the order oldest B, A, C (amount B, A, C; name A, B, C); `min_amount` 500 gives B, `min_days` 31 gives B 900 and A 200, `min_days` 0 counts an item due that day. `credit.note`: a note, a call, a promise (date 200.00 by the date) with an activity, and a note on an invoice, read back newest first with the promise's date and amount, the author and the activity; revert removes a note and an activity. `credit.remind`: the plan is the dry run (the rendered subject, recipients, body; nothing in the catcher before the apply), the holds (`unknown-template`, `unknown-record`, `template-model`, `nothing-to-attach`), a reminder to A with no attachment and one to B with its two overdue invoices attached (two PDFs in the catcher, the first read as text and carrying the invoice number), the rows form (jsonl: two customers, an extra recipient, a row with no customer held `invalid`), the mail and the chatter line found, `credit.followup` reading the last reminder for the template named, none for another template, none for a customer not written to; revert holds the mail `irreversible`. `credit.statement`: the outstanding statement rendered by Odoo (a PDF, 34 lines of text on 16, 33 on 18) shows B's customer name, both invoice numbers with 400.00 and 500.00 and the amount due 900.00; the same PDF is the attachment in the catcher (28,855 bytes on 16, 23,909 on 18); the activity statement shows C's invoice; a caller's PDF (`file`) is attached as it is; the rows form mixes a rendered statement and a supplied one; `credit.followup` reads the statement as the last contact for its template.
- Offline, `./scripts/run-tests.sh --summary`: 175 files, 12,678 tests, green. New: `packs/credit/t/10-credit.t` (337; the same figures on a fake 16 and 18, `packs/credit/t/lib/Odoo/Test/CreditFixture.pm`, with two currencies, the credit limit and days sales outstanding on 18, the options of each statement, every hold and refusal, the rows and csv forms, a pack without `partner_statement`); `t/48-core-report.t` gains the `options` case; `t/lib/Odoo/Test/MailFixture.pm` renders templates made for `res.partner`; `FakeOdoo` read_group `offset` is fixed (it dropped the last page).

Findings: (1) A statement cannot be rendered by `core.report` from the record ids alone: `partner_statement`'s report reads its data (`company_id`, `partner_ids`, `date_end` and the rest) from the wizard, which the report route takes as `?options=<json>`; `core.report` gained `options` for it. (2) The statements' `report_name` (`partner_statement.outstanding_statement`) belongs to a `qweb-pdf` and a `qweb-html` action, so the report is named by the xml id of the action. (3) `core.mail` rendered `reports=REPORT:ID` without the record's model when the id equalled the mailed record's own, so an invoice id equal to the customer's id made `core.report` refuse the model; fixed. (4) A template's `body_html` is QWeb on both series (`<t t-out=.../>`): `{{ }}` renders in the subject and the address fields and stays literal in the body. (5) The first bank journal is not always the same one: another agent's run added a bank journal to demo16, so the test names the journal it made. (6) Odoo leaves no follow-up or reminder field in Community, and a mail sent with a template carries no link to the template, so the pack's own chatter line is what `credit.followup` reads; a mail sent any other way is not seen. (7) The pack manifest says `oom_min: "0.39"` because the tree still reports 0.39; it needs `core.group` and `core.mail` of the open 0.40 entry, and the value is to be raised to 0.40 when the version is.
## 2026-10-21 - The recon pack (recon-1), live on demo16 and demo18

Target: demo16 (with OCA `account_reconcile_oca` 16.0.2.5.1 and `partner_statement`) and demo18 of the local odoo-cluster, as `admin` holding `account.group_account_user` (granted for this work), by API key (`tmp/ops16.conf`, `tmp/ops18.conf`: copies of the `ops-local` configs with their own run folders and `pack_dirs` at the worktree's `packs`). Run by `ODOO_OOM_OPS_CONF=... ODOO_OOM_LIVE_RECON=1 prove -l -v packs/recon/t/20-recon-live.t`.

- `packs/recon/t/20-recon-live.t` (new): 103/103 on 16 and 99/99 on 18, one series at a time, under a fresh stamp (`RC1` and five digits). It builds a bank journal with its own liquidity account, five accounts, three customers, 30 invoices and 60 statement lines over July to September 2026 with repeated labels (four card payouts, four bank charges, a standing order for rent, an insurance direct debit and ten customer payments a month, eight of them quoting the invoice number and naming the partner, two anonymous), then:
  - July and August (40 lines) are reconciled by `recon.apply` as an accountant would: payouts to a clearing account, charges to bank charges (one interest line to sundry expenses, the planted exception), rent, insurance, payments to the invoices they pay. 18 and Odoo's own calls: 40 of 40 verified. 16 with OCA: the plan says `path: OCA account_reconcile_oca 16.0.2.5.1` and 24 verified; the other 16 (the payments that quote an invoice number and name the partner) had been reconciled when the lines were created, by the instance's own stock model `Invoices/Bills Perfect Match` (`auto_reconcile` on) applied by OCA.
  - `recon.trace`: a payment's counterpart is `matched` to the invoice its label quotes, with the key `F<id>`; raw `matching_number` is `A248` (full reconcile name) on 16 and `205` (its id) on 18; a bank charge is a `writeoff` with no partial and no key.
  - `recon.evidence` of July and August, six groups on both series: `in | payment inv` 16 (all `match@121000`), `in | stripe payout` 8, `out | bank charges` 8 (two signatures: 87.5% to the bank charges account, one exception, the interest line to sundry), `in | faster payment` 4, `out | direct debit` 2, `out | standing order` 2. The bank charges draft is a `writeoff_suggestion`, `amount_paid`, in the journal, `match_regex` `[^a-z0-9]*bank[^a-z0-9]+charges`, one 100% line to the bank charges account, `counterpart_type` `general` on 18 and none on 16.
  - `recon.model_test` of the four group drafts and, after `recon.model_save`, of the saved models by id (the same counts): charges selected 8, agreeing 7, disagreeing 1, missed 0, selected outside the group 0; payouts 8/8/0/0; rent 2/2/0/0; insurance 2/2/0/0. `recon.model_save` held the same name again (`name-exists`), updated a field set, and `recon.model_auto` planned and applied auto on the charges and payouts models with the counts in the plan (`selected 8, agreeing 7, disagreeing 1, missed 0, selected outside the group 0; 0 line(s) already name the model`).
  - September's 20 lines through `core.import`. 16 with OCA: 16 were reconciled at creation, the four payouts and the four charges by the two auto models (the write-off items name the model, `recon.evidence` lists it with its four lines, `recon.model_test` counts four lines `applied_with_model`) and the eight payments by the stock model; the rent, the insurance and the two anonymous payments waited and were reconciled by `recon.apply` (a model each for rent and insurance, items for the payments). 18: none reconciled on import (`applies` `neither`); `recon.model_test` listed the queue lines each stored model selects with its proposal and, for the payment draft, candidate invoices (`partner`, `reference in label`, `amount equals the residual`); `recon.apply` reconciled all 20 (10 by a model, 10 by items), each verified; its revert put them all back in the queue.
  - A write-off with a tax: 23 with a 15% purchase tax is a base item of 20 carrying the tax and a tax item of 3 naming it (`recon.apply` with `taxes`, Odoo's `compute_all` with `force_price_include`), on both paths; `recon.trace` shows a `writeoff` and a `tax` item and the signature `writeoff@CODE+tax:ID`.
  - Reads reconcile nothing: every queue line traced and read through `recon.model_test` and the queue is the same afterwards (on 16 with OCA too).
  - The counterparty: invoices of 200 (June, paid), 300 (July, 120 paid), 150 (August) and 80 (September), and the statement as a CSV with the 300 and the 120 payment matched, the 150 at 140 (a difference of 10), the 80 missing and one row (`INV/9999`, 12.50) not in Odoo: `recon.partner_items` gives opening 0, the part-paid invoice in a partial group (`P<n>`; raw `P` on 16 and `P<n>` on 18) with its payment, and three items open; `recon.partner_compare` gives two matched, one amount difference (10), one item only in Odoo, one row only on the statement, and the balances' difference explained by those lists (`unexplained` 0): 18: 410 against 332.50; 16: 489.50 against 400.
  - Everything the stamp made is removed (statement lines undone with `account.statement_undo` then deleted, invoices, payments, models, journal, its account, the five accounts, the partners): nothing left on either instance.
- Offline `packs/recon/t/10-recon.t` (new): 887 tests on the 16 and 18 fake and the 16 fake with OCA: the pack and its lint, the normalised label, every operation with its refusals and holds, the three apply paths, the revert, a stale plan, a reconcile that fails part-way (the line is put back), taxes, the models' conditions term by term (`contains`, `not_contains`, `match_regex` anchored and lower-cased, bands, partners), the proposals Odoo's way (percentages of what is left, fixed amounts), `unknown` when the login cannot read the installed modules, a CSV with its own columns, separator, dates and decimals. `./scripts/run-tests.sh --summary`: 175 files, 13,220 tests, green.

Findings: (1) On 16 with OCA the stock `Invoices/Bills Perfect Match` model has `auto_reconcile` on, so a statement line that quotes an invoice number and names the partner is reconciled when it is created; a fixture that wants such lines to reach `recon.apply` makes them anonymous. (2) A posted statement entry cannot take new items (16: `You cannot delete an item linked to a posted entry.`; 18: `You cannot modify the following readonly fields on a posted move: line_ids`); `button_draft`, a `write` of `line_ids` commands and `action_post` do it on both, and `reconcile()` then works. (3) OCA's own reconcile path is reachable from outside: a `write` of `reconcile_data_info` and `reconcile_bank_line` reconcile a line, `unreconcile_bank_line` undoes it. (4) On 18 `checked` is true on a new statement line and stays true, so it does not tell a queue line from a reconciled one; 16's `to_check` is false on both. (5) The credit agent's fixture posted payments in the first run's bank journal (it takes the first bank journal; a new journal sorted first), which blocked its removal until those payments were gone; the fixture's journal now has `sequence` 900. (6) The statement entry's items after a reconcile on 18 are read back with `matching_number` an id (`205`) and no name on the full reconcile; the pack's key `F<id>` is the same on both. (7) `account.tax.compute_all` answers over RPC on both series; `group` is `null` on 16 and the text `account.tax()` on 18.

## 2026-10-21 — mail-41: slices of one part, each scheduled in Odoo's queue, live on 16 and 18

Target: demo16 and demo18 of the local odoo-cluster, mail to the cluster's catcher (Mailpit) only, stamped contacts, everything removed afterwards.

- `t/158-mail41-live.t` (new): 77/77 on 16, 77/77 on 18. Thirty stamped contacts on one list (eighteen in Australia, twelve in Japan) get their
  country through `mailing.contact_country`. `mailing.partition` with `slices=7` and two parts cuts the Australian part 7, 7, 4 and the rest 7, 5;
  the first slice of each is open below, the last open above, each ends where the next begins, and each slice's `count` equals Odoo's own
  `search_count` for the part's domain and that range. `mailing.create` with `slice` writes the domain, reads it back as written, and the
  mailing's `total` is the slice's seven; a range that holds nothing is refused `usage`. `oom-mailshot prepare --slices 7 --first 2027-03-01
  10:00:00 --every 60 --yes` makes a draft per slice (the subject unchanged, each an hour after the one before), one plan for all of them, and
  queues each with `mailing.send` without `now`: five slices `in_queue`, Odoo's `recipients` the partition's counts, no trace made. A repeat is
  refused `sent-before`. `status` of a slice lists the slices of its part. A contact made after planning is in the Australian slice with no
  upper bound (total 4 to 5) and in no other, and a new partition reads the same cut points. The five slices are cancelled (back to draft, still
  no trace); one slice of the second part is sent: the catcher holds one mail for each of its five contacts and for no other, its traces are
  those contacts, nothing is left to go.
- Offline, `./scripts/run-tests.sh --summary`: 179 files, 13,768 tests, green. New: `t/157-mail41.t` (199, on the 16 and the 18 fake: the cut
  points, open ends, a contact added after planning, an address on two contacts in two slices, the domain written and read back, the refusals,
  the tool's plan and drafts, `--yes` queueing, the over-max refusal, the status grouping).

Findings: (1) The filing's "recomputed only when the lists change" is narrower than Odoo's: `_compute_mailing_domain` depends on
`mailing_model_id`, `contact_list_ids`, `mailing_type` and `mailing_filter_id` on 16 and 18. (2) A repeat of `prepare --yes` finds the slices it
queued: `mailing.create` notes them `sent before` (any state but draft), so the tool refuses `sent-before` rather than queue twice. (3) The
count of a slice is over the contacts Odoo's domain gives, opted-out and blacklisted ones included (Odoo's `total`); `mailing.send` mails fewer
when some are opted out, so a slice's size bounds its mails from above.

## 2026-10-21 — stock18-42: a stock profile for Odoo 18, live on 18

Target: demo18 of the local odoo-cluster. Series 17 is not probed (it shares the host's one spare name with 18).

- `profiles/stock/18.yaml` (new). `oom-ops run core.check --set pack=stock` on the local 18: 11 models, 86 fields, none missing, none not applicable. `oom-ops doctor`: `profile.stock` is `ok` (`series 18, 11 model(s), 86 field(s)`), no `profile.stock` warning; the summary is 84 ok, 1 warn, 0 fail.
- Live, `ODOO_OOM_LIVE_STOCK=1 ./scripts/live-proof.sh 18 t/94-stock-live.t t/81-stock-6-live.t t/88-stock-dispatch-live.t`: 122 tests in 3 files, all pass.
- Offline, `./scripts/run-tests.sh --summary`: 179 files, 13,780 tests, green. `t/37-doctor.t` now expects `profile.stock` `ok` on the 18 fake and checks the fallback warning on a series 20 fake (`using 19`).

Findings: (1) Every field 17's file maps exists on 18 with the same meaning: there is no 17-to-18 difference in the stock profile, and the 18 file differs from 17's in its series and header only (MAPPER-SPEC section 9, with the source lines). (2) 18 keeps `stock.quant.package` and `stock.move.name`, which 19 renamed and dropped.
## small-42: unknown-run and mailing.status limit (2026-10-21)

Offline, `./scripts/run-tests.sh --summary`: 179 files, 13833 checks, all pass. Changed or added: `t/31-runs.t`, `t/32-cli-runs.t` and `t/44-cli-ergonomics.t` (an unknown run is `refused/unknown-run`, exit 1, where it was `usage`, exit 2), `t/157-mail41.t` (108 slices of one subject are all in the group of `status`, a group cut by the tool's read limit says so, `mailing.status` reads 100 rows by default with a filter, honours `limit` and notes a cut, and refuses a `limit` below 1 or no number as `usage`), `t/47-agent-guide.t` (the `refused/unknown-run` row).

Live, `./scripts/live-proof.sh 16 t/158-mail41-live.t` on 16: 77 checks, all pass (2026-10-21). No live test file reaches an unknown run, so none else was run. 17 not probed (unreachable); 18 and 19 not run for this piece.

## people-43: activities done, quiet create, user delete, rules on existing groups (2026-10-29)

Target: demo16 and demo18 of the local odoo-cluster, as the config's administrator. Series 17 not probed (it shares the host's one spare name with 18); 19 is reachable but the spec asks 16 and 18 only, so 19 is not probed live. hr18 is not used.

- Live, `./scripts/live-proof.sh 16 t/166-people43-live.t`: 55 checks, all pass. `./scripts/live-proof.sh 18 t/166-people43-live.t`: 54 checks, all pass. Every record carries the stamp `oomp43<digits>` and is removed by the test (`LEFT 16: nothing`, `LEFT 18: nothing`); the logins it makes are deleted by the test's own `core.user delete` or its clean-up.
- Offline, `./scripts/run-tests.sh --summary`: 181 files, 13,965 tests, green. New: `t/165-people43.t` (166 checks: `mail.activity` done on the 16, 18 and 19 fakes, `core.make quiet`, `core.user delete`, roles on an existing group on 16, 18 and 19, the category note).

Findings:

(1) `action_feedback` and `action_done` on `mail.activity`: 16 deletes the activity (the type has no `keep_done`); 18 archives it when the type has `keep_done` and deletes it otherwise; 19 always archives. The plan reads the activity's type and says which. Live on 16 and 18: an activity of the To Do type was deleted, the feedback text is a message on the partner's chatter, an `action_done` with no feedback behaves the same, and a type with `trigger` chaining made the next activity, which the result names as made by this login (`made: mail.activity`). On 18 a type with `keep_done` archived the activity (`active true -> false`).

(2) The assignment mail: with `core.make quiet=1` on `mail.activity` no `user_notification` message was posted to the assignee on 16 or 18; the same create without `quiet` posted one on each.

(3) `core.user delete`: Odoo refuses the superuser row ("You can not remove the admin user as it is used internally for resources created by Odoo (updates, module installation, ...)") and the run goes on to the next row without `--continue-on-error`. A login with activities assigned to it is refused on 16 (`mail_activity_user_id_fkey`, "another model requires the record being deleted") and deleted on 18, which cascades the activities (17, 18 and 19 declare `ondelete='cascade'` on `mail.activity.user_id`; 16 does not). A clean login is deleted, its partner stays, and the result names it (`partner 25008 (...) is left behind`). Records that depend on a user therefore differ by series; OOM reports Odoo's answer and decides nothing.

(4) filing 2026-10-27: an administrator cannot create an `ir.module.category` on 16 or 18. The access list gives `group_erp_manager` read only (16.0, 18.0, 19.0 `ir.model.access.csv`), and Odoo answers "You are not allowed to create 'Application' (ir.module.category) records. No group currently allows this operation." The code already made the group without a category; the plan note now quotes Odoo's words and names the fix (a module's data file). It is a refusal to report, not a bug to fix.

(5) A role file's `group: base.group_partner_manager` made the access row and the rule on the existing group on 16 and 18, left the group's name and implied groups as they were, and `revert` removed the row and the rule and kept the group.

Not probed live: that an assignee without rights on the record may close their own activity (source: 17, 18 and 19 browse the record with sudo; 16 does not and needs the record's post right); a login with that restriction was not made.
## revert-43: a revert that cannot happen or would harm is said first (2026-10-29)

Offline, `./scripts/run-tests.sh --summary`: 181 files, 13,885 checks, all pass. New: `t/161-revert43.t` (86 checks: the template refusal and the forward count, the journal seal hold on 16 and 18, the payslip undo note, the records made beside employees, attendances and the interview invitation). `t/59-hr-expense-entries.t` expects the new note on the payslip undo line.

Live, `./scripts/live-proof.sh 16 t/162-revert43-live.t` and `... 18 ...`: 32 checks on each (1 skipped: `hr_attendance` is not installed), all pass. 17 not probed; 19 has no template user; hr18 was read, never written.

Findings: (1) A group added to `base.default_user` reached every internal user, as the plan counted: 20 of 20 on 16, 30 of 30 on 18; taking it off reached no one; the revert is `refused/template-groups-propagate`. (2) Turning a sealed journal's seal off is refused by Odoo in its words on both series (16 "Lock Posted Entries with Hash", 18 "Secure Posted Entries with Hash"); the revert holds it `refused-by-odoo` once a hashed entry exists and plans it before. (3) A created employee made one `resource.resource` on 16 and a work contact plus the resource on 18, and no `resource.calendar`; deleting the employee removed the resource and left the contact. (4) hr18's `ir.rule` 477 to 480 are global, made by hand, with no xml id: configuration, not the payroll module. (5) Not run: the attendance overtime after a revert (`hr_attendance` absent; the 18 source recomputes on unlink) and the survey invitation (`survey`, `hr_recruitment_survey` absent). Left on 16 and 18: one posted, sealed entry and an archived journal each.
## quiet-43: quiet means no mail, and live tests leave nothing behind (2026-10-29)

Targets: demo16 and demo18 of the local odoo-cluster. 17 is not probed (it shares the host's one spare name with 18); 19 and hr18 were not run (the hr18 key login is archived; hr18 was read once with `scripts/test-leftovers.sh`, nothing written).

- Live, `./scripts/live-proof.sh 16 t/160-quiet43-live.t` and `./scripts/live-proof.sh 18 t/160-quiet43-live.t`: 9 checks each, all pass. A `crm.lead` assigned to another user through `core.import` sends "You have been assigned to" with `quiet = 0` and none with `quiet = 1`, on both series. A password set through `core.user`: on 18 the plan carries the note and Odoo queues a "Security Update: Password Changed" `mail.mail`; on 16 there is no note and no mail. A user made with `groups => ['base.group_user']` holds 7 groups on 16 and 6 on 18 (a create without groups held 27 on 16 and 25 on 18 in the leftovers read below).
- Offline, `./scripts/run-tests.sh --summary`: 179 files plus 2 pack files: 181 files, 13,834 checks, green. New: `t/159-quiet43.t` (34 checks).

Findings: (1) On Odoo 16 `project.task._task_message_auto_subscribe_notify` tests no context key (17 added the test), so the filing's key cannot silence a task's assignment mail on 16; it silences a lead's. `project` is not installed on the local 16, 18 and 19, so the task path is from the source only. (2) The mail server of stamp `oomu2440874` on hr18 (id 10) came from `Odoo::Test::ResetLive`, which had no cleanup at exit; `HelpdeskMail` already had one. It is still on hr18 and was not removed. (3) Test users made by `ResetLive` (no `groups`) held 25 to 27 groups on 16 and 18; it now passes `base.group_user`.
## fields-43: text, many-to-many and empty values (2026-10-29)

Offline, `./scripts/run-tests.sh --summary`: 181 files, 13,927 tests, green. New `t/163-fields43.t` (129 checks: D-1 through `oom-ops`
into the fake, D-2 to D-6). Changed: `t/65`, `t/76-rows-params.t` (a many2many is now accepted), the fake (`hide_record`), `CliFake` (UTF-8 state).

Live, `./scripts/live-proof.sh 16|18 t/164-fields43-live.t`, 2026-10-29: 55 checks each, all pass (16 and 18). 19, not asked, ran 43 checks and passed
them, then stopped at `core.make hr.employee`, which on 19 also needs `version_ids`. 17 not probed. Covered live: an accent, dash and emoji given to
`oom-ops --set` stored as typed; a many2many by ids, by names and mixed, reverted; `[]` and `false` clearing in `core.set` and `core.import` with the
before value reverted; a calendar event whose default attendee is cleared after the create (control event keeps it); `hr.employee` made by `core.make`;
a salesman reading another's order: `refused/access` on both, a missing id `refused/missing`. D-6 offline only (no installed method answers a URL).

Findings: (1) `core.import` has no required-field check to share with `core.make`; `core.make` now finds a delegated field through the model's
`related` fields. (2) 19's `hr.employee` needs `version_ids` (a required one2many Odoo fills): not handled. (3) `oom-accounts handover --out` wrote
its file without an encoding layer; it now writes UTF-8. (4) A resume plan cannot carry an `id_ref` write whose create was done in the first run.

## 2026-11-04 - import-44: `datetime:FORMAT:ZONE`, `quiet` on `core.set` and `core.action`, `hr.employee` on 19

Offline, `./scripts/run-tests.sh --summary`: 189 files, 14,294 tests, green. New `t/171-import44.t` (75 checks: the transform across the New York clock
changes, an offset in the value, a fixed zone, a zone from a column, every held case and every load refusal; `quiet` on the three operations on 16 and 18;
a 19-shaped `hr.employee`). Changed: `t/165-people43.t` (`core.make` no longer refuses `quiet`), `t/166-people43-live.t` (the plan wording).

Live, `./scripts/live-proof.sh 16|18|19 t/172-import44-live.t`, 2026-11-04: 20 checks on 16, 20 on 18, 8 on 19 (T-2 is 16 and 18 only), all pass; `t/166-people43-live.t`
and `t/164-fields43-live.t` re-run on 16 and 18, pass. 17 not probed. Covered: a stamped lead assigned with `core.set quiet=1` posts no `user_notification` message, the
same write without `quiet` posts one (16 and 18); `core.make` quiet with an assignee, `core.action` quiet; `core.make` of an `hr.employee` plans, applies and reverts on
16, 18 and 19.

Findings: (1) 19's `hr.employee` lists `version_ids` as required with no default; Odoo makes the `hr.version` through the `_inherits` delegate `version_id` in the same create
(one version after the create), so `core.make` now leaves it for Odoo, found by a many2one to the same comodel that other fields are `related` to. (2) The loud assignee
write was accepted on both series (the acting login has an email), so the control posts one message. (3) A skipped or repeated local time cannot be told apart by
core Perl without a tz database call per candidate; `DateTime::TimeZone` is used (new Depends).
## verify-44: verified means the after-image holds what was asked (2026-11-04)

Offline, `./scripts/run-tests.sh --summary`: 189 files, 14,257 tests, green. New `t/167-verify44.t` (41 checks: scalars, many2one,
many2many add, remove, replace and clear, normalised floats, trimmed text, fields named as unchecked, a create with `readback`, `core.user` groups that
Odoo drops, and the `base_user_role` plan note). The fake gains `drop_writes` (a written value dropped inside the same write).

Live, `./scripts/live-proof.sh 16|18 t/168-verify44-live.t`, 2026-11-04: 11 checks each, all pass. A stamped login given `base.group_partner_manager` and
then losing it through `core.user`: `done 1, verified 1, not verified 0` for each, and the group read from Odoo agrees. Regression, the same day on 16 and 18:
t/35, t/36, t/54, t/65-core-one-record, t/84, t/97, t/98, t/99-integration, t/112, t/160, t/162, t/164, t/166 and t/168 pass (430 checks on 16, 402 on 18)
with the new comparison in the Runner.

Findings: (1) `core.user` `groups` read back only the record id (`readback => []`), so its `verified` never said anything about the groups; it now reads
`groups_id` (`group_ids` on 19). (2) `base_user_role` is on neither instance here, so the dropped group is proved offline only; the filing's hr18 case was
not re-run (hr18 is not written to). (3) A float is compared to the places Odoo returned, since `fields_get` here does not ask for `digits`.
## discuss-44: channels made, joined, pinned and left (2026-11-04)

Offline, `./scripts/run-tests.sh --summary`: 189 files, 14,260 tests, green. New `t/169-discuss44.t` (the behaviour files of the channel
models on 16, 17, 18 and 19; `discuss.channel_create`, `discuss.members`, `discuss.pin`, `discuss.leave` on 16, 18 and 19 and refused on 17; `id_ref` on a
`call`), on `DiscussFixture`, which now does a channel create, `add_members`, `action_unfollow`, `set_message_pin` and a member unlink as the sources do.

Live, `./scripts/live-proof.sh 16|18|19 t/170-discuss44-live.t`, 2026-11-04: 54 checks on 16, 61 on 18, 61 on 19, all pass. Covered: a stamped open channel made
with a partner as member (creator and member are the rows, no message, description stored), the same name skipped; a login added (the invitation posted on 16
and 18, written `@NAME` on 18, nothing on a 19 channel), the revert a remove; a partner with no login refused by Odoo 16 outside the channel's group, accepted on
18 and 19; a member taken out by the administrator (nothing posted) and put back by the revert; a login with the internal group alone leaves the channel (`left the
channel` on 16 and 18, nothing on 19), is told a leave has no revert, joins again (`joined the channel`, nothing on 19); a message pinned on 18 and 19 (`pinned_at`,
one notification, a second pin skipped, the revert unpins and posts nothing) and refused by name on 16; a stamped group made with a login and a partner, the login
leaves it and is invited back (both notices on every series), the create reverted by unlink. The stamped channels, user and partners are gone at the end.

Findings: (1) A channel create given `[6, 0, ids]` for `channel_partner_ids` faults `unhashable type: 'list'` on 16 (and in the 18 and 19 source): the code adds `cmd[2]`, the
list, to a set; link commands `[4, id, 0]` work, and the verb sends those. (2) 16's `add_members` checks the channel's `group_public_id`; a new channel gets Internal User
by default, so a partner without a login cannot be added to an open channel there; 18 and 19 do not check. (3) What a join and a leave post differs by series: 16 and 18 post
on every channel type; 19 only on a group or a chat. (4) 16 has no pinned messages. (5) No public method of Odoo takes another person out of a channel, so a remove is the
member row's unlink, which Odoo allows for an administrator and for the row's own login. (6) A journal entry of a `call` change with `id_ref` carried no id; the runner now
records the id it resolved. (7) The `id_ref` of a `call` (and a `write`) was documented nowhere; it is now in the `Odoo::Ops::Plan` POD and `docs/OPS.md`. 17 not probed; 19 was probed
beyond the 16 and 18 the spec asked for.

## chatter-45: a note a run posted can be taken back (2026-11-07)

Offline, `./scripts/run-tests.sh --summary`: 196 files, 14,443 tests, green. New `t/174-chatter45.t` (28 checks each on the discuss fixture as 16, 18 and 19: the author
empties a note on a record, the plan's line, the read-back, the revert of a `message_post` call, a journal without the message id, `not-author`, the administrator's
exception, a comment held `series` on 16 and emptied on 18 and 19, a channel message planned as before). The test numbers 171 and 172 of the specification were taken
by import-44, so the files are 174 and 175.

Live, `./scripts/live-proof.sh 16|18|19 t/175-chatter45-live.t`, 2026-11-07: 31 checks on 16, 30 on 18, 30 on 19, all pass. A stamped partner takes notes through
`message_post` (an operation that plans the call, `test.postnote`): the administrator's note is emptied by `discuss.delete` (record named, body reads empty, the message
record stays, a second plan finds it empty, the revert of the delete holds); a second note is emptied by `oom-ops revert` of the post (`undo-post`); a stamped internal user
with the contact-creation group is held `not-author` on the administrator's note and empties and reverts its own; a comment is held `series` on 16 (and the route itself
answers `Only logged notes can have their content updated`) and emptied on 18 and 19. Regression the same day: `t/64-discuss-live.t`, `t/170-discuss44-live.t` on 16
and 18, `t/162-revert43-live.t` on 18.

Findings: (1) 16 empties a logged note only; 17 (source), 18 and 19 empty a comment of any subtype. (2) `message_post` answers an integer on 16 and 18 and a list of one id on
19; the journal of a `call` keeps either. (3) A login without the Administration/Access Rights group cannot read `ir.model.data` on 16, so the note subtype is resolved with
`check_object_reference`. (4) `mail.message.tracking_value_ids` is not in a non-administrator's `fields_get` (16), so the profile does not map it; Odoo's tracking refusal is left to
Odoo. (5) An internal user with no further group cannot post on a partner (16: no write on `res.partner`; 18 and 19: no create on the message), so the live test grants the stamped
login `base.group_partner_manager`. (6) A revert is planned by the login that applied the run or an administrator, so `not-author` in a revert's plan arises for an administrator-only
rule on a note another login wrote; the plain case is the direct `discuss.delete`. 17 not probed.

## configure-46: a chart of accounts on 17 to 19, for a named company (2026-11-17)

Offline, `./scripts/run-tests.sh --summary`: 198 files, 14,488 tests, green. New `t/176-configure46.t` (43 checks on the fake: the call shape on 18 and 19 and the 16
module path, `country` with and without a country and with the country set in the same block, two companies with and without `company:` by name and by id,
`company-ambiguous`, `unknown-record`, settings refused and allowed, a rename as the first note, the journal count in the read-back). `t/16-core-configure.t` and
`t/60-hr-coverage.t` follow the new call (the fake takes the code from the second argument) and the company read the settings check makes.

Live, `./scripts/live-proof.sh 16|18|19 t/177-configure46-live.t`, 2026-11-17: 13 checks on 16, 33 on 18, 33 on 19, all pass. A stamped company made with `core.make`
(Nauru, which has no localisation, so Odoo loads no chart) is configured by name: `chart: generic` loads `generic_coa` through `try_loading([], 'generic_coa', company=)`,
the company has journals, the first company has the same count as before, a second run naming the company by id is `unchanged`; a plan with no `company:` on the
instance of several is refused `company-ambiguous` naming the stamped company, so is a `settings` section alone, and so is one that names another company than the signed-in
user's; a name matching nothing is `unknown-record`; a stamped company with Belgium and no chart (made with the key Odoo sets while loading a chart) is planned `chart: country`
with the plan naming Belgium, loads `be_comp` and its journals; a company with no country is held `no-country` naming it; a company given Belgium and `chart: country` in one
file ends with the chart and journals; a rename heads the plan; `core.action` `account.chart.template` `try_loading` with `[[], "generic_coa", <company>, false]` loads the chart
(journals and accounts reported as made). On 16 the module path is planned (no `try_loading`), the plan acts on the named company, and the refusals, the rename note and the
settings rule hold. The stamped companies stay (a company with accounting cannot always be removed); names carry the stamp.

Findings: (1) Odoo loads a country's own chart when a company is created with a country that has a localisation (18: BE gave `be_comp` and 8 journals at once; 19: 7
journals), and on 18, when a country is written to a company that has none (19 does not), so a company "with no chart" is one with no country or a country with only the generic
chart; `chart: country` on 18 with a country in the same file therefore plans a chart row, the country write loads the chart, and the following `try_loading` runs over it and
ends with the chart and journals, no error. (2) `account.chart.template.try_loading` is not `@api.model` on 17, 18 and 19 (source), so the code in the ids slot is Odoo's `missing 1
required positional argument`; `_load` raises `Only administrators can install chart templates`. (3) `core.action` carries the call with no new machinery (a model-level entry with
four positional arguments), reporting the journals and accounts made. (4) On 16 the chart for a second company cannot be loaded by configure: the module path only reaches a company
that exists without a chart when the module is installed (unchanged, outside this piece). (5) The `ldap` section's company still defaults to the first company; it is its own explicit
`company:` per entry. 17 not probed (not reachable on this host).

## delete-46: core.delete, a general delete with guard rails (2026-11-17)

Offline, `./scripts/run-tests.sh --summary`: 198 files, 14,549 tests, green. New `t/178-delete46.t` (94 checks on the fake as an 18 and as a 16): the `delete:` behaviour key and its
checks (shape, evidence, subset of `unlink_requires`, a parent rule), the refusals (`not-deletable` naming the deletable models, `too-many` at 21 without a marker, a usage
error for an empty marker), the holds (`unknown-record`, `not-deletable-state`, `no-marker` case-sensitive, `cascade-state`, `cascade-deep` with the path), the cascade named from
`ir.model.fields` (lines, attachments, messages; a set-null record named as staying), the before-image with a binary field as name and length only (its content is nowhere in the plan),
one `unlink` call for the set, the journal's full read, a fault in Odoo's words with nothing deleted, and a revert that holds each change naming the record and the journal entry.

Live, `./scripts/live-proof.sh 16|18 t/179-delete46-live.t`, 2026-11-17: 9 checks on 16 and 9 on 18, all pass. A model with no `delete:` key (`res.partner`) is refused
`not-deletable`, naming the series and the models deletable on it, and the stamped partner is untouched; a stamped draft mailing is planned and deleted by `core.delete` and read back
absent (verified); a second stamped mailing is held `no-marker` for a marker its subject lacks. On the plain 19 the same file ran 4 checks (the refusal; no mailing rule for 19).

**Not run: the hr18 part of `t/179-delete46-live.t`** (the payslip batch and its two draft payslips, a computed payslip held `not-deletable-state`, a draft payslip deleted with its
lines named, the timesheet line on a sheet waiting for review). The key login `td34-hr18-test` stopped authenticating on 2026-11-17 (`oom-ops run core.whoami --conf tmp/ops-hr18-key.conf`:
authentication failed, Odoo answered false); the administrator password config answers, but using it for this run was refused, so the file has not run on hr18. The payroll and timesheet
rules in the behaviour files are written from the OCA source and proved offline only, and say so in their `evidence`. The file skips those blocks where `payroll` and `hr_contract`
are not installed (the plain 16, 18 and 19).

Findings, from the OCA 18.0 source on the cluster (`odoo-cluster/custom/odoo18`): (1) `hr.payslip.line`, `hr.payslip.worked_days` and `hr.payslip.input` point at the payslip with
`ondelete="cascade"`, so a payslip takes its lines with it. (2) `hr.payslip.payslip_run_id` has no `ondelete` (set null): deleting a payslip batch does NOT delete its payslips, they stay with the
link cleared, so the plan of a batch says its payslips stay, and the two payslips are deleted by their own call. (3) `hr.payslip.run` has no `unlink` override, so Odoo deletes a batch in any state;
`core.delete` limits it to `draft` by the owner's ruling. (4) `hr.payslip.unlink` refuses a state outside draft and cancelled; the custom `payroll_posted_lock` adds a refusal for a posted-locked
payslip, passed through in Odoo's words. (5) `hr_timesheet.sheet.state` is `new`, `draft`, `confirm` (Waiting Review) or `done` (Approved); `account.analytic.line.unlink` calls `_check_state`,
which refuses a line whose sheet is in `confirm` or `done` (`You cannot modify an entry in a confirmed timesheet sheet`) and does not look at a line on no sheet; `sheet_id` has no `ondelete`.
So the timesheet rule lets `new` and `draft` go (not only "not done"). (6) The journal of a `custom` change keeps `returned` and not `after`; the delete's evidence is `returned.says` and the verified
count of the result. (7) Without a marker `core.delete` refuses more than 20 records as a whole, before any read. 17 not probed; 19 has no deletable model.

## 2026-11-17 - hrlab-46: OOM's own Odoo 18 for the HR stages (oomhr18.localhost)

From docs/specs/hrlab-46.md. `oomhr18.localhost` was made fresh with `odoo-cluster.sh instance-add oomhr18.localhost odoo18 oomhr18 <modules> --force --job` (job finished, exit 0; the database is initialised with `--no-demo`, so it holds no demo data and the tests make what they need under their stamp). Modules: crm, sale_management, account, hr_expense, contacts, portal, stock, sale_stock, product_expiry, stock_account, hr, hr_contract, payroll, payroll_account, hr_holidays, hr_expense_invoice, hr_expense_cancel, hr_timesheet_sheet, hr_timesheet_time_control_begin_end, project_timesheet_holidays, hr_attendance, hr_attendance_rfid, hr_dms_field, mass_mailing (every one is in the odoo18 stack; none was missing). The administrator's password was set with `odoo-instance.sh user-set-password` from a 0600 file; `tmp/ops-oomhr18.conf` (0600) names it. The page `https://oomhr18.localhost:8443/web/login` answers 200 through the proxy (curl with `--resolve`).

Logins: the administrator's password config answers (`oom-ops run core.whoami`); the stamped login `oomhr18-test@oom.example` was made with `oom-accounts provision` as the administrator (internal user holding every group of the administrator but the portal, public and none of its own; password and API key in 0600 files under `tmp/oomhr18-secrets/`) and `tmp/ops-oomhr18-key.conf` (0600) names it. The config's `api_key_file` holds the login's password: an API key does not open a web session, and `t/64`, `t/87` and `t/175` need one as the login (as the local 16, 18 and 19 configs do). The company, the administrator and the login were given an email and an outgoing mail server to the catcher was made (`odoo-instance.sh company-set`, `mail-outgoing-set`; message_post and mass mailing refuse without a sender), and the login an employee (the leave and timer tests act as it). Modules added after the first install because tests skipped or failed without them: purchase, helpdesk_mgmt, helpdesk_mgmt_sla, helpdesk_mgmt_stage_validation, hr_payroll_document, hr_expense_tier_validation, hr_holidays_public, hr_shift, resource_booking, hr_appraisal_oca, hr_recruitment, hr_recruitment_survey, hr_course, document_page_approval, hr_contract_update_overtime, hr_contract_renew, hr_timesheet_sheet_autodraft, hr_employee_document.

Live on oomhr18 (`./scripts/live-proof.sh oomhr18 <files>`, `t/60` with `LIVE_AS_ADMIN=1`), the files that named the former instance: t/179-delete46-live.t 48 checks, t/60-hr-coverage-live.t 201 (as administrator), t/97-hr-actions-live.t, t/59-hr-expense-flow-live.t, t/54-empty-values-live.t, t/129-pack-compose-live.t, t/37-doctor-operator-live.t, t/48-core-report-live.t 161, t/121, t/81, t/56, t/65, t/76 and t/74 pass (14 files, 566 checks in the run of t/179 t/54 t/121 t/59 t/129 t/81 t/56 t/48 t/65 t/36 t/131 t/97 t/76 t/74, of which t/48 was then fixed and t/36 is held by the first finding below; t/131 skips, its helpdesk configs are of another instance). `t/179-delete46-live.t` ran its payslip, payslip batch and timesheet blocks live for the first time: the batch is deleted and its two payslips stay with the link cleared, a computed payslip is held `not-deletable-state`, a draft one goes with its lines named, a line on a sheet in confirm is held and Odoo refuses it too, and the revert holds `irreversible`.

Rewritten, because they depended on the former instance's data (the instance holds no demo data): `t/179` makes its user, employee, salary rule and payroll structure (it read a structure `SAL` and a contract's structure type that only the old instance held), and its ordering and journal-number assertions no longer depend on the order Odoo lists records or on how many changes a plan holds; the timesheet block links the employee to a user (OCA's sheet refuses an employee with none) and takes the sheet to done before draft (OCA's sheet goes back to draft from done only). `t/97`, `t/59` and `t/60` made their structure, rule and structure type, and `t/60` its skill type, skill and level (it read type id 3 and a skill `Accounting`). `t/60`'s settings files name company 1, since the instance holds the companies `t/177` leaves behind and `core.configure` refuses a settings section without one. `t/48` takes the sale journal of the login's own company. Dropped: in `t/59`, the branch that asserted the old instance's four hand-made global record rules (`ir.rule` 477 to 480) locking a done payslip with an entry; that was that instance's configuration, not the payroll module's behaviour, and the revert of a done payslip is now asserted as Odoo's own (draft, the entry taken away with the cancel).

Findings, outside this piece, with the logs `tmp/oomhr18-sub.out`, `tmp/o4.out` and `tmp/live-proof-oomhr18.log` in the worktree:

- **`crm.lead` cannot be created on any database of the 18 pool** (`Odoo Server Error: county_id`: a `KeyError` in `crm_lead._prepare_address_values_from_partner`). The OCA module `l10n_us_crm_county` extends the module-level list `PARTNER_ADDRESS_FIELDS_TO_SYNC` when its Python file is imported, and a pool worker that has imported it keeps the list after the module is uninstalled; the module is `uninstalled` on oomhr18. `odoo-cluster.sh pool-roll odoo18-p1` (HUP) did not clear it; a restart of `odoo-cluster-odoo18-p1-w1-1` and `-w2-1` is needed, which was not done (the restart was refused). Held by it: `t/36`, `t/160`, `t/172` (every other check passes).
- **Odoo's cron does not run the jobs of oomhr18, and the same checks fail on 16 (release proof 2026-11-17, `tmp/proof-0.46-proof16.log`: `t/83` 8 checks, `t/85` 4).** `ir.cron` 3 with `nextcall` set five seconds in the past was not run in 90 seconds, and "Mail: Email Queue Manager" is two hours overdue; the pool's job runner (`odoo18-p1-jr-1`) logs `queue job runner ready for db oomhr18`. Held by it: the cron-worker checks of `t/83` (8) and `t/85` (3).
- `t/177-configure46-live.t` leaves four companies with charts behind (it cannot delete them), so every later test on the instance sees five companies; `t/48` and `t/60` needed the changes above.

Release proof: `./scripts/release-proof.sh` was started and stopped after `proof 16` failed on those two files (offline, series 16 and credit 16 exit 0); the 18, oomhr18 and shop16 stages did not run. Log: `tmp/release-proof.out` in the worktree.

## marshal-47: a method that answers nothing over XML-RPC is done, not failed (2026-11-18)

From docs/specs/marshal-47.md. Odoo commits an object call and only then marshals its answer, so a method that returns `None` makes its change and then fails over XML-RPC with `cannot marshal None unless allow_none is enabled`. The transport now reads that fault, on `object` `execute_kw` of a method that is not a read, as the call done with no answer (undef, plus a mark the client keeps once); the client never sends a marked call again; the Runner journals `answered: none (over XML-RPC Odoo cannot marshal an empty answer; the call ran)` and relies on the read-back, reporting a `call` change with no `verify` and no state read-back as not verified.

Commit order, read in the OCB source (local 16.0 and 18.0 branches): both series commit inside `retrying` (16.0 `odoo/service/model.py` line 192, 18.0 line 196), reached from `execute_cr` (lines 71 and 73), and marshal afterwards in `odoo/addons/base/controllers/rpc.py` (16.0 line 128, `allow_none=False`; 18.0 lines 114 and 140). Neither series marshals inside the transaction, so the fix holds on both.

Offline: `t/184-marshal47.t`, 43 checks: the fault as the traceback Odoo puts in `faultString`, as the bare text and in `faultCode` (the legacy endpoint) on a write method returns undef with the mark, read once; the same fault on a read method, four texts that only resemble it, another service and `execute` instead of `execute_kw` are errors; through the client the call is sent once with a ladder of three, a read with the fault is an error and is not retried; the Runner journals `answered`, proves by `verify`, does not count a call whose change did not happen as verified, reports no `verify` as `unverified` with the reason, and JSON-RPC keeps its own words.

Live: `t/185-marshal47-live.t` (`ODOO_OOM_OPS_CONF=<ops conf> ODOO_OOM_LIVE_MARSHAL47=1`), 15 checks on each of 16 and 18, passed on both (2026-11-18, local demo16 and demo18). The test writes a copy of the ops config with `transport = xmlrpc` to a 0600 file in a temporary directory; the shared configs are not edited. Two stamped draft customer invoices are made; the first is cancelled with `account.cancel` over XML-RPC (the run ends applied, the journal says `answered: none`, the read-back shows `state = cancel`, Odoo holds it cancelled), the second the same way over JSON-RPC (applied, no `answered` line, `state = cancel`). Everything the stamp made is removed. 17 and 19 not probed (17 unreachable; 19 not run for this piece).

Findings: (1) The specification's example does not meet the fault: `account.move.action_post` answers `False` on 16 (source `account_move.py` line 3888) and is not a core.action method (`account.post` is the operation that calls it), and `button_draft` answers `True` on 18; the methods that answer `None` on both are `button_cancel` and `account.payment` `action_post`, so the live test uses `account.cancel`. (2) `account.cancel`, `account.post` and the other state operations are `custom` changes: the Runner marks `answered` for them too, and holds the change not verified only when the handler's after-image holds nothing but the record's id. (3) A guard wraps the transport, so the client walks to the inner transport to read the mark. (4) The `call` changes that carry no `verify` (and no state field in the model's behaviour file): `crm.activity` `done` (`action_feedback`), `crm.lost` (`action_set_lost`, `action_unarchive`) and `core.user` reset (`action_reset_password`); `crm.note`, the activity schedule, `core.configure` install and `mailing.cancel` carry one. None was changed in this piece.
Offline suite (this worktree): 202 files, 14639 checks; the only failure, t/47 on a history word in the new MAPPER-SPEC text, was reworded and t/47 passes (1690).
## 2026-11-18 - quality-47: core.quality, a data-quality read of counts and ids

From docs/specs/quality-47.md. Offline `t/180-quality47.t`, 106 checks on the fake in series 16 and 18 (each check with and without a finding; case, spaces and `mailto:` normalised; empty values ignored; the default field set and a named field the model lacks; `required` skipping a field with a default and a boolean; `dangling` with an archived target that exists; `ids_per_finding` and its cap; the `too-large` refusal; five records read as pages of two; a refused `read_group` reported without its message; no seeded value in the answer, on STDOUT or on STDERR). The fake had a bug that made a dangling target exist: reading a many2one label autovivified the missing record (`$data{model}{id}{name}`), so the fake never had a dangling id; fixed in `t/lib/Odoo/Test/FakeOdoo.pm`.

Live `t/181-quality47-live.t` (`./scripts/live-proof.sh 16|18 t/181-quality47-live.t`): 25 checks on 16 and 25 on 18, passed on the local demo16 and demo18 (17 and 19 not run; 17 is not reachable, 19 not asked). Four stamped partners (two emails differing in case and spacing, an email with no `@`, a ref with a trailing space), the domain the stamp: exactly five findings, with the counts and ids asserted (`duplicates` on `email` and on `email_normalized`, one group of two; `format` email kind 1, email whitespace 1, ref whitespace 1), no seeded value in the answer or in what `oom-ops run` prints (five JSON lines and `5 findings`), the stamped partners archived afterwards. Run on all of `res.partner`, archived included: 16 checked 1328 records, 18 checked 1150; each had 3 duplicate findings, 3 format findings, no `required` or `dangling` finding, and `required` skipped (no stored required field without a default). A first run on 18 timed out in the sign-in (120 s, `Timed out while waiting for socket`) and was repeated (66 s); the one stamped partner it had made was archived by hand.

Offline suite with this piece: 202 files, 14703 tests, PASS (`prove -l -j6 t/ packs/*/t/` under the environment `scripts/run-tests.sh` sets; the wrapper's sequential run was too slow on the loaded host). `t/43-matrix.t` needed the `core.quality` row in `matrix.yaml`, in name order.

Findings: Odoo stores `email_normalized` on `res.partner`, so two emails that differ in case are duplicates under both fields (not a fault of the check; the field is in the default set). A dangling many2one cannot be made on a live server (the foreign key refuses it), so `dangling` is proved offline only and live asserted to find nothing; what `read_group` answers for a dangling id is not observed. `read_group` by a many2one with `lazy` false answers `__count` on 16 and 18 alike. Odoo 18 answered the first call after an idle spell far slower than 16.
## fieldpolicy-47: fields a config may never read (2026-11-18)

From docs/specs/fieldpolicy-47.md. Offline `t/182-fieldpolicy47.t`: 222 checks on the fake and on a stubbed daemon client (every file-format error and the mode check, each method refused and allowed, the no-field-list substitution with the fake's `fieldless` ledger empty, domains with `|`, `!`, dotted paths across two models and `any`, grouping and aggregates, `export_data`, `create` and `write`, `core.set` and `core.make` at plan time, an arbitrary method, `core.fetch` with `datas` and with `raw` denied, `core.report` with a denied report, the doctor's `config.field_policy` and `posture` lines, the daemon client's `policy-mismatch`, and a config without a policy behaving as before).

Live `t/183-fieldpolicy47-live.t` on `demo18` (Odoo 18, ops config `ops-local18.conf`, a policy file written by the test, mode 0600, denying `res.partner` `email` and `ref`; run with `ODOO_OOM_LIVE_FIELDPOLICY=1`): 17 checks passed, the two stamped partners removed at the end. `core.read` of the stamped partners without `fields` returns no `email` or `ref` key; the same read with no field list through a client with no policy returns both, with the policy neither (the substitution is shown on the client, because `core.read` names its own default fields); `fields=email` is refused `field-denied` naming the model, the field and the method and holding no value; `core.group` by `email` and a domain on `ref` are refused; `core.set` of `ref` is refused at plan time and the record is unchanged; `core.read` of `name` works. Review follow-up: `search_fetch` and `fetch` (field list `field_names`, domain) are checked like `search_read` and `read`, and `onchange` is refused on a model with denied fields. The same 17 checks passed on `demo16` (Odoo 16, `ops-local16.conf`) the same day. Series 19 was not run.

Findings:

- `core.make` has no before-image to read, so the policy was not reached at plan time; `core.make` now asks it (`Odoo::Client::check_policy`) once the values are typed.
- A policy that denies `raw` alone would not have stopped `core.fetch`, which reads `datas`; the two are the same bytes, so the policy treats a denial of either as both.
- `read_group` with no field list sums every numeric field in Odoo; under a policy the list is filled in with the numeric fields that are not denied.
- Three places made a second `Odoo::Client` (`core.user`'s session as the person, the sign-in probe of `oom-accounts`, its key client) and would have gone round the check; they now carry the first client's policy.

## shop18-48: the shop pack on Odoo 18.0 (2026-11-30)

From docs/specs/shop18-48.md. Target: `shop18.localhost`, Odoo 18.0 (`website_sale` 18.0.1.1), database `shop18`, made fresh with `odoo-cluster.sh instance-add` (no demo data, `payment_stripe` installed, no keys), seeded by `scripts/shop-seed.pl --name shop18` (43 steps on the first full run, then 3 and 2 on re-runs after the fixes below; a re-run plans nothing else) and the service login `svc.shop18@shop.example` made with `oom-accounts provision` (Sales User, Contact Creation, Billing).

Offline: `packs/shop/t/10-shop.t` and `12-shop-3.t` run every operation for 16 and for 18 on the fixture shaped as each series (630 checks); the fixture refuses a flat `onchange` spec, the key `warehouse` for free stock, a portal read of `product.ribbon`, and has none of the fields 18.0 dropped. Whole suite: `./scripts/run-tests.sh --summary`, 206 files, 15251 tests, PASS.

Live (`ODOO_OOM_LIVE_SHOP=1`, `ODOO_OOM_SHOP_NAME=shop18` for shop18):

- `packs/shop/t/20-shop-live.t`: 162 checks passed on shop18 and 162 on shop16 (a full basket to confirm for the consumer, the business customer's order short and cancelled, prices equal to the order lines at quantity breaks, the bands against the levels read by hand, the audit naming the person with `via`, the service login with no right beyond the README's list, the visitor priced at the public pricelist in GBP).
- `packs/shop/t/30-shop-latency-live.t`: nine of ten checks passed on each; the tenth, "OOM adds at most 40 ms to the requests of a change", failed on both series (shop16 65 ms, shop18 74 ms) with the host's load average at 20 (a raw JSON-RPC call medians 69 to 97 ms here, against single digits on an idle host). A change is eight requests on 18.0 as on 16 (website, basket, lines, variant, unit, line read, write, read).

Findings that changed shipped files (each a MAPPER-SPEC section 9 row): `detailed_type` is gone (`type` `consu` with `is_storable`); `free_qty` narrows by `warehouse_id` only; `sale.order.line` has no `product_qty`; a reserved move line is `quantity`; `onchange` takes a nested `fields_spec` (a flat one faults `'str' object has no attribute 'get'`) and answers a many2one as its id; `product.ribbon` has `name` and `position`, tags carry no ribbon, and internal users only may read it (a portal customer was refused until the pack read it through the service login); `account.tax.price_include` is computed from `price_include_override` (the seeded included tax read as excluded until the override was set, which the live price check caught: 14.40 plus tax instead of 14.40 with it); `product_pricelist_setting` is gone; a fresh shop18 holds the generic chart, not the UK one; the public pricelist is "Default" and USD.

For pay-48: the service login with Billing reads, creates and writes `payment.transaction` (no unlink), reads `payment.method` and `payment.token`, and cannot read `payment.provider` (Administration/Settings only); `payment_stripe` is installed and its provider (code `stripe`) is disabled with no keys.

## 2026-11-30 — release proof for 0.48: released with one known failure (owner)

`scripts/release-proof.sh` ran every step. The ones 0.48 added passed: offline, shop16, shop18 (both shop files, the latency file included) and pay18.

- **Latency:** the shop latency check passed on shop18 when re-run alone with the host's load at about 10. OOM adds a median of 34 ms against the 40 ms limit.
- **Three live mailing files failed:**
  - proof 16, `t/143-mail38-live.t` ("it waited twice": 1);
  - proof oomhr18, `t/83-mailshot-tool-live.t` and `t/85-mailing-live.t`.
  
  Each waits on Odoo's own mailing cron. Re-run alone at load 1.5, `t/143` and `t/83` passed, and `t/85` failed again: tests 106-108 (the cron did not send a queued mailing within 30 s) and 119-121.
- **Cause: the cluster's cron runner, not OOM.**
  - The pool's job-runner containers restart through their watchdog when a cron thread dies (`RuntimeError: OrderedDict mutated during iteration` while registries load; a psycopg2 `PoolError` was also seen).
  - Rate: Odoo 18 had 5-15 restarts an hour on 30/11, highest during the proof; Odoo 16 about 11 an hour since at least 29/11. No cron runs while the runner reloads its databases.
  - Odoo 18's runner was recreated at 07:41 on 30/11, when shop18 joined the pool, so its earlier rate is not known.
  - 0.48 changed no mailing code.
- **Decision:** the owner ruled to release 0.48 with this failure recorded. The runner goes to the odoo-cluster project.

Later the same day: the cluster runner was fixed (odoo-cluster 0e70e11: the cron loop iterates a snapshot of the registry cache). `t/85-mailing-live.t` on oomhr18 then passed 259/259 at load 23. None of the four runners restarted or logged "mutated during iteration" over the run.

## 2026-12-01 — perf-50: what an in-process read pays for (Odoo 18.0, lab18)

Target: lab18 (Odoo 18.0, `https://lab18.localhost:8443`, database `lab18`, through the cluster's TLS proxy), reads only. The instrument is `scripts/bench-inprocess.pl`: N fresh perl processes, each one `core.read` through `Odoo::Ops::Service` in `inproc` mode (what an embedding program with no daemon runs), medians of 12 runs after one warm-up that fills the cache directory. "Before" is the tree at the spec commit (`fa8c2b6`, a copy of `lib/` under `tmp/`), "after" is this branch. Operation: `core.read model=hr.department fields=name` (the same rows before and after). `hr.job`, the model of the filing, is refused to the connection login on this instance ("Employees/Officer" group), so `hr.department` stands for it.

The public read is the connection login `lzlab-connection@lab18.local` (an API key; group `base.group_user`; it may not read `ir.model.fields`, which is the case measured). The session read is `owner@lab18.local`, a web session whose id each process is handed, with no identity unless the row says so.

```datatable
columns: Read | RPCs before | RPCs after | median total before (ms) | median total after (ms)
widths: X | 2cm | 2cm | 3cm | 3cm
---
public, connection key (run 1) | 3 | 1 | 1674 | 1544
public, connection key (run 2) | 3 | 1 | 834 | 804
session, no identity | 4 | 2 | 939 | 810
session, identity handed over | 4 (3 on the wire) | 2 (1 on the wire) | 825 | 698
```

- **Public read.** Before: `hr.department.search_read`, `ir.model.fields.search_read` (refused for this login, asked again by every process: 113-306 ms) and `hr.department.fields_get` (49-56 ms). After: the `search_read` alone, once the refusal and the definitions are kept (warm). The connection key's `uid` was already remembered, so there is no `authenticate`; the `res.partner` reads of the filing (`Acting::person`) belong to operations that act for a person and `core.read` does not make them (t/101 proves that part offline: asked once, then from the cache). The `search_read` of the connection key itself varied from 73 to 921 ms between runs on the same code (the server: API-key checking and its caches), which dominates the totals; the RPCs removed are 190-440 ms of the median in each run.
- **Session read.** Before: `get_session_info` (150-250 ms, asked by every process), `search_read`, `ir.model.fields` (refused), `fields_get`. After: `get_session_info` and the `search_read`. With the identity handed over, `get_session_info` is not sent (`common.authenticate` is answered locally): one request on the wire.
- **P-3, read live (lab18, 2026-12-01, `hr.department` `search_read` as `owner@lab18.local`, `tmp/p3-live.pl`).** No identity: 3 requests (`get_session_info`, the read, `fields_get`). `identity => { uid }`, `{ uid, login }` and `{ uid, login, name, partner_id }`: 2 requests, no `get_session_info`. The session ended at Odoo, with an identity given: one request, no `get_session_info`, fault category `session` (nothing stale is trusted past the first real call). Offline: `t/101-perf-50.t`.
- **Where the rest of the time goes (the bench's stages, the same on every read):**

```datatable
columns: Stage | median (ms)
widths: X | 3cm
---
load of modules (`Odoo::Ops::Service`, `Context`, `Client` ...) | 160-200
registry (index read, then the operation's module loaded) | 400
config, context and transport construction | under 1
RPCs | 110-900, the server
operation and the rest | 5
```

**P-5.3, the registry.** `Registry->new` alone costs 46 ms with the shipped index (the namespaces of the package are not scanned: the shipped `registry-index.json` answers) and 53 ms with one extra namespace of 21 modules (a copy of the helpdesk namespace) when the cache directory keeps the index of it. With no cache directory, or an empty one, every process scans the extra namespace and **compiles every module of it**: 148 ms with only the shipped namespaces and no cache directory (the pack scan is not kept either), 185 ms with the extra namespace and an empty cache directory, 191 ms with none; 21 small modules cost about 130 ms, so an embedding program's `odoo_packs` of a few dozen modules pays most of a second on every call whenever the cache directory is absent or unwritable, and once on a cold one. Proposal (not built): keep the index of an extra namespace next to the program that names it (a file the program ships, built by `scripts/build-registry-index.pl`, as the package's own), so that a read-only or absent cache directory costs nothing; and have `scan_namespace` read the `op_name` of a module without compiling it where the module declares it as a literal.

**What else costs time in-process, largest first (none built; proposals):**

1. **The first `require` of the operation: 400 ms for `core.read`.** `Odoo::Ops::Core::Read` loads `OneRecord`, which loads `Core::Import`, `Source` and `Zone`, and `Zone` loads `DateTime` (250 ms of the 400). A read needs none of them. Proposal: load `Source`/`Zone`/`DateTime` where an import or a date conversion first needs them, or move the helpers a read shares out of `Import`. Measure with `tmp`-style `require` timing as in this entry.
2. **The API-key RPC itself, 70-900 ms for a four-row `search_read` as the connection key.** This is Odoo's key check on every call; the session read pays 11-130 ms for the same rows. The caller can only choose a session over a key where it has one; OOM cannot shorten it. Proposal: record it in the lazysite guide so a page that has a person's session reads with it.
3. **Loading `Odoo::Ops::Service`, `Context`, `Client` and `Profile` (160-200 ms; `IO::Socket::SSL` 80 ms, `YAML::PP` 75 ms in `Profile`, `HTTP::Tiny` 60 ms).** Proposal: load `Profile` (YAML) when a profile is first used, not when the context is built; `IO::Socket::SSL` is paid on the first https request only and cannot be avoided for a read.
4. **`get_session_info` on every call of a session (150-250 ms) where the embedding program does not pass the identity.** It is in the caller's hands (P-3); OOM could offer `session_identity` through `Odoo::Ops::Client::Daemon`'s in-process fallback, but a request-supplied identity is a claim and `oomd` deliberately remembers its own, so this is the program's own decision. Not built.
5. **The `res.users` read of `Acting::person` for a key credential** (a session carries it): one more RPC per process in an operation that acts for a person. Proposal: keep `{ login, name, partner_id }` beside the commercial partner in the same file (`person-<digest>.json`), keyed by uid and a digest of the key.
6. **Authentication of a key whose uid is not remembered: 250-1050 ms** (`common.authenticate`, slow by Odoo's design). Already kept per key in the cache directory (perf-1); a cold or absent cache directory pays it each time.

**P-4.** `Odoo::JSON` (`Cpanel::JSON::XS`, else `JSON::PP`; `ODOO_OOM_JSON=pp` forces `JSON::PP`) and `libcpanel-json-xs-perl` in Recommends were already in 0.49 (`t/100-json-encoders.t`); `JSONRPC`, `Cache` and `Registry` use it. This run only proves the suite under both encoders (see the suite lines below) and doctor reports `config.json: Cpanel::JSON::XS (4.39)`.

Doctor on lab18 as the connection login: `config.fields_cache: by time (300 s; this login may not read ir.model.fields); set cache_stamp_conf ...`.

Offline suite, 2026-12-01: `./scripts/run-tests.sh --summary` with `Cpanel::JSON::XS` 4.39: `Files=210, Tests=15636, Result: PASS`; with `ODOO_OOM_JSON=pp` (`JSON::PP`) every file passed after two tests that compared a JSON boolean to a number were made to read it as a boolean (`t/163-fields43.t`, `packs/credit/t/10-credit.t`; both failed the same way on the tree before this spec).

## 2026-12-01 — perf-51: a fresh process loads only what its call needs; where Odoo's time goes (Odoo 18.0, lab18)

Target: lab18 (Odoo 18.0, `https://lab18.localhost:8443`, database `lab18`), reads only; nothing was written to Odoo, the cluster or the BOOM Lab. The instrument is `scripts/bench-inprocess.pl` as in perf-50: N fresh perl processes (12 measured after one warm-up), each one `core.read model=hr.department fields=name` through `Odoo::Ops::Service` in `inproc` mode; medians per run, then the median of three such runs. "Before" is `lib/` of the perf-50 merge commit (`9760aa0`, a copy under `tmp/`, `--lib`), "after" is this branch. The public read is the connection login (`lzlab-connection@lab18.local`, an API key); the session read is `owner@lab18.local` with a session id handed to each process (and, in one row, the identity too). Five packs are installed on this host (`/usr/share/odoo-oom/packs`), so the rows say whether they were in play. The host was busy with other work throughout: load average 17-20 for the first runs, 11-17 for the last (`uptime` at the start and end of each run is in the log of the run); the absolute times are inflated by that and the before and after rows were taken in the same passes, interleaved, so the ratios hold.

**What was built (spec Q-1 to Q-4, and two further changes the target needed).**

- **Q-1.** `require Odoo::Ops::Core::Read` no longer loads `Core::Import`, `Source`, `Zone` or `DateTime` (nor `Template`, `Text::CSV_XS`): `OneRecord` requires the import where a value is first coerced (html, boolean, date, datetime), which a read never reaches. The same for `core.get`, `core.group`, `core.check`, `core.report`, `core.reports` and `core.whoami` (there is no `core.me`; `core.whoami` is the one that answers who the caller is). `t/187-load-set.t` requires each in a fresh perl, alone and with the service, context, client and registry, and fails if any of `DateTime`, `YAML::PP`, `Core::Import`, `Source`, `Zone`, `Template`, `Text::CSV_XS` is in `%INC`.
- **Q-2.** `YAML::PP` is required where a profile, pack, behaviour, matrix, template, policy or access file is first read (eight modules), not when the module loads. A profile asked for still loads it, and a file that cannot be read is the same `config` error naming the file (`t/187`).
- **Q-3.** `scripts/build-registry-index.pl --namespace NS --lib DIR` writes `<lib>/<Namespace path>/registry-index.json`; the registry reads it before the cache directory and only while the signature (module names, sizes, times) is the files'. `scan_namespace` reads a literal `op_name` of a module that says `use parent 'Odoo::Ops::Operation'` without compiling it, and compiles the rest (a name anywhere else in the text, a here-document, POD or a multi-line quote-like string, an inherited or computed name, a second or missing `package`). Of the 115 modules of the shipped namespaces 61 are read and 54 compiled, and the literal reader agrees with the compiled answer on all 61. `t/188-registry-program-index.t`; `docs/OPS.md`, "Speed". Not written into the BOOM Lab: the lab runs the builder itself (`--namespace LzLab::Ops::Crm --lib apps/oom-crm/lib` is the example in OPS.md).
- **Q-4.** `Acting::person` keeps `{ login, name, partner_id }` of a key credential in `person-key-<digest>.json` (url, db and a digest of the key name it; the uid it answered for is inside, and a file for another uid is forgotten), for `cache_ttl_version` seconds, not on a refused read (`t/189-person-key.t`). *Deviation:* not in perf-50's `person-<digest>.json` itself: that file is named by the partner id, which is what this read finds out, so the key's person has a file of its own beside it (it was the only way to avoid asking before the name is known).
- **Also (not in the spec, needed for its target).** `Odoo::Ops::Service` required `Odoo::Ops::Runner` (and with it the journal, blob, plan printer, route and result modules) in every process; it now requires it where apply, revert and resume call it (about 30 ms of the load stage). And with packs installed every process parsed each `pack.yaml` with `YAML::PP` and ran the "may not replace core" check (about 100 ms with five packs, and the reason `YAML::PP` was still loaded after Q-2): `Pack->discover` now keeps its answer in `pack-discover.json`, while the manifests' stamps, the running version and the model directory names the check compares are as they were (`t/190-pack-discover-cache.t`).

**Load sets** (modules in `%INC` after the service, context, client and registry and then the operation are required in a fresh perl; before is `9760aa0`):

```datatable
columns: Operation | modules before | modules after | DateTime modules before/after | YAML::PP modules before/after | Core::Import, Source before/after
widths: X | 2cm | 2cm | 2.5cm | 2.5cm | 3cm
---
core.read | 236 | 97 | 16 / 0 | 17 / 0 | yes / no
core.get | 236 | 97 | 16 / 0 | 17 / 0 | yes / no
core.group | 113 | 89 | 0 / 0 | 17 / 0 | no / no
core.check | 112 | 88 | 0 / 0 | 17 / 0 | no / no
core.report | 113 | 89 | 0 / 0 | 17 / 0 | no / no
core.reports | 112 | 88 | 0 / 0 | 17 / 0 | no / no
core.whoami | 112 | 88 | 0 / 0 | 17 / 0 | no / no
```

(`YAML::PP` is loaded again, once, when the registry is first made with packs installed and no kept discovery, or when a profile is read.)

**The bench: stage medians** (ms; "boom" is the total less the RPCs: what the process spends itself; the RPC column is the request and the server's answer):

```datatable
columns: Read | before: load | before: registry | before: boom | before: total | after: load | after: registry | after: boom | after: total
widths: X | 1.4cm | 1.6cm | 1.4cm | 1.5cm | 1.4cm | 1.6cm | 1.4cm | 1.5cm
---
public key, warm cache, 5 packs installed | 226 | 485 | 739 | 1037 | 127 | 28 | 206 | 407
public key, warm cache, no packs | 222 | 476 | 713 | 925 | 140 | 24 | 194 | 399
session, warm cache | 236 | 487 | 784 | 1155 | 135 | 76 | 211 | 591
session, identity handed over (1 HTTP request) | not run | not run | not run | not run | 136 | 73 | 196 | 381
extra namespace (19 operations in 21 modules), empty cache directory each run, no packs | 237 | 484 | 763 | 2328 | 127 | 25 | 206 | 1670
extra namespace, empty cache directory each run, 5 packs | 249 | 613 | 879 | 2374 | 139 | 192 | 327 | 1754
extra namespace, cache directory that cannot be made, 5 packs (before the pack discovery was kept) | 243 | 474 | 767 | 2269 | 161 | 46 | 217 | 1883
```

The extra-namespace rows have four RPCs (a cold cache asks `authenticate`, the version and the fields again), so their totals are dominated by Odoo; the stages left of them are what Q-3 changes. With five packs and an empty cache directory the 192 ms registry stage is the packs' own scan (the packs' modules compiled once for each process on a cold directory), which the shipped-index mechanism of Q-3 does not cover because the packs are not a namespace a program names; they cost nothing once the directory is warm.

**The target** (a fresh process's public `core.read`, one `search_read`, warm cache directory, under 250 ms in boom excluding the request): **met on this host: 206 ms (194 ms with no packs installed), against 739 ms (713 ms) before**, at a load average of 11-17. With only Q-1 to Q-4 and the runner change, before the discovery of packs was kept, it was 309 ms with five packs installed (199 ms with none): Q-1 to Q-4 alone do not reach 250 where packs are installed. What is left in the 206 ms is the load stage (127 ms: the service, context, client, transport and JSON modules, `HTTP::Tiny`, `Digest::SHA`, `Time::Piece`) and the registry (28 ms). The request itself is the RPC column: 192 ms here (one `search_read`, a median that moved from 73 to 921 ms between runs in perf-50) and is the server's.

Other facts. The session read is 2 requests (`get_session_info`, the read) and 1 with the identity handed over; the public read is 1. Doctor on lab18 is as in perf-50.

### Q-5: where Odoo's own time goes (Odoo 18.0, lab18; measured, nothing built in Odoo or the cluster)

Method and limits. Series are sequential `search_read` calls (`hr.department`, `fields=[name]`, `limit=4`) from this host through the cluster's TLS proxy, made by `tmp/q5-series.pl` (a script of this branch's worktree, not shipped): one as the connection key over `/jsonrpc`, one as `owner@lab18.local` over a web session, each paired with an unauthenticated call (`common.version` / `version_info`) made in the same loop, as a floor for the host and proxy. The Odoo-side figures come from a read-only `odoo shell` in one pool worker (`docker exec`, nothing written, nothing restarted; the snippet hashes and verifies random secrets and reads no key) and from `docker logs` of the two lab18 web containers. The host was never quiet: the series below ran at a load average of 11-32 (other agents' test suites), so the floor (a call that asks Odoo nothing) is itself 68-200 ms, and the figure that matters is each series against its own floor. The lowest load reached was 11 (series 4); a load under 4 never came, and idle-host numbers need the same scripts at such a moment. The password hash is CPU-bound on one core, and its cost moved little with the load (992 ms at load 30, 1 001 ms at 23, 1 065 ms for the session sign-in at 11).

**Q-5.1 What a key call pays (source 18.0, `git -C /srv/projects/odoo/OCB show 18.0:...`).**

- `/jsonrpc` `object.execute_kw` reaches `odoo/service/model.py` `dispatch`, which first calls `security.check(db, uid, key)` = `res.users.check`, `@tools.ormcache('uid', 'passwd')`: the answer is cached in that worker process until the registry's `default` cache is cleared. A miss calls `_check_credentials({login, password: key, type: 'password'}, {interactive: False})`.
- `APIKeysUser._check_credentials` runs the user's password check first (the key is compared with the user's own password hash, pbkdf2-sha512, at least 600 000 rounds, `MIN_ROUNDS` in `res_users.py`) unless the user's `_rpc_api_keys_only()` is true (`auth_totp`: 2FA on). Only when that fails does it select the key by its first 8 hex digits and verify it at 6 000 rounds (`KEY_CRYPT_CONTEXT`).
- 18.0 has no `/json/2` (the 19.0 tree has a `json2` routing type). Its `auth='bearer'` method calls the key check directly, with no password hash and no cache: 8 ms measured.
- The connection login of lab18 holds a password hash (600 000 rounds). Measured in the pool worker: a wrong secret against that hash 992 ms median (min 907) at load about 30; the key's own verification 8 ms; the index lookup 0.5 ms. `common.authenticate` as the key, which is never cached, took a median of 1 001 ms over 12 calls (load 23) against 107 ms for the floor call: the hash is about 900 ms of it.
- So a key call costs about 10 ms of Odoo's check when the worker has it cached, and about a second, at any load measured (11-30), when it has not. That is the spread perf-50 saw. The check is cached per worker, and the lab18 pool has 8 sync workers (below); the cache is lost whenever the registry's `default` cache is cleared and whenever a worker is recycled.
- The pool logs: `Invalidating caches after database signaling: ['default', ...]` 394 and 398 times on the two web containers in the 13:00 hour of 30/11 (the proof), and 1-91 an hour since; 22 worker starts on each container in 24 hours (four at each container start, the rest recycles after `POOL_MAX_REQUESTS` 2 000 +/- 200).

```datatable
columns: Series (key, 4 rows) | calls | load | search_read median (ms) | floor median (ms) | calls over 800 ms | maximum (ms)
widths: X | 1.5cm | 1.5cm | 3cm | 3cm | 3cm | 2cm
---
1 (cold: the first calls) | 30 | 29 | 200 | 200 | 4, among the first 12 | 1505
2 (a minute later) | 60 | 28 | 129 | 106 | 4, all among the first 5 |  1413
3 (straight after) | 30 | 26 | 94 | 117 | 0 | 278
4 (load 11, about forty minutes later) | 60 | 11 | 68 | 68 | 0 | 309
```

Reading the series. In series 1 and 2 the calls over 800 ms are all early; they are the size of the measured password hash (about 1 s at this load) and there are four of them, about the number of different workers a few early calls reach. Series 3 and series 4 had none, and their medians are at or under the floor: a cached key call costs the proxy and the host, not Odoo. This fits a per-worker miss; it is not proof. What would prove it: the same series with the worker's `check` cache read directly (a shell in the worker process cannot see another process's cache) or Odoo's log at debug for one worker; both need a restart or a config change to the pool, which this task may not make. What the logs do show for the first series: an invalidation at 13:24:12 (worker 81634 on container w1) during the session series, whose login came first in time; a first sign-in with a password hash older than the current rounds is re-hashed by Odoo (`verify_and_update`) and clears the cache; this is a hypothesis for the cause, not tested.

**Q-5.2 The session read.** `/web/dataset/call_kw` is `auth='user'`: `check_session` compares the session's token, `_compute_session_token(sid)`, which is `@tools.ormcache('sid')` (one query and an HMAC, no password hash). The password check happens once, in `/web/session/authenticate` (1 995 ms at load 32 for the one call). reads as `owner@lab18.local`: 40 at load 27-32 had a median of 122 ms (minimum 48, p90 212, maximum 716) against a floor of 100 ms, and 60 at load 11 a median of 87 ms (minimum 8, p90 168, maximum 444) against a floor of 70 ms, with the sign-in at 1 065 ms: the session read costs about the floor plus 20 ms; the key read costs the floor plus about 0 to 10 ms when the worker has the check cached, and the floor plus a second when not. (perf-50 measured a session 11-130 ms against a key 73-921 ms for the same rows.)

**Q-5.3 The pool (from `odoo-cluster` files, read only; the generated `odoo.conf` was read for `limit_*` and `db_maxconn` only).**

```datatable
columns: Setting | Value | What it implies for a page that makes several calls at once
widths: 4cm | X | X
---
web containers and workers | 2 containers (`odoo18-p1-w1`, `-w2`), each gunicorn with 4 `sync` workers: 8 concurrent requests for every database of the pool (`cluster.conf`, `compose.stacks.yaml`, `POOL_WORKERS` 4) | a page's calls beyond 8 wait for a worker, whatever the databases; calls of one page made in parallel take workers from every other user of the pool, and each worker pays its own key check once
limit_time_cpu, limit_time_real | not set in the generated `odoo.conf`; Odoo's 60 s and 120 s apply to its own prefork server, not to gunicorn. gunicorn `timeout` 240 s (`POOL_TIMEOUT` in `pool/odoo_pool_wsgi.py`), `max_requests` 2 000 with jitter 200 | a request that blocks, as a report render waiting for its own assets does, holds its worker for up to 240 s before gunicorn kills it
db_maxconn | not set: Odoo 18.0's default, 64 for each worker process | not a limit here: PgBouncer is the limit
PgBouncer | `pool_mode = transaction`, `default_pool_size` 10, `reserve_pool_size` 5, `max_user_connections` 80, `max_client_conn` 2 000 (`compose.yaml`) | at most 10 (15 with the reserve) server connections for the database lab18 and 80 for the whole cluster; 8 workers cannot starve it alone, but a cluster-wide burst (several pools at once) can reach 80 and queue
```

**Q-5.4 Changes in order of expected gain, with the owner of each.**

1. **A login that only ever uses an API key has no password hash.** The 600 000-round hash is what a cold key call pays (about 90 % of it). A user with an empty password fails the first check at once, and a user with 2FA (`auth_totp`) skips it. Gain: the cold key call falls from about 1 s (loaded host) to about 10-20 ms. Owner: the cluster (`odoo-instance.sh user-set-password` and the lab's provisioning; the lab18 connection login has a password file) and boom (`oom-accounts` makes the stamped logins; whether it should leave a key login without a password is boom's to decide; not built here).
2. **Fewer cache clears and worker restarts** (each clears the cached check on every worker): find what signals the registry so often (394 times an hour in the proof; a write to `res.users`, groups or a setting does it, and a re-hash of an old password hash at sign-in is suspected) and keep that off the hot path. Gain: depends on 1; with 1 done it is worth 10 ms a miss. Owner: the cluster for `POOL_MAX_REQUESTS` (a larger value, or a recycle that warms the check), Odoo for the signal itself; no change proposed to Odoo.
3. **A session where the page has a person's.** 20 ms over the floor against 10 ms when warm and 1 s when not. Owner: lazysite (the guide already says so; the page hands its session and identity to boom, perf-50 P-3).
4. **A resident `oomd` for programs that start a process per call**, which keeps the uid, the cache and the TLS connection, and removes the 200-300 ms of module loading measured below. Owner: lazysite (adopts it) and boom (ships it).
5. **More workers or a worker class that does not block, on the pool a page of several calls uses.** Eight sync workers serve every database of the pool; a page that makes six calls at once fills most of them. Owner: the cluster (`pool-add --workers`, `web`), at a memory cost (each worker holds registries; `mem_limit` is 4 g a container).
6. **Pack discovery in boom** costs 65-95 ms in each process when packs are installed (YAML parse of each `pack.yaml`, `_not_core` checks); a kept answer, signed by the manifests' stamps and the pack's behaviour and profile directory names, would cut it. Owner: boom. Not built (the spec did not ask; it touches a check).
7. **Nothing in Odoo's own code needs changing.** The check is deliberately slow for passwords; 18.0's bearer route and the 19.0 `/json/2` do not pay the password hash, which is the upgrade path for the key calls.

**A known fault in the same picture: payslip PDFs at once.** Part of it, by the configuration, not by a measurement made here. The cluster sets `report.url` to `http://localhost:8069` (`bin/odoo-cluster.sh` 2640, `bin/migrate-lib.sh` 848). wkhtmltopdf renders a report by fetching its assets back from that address, inside the same container, which is served by the same four gunicorn `sync` workers that are rendering. N concurrent renders that fill a container's four workers leave none to answer the asset requests; each waits until gunicorn's 240 s timeout kills it. The key check and this fault share the cause (few synchronous workers per container, with a request that waits on another request), not the mechanism: the key check is a CPU cost on a worker, the deadlock a wait between workers. The lab18 logs show no `WORKER TIMEOUT` in the last 24 hours and three and two lines mentioning wkhtml: no instance of it in that window, and none was provoked (that would need a write on lab18 and four concurrent renders). The remedy is the cluster's: render reports from a worker that is not the one asking (a `report.url` to a dedicated container, or a gevent worker for report assets) or cap concurrent renders per container below the worker count.

Offline suite, 2026-12-01 (this branch, at the last commit of the code; load average 9 at the start of the first run and 17 at the end of the second): `./scripts/run-tests.sh --summary` with `Cpanel::JSON::XS` 4.39: `Files=214, Tests=15725, Result: PASS` (842 s).

With `ODOO_OOM_JSON=pp` (`JSON::PP`): `Files=214, Tests=15725, Result: PASS` (905 s). The four new files are `t/187-load-set.t`, `t/188-registry-program-index.t`, `t/189-person-key.t` and `t/190-pack-discover-cache.t`.

## 2026-12-01 — perf-52: a key login pays no password hash (K-1 facts, K-2 and K-3 not possible as specified, K-4 measures, K-5 portal keys and expiry)

Targets: lab18 (Odoo 18.0, `https://lab18.localhost:8443`, database `lab18`), demo16 and demo19 of the local cluster (`demo17` was not probed live: README says it shares a name with 18). Only copy logins were written: `lab-keyonly@lab18.local`, `lab-portal@lab18.local`, `lab-nopw@lab18.local` (lab18), `lab-keyonly@demo16.local`, `lab-portal@demo16.local`, `lab-nopw@demo16.local` (demo16) and the three of the same names on demo19 (`@demo19.local`). None of the lab's own logins was changed (the connection login's key was only read, for the "before" measure). No SQL, no `sudo`, no private method, no change to Odoo, its configuration (the config parameter `portal.allow_api_keys` was read on 16 and 19, never written) or the cluster. The host was busy throughout: load average 5-34 (the cold-check measures at 32-34), so every figure is of one moment and the hash cost is a range.

**K-1: the facts.** Written as rows of MAPPER-SPEC section 9 (perf-52 rows) with their grades. In short:

```datatable
columns: Fact | 16 | 17 | 18 | 19
widths: 5cm | X | X | X | X
---
Password hash checked before the key, on every non-interactive check | source + live (key 1.3-1.7 s, `common.version` 0.3 s) | source only | source + live (key 800-980 ms) | source + live (key 1.0-1.5 s)
Empty or NULL stored password | source + live: fast refusal (85 ms) | source | source + live: fast refusal (50-70 ms) | source + live: fast refusal (208 ms)
Clearing a password through the public ORM | not possible, live: `''` stores a hash of the empty string (still 1.2 s a check), `false` and `null` refused by passlib | not possible, source | not possible, live (also the wizard and `new_password`) | not possible, live
Bearer route that reaches `execute_kw` | none | none | none: only `/json/1/` (view JSON, read-only, needs the export group); live: `call_kw` with a bearer key answers `Odoo Session Expired` | `/json/2`: no hash, live 399-494 ms against 1 218 ms over `/jsonrpc`
Two-factor on skips the hash | live (215-399 ms) | source | live (26-136 ms; shell 19-114 ms) | live (98-199 ms, one 901 ms on a loaded host)
```

**K-2: not built, and why.** K-1.2 found no public ORM path that empties a password on any series, so the state "key-only" the spec describes does not exist: `core.user key-only`, the `rotate` and `api-key` set-and-clear plan and the `provision` default for connection logins are not built (the spec: "if no such path exists on a series, record the fact and do not work around it"). The one public mechanism that does skip the hash is two-factor on the login (`auth_totp`), which boom already sets (`core.user totp`, `two_factor: on` in the accounts file). It is a different state from the one the spec names (the password stays, the login can no longer sign in on the web, key rotation needs an administrator's password session to turn it off and on), so it was measured and documented, not made the default: that is the owner's decision (open item in the report). Built, because it needs no password to be cleared: **K-2.4** `oom-ops doctor` (`auth.key_cost`) and `oom-accounts probe` (`key cost:`, kept in `probe.last.json`) measure a cold key check (`Odoo::Ops::KeyCost`: `common.version` as the floor, then two `common.authenticate` calls with the key, never cached) and report `warn` / `WARNING key login with a password: about 1 s per cold check (perf-52)` when the faster of the two is over 500 ms above the floor, and `ok` otherwise (a password's presence is not readable over the public API: the field reads empty). `t/191-key-cost.t`, and a probe block in `t/38-accounts.t`.

**K-3: nothing built.** 18 has no bearer route that reaches `execute_kw` or `call_kw` (above), so there is no transport to add; 16 and 17 have no bearer route; 19's `/json/2` is the existing `json2` transport, which now shows in `doctor` as `auth.key_cost` ok ("checks the key alone").

**K-4: the cold key check, before and after.** Measured as a fresh `odoo shell` in a lab18 pool worker (`docker exec`, read-only, the key passed in an env file removed afterwards; `res.users.check`, whose `ormcache` is empty in a new process, first call = cold, second = cached 0.0 ms) and as `scripts/bench-inprocess.pl --cold` (`core.read hr.department`, six fresh processes, an empty cache directory each, so every process authenticates: the `common.authenticate` row is the cold check plus the request). Load average 32-35 for all four.

```datatable
columns: Login (lab18) | state | `res.users.check` cold, three fresh shells (ms) | `bench-inprocess.pl --cold`: `common.authenticate` median (ms), two runs | whole call (ms)
widths: 4cm | 4cm | 3.5cm | 3.5cm | 2cm
---
`lzlab-connection@lab18.local` (before) | password hash and key | 890, 1 242, 999 | 1 507, 1 361 | 2 564, 2 418
`lab-keyonly@lab18.local` (after) | copy login, two-factor on (`two_factor: on` by `oom-accounts provision`) | 114, 19, 83 | 347, 407 | 1 223, 1 437
```

The same key as the copy had before two-factor (a password, a key): `common.authenticate` 946, 802, 980, 910 ms. Over the wire at the end of the run the floor (`common.version`) was 0.1-0.3 s, so the cold check fell by about 0.8 to 1.1 s, to the floor plus 20-100 ms. 19 over `json2`: a read 399 and 494 ms against 1 218 ms over `/jsonrpc` for the login with a password, same moment. No transport was built for 18.

**K-5: a portal user's key, and what a caller chooses of a key's expiry.**

- `core.user api-key` on a portal user: the plan reads `portal.allow_api_keys` (`ir.config_parameter` `search_read`; any non-empty value is true, as Odoo's check) and plans the mint where it is set; where it is not the hold is `not-internal` and the message names the parameter. Source: the portal module's `check_access_make_key` override is in 16, 17, 18 and 19 (portal group on 16 and 17, `_is_portal()` on 18 and 19). **Live on lab18** (parameter true): `lab-portal@lab18.local`, made as a portal user by `core.user create kind=portal` and given a password from a 0600 file, was given a key; the key authenticates, reads its own row (`share` true) and expires at 2026-12-02 00:00:00. A date of 2026-12-31 was refused by Odoo at apply (`You cannot exceed 1.0 days.`), which is the portal user's group limit. **On demo16 and demo19 the parameter is unset** and was not changed: the live plan there holds `not-internal` naming the parameter, so the mint on 16 and 19 is source-only (16 not proved live at all).
- The default expiry of an `api-key` row is Odoo's first choice: **one day on 18 and 19** (the lab18 service key's 2026-12-02 00:00 is that), none on 16 and 17. `duration` (days, from Odoo's list, subject to the user's groups) already existed; the new optional `expiration` is a date (`YYYY-MM-DD`, midnight UTC) or `none` (a key that never expires, which Odoo allows an administrator only), not both with `duration`. A date on 16 or 17 is held `invalid` (a key there has no expiry). The plan notes the one-day default when neither is given. The accounts file's `api_key` accepts `expiration` too. Odoo decides what it refuses (limit by group, `none` for a non-administrator); boom does not predict it.
- Tests: `t/35-core-user.t` (portal hold with the parameter named, planned with it on 16, 18 and 19, the date and `none` carried to the wizard, held cases, 16 date), `t/38-accounts.t` (the accounts file's `expiration`).

**What was not proved live.** 17 (source only). The portal mint on 16 and 19 (the parameter is off there and out of scope to change). `rotate` and the `api-key` action for a portal login's old keys (`api-key-revoke` still holds portal users `not-internal`). `expiration: none` for an administrator (not run live).

**Not found while here (outside this piece).** With a config whose credential is a password (`credential = password`, as the lab's admin config) `core.user`'s "already authenticates" test runs over the administrator's own web session and answers the administrator's uid for any login, so a re-run of `api-key` for an existing key file holds `key-file-exists` ("its key does not authenticate"); an API-key config does not have this. Noted, not changed.

Offline suite, 2026-12-01 (this branch, at the last commit of the code; load average 8-20): `./scripts/run-tests.sh --summary` with `Cpanel::JSON::XS`: `Files=218, Tests=15949, Result: PASS` (936 s). With `ODOO_OOM_JSON=pp`: `Files=218, Tests=15949, Result: PASS` (1 033 s). The new file is `t/191-key-cost.t`; `t/35-core-user.t` and `t/38-accounts.t` grew.

## 2026-12-01 — perf-53: key-only logins for services (K-1 `key-only`, K-2 one-run rotation, K-3 `use` in the accounts file)

Targets: lab18 (Odoo 18.0, `https://lab18.localhost:8443`, database `lab18`), demo16 and demo19 of the local cluster (17 not probed: README says it shares a name with 18). Only copy logins were written: on lab18 `lab-keyonly@lab18.local` (perf-52's, found with two-factor on and its secrets gone with its worktree; its password was set again, two-factor turned off by the new `core.user totp off` path and the login re-made key-only), `lab-copy2@lab18.local` and `lab-svc@lab18.local` (new); on demo16 and demo19 `lab-svc@demoNN.local` and `lab-plain@demoNN.local` (new). None of the lab's own logins was changed (`owner@`, `lzlab-connection@`, `svc.lab18@`, the shop and portal logins; the connection's key was not read). No SQL, no `sudo`, no private method, no change to Odoo, its configuration or the cluster. The administrator's config on lab18 is the lab's `credential = password` one (`admin.conf`); on 16 and 19 the local configs, whose `api_key_file` holds the administrator's password. The host was busy: load average 26-28 for the first measures, 6-11 for the later ones (the figures below say which).

**What was built.**

- **K-1 `core.user` action `key-only`** (`key_only: on | off`). On: the `totp` flow as the user (wizard, secret read, code computed here, `enable`); the secret exists inside one sub and is never written. It holds `no-key` where the login holds no unexpired key (`res.users.apikeys`, `expiration_date` where the series has it), `password-file-missing` without the file the identity check needs, `inactive-user`, `not-internal`, `not-applicable` where `auth_totp` is not installed (the reason names the module and the series), and is `unchanged` when two-factor is already on. The plan note says it makes web sign-in impossible and minting a key impossible without an administrator, and that only `key_only: off` reverses it. Off needs an administrator whose secret is a password: the plan opens the connection's web session once to find out and holds `admin-password-needed` otherwise. `oom-ops doctor` `auth.key_cost` says `ok (key-only)` where the login's own `totp_enabled` reads true and the check is fast.
- **K-2 rotation.** `api-key` with `key_only: yes` (and `revoke_old: yes`) is one change of four steps (two-factor off, mint into `key_file`, remove the older keys of that name, two-factor on with a fresh secret), each reading the state first. A failure stops the run and the error names the step and the state (`stopped at step 3 (remove the older keys) ... State now: two-factor off, new key file written, done: two-factor off, key minted`). Without `key_only` a login with two-factor on is held `two-factor-on` as before (it may be a person's: turning its two-factor off and on would replace the secret in their authenticator).
- **K-3 accounts file.** New fields `use` (`person`, `connection`, `service`; none as before) and `key_only` (`on`/`off`). `connection` and `service` end key-only unless `key_only: off`; `person` never; no `use` is as before (`key_only: on` asks by name). `two_factor` beside key-only is refused (the same switch). `provision` has a stage 3 (key-only) after stage 2, `rotate --api-key` rotates a key-only account's key in one stage and keeps the `.new` key of a run that stopped, `probe` prints `key cost: ok (key-only)` (and a MISMATCH where the file says key-only and Odoo does not), `handover` lists `API key only; no web sign-in`.
- **Two defects found and fixed on the way** (both are in `Odoo::Client`, reached by `credential = password` configs, which the spec's off path needs): `core.user totp off` died with "this client holds no login and key to open a web session with" under such a config (`own_web_session` knew only a key; the context now gives the client a way to read the password file when it asks: `set_own_secret_source`), and `verify_credentials` on a client on a web session answered the session's uid for any login and secret (perf-52's "not found while here"), so every "does this key authenticate" test under such a config was wrong; it now asks over a JSON-RPC wire of its own on the session's HTTP client, through the same guard and audit.

**Live on lab18** (every step through `oom-accounts` or `oom-ops run core.user`, plans approved and applied, the journal read):

```datatable
columns: Step | Result
widths: 5cm | X
---
`totp off` of `lab-keyonly@` as administrator (`credential = password`) | first try failed with the `own_web_session` message; after the fix applied, verified
`provision` of `lab-keyonly@` (key) and `lab-copy2@` | key minted with `expiration: 2026-12-05`
`key-only on` (`lab-keyonly@`) | applied, verified; the key authenticates, the password is refused over RPC, the web login answers accepted-no-session
`api-key` `key_only: yes`, `revoke_old: yes` (rotate under key-only) | one run, steps `two-factor off, key minted, older keys removed, two-factor on`, verified; the new key works
the same with a `key_file` in a directory that does not exist (forced failure) | stopped at step 2: `State now: two-factor off, new key file not written, done: two-factor off`; the login was left with two-factor off, as the journal says
planned and applied again with a good path | steps `key minted, older keys removed, two-factor on`, verified; two-factor on, one key of that name
`key-only off` | applied, verified; a second plan is `unchanged`
`oom-accounts provision` with `use: service` for `lab-keyonly@`, `lab-svc@` (new) and `lab-copy2@` (`key_only: off`) | stage 1 created `lab-svc@`; stage 2 password and key; stage 3 `key-only 2`; a second run is quiet
`oom-accounts rotate --login lab-svc@ --api-key` | one stage, the key file swapped, the old one kept as `.previous`; probe afterwards `as the file says`
`oom-accounts probe` and `handover` | `key cost: ok (key-only)` for the two, `WARNING key login with a password` for `lab-copy2@` (about 1 s), sign-in `refused (second_factor)` for the two; the sheet lists them as `API key only; no web sign-in`
`oom-ops doctor` as `lab-svc@` | `auth.key_cost ok (key-only)`
```

**The cold check, before and after** (`scripts/bench-inprocess.pl --cold`, `core.read res.partner`, six fresh processes with an empty cache directory each, so every one authenticates; the `common.authenticate` row is the cold check plus the request):

```datatable
columns: Login (lab18) | state | `common.authenticate` median (ms) | whole call (ms) | load average
widths: 4cm | 4cm | 3cm | 3cm | 2cm
---
`lab-copy2@` | password and key | 1 471 | 4 145 | 26
`lab-keyonly@` (before) | password and key | 1 415 | 4 274 | 27
`lab-keyonly@` (after) | key-only | 592, 347, 222 | 3 652, 1 258, 1 003 | 28, 28, 7
`lab-copy2@` | password and key | 974, 1 025 | 2 285, 1 598 | 6-7
`lab-svc@` | key-only | 134, 128 | 605, 638 | 6-7
```

At load 6-7 the cold check fell from about 1.0 s to 130 ms (the floor, `common.version`, was 11-44 ms in the probes of the same hour). Probe's own two-check figure: 856 and 787 ms against 11 ms for `lab-copy2@`, 61 and 58 ms against 44 ms for `lab-keyonly@`.

**Live on 16 and 19** (`auth_totp` installed on both): `oom-accounts provision` with `use: service` for `lab-svc@demoNN.local` and an account with no `use` (`lab-plain@`). On 16 the first run held `invalid` for the file's `expiration` (a key on 16 has no expiry) and stage 3 held `no-key` for the login that had no key yet: the hold worked on a real instance; the file was corrected and the second run made the key and the login key-only. `rotate --api-key` as the administrator whose `api_key_file` holds the password: one stage on both, verified. Probe: `lab-svc@` `key cost: ok (key-only)` (76 and 58 ms against 47 on 16, 140 and 201 against 77 on 19) and sign-in `refused (second_factor)`; `lab-plain@` `WARNING key login with a password` (846 and 939 ms on 16, 887 and 962 on 19).

**What was not proved live.** 17 (source only). `key-only on` for a login whose key has an expiry date in the past (offline only). The forced failure at steps 1, 3 and 4 (live: step 2 only; the other three offline). `key_only: off` through `oom-accounts` (the file does not release, by design: it opts out of the default; `core.user key-only off` did, live). The secret-never-written claim is proved offline by searching every file a run writes (plans, journals, audit, run folders, key and password files) for the secret in both spellings, after a check that the search finds one that is written; live it rests on the same code path (no run folder was searched for a secret the run did not keep).

**Offline.** `t/192-key-only.t` (new: the action's plans and holds on 16, 18 and 19, off and the held off, the four-step rotation, a forced failure at each step then both finishing routes (plan again, apply the same plan again), the holds of a rotation, the accounts file's `use` and `key_only`, `provision` stage 3, probe, handover, `rotate` and the kept `.new` key after a stopped run, a session client's `verify_credentials`, and the secret search), additions to `t/191-key-cost.t` (the doctor's `ok (key-only)`) and the fake's `web_refuses_keys`.

Offline suite, 2026-12-01 (this branch, at the last commit of the code; load average 10 at the start of the first run and 25 at the start of the second): `./scripts/run-tests.sh --summary` with `Cpanel::JSON::XS`: `Files=219, Tests=15978, Result: PASS` (986 s). With `ODOO_OOM_JSON=pp`: `Files=219, Tests=15978, Result: PASS` (977 s). The new file is `t/192-key-only.t`; `t/191-key-cost.t` grew.

## shop-54: shop.categories and shop.addresses (2026-12-02)

From docs/specs/shop-54.md; the shop pack is 1.3.0. Offline: `packs/shop/t/10-shop.t` runs both operations for 16 and for 18 on the shop fixture, which now holds a category tree (a second website's categories among it), partners with country, state and email, and Odoo's default invoice and delivery address in its `onchange` of a new order. Checked: the tree, its order and depth; counts equal to `shop.catalogue`'s `count` for every category and for three logins; the own rule (another customer's addresses never listed; every address listed is one `shop.address` accepts; a colleague of type `contact` accepted by `shop.address` and not listed; a company-in-a-company refused by the rule and not listed; an archived and a private child not listed); the defaults; the person never a parameter; the service login refused as no person; neither operation writes.

Live (`ODOO_OOM_LIVE_SHOP=1`, `packs/shop/t/20-shop-live.t`, which now makes a parent and a child category under its stamp, a product in the child and an unpublished one beside it, and removes the categories at the end):

- shop16: 210 checks passed (2026-12-02).
- shop18: 210 checks passed (2026-12-02).
- lab18 (`ODOO_OOM_SHOP_NAME=lab18`): 212 checks passed (2026-12-02).

Findings: a consumer, a business contact and the visitor login read `product.public.category` as themselves on 16 and 18.0, so `shop.categories` needs no service read; a customer reads their own partner, their company and its children as themselves, and the defaults match `address_get` (MAPPER-SPEC section 9, the shop-54 rows). The test's cleanup line `stock.adjust: no product with default_code ...-P1` appears in every run of this file, before and after this change: the products are archived before the stock is cleared (not changed here).

## stock-55: a transfer that stops at reserved, validate and cancel by id, the shop's category totals (2026-12-03)

Live, `./scripts/live-proof.sh SERIES t/194-stock-55-live.t` (stamp `st55-N`): 77/77 on 16, 77/77 on 18, 77/77 on 19; 17 not probed. A reserved internal transfer (`stock.transfer stop=reserved`: `assigned`, 10 of 10 reserved, the quant's reserved quantity raised, nothing moved) validated with `stock.validate` (done, quants moved, reservation used up); a second one cancelled with `stock.cancel` (reserved back to 0), another reverted (cancelled); a reservation short of the demand (40 planned, 30 reserved) reported short, held `backorder` without a choice, validated with `backorder=create` (one backorder of the 10, cancelled afterwards with `stock.cancel`); a reserved pallet whose lot expired after it was reserved, held `expiry` without `allow_expired`, done with it (the expiry wizard answered); every hold by name; both reverts refused, and the revert of a reserved transfer refused at apply once the picking is done. Findings: on 18 Odoo does not reserve a lot that is already expired (the first run, which seeded the lot expired, left the picking `confirmed` with nothing reserved), so the pallet is seeded valid and made to expire after it is reserved; Odoo keeps the counterpart of a count in Virtual Locations/Inventory adjustment, so the run counts its stock back to zero in the internal locations and leaves its (archived) products' counterpart quants there. The stock the run made is counted to zero and its products archived; the lab databases hold no other change.

Shop totals, `ODOO_OOM_LIVE_SHOP=1 prove -l packs/shop/t/20-shop-live.t`: 219/219 on shop16 and 219/219 on shop18. `products_all` equals `shop.catalogue`'s `count` with no category and `products_uncategorised` the published, saleable products in no category, for the consumer and the business customer; neither is in the report without `counts`.

Offline: `t/193-stock-55.t` (FakeOdoo reserves, cancels and makes backorders) and `packs/shop/t/10-shop.t`.

## stock-56: stop at reserved for a named package or lot (2026-12-03)

Live, `./scripts/live-proof.sh SERIES t/196-stock-56-live.t` (stamp `st56-N`): 18 and 19 run the whole file, 16 runs its hold branch; 47/47 on 18, 47/47 on 19, 12/12 on 16 (the hold branch); 17 not probed. On 18 and 19: a whole pallet of two products (A 10, B 6) reserved by `stock.transfer stop=reserved` with a row naming only the package, loose A (5, made first, so Odoo's own choice would take it) left unreserved: the picking `assigned`, a move line per quant with the package and the same result package, planned against reserved 10 of 10 and 6 of 6, the pallet quants reserved; validated with `stock.validate` (done, both quants in the bay in their package, loose A where it was) and moved back by a validated transfer naming the package; the same pallet reserved and cancelled (quants back to 0 reserved), reserved again and reverted; the pallet reserved a second time held `reserved-quant`; a lot row (5 of lot LM of a lot-tracked product reserved on that lot, none of the other, validated, 5 in the bay), then `short-stock`, `no-match` and a quantity over the other lot, held. On 16: a row naming a package, and a row naming a lot, held `needs-17`, no transfer planned, nothing reserved. Findings: on 16 a move line made with `reserved_uom_qty` leaves the quant's `reserved_quantity` at 0 and the move and picking `confirmed`; `action_assign` on it makes the move `assigned` with the quant still unreserved and the cancel that follows is refused; Odoo reserves on 16 only through `action_assign`, which chooses the quant, so OOM holds the row and does not write Odoo's reservation fields (a probe that did, on demo16, worked but was not built); on 18 and 19 the line's `quantity` (picked false) reserves the quant, and the move and picking read `assigned`, with no call; the demo databases' internal picking type for the stock location is `WH/PICK`. The stock the runs made is counted to zero and their products archived; the earlier 16 runs of the withdrawn write path left pickings and probe stock that were put right by hand (reservation raised to match, pickings cancelled, quants counted to zero); the lab databases hold no other change than the stamped bays and archived products.

Offline: `t/195-stock-56.t` (FakeOdoo takes a hand-made reserved move line; a flag stands for 17's reservation), `t/193-stock-55.t` and `t/47-agent-guide.t`.

## stock-57: the picking in created, and an origin for stock.transfer (2026-12-04)

Live, `./scripts/live-proof.sh 18 t/198-stock-57-live.t` (stamp `st57-N`): 18/18 on 18; 16, 17 and 19 not proved live (the 16, 17 and 19 stacks of the local cluster were down on 04/12/2026, their database pooler stuck; the cluster was not repaired). One `stock.transfer stop=reserved` of 2 of a stamped product with an `origin`: the plan shows the origin and its change key is not the origin; the picking is in the result's `created` as `stock.picking`, the same id as the journal line and as `custom`'s `created` list (`model`, `id`, `name`, `state`), `custom` keeps `returned.pickings`; read back, the picking's `origin` is the label and its name and state are the ones reported; cancelled with `stock.cancel`; the stock counted back to zero and the product archived.

Offline: `t/197-stock-57.t` (35 checks: `created` for `validated` and `reserved`, two pickings in one apply, every row held creates nothing, `origin` given, not given, 64 and 65 characters and blank, a repeat with the same key and another origin keeps the key). The whole offline suite, `./scripts/run-tests.sh --summary`: 226 files, 16372 tests, PASS.

## shop-58: the category totals take the catalogue's domain (2026-12-04)

Live, `ODOO_OOM_LIVE_SHOP=1 prove -l packs/shop/t/20-shop-live.t`: 219/219 on shop16 (Odoo 16) and 219/219 on shop18 (Odoo 18.0), with `shop.categories` and `shop.catalogue` now building the products' domain from one function (`Odoo::Pack::Shop::Common->catalogue_domain`). For the consumer and the business customer `products_all` equals `shop.catalogue`'s `count` with no category and `products_uncategorised` equals the published, saleable products with no public category; the visitor login reads the categories; neither total is in the report without `counts`. 17 and 19 not probed: the shop pack refuses them `not-applicable` (series 16 and 18 only). The report itself was already as the specification asks since stock-55 (shop 1.5.0); shop-58 removed the copied domain.

Offline: `packs/shop/t/10-shop.t` (664 checks), which now also checks that All less the uncategorised is the products some category holds, and that the shared domain is the one both operations use.

## shop-59: sign-up, the password and the guest's basket (2026-12-04)

Live, `ODOO_OOM_LIVE_SHOP=1 prove -l packs/shop/t/20-shop-live.t` (the shop-59 part runs last; its logins are `oomu59<stamp>@shop.example` and `oomu59g<stamp>@shop.example`): 263/263 on shop16 (Odoo 16) and 265/265 on shop18 (Odoo 18.0). Mail was caught by the mailcatcher (Mailpit, `http://127.0.0.1:8025`): the run adds an `ir.mail_server` named `oom-test-<stamp>` (`mailcatcher:1025`) and an address on the service login's partner, and puts both back. It proves: a new address signs up (one portal user whose login is the address, its own partner with no parent and no fiscal position, the public pricelist); Odoo's mail reaches the mailcatcher; the link in it is read; `shop.password` sets the password from its token and the login signs in with it; the same token a second time is `refused/token-invalid` and says nothing more; a known address gets the same answer and the same plan, Odoo's own mail again and no new user; a second request for an address inside 10 minutes sends no mail; a `return_url` on another host is `refused/return-url`; a guest order goes from `shop.guest_basket` through `shop.basket`, `shop.line`, `shop.delivery_methods` and `shop.delivery` to `shop.confirm` `confirmed` by its token, a wrong token and the right token of a request that is not the visitor login are `refused/not-yours`; `shop.confirm` with `invite` invites the guest's address; no password, guest token or mailed token is in any plan, journal, run file or audit line. On shop18 `pay.payable` takes the guest's order by name and the same token (`payable` 1) and refuses a wrong token as `not-found`; the pay pack is Odoo 18 only, so shop16 answers `refused/not-applicable`. `pay.settle` finds the order the same way (`Pay::Record` compares the token with `const_eq`); it was not run live because it records a provider's payment.

Facts the run saw: the mailed link is `/web/signup?db=D&token=T` for an invitation and `/web/reset_password?db=D&token=T` for the invitation again, with no `redirect`: it opens Odoo's own page and not the shop's `return_url` (a mail template or module change is needed; the pack makes none). The public pricelist is not the website's on shop18 (public "Default", website "Consumer (GBP)"; shop16 both "Public Pricelist"). The service login cannot run `res.users` `action_reset_password` (the partner's signup token fields are Access Rights only), so a known address is sent the portal wizard's `action_invite_again`.

`./scripts/test-leftovers.sh` after the runs: 0 mail servers named `oom-test-*` and 0 active stamped logins on shop16 and on shop18; the run's users and partners are archived, its orders cancelled.

Offline: `packs/shop/t/14-shop-59.t` (176 checks: each op and refusal, a known address against a new one, the bound, a wrong or another order's token, the invitation, the revert, no password or token in any file, and the public pricelist that is not the website's), `packs/shop/t/10-shop.t` (678 checks, seventeen operations at 1.7.0) and the whole suite once at the end (below).

## shop-60: the partner carries the website, the link's validity, an order mail (2026-12-04)

Live, `ODOO_OOM_LIVE_SHOP=1 prove -l packs/shop/t/20-shop-live.t` (the shop-60 part runs after the shop-59 part; its logins are `oomu60<tag><stamp>@shop.example`): 282/282 on shop16 (Odoo 16) and 284/284 on shop18 (Odoo 18.0). The mailcatcher, the temporary `oom-test-<stamp>` mail server and the service partner's address are those of shop-59 and are put back. The run also sets the website's `domain` for one test (`http://oom60-<stamp>.localhost:8099`) and puts it back (the END block restores it if the run dies). Both instances have no `ir.default` of `res.partner.website_id`; the test reads `ir.default` and says so (`FACT ir.default of res.partner.website_id: none on this instance`), and skips the website checks where one exists. It proves: a sign-up's partner reads back with the website; with the website's `domain` set, the caught mail's link is `<domain>/web/signup?db=<db>&token=...`; a guest's new partner reads back with the website; `shop.signup`'s answer carries `valid_hours` 4 for a new and for a known address (the service login cannot read `ir.config_parameter`, so the series' defaults 4 and 144 are taken; the administrator reads both settings unset on both instances); a guest order confirmed with `notify` answers `notified` 1 and Odoo's order confirmation mail (subject "Corner Provisions Ltd Order (Ref S...)") reaches the mailcatcher at the guest's address; a guest order confirmed without `notify` sends nothing (no mail after 6 seconds, no `notified` in the answer).

Facts the run saw: the service login cannot read `ir.config_parameter` (nor `ir.model.data`) on 16 or 18.0. `_send_order_confirmation_mail` is private and cannot be called remotely. `action_quotation_send` on a confirmed order answers Odoo's own choice of template in `context.default_template_id`. On 16 `sale.order.message_post_with_template(template_id, ...)` posts it; on 18.0 that method does not exist and `message_post_with_source` takes a record, so `mail.template.send_mail(order)` with the notification layout and `force_send` is used (both caught). Odoo's `async_emails` setting was not probed (the service login cannot read it).

`./scripts/test-leftovers.sh` after the runs: 0 mail servers named `oom-test-*` and 0 active stamped logins on shop16 and on shop18; the run's users and partners are archived, its orders cancelled.

Offline: `packs/shop/t/16-shop-60.t` (50 checks over both series: the website on both partners, `valid_hours` and its fallbacks, `notify` for a guest and a customer, none when off or short, a refused mail leaves the order confirmed), `packs/shop/t/10-shop.t` and `14-shop-59.t` at 1.8.0.

## shop-61: fewer Odoo round trips per shop call (2026-12-07)

Request counts, HTTP requests counted at `HTTP::Tiny` (`Odoo::Test::HttpCount`), one consumer context kept for the calls (as a worker keeps one), the field cache warm, 8 products, 12 a page. Before is the main checkout at the 0.61 base (`4706c35`), after is this branch; the answers (the report of a read, the changes of a plan) are equal field for field in every row, compared as canonical JSON.

```datatable
columns: Call | shop16 before | shop16 after | shop18 before | shop18 after
widths: X | 2.5cm | 2.5cm | 2.5cm | 2.5cm
---
shop.catalogue, a warm page of 12 | 13 | 8 | 12 | 7
shop.catalogue, a search | 11 | 6 | 11 | 6
shop.catalogue, page 2 of 3 | 11 | 7 | 11 | 7
shop.catalogue, page_size 100 (one short page) | 13 | 8 | 12 | 7
shop.line plan, a warm change | 4 | 3 | 4 | 3
shop.basket, warm | 2 | 1 | 2 | 1
shop.line through oomd, plan then apply (`30-shop-latency-live.t`) | 5 + 3 | 4 + 3 | 5 + 3 | 4 + 3
```

Saved on a warm page: the website, the pricelist, the currency and the taxes (4 requests) and the count when the page is short (1); on a full first page or a later page only the first four. Through oomd (`ODOO_OOM_LIVE_SHOP_LATENCY=1 ... 30-shop-latency-live.t`, the load average 4.1 to 5.6 on the host) a change of a quantity: shop16 465 ms median before (plan 264, apply 199), 407 ms after (plan 207, apply 192); shop18 494 ms before (plan 302, apply 179), 424 ms after (plan 236, apply 193). The test's check that OOM adds at most 40 ms to the requests fails on the base as it does after (129 and 75 ms before, 129 and 78 ms after, on a loaded shared host): it is a timing check and is not changed.

Live, `ODOO_OOM_LIVE_SHOP=1 prove -l packs/shop/t/20-shop-live.t`: 282/282 on shop16 (load 5.5 before, 6.4 after) and 284/284 on shop18 (load 4.7 before, 5.4 after); `ODOO_OOM_LIVE_SHOP=1 ... prove -l packs/shop/t/32-shop-61-live.t` (new): 14/14 on each. Offline: `packs/shop/t/18-shop-61.t` (82 checks over both series: the website, pricelist, currency and tax read once within the time and again after it, a changed setting seen only after it, the kept row a copy, a refusal not kept, another customer's pricelist kept apart, no count on a short first page, a full first page, a later page and an empty answer counted or not as before) and the whole suite `./scripts/run-tests.sh --summary`: Files=231, Tests=16705, PASS.

Facts the run saw:

- One `sale.order` `onchange` with the partner and the lines together is not the two calls: shop16 108 of 108 probe cases differ, shop18 36 of 81 (`docs/MAPPER-SPEC.md` section 9). The pack keeps two calls.
- The readiness gate (`Common::need`) costs no request beyond the field cache: with the field definitions warm it makes none, 300 s later or not (measured on shop18 with the clock moved 6 s and 301 s on: 12 requests a catalogue page both times, as with the gate valid). With the field cache cold the gate asks for the 5 models it stands on (`product.ribbon`, `product.template`, `choose.delivery.carrier`, `sale.order`, `delivery.carrier`) once, 5 of the 14 `fields_get` of the first call, and two of them (`choose.delivery.carrier`, `delivery.carrier`) are asked for nothing else. The gate is not changed.
- The role logins of the shop labs authenticate by web session only (the password is refused over RPC, "key-only"): a script that signs in over `common.authenticate` with the role password gets "authentication failed", the config's own credential (a session) works. The service login is used through its API key file.
- The service login's `ops-<name>-service.conf` names its password; the measurements here used a copy naming its API key (`ODOO_OOM_SHOP_SERVICE_KEY_CONF` for `32-shop-61-live.t`).
## shop-62: abandoned baskets, oversold after payment, a guest matched to a customer, the pay link (2026-12-10)

Live, as the service, visitor and consumer logins through OOM, the harness reading as the administrator. Shop: `ODOO_OOM_LIVE_SHOP=1 prove -l packs/shop/t/20-shop-live.t` (the shop-62 section), 322/322 on shop16 (Odoo 16) and 324/324 on shop18 (Odoo 18.0). Pay: `ODOO_OOM_LIVE_PAY=1 prove -l packs/pay/t/23-pay-link-live.t`, 21/21 on shop18 only (the pay pack is Odoo 18 only).

How `shop.abandoned` is proved, since it selects quotations older than `days` (at least 1) and no live quotation is a day old: the run makes a website of its own (`oom-test-<stamp>`, holding only this run's three quotations) and plans with the test harness's clock two days on (the context's `now`, which no operation takes as a parameter). The plan, the apply, the skip of an order written between the plan and the apply and the revert are then the real operation on quotations the run made; no other order on the instance can be selected, and nothing in Odoo is aged or changed to make it so. One of the three carries a pending `payment.transaction` that the run makes with Odoo's own create and a write of its state, and is left out of the plan; the second is written between the plan and the apply and is skipped with a note; the third is cancelled by `action_cancel` and is a draft again after the revert. A request as the visitor and as the consumer is `refused/service-only`.

Facts the run saw: Odoo requires an assignee for a `mail.activity`; with no salesperson on the order (a website order has none) and a sales team ("Website") with no leader, the activity is given to the login that makes it, the service login (uid 9 on shop18, the same on shop16): `shop.confirm` with `paid` reads `oversold`, state `sale`, one To Do activity with the summary asked for. Writing a new `partner_id` on a `sale.order` works the delivery address, the invoice address and the pricelist out again unless the write names them; `shop.guest_match` names the delivery address, which the guest's partner keeps (the pricelist is the same, `Default (GBP)` on shop18 and `Public Pricelist (GBP)` on shop16, for both partners). A website's `domain` is stored as typed, so `pay.link` takes the host from it whether or not it has a scheme and a trailing slash. Unlinking a website that partners hold fails on `res_partner_website_id_fkey` (the guest partners carry the website), so the run clears `website_id` on its own partners first; unlinking it sets `website_id` of its orders to null.

`./scripts/test-leftovers.sh` after the runs: 0 mail servers named `oom-test-*` and 0 active stamped logins on shop16 and on shop18; the run's orders are cancelled, its partners archived and its websites removed.

Offline: `packs/shop/t/22-shop-62.t` (222 checks, once for each series: the selection and its exclusions, the skip, the revert, `paid` and `oversold` with and without a refused activity, the match, `none`, `ambiguous`, the revert, the token and the visitor), `packs/pay/t/13-pay-link.t` (56 checks: the url, its encoding, the token made, the refusals, the secret in no file the run writes) and the whole suite (`./scripts/run-tests.sh --summary`): Files=237, Tests=17037, PASS.

## perf-61: oomd workers start warm (2026-12-07)

Live, `ODOO_OOM_LIVE_SHOP_LATENCY=1 ODOO_OOM_SHOP_NAME=<name> prove -lv t/200-oomd-warm-live.t`: 8/8 on shop16 (Odoo 16) and 8/8 on shop18 (Odoo 18.0); 17 and 19 not probed (the shop is on 16 and 18). The test starts two private daemons of one worker over the same shop, one with `warm = 0` and one with `warm = 1` and `warm_models` set to the models the cold worker's first request read the fields of (14 on shop16, 13 on shop18), and sends each a `shop.catalogue` (page size 50) with a consumer's web session, the service login's key being `act_as`. HTTP requests are counted at HTTP::Tiny (`Odoo::Test::HttpCount`). The ready time is from the start of `oomd` to its ready line. Load average (1 minute) is read at the end of each daemon's measurement, so it is the host's, with another agent's suites running beside; one run of each, so the figures are what they were on the day.

```datatable
columns: Series | Worker | Ready after | HTTP before the first request | First catalogue | Second catalogue | Load
widths: 1.5cm | 2cm | 2.5cm | 3cm | 3.5cm | 3.5cm | 1.5cm
bold: 1
---
18 | cold (`warm = 0`) | 458 ms | 0 | 2859 ms, 34 requests | 600 ms, 12 requests | 5.02
18 | warm (`warm = 1`) | 2677 ms | 32 | 754 ms, 16 requests | 651 ms, 12 requests | 4.70
16 | cold (`warm = 0`) | 727 ms | 0 | 2894 ms, 37 requests | 653 ms, 13 requests | 5.65
16 | warm (`warm = 1`) | 2961 ms | 34 | 824 ms, 19 requests | 660 ms, 13 requests | 5.52
```

Facts the run saw: the warm-up moves about 2.1 s (both series) from the first request to the start, and the first request of a warm worker is within 100 to 170 ms of a second one. The first request of a warm worker still makes 16 (shop18) and 19 (shop16) HTTP requests against 12 and 13 for the second: the difference is the consumer's own session, which no worker can warm (`get_session_info`, a read of the person's `res.partner`, and the person's own `fields_get`, kept per login),. The cold first request makes a sign-in (`/web/session/authenticate`), reads `ir.model.fields` three times (the state), a `fields_get` for each of the 13 or 14 models and the version; the warm first request makes none of those but the person's. The time the daemon takes to say ready rose from 0.5 to 0.7 s to about 2.7 to 3.0 s with one worker; with several workers warming side by side the ready line waits for the slowest, not their sum (not measured here). The `warm_timeout` default of 20 s and a reload's 30 s wait hold when Odoo answers; a slow Odoo that uses all 20 s per worker leaves 10 s for the registry build of a reload.

Offline: `t/199-oomd-warm.t` (40 checks over a fake that logs every call: with `warm = 1` each credential signs in once before the first request (conn, the `act_as` credential and the worker's own connection that reads the state of `ir.model.fields`: three sign-ins) and the first request signs in no more and asks for the version no more; with `warm = 0` nothing is called before the first request; an unreachable Odoo still gives `READY`, the first request reports the transport error and a later one is served (the failed warm-up left no refusal); a slow Odoo with `warm_timeout = 1` still gives `READY` within seconds; `warm_models` primes those models' fields files and a request reads them no more; a replacement worker (`max_requests = 1`) and a reload's workers serve with no sign-in of their own; a bad `warm`, `warm_timeout` or `warm_models` is refused naming the key).

## Release proof 0.61 (2026-12-08)

`scripts/release-proof.sh` on ai-dev, then the failed steps again. Passed: offline; series, proof, credit and recon on 16 and 18; pay18; shop16 and shop18 `20-shop-live.t`; oomhr18 (69 files) once the environment below was put right; oomhr18 `t/60` as its key login and as admin.

Not the code, and put right on the instance: the oomhr18 admin password file had stayed in the retired oom tree (re-minted); a run killed by ai-dev's overnight stall on 07/12 had left public holidays, `timesheet_sheets_autodraft` on, and records under the fixed stamp `hx2-1017` that its own clean-up could not delete while autodraft sheets held them (removed over RPC; `t/60` then 0 failed both ways). The killed run had also left a test `oomd` holding the heavy lock; heavy runs now take it with `flock -o`, so a daemon they leave cannot keep it.

**Known failure, released by the owner's decision (08/12):** `packs/shop/t/30-shop-latency-live.t` "OOM adds at most 40 ms to the requests of a change" fails on this host for 0.60 and 0.61 alike. Same window, alternated, shop16, load 6.3 to 6.7:

```datatable
columns: Run | Code | OOM adds (median, min-max) | A change through oomd (median) | Requests per change
widths: 1.5cm | 3cm | 4.5cm | 4.5cm | X
bold: 1
---
a | 0.60 (07f4ed0) | 95 ms (74-162) | 636 ms | 8
a | 0.61 (main) | 99 ms (69-137) | 410 ms | 7
b | 0.60 (07f4ed0) | 97 ms (67-151) | 606 ms | 8
b | 0.61 (main) | 87 ms (67-143) | 405 ms | 7
```

OOM's own share is unchanged; the change is about a third faster on 0.61. In the proof runs: shop16 70 and 76 ms, shop18 72 and 186 ms. The check is kept as written and is to be rerun on the quiet aidev-odoodev-1 rig.

## 0.62 release proof (10/12/2026)

Offline 237 files, 17,037 tests, PASS. Live on ai-dev's cluster: series, proof, credit and recon on 16 (proof 70 files, 2,880 tests) and 18 (70 files, 2,924 tests), oomhr18 (the key login and t/60 as administrator), pay18: all PASS. shop16 and shop18 `20-shop-live.t` PASS. `30-shop-latency-live.t` fails only its OOM-share check, as at 0.61: in the proof shop16 83 ms and shop18 75 ms, run alone at load 5 to 6 shop16 102 ms (75-395) and shop18 87 ms (69-127), against the 40 ms limit. 0.62 changes nothing on a change's path (`shop.line`, the core library; `Common->need` keeps its default), so the figure is the host's, as in the 0.60/0.61 table above. The check stays as written and is rerun when the test matrix is on aidev-ctr-1.

## 0.63 shop-63 proof (11/12/2026)

Offline: the whole suite, 238 files, 17,402 tests, PASS. Live on the test cluster aidev-ctr-1, `packs/shop/t/20-shop-live.t`: shop16 368 tests, PASS; shop18 371 tests, PASS. Pay on shop18 (`20-pay-live.t`, `21-pay-settle-live.t`, `22-pay-token-live.t`, `23-pay-link-live.t`): 4 files, 191 tests, PASS. `./scripts/test-leftovers.sh` on both: nothing left behind. A first live run failed six checks on each series, all in the price_lines comparison (price_lines priced a row `shop.basket_from` held); `shop.price_lines` now returns such a row as a row error in `basket_from`'s words and leaves it out of the totals, and the rerun passed. Proved live: `shop.confirm_paid` (a draft confirmed once, an order Odoo confirmed first read as it stands with no second `action_confirm`, a short paid order flagged once and a repeat making no second activity); the guest basket from a phone alone with a token of the caller's (a repeat answers the same quotation with no token, another order's token is `refused/token-in-use`); `shop.guest_address`, whose recompute ran and changed nothing on these instances (no fiscal position applies, with the country GB or FR); the basket's `version` equal to `pay.payable`'s on shop18; and the three moved operations running for no person with the service credential. The run's cleanup said `stock.adjust` found no product with the run's stamp at the final clear, because the products were already archived. t/30's timing and request-count checks fail on ctr-1 (79 ms, 9 requests); see the release proof below.

## 0.63 release proof (11/12/2026)

The first release proof on the test cluster aidev-ctr-1, where the test matrix moved on 10/12. Offline 238 files, 17,402 tests, PASS. Series 16 and 18, credit and recon on 16 and 18, pay18 (145 tests): PASS. Proof 16: 70 files, 2,880 tests; proof 18: 70 files, 2,922 tests; oomhr18: 69 files, 3,177 tests. shop16 and shop18 `20-shop-live.t` PASS (shop18 with `30-shop-latency-live.t`: 381 tests). `test-leftovers.sh` on shop18: nothing left behind.

What failed, all checks that passed on the ai-dev cluster and fail the same way on 0.62 against ctr-1; 0.63 changes none of their paths. Released with them on the owner's decision of 11/12:

- t/30 `OOM adds at most 40 ms to the requests of a change`: shop16 about 80 ms, shop18 72 ms. Its "at most 7 requests" check read 9 on both series on 10/12 and passed in this proof.
- t/70 the 40 ms core latency allowance: failed in proof 18, passed in proof 16.
- t/143 test 50 `it waited twice` (the drip's sleep count): proof 16 and 18.
- t/74 the test's own oomd did not answer within 30 s: oomhr18 (all 19 subtests pass before it).
- t/60 `nothing the test made is left`, on oomhr18 with the key login and as administrator: its cleanup leaves records (16 on 11/12: employees, a user, partners, DMS storages, groups and a folder, a candidate, a job, a survey). The imported oomhr18 also holds an Iceland 2087 public holiday from before the move, left in place.

The proof was cut off twice and finished step by step with the same commands (`tmp/release-proof-0.63-rest.sh`, `tmp/release-proof-0.63-last.sh`): by a restart of ai-dev at 11:06 UTC during credit 16, and by the DL360 move (ctr-1 down 15:30 to 16:22 UTC) during shop18. The shop18 run that the move cut off left the business test customer's basket S00435 open, so the first rerun stopped after 86 tests (its `shop.basket_from` added to that basket instead of making one). S00435 was cancelled through OOM's `sale.cancel` and the rerun passed. `test-leftovers.sh` does not yet look for an open basket of a test customer.

Why ctr-1 fails these checks where the ai-dev cluster passed is still to be found; until then the ai-dev cluster stays as the baseline.

## 0.64 shop-64 proof (11/12/2026)

Offline: the whole suite, 240 files, 17,547 tests, PASS. Live on aidev-ctr-1 after the outage (from 21:54 UTC, `render: in sync`), one file set at a time under the heavy lock, load under 1.5:

- `packs/shop/t/20-shop-live.t` and `packs/shop/t/30-shop-latency-live.t`: shop16 395 tests, PASS; shop18 398 tests, PASS (the second run; the first failed only two expectations that this work changed: free_qty is net of what the run's orders reserve, and a plan is now three requests, the unit row being kept). The shop-64 checks: a catalogue row's `free_qty` equals `shop.product`'s and the figure read by hand; a `max_age` read twice answers cached (age 3 s) with `free_qty` live; stock added since is seen at once; a write to the product moves the signal and the next read is fresh; the business customer's price under `max_age` is his own.
- t/30's OOM share (oomd's own time beside the requests of a change), after B4: shop16 median 25 ms (min 23, max 32; second run 25), shop18 23 ms (min 22, max 30; second run 23). Before, 0.63 on ctr-1: 72 to 80 ms. A change through oomd: median 412 ms (shop16), 559 ms (shop18); a plan is 3 requests (was 4), an apply 3.
- `t/70-latency-live.t`, `t/74-oomd-live.t` and `t/143-mail38-live.t` on 18 (`./scripts/live-proof.sh 18`): 113 tests, PASS. t/70 with the raw side as OOM sends (`Odoo::Transport::HTTP`, TCP_NODELAY): oomd median 130.0 ms, raw 126.6 ms, gap 3.4 ms (margin 40 ms kept). Before, 0.63 on ctr-1: 47 ms over a plain HTTP::Tiny raw side.
- `t/60-hr-coverage-live.t` as administrator on oomhr18: skipped at the start, naming the stale records of the run of 11/12 02:42 UTC (stamp tail 56953): hr.employee 210-213, res.users 497, res.partner 1230-1236, resource.booking.type 24, resource.resource 234, 235, 237, hr.candidate 40, hr.job 30, survey.survey 21, dms.storage 39, 40, dms.access.group 77-80. No public holiday of 2084-2088 was found. Removing them is the owner's step.
- `scripts/test-leftovers.sh` on shop16 and shop18 before and after each run: nothing left behind (no open website quotation of the consumer, business or visitor login).

Offline B4 (`t/202-oomd-registry.t`, in-process, the repository's 5 packs, 150 requests each): median per request 14.9 ms with the pack look on every request (`pack_check = 0`, the 0.63 behaviour) against 0.70 ms with the default; no registry built between two looks. The micro-benchmark of 200 `core.read` requests: median 23.35 ms on 0.63, 0.72 ms after.

Offline B5 (Odoo calls of a person's second read, the two identity calls included): catalogue 11 to 7, product 12 to 8 (16 and 18); cold catalogue 15 to 14 (16), 14 to 13 (18). With `max_age` and a warm cache a catalogue read makes 1 Odoo call beside the signal reads (the live `free_qty`).

## 0.64 release proof (12/12/2026)

`scripts/release-proof.sh` on the test cluster aidev-ctr-1, 11/12 about 23:00 UTC to 12/12 03:12 UTC: **release-proof: PASS**, every step, the first whole pass on ctr-1. Offline 240 files, 17,547 tests. Series 16 and 18 PASS. Proof 16: 70 files, 2,879 tests; proof 18: 70 files, 2,922 tests; oomhr18: 69 files, 3,006 tests. Credit 159 tests on each series, recon 103 (16) and 99 (18). shop16 395 tests and shop18 398 tests, `30-shop-latency-live.t` included: OOM's share of a change is now within its 40 ms. pay18 145 tests.

The five checks 0.63 was released with all pass: t/30 and t/70 after B4 and the raw client as `Odoo::Transport::HTTP`, t/143 and t/74 after their test fixes (docs/notes/ctr1-differences-2026-12-11.md). t/60 as administrator skips at its start, naming the stale records of one earlier run under hx2-1017/ac4-1017 (tail 56953) on oomhr18: they are still in place, for the owner to decide.

## core-66 proof (14/12/2026)

Branch `note66`, on the test cluster aidev-ctr-1 through `scripts/live-proof.sh`, 14/12 about 20:50 UTC: `t/204-core-note66-live.t` 25/25 on 16 (demo16) and 25/25 on 19 (demo19). A stamped receipt (`stock.picking`) took a `core.note`: one `message_post`, read back as a `comment` with the subtype `mail.mt_note` (internal), the body's escaped markup kept once and its paragraph HTML (19 with `body_is_html`, 16 without), no `mail.mail` and no `mail.notification` for the message. `core.set` with `note` wrote the picking's `origin` and then posted its note (the journal: write, then call). `core.note` on `res.country` was refused `no-chatter`; the revert of the note emptied it. The receipt was removed. Offline: the whole suite (242 files, 17,613 tests) after the docs fix; `t/203-core-note66.t` 60 checks. Not run: 17 and 18 (the spec names 16 and 19).

## core-67 run-apply, offline (14/12/2026)

Offline: the whole suite, 241 files, 17,638 tests; the one failure (t/47, the guide's error table and its history check) was fixed in the docs and t/47 passes again. `t/207-core-67.t`, 91 tests: one `run-apply` writes `plan.json`, the approval in `run.json` and `result.json` in one run folder, the same as `run`, `approve`, `apply` for the same request, with the same Odoo calls; a repeat answers the first answer and sends nothing; no key is `usage`; a key bound by a `run` or an `approve` is `refused/idem-phase`; a nothing plan answers `nothing` with no approval; a config without `allow_writes` is `refused/read-only` before a run folder or a key is made; the run reverts; through oomd, one `command: run-apply` trail line with the run, the actor and the key, and the health answer lists `phases`.

Timing over the fake (`OOM_RUN_APPLY_TIMING=1`, oomd with one worker, `core.make`, 20 each): median 56.8 ms for one `run-apply`, 58.3 ms for `run` + `approve` + `apply`. Over the fake the daemon's own cost per request is under a millisecond, so this shows the two paths do the same work; the gain is the round trip and the context of each request against a live Odoo, which is not measured here. Live on 16 and 19 and the live timing: not run (the live instances are on the tenant machine); left for the release proof.

## core-67 run-apply, live (14/12/2026)

`t/208-core-67-live.t` (gated by `ODOO_OOM_LIVE_RUNAPPLY=1`, set by `scripts/live-proof.sh`) on the test cluster aidev-ctr-1, 14/12 about 21:30 UTC: 28/28 on 16 (demo16) and 28/28 on 19 (demo19). Through an in-process oomd (one worker): one `run-apply` `core.set` (`ref`) on a stamped partner answered `kind: result` with `run_id`, `dir`, `path`, `fingerprint` and the approval (approved, by the request's actor); its `result.json` (applied, op, total, counts, by_bucket), the run record (state, op, buckets) and the approval (by, note) equal those of `run` + `approve` + `apply` on the twin partner, which reads the same value; a repeat with the same key answered `repeat: 1` of the same run, made no run folder and left the partner's `write_date` as it was; `health` lists `run-apply`; the stamped partners were removed. `t/206-stock-65-live.t` (never run before): 18/18 on 16 and on 19, no change needed.

Timing, 20 of each path on the same write (a new `ref` each time, one `core.set` on one partner), the median:

| series | run-apply | run + approve + apply |
|---|---|---|
| 16 | 410.5 ms (339.0-524.6) | 462.6 ms (369.0-560.5) |
| 19 | 571.5 ms (493.5-794.4) | 589.6 ms (458.4-740.0) |

Load under 0.3 in both. One `run-apply` saves 52 ms on 16 and 18 ms on 19 against the three requests: the write's own Odoo calls (the plan's reads, the write, the read back) are most of the time on either path.

## 0.65 release proof (15/12/2026)

`scripts/release-proof.sh` on the test cluster aidev-ctr-1, 14/12 21:30 UTC to 15/12 00:49 UTC, at HEAD ccf57f3: **release-proof: FAIL**, one check. Offline 246 files, 17,754 tests, PASS. Series 16 and 18 PASS. Proof 16: 73 files, 2,950 tests; proof 18: 73 files, 2,994 tests; oomhr18: 72 files, 3,277 tests (t/204, t/206 and t/208 now among them); t/60 as administrator on oomhr18: 201 tests, PASS. Credit 159 tests on each series, recon 103 (16) and 99 (18). shop16 395 tests, PASS (OOM adds median 24 ms to a change's requests). pay18 145 tests, PASS. shop18: 398 tests, 1 failed (OOM's share of a change median 24 ms, within its 40 ms).

The failure: `packs/shop/t/20-shop-live.t` test 178 (line 481), `... two lines`: the consumer's `shop.basket_from` of 2 tea tins and 1.5 kg of almonds (`SHP-ALM-KG`) made a basket with one line. The plan's hold reason is not in the log; the stock says the almonds row was more than is free: after the proof, read only, `SHP-ALM-KG` on shop18 has 37.75 kg on hand and 1.25 kg free, 36.5 kg reserved by 24 confirmed orders of the consumer test login, their deliveries `assigned`. 23 of them were made from 30/11 on by the pay18 step, two in this proof (S00623 and S00625, 00:47 and 00:49 UTC): 13 of 1 kg with a `PAY...-F` customer reference, order F of `packs/pay/t/20-pay-live.t`, whose END ran `action_cancel` without `disable_cancel_warning`, so the confirmed order answered the wizard and stayed confirmed, and 10 of 2 kg, the order of `packs/pay/t/21-pay-settle-live.t`, which cancelled nothing; the 24th is S00434 (3.5 kg almonds, 12 tea), the order of the shop18 run the DL360 move cut off on 11/12. Before this proof's pay18 step 4.25 kg was free; what the pack counted as held beside that at test 178 (the run's own baskets of 3.5 kg, line 269, are the likely part) was not read during the run. On shop16, where the pay pack is not run, the same product has 137.75 kg free and nothing reserved. A stock drift of the test instance, not a 0.65 change; the remedy is a decision beyond the release: cancel those orders (through `sale.cancel`), and make `21-pay-settle-live.t` cancel what it confirms.

After the proof, on the owner's approval (15/12): the pay tests now cancel the orders they make. `21-pay-settle-live.t` cancels its order at the end as the service login (`action_cancel` with `disable_cancel_warning`, a check of its own) and in END on a run that stops early; `20-pay-live.t`'s END passes `disable_cancel_warning` and reports any order not `cancel`. Offline the pay pack (8 files, 591 tests) PASS; the pay18 step rerun: 2 files, 146 tests, PASS, and the test consumer's confirmed orders on shop18 were 23 before and 23 after. Of the 24 orders, S00039 was cancelled through `sale.cancel` (plan, approve, apply as the administrator config: free `SHP-ALM-KG` 1.25 to 2.25 kg); the other 23 by the owner's run of the same script (`tmp/shop18-cancel-065.sh`, 07:34 to 07:35 UTC, each plan one `sale -> cancel`, each applied). Read back after: all 24 `cancel`, the test consumer holds no confirmed order, and `SHP-ALM-KG` has 37.75 kg on hand, 37.75 kg free, nothing reserved.

The shop18 step rerun alone with the proof's environment (`packs/shop/t/20-shop-live.t` and `30-shop-latency-live.t`), 15/12 07:36 to 08:02 UTC: 2 files, 398 tests, PASS; OOM adds median 36 ms (min 23, max 54) to a change's requests, within its 40 ms. After it the test consumer still holds no confirmed order and 37.75 kg is free. With the pay18 rerun above, every step of the 0.65 proof has passed; 0.65 is packaged.

## stock-68 dispatch crossings (15/12/2026)

Branch `stock68`, on the test cluster aidev-ctr-1 through `scripts/live-proof.sh`, 15/12 about 08:40 UTC: `t/210-stock-68-live.t` (gated by `ODOO_OOM_LIVE_STOCK68=1`, set by `scripts/live-proof.sh`) 17/17 on 16 (demo16) and 17/17 on 19 (demo19). The stock-6 chain seeded under a stamp (warehouse set to `pick_ship`, a lot-tracked product with 100 in stock, a confirmed sale order of 60) and dispatched with `stock.dispatch` (paper 60 of the lot): on 16 the change names the delivery, on 19 the pick (the delivery is made by validating it). Both applied ok; `lot-totals-internal` judged the dispatch and held, expecting -60 (in 0, out 60), and the internal total fell by 60 (16: 11788 to 11728; 19: 4367.5 to 4307.5); the journal entry's `touched` names both pickings of the order, both `done`. Cleanup: the 40 left counted back to zero with `stock.adjust`, the order cancelled (`action_cancel` with `disable_cancel_warning`, read back `cancel`), no move line of the product left open, `delivery_steps` put back, the product archived. Not run: `t/88-stock-dispatch-live.t` (it leaves confirmed orders it does not cancel); 17 and 18 (the spec names 16 and 19).

## t/88 cleans up after itself (15/12/2026)

`t/88-stock-dispatch-live.t` left its six confirmed orders a run (and their reserved stock) on the instance, the drift that starved the shop18 test in the 0.65 proof. It now cleans up as `t/210-stock-68-live.t` does, at the end and in END on a run that stops early: every order cancelled (`action_cancel` with `disable_cancel_warning`, which cancels their open pickings and the draft down-payment invoice), the stock left counted back to zero with `stock.adjust`, `delivery_steps` and the acting user's email put back, the product and the customer archived, and checks that every order is `cancel`, the invoice `cancel`, no picking of the run open, nothing reserved and no stock left in an internal location.

On the test cluster aidev-ctr-1, `ODOO_OOM_LIVE_STOCK=1 ./scripts/live-proof.sh <series> t/88-stock-dispatch-live.t`, 15/12 17:48 to 17:52 UTC, one series at a time: 53/53 on 16 (demo16, stamp OOMD56927) and 53/53 on 19 (demo19, stamp OOMD57012), PASS. Read back after each run (`tmp/t88-leftovers.pl`, read only): the run's six orders `cancel`, its invoice `cancel`, its pickings done or cancelled (16: 6 done, 6 cancel; 19: 6 done, 3 cancel), its product archived with 0 in internal locations. The counts of what earlier t/88 runs left (orders with an `OOMD` customer reference, pickings of an `OOMD` customer), before and after:

```datatable
columns: Series | confirmed orders before | after | open pickings before | after
---
16 | 283 | 283 | 296 | 296
19 | 108 | 108 | 64 | 64
```

Those 283 and 108 orders (and their 220 and 41 open move lines) are from runs before this change; the test cleans only what it makes, and they are left as they are. Offline suite: 248 files, 17,785 tests, PASS.

## 0.66 release proof (20/12/2026)

`scripts/release-proof.sh` on the test cluster aidev-ctr-1 (odoo-cluster 93de94a since 09:17 UTC), 20/12 10:03 to 15:00 UTC, in three runs:

- **Offline:** 249 files, 17,787 tests, PASS. The full suite under `ODOO_OOM_JSON=pp` before `release.sh` gave the same count, PASS.
- **Series 16 and 18:** PASS.
- **Proof 16:** 74 files, 3,011 tests. **Proof 18:** 74 files, 2,967 tests. Credit and recon on 16 and 18: PASS.
- **oomhr18:** 73 files, 3,294 tests; t/60 as administrator, 201 tests. Both PASS.
- **shop18:** 2 files, 398 tests. **pay18:** 2 files, 146 tests. Both PASS.
- **shop16:** 2 files, 395 tests, one check failing (below).

Twice the run stopped without a verdict, at the start of proof 18 (11:36) and in shop16 (13:43). Neither was a test failure, and the kernel shows no out-of-memory kill; the cause is not established. Each was rerun from the step it stopped at.

The stop at 13:43 left a draft basket (S00764) for shop16's business test customer. Each later run's `shop.basket_from` added to that basket and made no quotation, so `20-shop-live.t` read an undefined order id after test 86 ("a record id must be a positive integer, got undef"). S00764 was cancelled through `action_cancel` (checked first: still a draft of that customer). The rerun passes.

**The failing check:** `packs/shop/t/30-shop-latency-live.t` 'OOM adds at most 40 ms to the requests of a change', shop16: 41 ms in the proof and 42 ms rerun alone, at a load average of 4 to 5. **0.65's code (be9f840) measured 41 ms on the same test a minute later**, so this is the host, not 0.66. The proof's request-count check passed: 0.66 adds no request to a change. The 0.65 proof measured 24 ms at night. As on 08/12 for 0.60 and 0.61, this check is host-sensitive.
