# Odoo::Ops — operating guide

Named, previewable, journalled operations over Odoo, run from
`bin/oom-ops`. The mapper (`Odoo::Client` and friends, `docs/USAGE.md`)
is how the tools talk to Odoo; this layer is how a person changes live
business data safely: **every write is planned, reviewed, applied once,
journalled, read back, and — where Odoo allows — revertible.**

## The cycle

```
oom-ops run <op> --conf C [--set k=v ...]   read op  -> report.json
                                            write op -> plan.json (nothing written)
oom-ops apply --conf C --plan P             writes; journal.jsonl + result.json
oom-ops revert --conf C --journal J         plans the undo (apply it like any plan)
```

- A plan says `applied: 0`, a result `applied: 1`. Never report a write
  from a plan, and verify a result against Odoo itself.
- `apply` refuses: a config without `allow_writes = 1`; a plan made
  against another instance; a plan edited after planning (fingerprint);
  a second apply from the same run folder; a plan whose before-images no
  longer match live data (stale — re-plan).
- The first failed change stops the run; the rest are `not_attempted`
  (`--continue-on-error` to override).
- Every plan puts each input row in exactly one bucket; bucket counts
  sum to the input. Held rows (`hold`) wait for a person.
- A result counts `verified` (done changes read back and matching)
  and `not_verified` (done changes nothing read back: an unlink, a
  call without a `verify`); the two can never be confused. A `call`
  change declares `verify => { model, fields => { field => expected
  } }` and is read back by the ids its method returned (ints, or
  Odoo's `model(1,2,)` string); `crm.activity` does.
- Reads meant for display return `rows` beside `fields`, the
  descriptors of those rows keyed by logical field with a portable
  type (`Operation->fields_for`; `crm.export --set inline=1`).
- `revert` undoes creates (unlink) and writes (write back the
  before-image); deletes and sends are held as irreversible. Unlinking
  a lead needs Sales Manager rights in Odoo.

## Configuration

`key = value` file (`perldoc Odoo::Ops::Config`); unknown keys are
refused, so a typo cannot silently change behaviour. The API key lives
in its own file, mode 600, referenced by `api_key_file`. `runs_dir`
is where each run gets its folder (`<UTC stamp>-<op>/`), holding the
plan, journal, result and `audit.jsonl` — one line per RPC call,
never payload, never key.

## Credentials

`credential = file` (default) names an API key file, mode 600. A
consumer acting as a signed-in person builds the config in memory
with `credential => 'session', session => $sid` (see USAGE.md, the
session transport); the context then runs every operation as that
person through the same Guard, scopes, plan, journal and audit.

## Operations

| Op | Kind | What |
|---|---|---|
| `core.check` | read | version, identity; `--set pack=crm` validates the profile |
| `crm.inspect` | read | profile check, modules, lead counts by stage/tag/source/team/type — aggregates only |
| `crm.export` | read | leads as JSON lines under logical names (take one before writing) |
| `crm.import` | write | a mapped source → create / update (fill-only) / hold, by exact email/phone match |
| `crm.tag` | write | add/remove tags on selected leads |
| `crm.assign` | write | set stage / team / salesperson on selected leads |
| `comms.render` | read | a message per selected lead to files + `preview.html` |
| `comms.send` | write | send the rendered files through Odoo's composer (`test=1` first) |

`oom-ops describe <op>` prints params and the exact models/methods the
op may touch; the guard refuses anything else before it leaves.

Selecting leads (`crm.tag`, `crm.assign`, `comms.render`): `tag=NAME`,
`domain=JSON`, `run=path/journal.jsonl` (the leads a run created or
wrote), `ids=1,2,3` — at least one, combined with AND.

## Configuration as code (`core.configure`)

One desired-state file (`docs/examples/configure.yaml`), one plan that
is the difference from the live instance, one apply:

    oom-ops run   core.configure --conf site.conf --set file=configure.yaml
    oom-ops apply --conf site.conf --plan runs/<stamp>-core.configure/plan.json

Sections: `modules.install`, `params`, `settings` (the Settings page's
switches, compared through `default_get` and applied as one executed
`res.config.settings` record), `company` (plain fields, `country` and
`currency` by code, `chart: generic` to load a chart where there is
none - a module on 16, a template on 17+), `users` (login, name,
groups by xml id, `active: false` to deactivate; created without a
password - set one with the instance tool), `languages`. A second run
plans nothing. Parameters and company and user writes carry
before-images and revert; module, settings, chart and language
installs are held as irreversible. The serving container of a
consumer still needs its restart after a module install (the cluster's
module-install does that).

## Loading records (`core.import`)

Records already in a model's own field names, keyed, planned as the
difference, applied once. The mapping from wherever the data came
from is the caller's - middleware, a `Source` mapping, a spreadsheet;
this operation owns everything after it: types, relations by name,
matching, before-images, read-back, journal, revert.

    oom-ops run   core.import --conf site.conf --set model=res.partner \
        --set key=ref --set rows=partners.csv \
        --set 'lookup={"country_id":"code"}' \
        --set create_missing=res.partner.category
    oom-ops apply --conf site.conf --plan runs/<stamp>-core.import/plan.json

Three ways in, one per run: `records` (in-process, for a program),
`rows` (a `.jsonl`, `.json` list or `.csv` with field names as its
header), `mapping` (a `Source` mapping whose `target` is the model;
its `match.keys` may name the key). A record is `{ key, values,
held?, error? }` - the shape `Source` rows have - or a flat
`{ field => value }`; a caller that has judged a row bad passes it
`held` with a reason and the plan carries the hold.

The middleware case, in Perl:

    my $plan = Odoo::Ops::Core::Import->new(
        ctx    => $ctx,            # Odoo::Ops::Context from the site config
        params => {
            model   => 'res.partner',
            key     => ['ref'],
            records => \@rows,     # { key, values } or { field => value }
            lookup  => { country_id => 'code' },
            create_missing => ['res.partner.category'],
            on_match => 'overwrite',
        },
    )->run;                        # plans; nothing written
    my $result = Odoo::Ops::Runner->apply( $ctx, $plan, dir => $run_dir );

Values are in the field's terms: relations by name (or by the field
`lookup` names; `id` to pass ids), many2many as a list or a `;`/`,`
string, booleans as true/false/yes/no/1/0, selections by value or
label, dates `YYYY-MM-DD`, html from plain text. An empty value is
never written and never clears. Buckets: `create`, `update`,
`unchanged`, `no-key`, `ambiguous`, `duplicate-in-source`,
`matches-archived` (`archived=update` to update), `unresolved`
(a related name that does not exist and is not in `create_missing`),
`invalid` (a value that does not fit its type, named), `held-*`.
Unknown, one2many and read-only computed fields refuse the plan by
name before anything is read. A re-run after apply is all
`unchanged`: that is the test that the load is keyed. Writes carry
`tracking_disable` and the mail-silencing context (`quiet`), so a
load leaves no chatter.

