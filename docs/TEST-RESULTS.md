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
