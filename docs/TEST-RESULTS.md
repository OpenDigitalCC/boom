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

## 2026-10-13 — stock.dispatch and stock.link-stranded (0.08)

Targets: the local cluster instances 16 (`demo16.localhost`), 18
(`demo18.localhost`) and 19 (`demo.localhost`), `ops-local16/18/19.conf`,
`allow_writes = 1`. Series 17 not probed: it shares the host's one
spare name with 18 and was not reachable. t/93-stock-dispatch-live.t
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