Variants: `product.template` keyed by `default_code` creates the
templates and their variants; a second import on `product.product`
with the same key writes what lives on the variant (barcode). Live on
16 and 19 (t/96).

## Stock (`stock.inspect`, `stock.net`)

The stock pack repairs a stock record from what the quants say,
under the same cycle. `stock.inspect` (read only) validates the stock
profile (16; 17+; 19 with `stock.package`), reports the modules, the
picking types with their reservation method and the valuation
method, then classifies: negatives matched to their counterparts
(`same-place`, `same-package`, `unknown`, `output`, `none`), packages
in two places (`mirror`, `partial`, `neg-only`, `other`), stock
stranded in output locations, open reservations and how many a
person made later. Aggregates only; `list=1` names every row. The
"location unknown" bin and the output prefix are parameters.

`stock.net` plans one internal transfer per negative whose
counterpart is certain - `same-place` and `mirror` by default,
`unknown` and `same-package` on request - and holds the rest by name:
`uncovered`, `partial`, `reserved-counterpart`, `split-package` (a
partial take that would put a package in two places, which Odoo
refuses). Each transfer predicts the two quants it changes; apply
creates the picking, stages the line with its done quantity (never
the wizard's guess), validates, refuses any wizard, posts a note and
reads the quants back. `reverse=<journal>` plans the opposite
transfers - where Odoo allows them: undoing a mirror netting
recreates a package in two places, which 16 refuses. Live on 16 and
19 (t/94, which seeds its own anomalies).

## Stock dispatch (`stock.dispatch`, `stock.link-stranded`)

`stock.dispatch` records dispatches that left without being recorded.
It takes rows already in its own shape - `rows=<file.jsonl>` or
`records=` (a list) - one per sale order: `{ key, values: { order,
date, lines: [ { product, qty, lots: { lot: qty } } ], note, allow } }`
(`product` is `default_code`; the lots' sum is what the paper says
left; `date` is the paper's dispatch date; `allow` names the holds the
owner ruled through: `expired`, `stage-out`, `reserved`; a row with
`held` is held `held-<kind>`). It reads no portal; that is a Source's
business.

Per order the plan finds the sale order, its pick and delivery, the
move of each paper line, and chooses the quants each lot quantity is
drawn from: one pool per lot drawn down across the lines; tiers in
order - stock the move already reserves, free stock, stock another
move reserved; within a tier loose before packages, largest first;
output never counts for a pick (SE4); a partial take from a package
arrives loose (SA8, SE2). One `custom` change of kind `dispatch`
carries the staged lines, the expected `qty_delivered` and the
reservations it releases. Holds, by name: `no-order`, `invoiced` (SA4),
`multi-out`, `no-delivery`, `already-done`, `stage-out`,
`quantity-differs`, `no-move`, `reserved`, `shortfall`, `expired`,
`paper-date`, `staff-edit`, `blocker` (the acting user has no email
address, SA1) and `held-*`. The first problem of a row names its
bucket; the reason names all of them. A lot whose expiration equals its
creation was never given one (SC4) and is not held, but the plan answers
Odoo's expiry wizard for it, which Odoo still opens once the instant
has passed.

Apply stages the pick, validates it, stages the same lots on the
delivery and validates that (the wizards: the remainder closed with no
backorder, the expiry wizard only when the plan allowed it, the
immediate-transfer wizard always a refusal, a wizard's list of ids
unwrapped), backdates both transfers, their moves and lines to the
paper date, posts an internal note on each (what the paper said, what
the system held, what changed, the note from the row) and reads back
both pickings and each sale line's `qty_delivered`. The first failure
stops it and says what was done; nothing is rolled back. A dispatch is
irreversible: a validated picking is undone by a return, a separate
write. From Odoo 18 the delivery of a two-step warehouse does not
exist until the pick is validated (a push rule makes it); an order with
one open pick and no delivery plans through the pick and apply finds the
delivery it made.

`stock.link-stranded` repairs what staff leave behind when they add a
line to a pick that is already done (SA3): a done move into output with
no sale line and no onward move, the goods stuck there and the order
"nothing to invoice". `orders=S02591,S02577` (or `rows=`) plans one
`link` per stranded move: the lots of its lines put on the order's done
delivery, the new move tied to the sale line and to the stranded move,
backdated to the delivery's done date (or `date=`), a note on the
delivery, `qty_delivered` read back. Holds: `no-order`, `no-stranded`,
`invoiced`, `no-sale-line`, `delivery-not-done` (validate it normally),
`not-free` (the stock left output), `over-delivery` (`allow_over=1`
permits) and `already-linked`. Irreversible. Live on 16, 18 and 19
(t/93).

## Behaviours

`behaviours/<model>/<series>.yaml` records what a model does when
touched - the lessons each operation used to carry alone: effects per
trigger with the precondition they need, the context that suppresses
them and their evidence; routes; probes; invariants (`perldoc
Odoo::Ops::Behaviour`). Every plan is annotated: each change carries
its model's effects for that action and those fields, marked
`suppressed` when the context carries the key, and the plan notes
how many stand. `core.check --set pack=<pack>` lists the behaviours
known for the pack's models and reports their probes as instance
facts (`acting_user_email`, `module:<name>`). Shipped: `crm.lead`,
`mail.activity`, `stock.move.line` (16), `stock.picking` (16, 19).

## Batch apply

`oom-ops apply --batch N` sends runs of up to N consecutive creates
on one model as one create call, with the `unique_by` re-check as one
search and the read-back as one read; every change keeps its own
journal line in plan order. A batch that fails as a whole is retried
one change at a time, so the failing row is named. Writes, calls and
custom changes are never batched.

## Activities (`crm.activity`)

One JSON line per lead with an `action`: `schedule` (default: summary,
one-line note, due, user, type, and an optional `brief` that goes into
the lead's Internal Notes in the same plan), `edit` (`set` of summary,
note, due, user; before-image kept), `done` (`feedback`; Odoo's own
action_feedback, the activity goes and the feedback stays in the
chatter), `cancel` (unlink). Name the activity by `activity` id or by
`summary`; none or several match → held. Odoo allows the creator or
the assignee to edit or cancel.

## Sources and mappings (`crm.import`)

A mapping file per source says where rows are (`json-dir`, `jsonl`,
`csv`), how they are keyed, which source flags hold a row, and how each
logical lead field is built (`from`, `const`, `template`; transforms
`trim lower upper collapse split:SEP digits blank_undef`; `map`, `add`;
per-field `on_match: fill|add|append|overwrite|ignore`). See
`perldoc Odoo::Ops::Source` and `perldoc Odoo::Ops::CRM::Import` for
the buckets. Matching is exact on normalised keys only; archived
matches, ambiguous matches, in-source duplicates, unknown stages and
rows with no key are held. Missing tags/sources are created as support
changes; a re-plan after apply is all `unchanged`.

## Messages (`comms.*`)

Template: YAML with `campaign`, `subject`, `body` (Template Toolkit;
variables `lead.*` in logical names, `sender.name/email`). Render,
read `preview.html`, edit any single message file if needed, then:

```
oom-ops run comms.send --conf C --set messages=runs/<render>/messages.jsonl --set test=1
oom-ops apply ...        # arrives in YOUR inbox
oom-ops run comms.send --conf C --set messages=runs/<render>/messages.jsonl
oom-ops apply ...
```

Leads without email, blacklisted, or already holding an email with the
same subject are set aside; a campaign cannot be sent twice. Sending
uses Odoo's own mail composer on each lead (series 16 implemented;
others refuse until probed), so Odoo addresses, blacklists, queues and
keeps a copy in the lead's history. One-to-one follow-up only — bulk
marketing belongs in Odoo mass mailing with its unsubscribe handling.

## Series

Operations speak logical names; `profiles/<pack>/<series>.yaml` maps
them per Odoo series and is validated against the live `fields_get`.
A new series: add a profile, run `core.check --set pack=crm`, fix what
it names, and add probes to `docs/TEST-PLAN.md`. Behaviour that
differs beyond field names (sending) is dispatched per series and
refuses on a series nobody has probed.

## Adding a function pack

A namespace of `Odoo::Ops::Operation` subclasses (registered by
`Odoo::Ops::Registry`; add it to `ODOO_OPS_NAMESPACES` if outside the
defaults), a profile under `profiles/<pack>/`, tests against
`t/lib/Odoo/Test/FakeOdoo.pm`. Declare `read_scope`/`write_scope`
honestly — the guard enforces them.
