---
title: "core-36: the generic pieces a shop needs"
subtitle: "From docs/reviews/ecommerce-survey-16-2026-10.md section 7 and the owner's ruling of 2026-10-19 on who the shop's calls run as"
brand: plain
---

Read first: `docs/PURPOSE.md`; `docs/specs/README.md`; the survey (all of it); `/srv/projects/odoo/headless-projects/ecommerce-brief.md`, last section (the rulings and how Odoo's own shop runs a basket); `docs/specs/oomd-1.md`, `oomd-2.md`, `perf-2.md`, `cache-2.md`, `audit-1.md`, `packs-1.md`; `lib/Odoo/Ops/Pack.pm`, `Operation.pm`, `Guard.pm`, `Trail.pm`, `Service.pm`.

Everything here is generic: nothing names a shop. The shop pack (shop-2) is built on it afterwards.

# C-1: an operation that acts for a person

The owner ruled (2026-10-19) that the shop works as Odoo's own does: reads as the customer; writes with elevated rights, scoped by trusted code to the signed-in customer. OOM gives a pack the means; the pack does the scoping.

- **Declaring it.** An operation declares `acts_for => 1`. Its writes are made by a **service credential** named in the config: `act_as = <label>` in an oomd config (a credential label it already holds), or `act_as_conf = <path>` (an ops config) in the library. Without one, the operation is refused before any call, `refused/no-service-credential`, naming the key.
- **The person is verified first.** The request's own credential (the person's session, or their key) is used to ask Odoo who they are (the remembered identity of perf-2 where there is one). That gives `uid`, `login`, `partner_id` (and `commercial_partner_id`). No person, or a session Odoo refuses, is refused before anything else (`refused/no-person`). A person is never taken from a parameter.
- **What the operation sees.** `$self->person` (the verified identity), `$self->client` (as today: the person's own client, for reads), and `$self->service_client` (the service credential's client, for writes and for reads the person may not make). `Odoo::Ops::Pack` exposes both through its public interface; the lint allows them only to an operation that declares `acts_for`.
- **A helper that scopes.** `$self->own( model => $m, ids => \@ids, field => 'partner_id' )` reads the records through the service client and refuses `refused/not-yours` (naming the model and ids, never the other partner) unless every record's `field` is the person's partner or commercial partner. The pack calls it before any write to a record the person names.
- **The plan and the runner.** A plan made by an `acts_for` operation records the person (uid, login, partner) and that the service credential applies it; apply uses the service credential and refuses if the person who applies is not the person who planned (a person's plan is theirs). Revert of such a run is the same.
- **The audit.** Every line of such a run carries `actor` as today, `login` and `uid` of the person, and `via` (the service login) and `acts_for: 1`. The transaction level's call lines say which client made each call.
- **The Guard.** Scope is checked for both clients: the operation's `read_scope` and `write_scope` bind the service client too.
- **`doctor`** reports `act_as` (the label or config name, whether it signs in, its login), never a credential.

# C-2: a context on reads

`core.read` and `core.get` take `context`, a JSON object of Odoo context keys from an allowed list: `warehouse`, `location`, `lot_id`, `pricelist`, `partner_id`, `quantity`, `lang`, `tz`, `active_test`, `to_date`, `from_date`. Any other key is refused, `usage`, naming it and the list. Ids are integers; `lang` and `tz` strings. The data cache's key includes the context. The existing `pricelist` parameter stays and is the same as `context.pricelist`.

Prove on 16 with shop16: `free_qty` of a product for the shop warehouse equals the figure the survey measured by hand.

# C-3: what a confirm reserved

`sale.confirm` reports, per order line: `product_id`, `demand` (product UoM quantity), `reserved` (the sum of its moves' reserved quantity), `state` of its moves, and `lines` (lot, location, quantity) of the move lines; and per order, `fully_reserved` (1 or 0). Read through the operation's client after the confirm, in the same run. Read only; no decision (the shop decides what to do with a short order).

# C-4: single-word models

`core.set`, `core.make` (and any operation refusing a dotless model) accept a model without a dot (`website`), checked against `ir.model` as today for dotted ones.

# C-5: a stock adjustment through Odoo's inventory mode

`stock.adjust`: rows of `product`, `location`, `lot` (optional), `package` (optional), `quantity` (the counted quantity). On Odoo's own path: set `inventory_quantity` on the quant (made if missing, through the quant's inventory mode as Odoo's own Physical Inventory screen does) and `action_apply_inventory`. Planned and applied like any stock operation; reverted by a counter-adjustment to the before quantity; the `stock.quant` invariant holds. Prove it on shop16 (and 16, 18, 19 for the series facts).

# Tests

- Offline: each of C-1 to C-5 against the fake, including: a person taken from a parameter is impossible; `own` refuses another's record and says nothing about it; a plan applied by another person is refused; audit lines carry `via` and `acts_for`; context keys outside the list are refused; the cache keys on context.
- Live on shop16 (`/srv/projects/odoo/oom/tmp/ops-shop16.conf` the administrator, `ops-shop16-consumer.conf` and `ops-shop16-business.conf` the portal customers): an `acts_for` test operation under `t/lib` that, as the consumer, makes a draft quotation through the service credential (make a service login for the shop under a stamp, internal user with sales rights, its config 0600 in the main checkout's `tmp/`), proves `own` refuses the business customer's order, and that the audit names the consumer with `via`. C-2, C-3 and C-5 live on shop16, and C-2, C-4 and C-5 on 16, 18 and 19.
- Run live sets one series at a time.

# Documentation

`docs/OPS.md` (a section "Acting for a person", and the other pieces where they belong), `docs/MAPPER-SPEC.md` section 9 rows, `docs/TEST-RESULTS.md`, `debian/changelog` bullets under the open 0.36 entry, no `docs/AGENT-GUIDE.md` line. State behaviour as it stands.
