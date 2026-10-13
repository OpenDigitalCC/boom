---
title: "Series probes"
subtitle: "The empty cells of the series table, filled by running the probes on 16, 18 and 19"
brand: plain
---

# Where this comes from

`docs/TEST-PLAN.md` (probes V3, V5, V14, V15) and `docs/MAPPER-SPEC.md` section 9, whose 17, 18 and 20 columns are mostly empty. 17 cannot be reached during this work (see the README); every 17 cell you cannot fill says "not probed". 20 does not exist yet. Each probe below ends with a row in section 9 and an entry in TEST-RESULTS; where a probe passes and the plan names an implementation gated on it, implement it in the same piece.

# V5 - the `/json/2` transport

Probe on 19 and 18: `POST <url>/json/2/res.partner/search_read` with `Authorization: Bearer <api key>` and a JSON body `{"domain": [], "fields": ["name"], "limit": 1}` (read the 19.0 documentation of the "JSON-2" API in `odoo/addons/base/controllers/rpc.py` or `web/controllers/…` of the running image: `docker exec odoo-cluster-odoo19-b-1 grep -rn "json/2" /opt/odoo/custom/src/odoo/odoo/addons/base/controllers/ | head`). Record: present or absent per series, the auth it accepts (API key as bearer; the session?), the error shape, the database selection (header `X-Odoo-Database`?). If present on 19: implement `Odoo::Transport::JSON2` presenting the same `call('object','execute_kw',…)` surface as the other transports (see `Odoo::Transport::Session` for the shape and the fault mapping), selectable with `transport => 'json2'`, refusing on a series where the probe found it absent; `t/26-json2-transport.t` offline with a fake HTTP, and `t/97`-style live checks on 19 (and 18 if present). If absent on every reachable series, record that and implement nothing.

# V3 - `properties` fields

On 18 and 19 (17+ have them): a model with a properties definition (`crm.lead.lead_properties` defined on `crm.team.lead_properties_definition`, or `project.task`). Set a definition on a team through the mapper, create a lead with a property value, read it back through `search_read` and through `Odoo::Record`. Record: how `fields_get` describes the field (`type: properties`), what a read returns (a list of definitions with values), whether `Odoo::Portable::describe` and `Model->default_fields` leave it alone or fault, and fix whatever faults (a properties field is neither stored scalar nor relation: decide where it sits in `default_fields` and make `describe` return no portable type for it). Test offline with the fake declaring a `properties` field.

# V14 - `read_group` count key

`Odoo::Ops::CRM::Inspect::_group` reads `<field>_count` (16) and should also read `__count`. Run `crm.inspect` live on 16, 18 and 19 (seed two leads with a tag first if the instance has none) and record which key each series returns; fix `_group` so both work and the fake can return either (a `series` option on the fake's `read_group`).

# V15 - `comms.send` on 17+

`Odoo::Ops::Comms::Send` sends through `mail.compose.message` in `mass_mail` mode on 16 and refuses other series until probed. Read the composer on 18.0 (`git -C /srv/projects/odoo/OCB show 18.0:addons/mail/wizard/mail_compose_message.py`) and on the 19 image for the field changes (`res_ids` replaces `res_id`, `composition_mode`, `auto_delete_message`, `partner_ids`), then probe on 18 and 19 with `test=1` style sending against a seeded lead whose email is a local address of your making: the composer must create the message on the lead's chatter and queue a `mail.mail` (the instances have no outgoing server; the queue is the proof, read `mail.mail` by `res_id`). Implement the per-series sender for 18 and 19 (and declare 17 as 18's shape, graded `source`), keep 16 as is, keep the refusal for an unprobed series. Record the composer fields per series.

# The crm profile and operations on 18 and 19

`core.check --set pack=crm` on 18 and 19 (the 16 profile is used with a warning; `t/95` already creates leads there, so the fields exist): record the validation; if a field is missing on a series, add `profiles/crm/<series>.yaml` for it. Then `crm.inspect` and `crm.export` live on 18 and 19 against the seeded leads: counts, `rows` + `fields` with portable types, no faults. Record.

# Documentation

MAPPER-SPEC section 9 rows (with the probe name), TEST-RESULTS entries, `docs/TEST-PLAN.md` (mark V3, V5, V14, V15 by status and date), OPS.md if a transport or sender is added, the changelog.

# Out of scope

Series 17 and 20, any probe not named here.
