# OOM — Odoo Object Mapper: assessment and recommendation

2026-09-03. Source read in full from `inbox/`; originals now under
`inbox/archive/2026-09-03-source/`. This is analysis only — no code has
been written.

## What the inherited source is

Four trees arrived in the inbox. They are one library plus three
copies of one internal tool:

| Tree | What it is | Last change |
|------|-----------|-------------|
| `OpenERP-OOM` | The actual mapper library (`OpenERP::OOM`, v0.49), OpusVL, CPAN-style dist | 2022-04-28 (Odoo 14 fixes) |
| `Cygnus-OpenERP-OOM` | Internal OpusVL CLI tool: class generator + app commands for the "Cygnus" application | 2012-08-14 |
| `Aquarius-OpenERP-OOM` | The same tool evolved for the "Aquarius" vehicle-management application; superset of Cygnus | 2017-04-12 |
| `OOM` (bare module tree) | `OpusVL::VMS::OpenERP::OOM` — Aquarius HEAD mechanically renamed to a VMS namespace | undated snapshot |

### Dedupe findings

- The bare `OOM/` tree was compared file-by-file against all three git
  histories (git blob hashes, then namespace-normalised diffs). Every
  difference in every file is the string rename
  `Aquarius::OpenERP` → `OpusVL::VMS::OpenERP` (plus an added
  `$VERSION = '2.023'` line). It carries no independent code and has
  been **deleted** as a duplicate; recoverable at any time by `sed`
  over the Aquarius tree.
- Cygnus vs Aquarius share the same core seven modules
  (ClassGenerator, ClassMap, Class/Model, Object/Model, Command);
  Aquarius adds app-specific commands (vehicle POs, VMA PDF, blob
  migration). Both retained in the archive: Aquarius is the mature
  line, Cygnus the only record of the 2011–2012 origin.

### Licensing

`OpenERP-OOM` is "same terms as Perl itself" — concepts and code
freely reusable. Cygnus/Aquarius READMEs cite an OpusVL "IP Assignment
Schedule" — treat those two as *reference for intent only*; do not
copy code from them into a new implementation.

## What the design is (specification-by-example)

`OpenERP::OOM` maps Odoo (then OpenERP) models to Perl classes the way
DBIx::Class maps tables, over XML-RPC:

- **Schema** (`OpenERP::OOM::Schema`) wraps `OpenERP::XMLRPC::Client`
  (a separate OpusVL dist, not present on this host), holds connection
  config, a language context, and a class cache.
  `$schema->class('Partner')` loads a hand-written (or generated) pair:
  a *Class* (set-level: `search`, `find`, `retrieve`, `create`,
  `retrieve_list`, `default_values`, `execute`) and an *Object*
  (row-level: `update`, `delete`, `copy`, `refresh`, relationship
  accessors, `execute`, `execute_workflow`, `get_report`).
- **Objects are declared statically** with Moose sugar:
  `openerp_model 'res.partner';` + one `has` per field +
  `relationship` declarations (`many2one`/`one2many`/`many2many`,
  each naming the Odoo key field and the target Perl class). A
  metaclass trait records relations; accessors traverse them lazily
  with a per-object cache for many2one.
- **Cross-system links**: `has_link` joins an Odoo record to rows in a
  DBIx::Class schema (external app data augmenting Odoo), including
  searching across the link. This was load-bearing for OpusVL's
  Catalyst apps.
- **Codegen closes the schema gap**: Cygnus/Aquarius call
  `model_fields` (Odoo `fields_get`) against a live server and write
  the boilerplate object classes, converting Odoo types to Moose type
  constraints, emitting POD from field help text, and commenting out
  relationships whose target class doesn't exist yet.
- Detail worth keeping, wherever it lives: DateTime inflation
  (UTC, two strptime patterns), the many2one `[id, name]` → id
  coercion, the one2many/many2many write-command translation
  (`[0,0,{...}]`, `[6,0,[ids]]`), context/lang passed on reads *and*
  writes (0.44 fixed translation bugs), retry on
  "current transaction is aborted", and `search_limited_fields` to
  avoid dragging binary fields down in list queries.

## Why not revive it as-is

- **Static declarations defeat the stated goal.** Every field must be
  declared (or generated) before it is usable; the generator output
  rots as the database evolves, and the three renamed copies of the
  generator tool are the fossil record of what that costs per
  application.
