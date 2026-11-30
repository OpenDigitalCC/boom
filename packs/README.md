# Packs

A pack is a modular library of operations for a kind of app or a customer, loaded by OOM at run time and released on its own. Base OOM stays generic: the mapper, the guard, plans, the runner, the journal, the audit and the primitives (`core.*`) are core's, and a pack composes them. A pack never changes core behaviour, and core never imports a pack.

This directory holds every pack of the OOM repository, each in its own directory. It ships as the package `odoo-oom-packs` in `/usr/share/odoo-oom/packs`, without each pack's `t/`.

## The format

```text
packs/<name>/
  pack.yaml                         name, version, oom_min, namespace, series (list), summary
  lib/Odoo/Pack/<Name>/*.pm         its operations (Odoo::Ops::Operation subclasses)
  behaviours/<model>/<series>.yaml  optional: models core does not list
  profiles/<name>/<series>.yaml     optional
  t/                                its offline tests (OOM's fake) and gated live tests
  CHANGES                           its own history
```

`pack.yaml` is checked when the pack is loaded:

- `name` is the directory's name: lower-case letters, digits and `_`, starting with a letter (`^[a-z][a-z0-9_]*$`), the rule a lazysite binding applies to an operation name. A pack with another name is refused (`pack crm-page: a pack name is lower case letters, digits and _, starting with a letter (rename it crm_page)`; the fix replaces each `-` with `_` and lower-cases it);
- `version` is dotted numbers (`1.0.0`);
- `oom_min` is the OOM the pack needs, dotted numbers, and not newer than the OOM running: a pack that needs more is refused by name (`pack crm_page needs OOM 0.31, this is 0.30`);
- `namespace` is `Odoo::Pack::<Name>`, the name in camel case (`crm_page` is `Odoo::Pack::CrmPage`);
- `series` is a list of the Odoo series the pack covers.

An operation of a pack is named `<name>.<op>` (`crm_page.lead`), so it never clashes with core's; each dotted segment is `[a-z][a-z0-9_]*`, and the lint (`t/66-packs.t`) names any `op_name` that is not. A name two pack directories share refuses both, naming both. A pack that fails a check is refused and the others load; `oom-ops list` and `oom-ops doctor` say which pack and why, and asking for one of its operations gives the same reason.

A pack's `behaviours/` and `profiles/` are search roots after core's. A behaviour file for a model core lists (or a profile under a name core has) refuses the pack: `core lists hr.leave; a pack may not replace it`. A pack adds models and actions.

## Loading

A config names the directories that hold packs:

```text
pack_dirs = /srv/site/packs:/usr/share/odoo-oom/packs
pack = crm_page
```

`pack_dirs` is a colon list (or `ODOO_OOM_PACK_DIRS`; the default is `/usr/share/odoo-oom/packs` when `odoo-oom-packs` is installed). `pack` is a comma list that limits which packs of those directories load; the default is all. A site that wants one pack points `pack_dirs` at a directory that holds just that one. A pack is replaced or updated by replacing its directory and raising its version; core is not touched.

The registry indexes each pack's operations (kept in the cache directory, checked against the pack's version and files on every start) and loads a pack's modules only when one of its operations is asked for.

## The contract

A pack uses only OOM's public interface; a core release that keeps it cannot break a pack. It is written in the POD of `Odoo::Ops::Pack` (`perldoc Odoo::Ops::Pack`):

- `Odoo::Ops::Operation` and the methods its POD documents;
- the change kinds of `Odoo::Ops::Plan` (`create`, `write`, `unlink`, `call`, `custom`, `skip`, `hold`), built with `$self->new_plan` and `$plan->add`;
- `Odoo::Error`;
- the helpers `json` and `iso_time` of `Odoo::Ops`;
- `Odoo::Ops::Pack->read($self, 'core.get', %params)`, which runs a core read operation (`core.get`, `core.read`) on the operation's own context and inside its declared scope;
- for an operation that declares `sub acts_for { 1 }` (it acts for a person, with a service credential; `docs/OPS.md`, "Acting for a person"): `$self->person`, `$self->service_client`, `$self->own(...)` and `Odoo::Ops::Pack->service_read(...)`, which the lint allows only to a file that declares `acts_for`;
- the pack's own namespace.

Any other `Odoo::` module, and any call into a core `_private` sub, fails the lint (`t/66-packs.t` reads every `packs/*/lib/**.pm`). A pack's operations declare `read_scope` and `write_scope` honestly: the guard refuses a call outside them, a composed `core.read` included.

## Testing a pack

```bash
./scripts/run-tests.sh --pack crm_page
```

runs `packs/crm_page/t/` with OOM's harness against the fake Odoo (`t/lib`); the whole suite runs every pack's offline tests too. A live test in a pack is gated as core's are (`ODOO_OOM_OPS_CONF`, `ODOO_OOM_LIVE_IMPORT=1`) and runs by `./scripts/live-proof.sh 16 packs/<name>/t/<file>`.

## The packs

| Pack | Holds |
|---|---|
| `shop` | The online shop as a web page needs it, on Odoo 16 and 18.0 (`packs/shop/README.md`): the catalogue, a product, availability bands, the signed-in customer's basket, address, delivery method and confirm, and their orders. Every operation acts for the person the request is, with a service credential. |
| `pay` | What a card payment taken outside Odoo needs from Odoo 18.0 (`packs/pay/README.md`): `pay.payable` (can an order be paid now, for how much, and the quotation's version) and `pay.choices` (the journals, payment method lines and providers a site may select its postings from). Postings come from the caller; OOM defaults none. `pay.record` records the payment as Odoo's own done transaction, which Odoo's cron posts. |
| `recon` | Bank reconciliation evidence and counterparty statements on Odoo 16 and 18 (`packs/recon/README.md`): the queue of unreconciled statement lines, a line traced to what it was matched with, reconciled history grouped with a draft reconciliation model, the model replayed against history, saved and set to auto, `recon.apply` (reconcile as named, through OCA `account_reconcile_oca` or Odoo's own calls), and a partner's items compared with the partner's statement. |
| `crm_page` | The CRM as a web page needs it: the pipeline (`crm_page.leads`, `crm_page.stages`), one lead (`crm_page.lead`, `crm_page.messages`), move a stage (`crm_page.stage`), a note (`crm_page.note`) and a new lead (`crm_page.create`), by id and plain `str`, `int` and `bool` parameters. |
| `credit` | Debtor follow-up on Odoo 16 and 18 (`packs/credit/README.md`): `credit.aged`, `credit.followup` and `credit.items` read the open receivable items (age buckets, customers with overdue items, one customer's items); `credit.remind`, `credit.statement` and `credit.note` send a reminder or a statement through Odoo and log a note or promise. The pack lists and sends; the caller decides who is chased. |

A pack stays here when it is meant for more than one app. A pack that encodes one customer's rules stays with that app's own tree and is loaded the same way; moving a pack between the two is copying a directory.
