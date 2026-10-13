---
title: "Behaviour layer, second half"
subtitle: "Files for every series, invariants checked around apply, routes consulted, a second model learned"
brand: plain
---

# Where this comes from

`inbox/archive/2026-10-13-answered/2026-10-02-model-behaviour-learning-and-partner-objects.md` ("Suggested first steps" 3-6) and the first half already shipped: `lib/Odoo/Ops/Behaviour.pm`, `behaviours/`, the annotation in `Odoo::Ops::Operation::annotate_effects`, the probes in `Odoo::Ops::Core::Check`. Read those, then `t/20-behaviour.t`.

# Files for every series

The 16 and 19 ends exist for `stock.picking`; 17 and 18 sit between them. Write `behaviours/stock.picking/17.yaml` and `18.yaml` (from 17 there is no immediate-transfer wizard; the move line carries one quantity with `picked`), `behaviours/crm.lead/17.yaml`, `18.yaml`, `19.yaml`, `behaviours/mail.activity/17.yaml`, `18.yaml`, `19.yaml`, `behaviours/stock.move.line/17.yaml`, `18.yaml`, `19.yaml`. Every effect keeps its evidence line honest: a rule read in the series' source (`/srv/projects/odoo/OCB` holds 16.0 and 18.0 checkouts; `git -C /srv/projects/odoo/OCB show 18.0:addons/crm/models/crm_lead.py` style reads work without switching branches; 17.0 and 19.0 are not checked out - say `source 18.0` or `inherited from 16, not read` rather than inventing) is graded `source`; a rule met on a local instance is `live <date>` with the test or run; a rule only inherited says so. Where a series changed the rule (a renamed context key, a removed method), the file says what changed. Then `core.check --set pack=stock` and `pack=crm` on 18 and 19 must report no "using 16" warning.

# Invariants checked around apply

A behaviour file may declare:

```yaml
invariants:
  - name: probability-manual
    text: no open lead's probability equals its automated score
    model: crm.lead
    domain: [["active","=",true],["probability","=","automated_probability_placeholder"]]
    expect: 0
```

Design the check so it is expressible for this case and for stock's SE3 (a lot's total over internal locations unchanged) - the second is a before/after comparison, not a count. Proposal: `check` is one of `count` (`model`, `domain`, `expect` a number, or `expect: unchanged`) or `sum` (`model`, `domain`, `field`, `group_by`, `expect: unchanged`); domains are plain Odoo domains, with the one extension that a right-hand value `{"field": "automated_probability"}` compares two fields of the record (Odoo cannot; read the rows and compare in Perl). `Odoo::Ops::Behaviour->invariants` returns them; `Odoo::Ops::Runner->apply` evaluates, before the first change and after the last, every invariant of every model the plan writes (the models of its changes, plus for a `custom` change the models its handler names in a new class method `models_touched($change)`), under the plan's scope (add `search_read`/`read_group` on those models to the apply scope in `Operation::scope_for`). Results go into `Odoo::Ops::Result` as `invariants => [ { name, model, before, after, ok } ]`; a violated invariant after apply sets `invariants_failed` on the result, `ok` false, and a line in the journal footer. Nothing is reverted automatically. `oom-ops apply` prints them. Tests: `t/25-invariants.t` with a fake that violates one, and the stock SE3 invariant in `behaviours/stock.quant/16.yaml` exercised by `t/19`/`t/21` (they already assert the invariant in the test; move the knowledge into the file).

# Routes consulted

The crm operations hard-code what the behaviour files now record: `Odoo::Ops::CRM::Note` creates `mail.message` directly (route `log_note`), `Odoo::Ops::CRM::Activity` passes `automated => false` (route `schedule_todo`), `Odoo::Ops::Comms::Send` chooses the composer per series (route `send_email`). Make each read its route from the model's behaviour (`$self->ctx->behaviour('crm.lead')->route('log_note')`) and fall back to today's literal when the behaviour has no route, so a behaviour file can change the route without code. Tests prove it: a temporary behaviours dir (`profile_dirs` on the context, as `t/20` does) with a different route changes the call the operation makes.

# A second model learned

Take `res.partner` on 16 through the learning sequence of the filing: read `addons/base/models/res_partner.py` (16.0) for `create`/`write` overrides, computed and inverse fields, constraints; record as `behaviours/res.partner/16.yaml` graded `source`: address fields propagating to child contacts of a company (`_fields_sync`, `_children_sync`), commercial fields (`vat`, `credit_limit`…) syncing from the commercial partner, `company_type` ↔ `is_company`, `email` normalisation/formatting on write (`_check_email`?), the `vat` check when `base_vat` is installed (a refusal at apply, met live on 19 by core.import on 2026-10-13 - cite TEST-RESULTS), `display_name` recompute, `commercial_partner_id`. Then probe two of them live on 16 and 19 through a gated test `t/92-partner-behaviour-live.t`: a company with a child contact, write `street` on the company, read the child; write `vat` on the child, read the company's; grade those rows `live` with the date. `core.check --set pack=crm` on a profile that does not map `res.partner`… the crm profile has no partner model; add `partner: res.partner` with `name`, `email`, `vat`, `street`, `parent`, `is_company`, `commercial_partner` to the crm profile so the check reaches it, and validate on 16, 18, 19.

# Out of scope

Automatic suppression of effects (the plan shows them; the operation decides), instance-fact caching (probes run each check), any new operation.