- **API drift.** `execute_workflow` (workflows were removed in Odoo
  11), the old report API, and OpenERP-era login are baked in. The
  transport dist `OpenERP::XMLRPC::Client` is abandonware and not
  packaged for Debian.
- **Heavy, ageing dependency set**: Moose + metaclass traits,
  `Switch::Plain`, `MooseX::NotRequired`, `RPC::XML` type objects
  smeared through business code (`RPC::XML::boolean` as the null
  idiom leaks into every caller).

## Recommendation: a new, introspection-first mapper

Build small and dynamic. The server already knows the schema —
`fields_get` returns every field with type, relation target, selection
values, required flag and help text — so the mapper should ask it at
runtime instead of shipping generated classes. That is what delivers
"as little pre-knowledge of the schema as possible".

### Shape (four small modules; plain packages + signatures per rules/perl.md — no Moose/Moo)

- `Odoo::Client` — auth (password and API-key), `execute_kw`, retry
  ladder, default context (lang/tz), timeout. Everything above it
  speaks only `call($model, $method, \@args, \%kwargs)`.
- `Odoo::Model` — lazy handle from `$odoo->model('sale.order')`; no
  pre-declared class needed. Caches `fields_get` per model (invalidate
  on demand or by `ir.model` write_date). Set-level API: `search`,
  `search_read` (paged, lazy iterator), `browse`, `create`, `count`,
  `read_group`. Discovery helpers for humans and for apps written
  against unknown schemas: `fields`, `describe($field)`, `selections`,
  `relations`, plus model discovery via `ir.model`.
- `Odoo::Record` / `Odoo::RecordSet` — accessors built from the cached
  field metadata (generated once per model per process, not
  AUTOLOAD-per-call); many2one returns a lazy `Odoo::Record`, x2many a
  lazy `Odoo::RecordSet`; DateTime inflation; dirty-tracking so
  `save` writes only changed fields; the x2many command grammar
  hidden behind `add`/`remove`/`set`/`create` helpers (the single most
  error-prone part of raw RPC — keep it in exactly one place).
- Optional **behaviour overlay**: if `MyApp::Odoo::SaleOrder` exists
  under a configured namespace, mix it into the handle/record for that
  model. Business methods live in hand-written code; field plumbing
  never does. This keeps the one good ergonomic idea from OOM's
  Class/Object split without the codegen.

Out of scope for v1 (extensions later if needed): the DBIC link
system, report rendering, workflows (gone from Odoo anyway).

### Transport: JSON-RPC first, pluggable

Both `/xmlrpc/2/` and `/jsonrpc` expose the identical
`execute_kw` surface, so the mapper is transport-agnostic by
construction; the choice is a deployment detail behind a role.
Recommend **JSON-RPC as the default backend**:

- Zero new dependencies — `HTTP::Tiny` + `JSON::PP` are core;
  XML-RPC needs `librpc-xml-perl`, which is not installed (and would
  need an install request under the no-sudo rule).
- Native `null`/`true`/`false` — removes the `RPC::XML::boolean`
  idiom entirely; "false means empty" remains an Odoo semantic to
  handle, but as data, not as objects.
- Forward path: Odoo's new external JSON API (`/json/2/…`, Odoo 19+)
  is where upstream is heading; a JSON-first transport role gets a
  third backend cheaply when the fleet moves past 16.

Ship the XML-RPC backend as the alternative, matching the same role.
Operational note from the stock-corrections work: on some proxied hosts,
`/jsonrpc` was gated by the proxy while `/xmlrpc/2/` passed — the
reverse of the dependency argument. That is precisely why this is a
per-deployment switch, chosen in config, and never visible to app
code.

### Proven reference implementation

`dispatch-reconciliation/lib/odoo_api.py` (Python, this workspace) is a
working miniature of the client layer against the same hosting: XML-RPC
execute_kw, API-key auth as a dedicated Odoo user, retry ladder, single
domain-argument gotcha. Use it as the behavioural test oracle for
`Odoo::Client`.

### Suggested first milestone

`Odoo::Client` + `Odoo::Model` read path (search/browse/fields), tested
against the reference clone db with the existing `integration-user`
credentials; write path and RecordSet mutation grammar second;
behaviour overlay third.
