# Object-mapper specification (for SM747)

Status: **DRAFT, growing with use** (started 2026-09-28). SM747 — the
lazysite Odoo extension filing — holds open a seam for "the
object-mapper specification ... to be merged into this spec". This is
that document, written from what has been built and exercised against
Odoo, not in advance of it. Not filed; the owner decides when.

Every claim below says what it rests on: **tested** (offline suite,
fake Odoo), **source** (read from the Odoo 16.0 source), **live**
(verified against a named instance and series), or **design**
(decided, not yet exercised).

## 1. Layers

| Layer | Modules | Responsibility |
|---|---|---|
| Mapper | `Odoo::Client`, `Model`, `Record(Set)`, `Commands`, `Transport::*`, `Error` | RPC, introspection, read/write, x2many grammar, fault classes |
| Operations | `Odoo::Ops::*` | named operations, scope guard, profiles, plan/apply/journal/revert, audit |
| Function packs | `Odoo::Ops::CRM::*`, `Odoo::Ops::Comms::*` | the business operations |

The extension would consume the mapper and the operations layer as the
`libodoo-oom-perl` package (OB7), never a copy.

## 2. Transport discipline (OB6) — tested

- No redirect is followed; a 3xx dies as kind `refused` (code
  `redirect`) naming the target. (HTTP::Tiny follows a 303 even on
  POST by default; switched off.)
- `max_response_bytes` caps an answer; over it dies `refused`
  (`oversize`), not retried.
- TLS verification on. Only kind `transport` is retried.

## 3. Fault kinds (OB5) — tested (wire shapes from source)

`Odoo::Error->fault_category`: `access` (AccessError), `credential`
(AccessDenied), `session` (SessionExpiredException), `validation`
(ValidationError, UserError), `missing` (MissingError), `other`.
JSON-RPC carries the class in `error.data.name`; XML-RPC only in the
traceback, from which it is recovered. Plus kinds `transport`,
`refused`, `config`, `usage`.

## 4. Named operations and scope (OB2, OM2) — tested

An operation declares `op_name`, `params` (typed, validated, unknown
names refused), `read_scope` and `write_scope` as `{model => [methods]}`.
`Odoo::Ops::Guard` wraps the transport and refuses any `execute_kw`
outside the running operation's scope **before it leaves**; base scope
is `common.*`, `fields_get` on any model, `res.users.read`. This is
SM747's scoped mode: a named query is an operation with a declared
scope and bound params. General mode (OB3) is the absence of the guard,
and applies only with the user's own credential.

## 5. Plan / apply (the UI's preview-then-confirm) — tested

Write operations only plan. A plan is JSON: changes (create, write,
unlink, call, custom, skip, hold) each in a named bucket with the
before-image it saw; buckets sum to the input; sealed by fingerprint;
bound to an instance; `applied: 0`. Apply refuses read-only configs,
other instances, edited plans, re-applies and stale before-images;
reads every write back; journals each change as it happens;
`applied: 1`. Revert is itself a plan. A lazysite app would present the
plan's buckets as the preview and call apply on confirm.

## 6. Audit (OB8) — tested

One record per RPC call, fixed fields only: `ts actor login service
model method op outcome fault_category ms`. The sink refuses any other
key, so payload or credential cannot be added by accident.

## 7. Credential strategies (OA1) — session shipped (0.03), live on 19

`Odoo::Ops::Credential->resolve($config)` returns what the client
needs. `file` (API key file, mode 600 enforced) ships. `session`
ships in 0.03: the config carries a run-time session value (never a
file entry: `Config->load` refuses it), and the context speaks
`Odoo::Transport::Session` as that user. `cookie` stays a reserved
name that refuses: a consumer replaying a per-user credential from a
cookie turns it into a session first.

The session transport: one round trip to `/web/session/authenticate`
(db, login, password) returns the identity and a session id the
caller carries; every later call goes through
`/web/dataset/call_kw/<model>/<method>` with the session cookie,
presented as `call('object','execute_kw', ...)` so the Guard and
everything above it are transport-blind; `/web/session/destroy` on
sign-out; `/web/webclient/version_info` for `common.version`;
`/web/session/get_session_info` once for a resumed session. Expired
or destroyed: category `session` (and the transport forgets the id);
refused login: category `credential`; neither retried. Two-factor
users cannot complete a password session login (Odoo refuses). Groups
are not in the identity: read `res.users` (in the Guard's base scope),
minding the field name per series (`groups_id` to 16, `group_ids` on
19).

## 8. Field descriptors — tested (shape and portable type), live on 19

`Profile->descriptor($model, $field)` returns the server's metadata
under the logical name: `type string help required readonly store
relation relation_field selection`, plus `name` (physical), plus a
**portable reading of the type** for consumers that hold no Odoo
knowledge (0.02, `Odoo::Portable`): `portable_type` is one of `text
integer decimal boolean date datetime enum`; an enum carries `values`
(selection keys) and `labels`; a decimal carries `places` (and
`digits`) when the server states them. Odoo types with no single
reading carry no `portable_type`: many2one, html, binary, the x2many
types, reference, json, properties. A profile overrides per field with
the map form `logical: { name: physical, portable_type: text }` (a
many2one shown as its label); an unknown portable type is refused at
load. A consumer that meets a field without `portable_type` refuses to
render it by name - the mapping never lives on the consumer's side.

**Display reads** return `rows` (a list of hashes keyed by logical
field) beside `fields` (those descriptors keyed the same way), built
with `Operation->fields_for($logical_model, @fields)`. `crm.export`
does so with `inline=1`; its report keys are `count`, `file`,
`fields`, `rows`.

## 9. Series — tested (mechanism), live pending

Logical→physical profiles per pack and series, validated against live
`fields_get`; nearest-lower fallback with a warning. Behaviour beyond
names (e.g. sending mail) dispatches per series and refuses on an
unprobed one.

| Behaviour | 16 | 17 | 18 | 19 | 20 |
|---|---|---|---|---|---|
| crm profile | live 2026-09-28 (16.0-20250909): 42/42 fields, restricted CRM user | — | — | not installed on the test instance | — |
| `/jsonrpc` + `execute_kw`, API-key auth | live (reference clone; local cluster 16.0 2026-10-13) | — | — | live 2026-10-13 (19.0, odoo-cluster) | — |
| `copy` answers a list of ids (multi-record since 18) | single id | — | — | live 2026-10-13: `Model->copy` returns one id for one id on every series | — |
| html field written as plain text reads back wrapped in `<p>` | verbatim | — | — | live 2026-10-13 | — |
| `res.partner.date` | present | — | — | absent, live 2026-10-13 | — |
| read/write/unlink/x2m commands/verify_credentials (t/98, t/99) | live (reference clone; local cluster 16.0 2026-10-13) | — | — | live 2026-10-13 | — |
| session transport: authenticate, call_kw, identity, destroy, expiry (t/97) | live 2026-10-13: 17/17 | — | — | live 2026-10-13: 17/17 | — |
| sale: basket as draft order, lines by x2m commands, action_confirm, invoice via `sale.advance.payment.inv` + `create_invoices`, `action_post`, payment via `account.payment.register` + `action_create_payments` (t/95) | live 2026-10-13: paid | — | — | live 2026-10-13: paid | — |
| chart of accounts on a fresh db | `l10n_generic_coa` is a module: `ir.module.module.button_immediate_install` over RPC loads the chart for a company without one; `res.company.chart_template_id` says so (live 2026-10-13) | — | — | `account.chart.template.try_loading('generic_coa', company=)`; `res.company.chart_template` (live 2026-10-13) | — |
| crm.lead create + ir.attachment (image) + message_post note (t/95) | live 2026-10-13 | — | — | live 2026-10-13 | — |
| hr.expense submit | report: `hr.expense.sheet` create + `action_submit_sheet`, state `submit` (live 2026-10-13) | — | — | no sheet: `hr.expense.action_submit`, result in `approval_state` (auto-approved when the submitter is the approver), live 2026-10-13 | — |
| portal user writes their own res.partner over RPC | REFUSED (access) live 2026-10-13, same pattern | — | — | REFUSED (access) live 2026-10-13: the app verifies the session identity (`partner_id`) and applies through its service connection, as Odoo's portal controller does | — |
| portal user reads crm.lead | refused (access), live | — | — | refused (access), live | — |
| API key at `common.authenticate` (RPC) | live 2026-10-13: ACCEPTED (key minted as the user; an earlier probe minted as the superuser was refused and misreported) | — | — | live 2026-10-13: ACCEPTED (same correction) | — |
| API key accepted at `/web/session/authenticate` | live 2026-10-13: REFUSED (credential) - a web session needs the password; "key once, then session" does not exist | — | — | live 2026-10-13: REFUSED (credential) | — |
| module enable over RPC (`button_immediate_install`), `ir.config_parameter.set_param`, `res.config.settings` create + `execute` | live 2026-10-13 (l10n_generic_coa) | — | — | live 2026-10-13 (survey; group_multi_currency; a parameter) | — |
| core.import: keyed create/update of res.partner (country by code, tag created when missing), product.template by default_code, product.product barcode by default_code; re-run all unchanged (t/96) | live 2026-10-13: 31/31 | — | — | live 2026-10-13: 31/31 | — |
| stock profile: quant, location, package, lot, picking, picking type, move, move line, sale line, order, wizards | live 2026-10-13: 12 models, 88 fields; move line `reserved_uom_qty`/`qty_done`, `stock.immediate.transfer` | profile 17.yaml: one `quantity` + `picked`, no immediate wizard (pending live) | — | live 2026-10-13: 11 models, 85 fields; `stock.quant.package` renamed `stock.package`; `stock.move.name` absent | — |
| a transfer that leaves a package in two locations | REFUSED at validation (SA8), live 2026-10-13 (the mirror netting's reversal) | — | — | ACCEPTED, live 2026-10-13 (same reversal) | — |
| `stock.quant.create` with `quantity` (no inventory mode) and `write` of `package_id`/`quantity` by an administrator | ACCEPTED, live 2026-10-13 (how the test seeds anomalies; SB3 on the live site) | — | — | ACCEPTED, live 2026-10-13 | — |
| internal picking type of a one-step warehouse | archived (`active` false); a picking of it validates, live 2026-10-13 | — | — | same | — |
| `product.category.property_valuation` values | `manual_periodic`, live 2026-10-13 | — | — | `periodic`, live 2026-10-13 | — |
| context `lang` naming a language that is not installed | ACCEPTED silently (served in the user's language), live 2026-10-13 (`fr_FR`, `xx_XX`) | not probed (the instance shares the host's one spare alias with 18) | REFUSED on every call: "Invalid language code", live 2026-10-13 - the live harness now sends a lang only when the config names one | REFUSED on every call, live 2026-10-13 (`en_GB` installed there is accepted) | — |
| root product category name | `All` (live 2026-10-13) | — | — | `Goods` (live 2026-10-13) - resolve categories by name only with that in mind | — |
| serving slot after an external module install | needs a restart to see new models (live 2026-10-13); the cluster's module-install does it | — | — | same | — |
| `auth_ldap` server model | `res.company.ldap`, not `ldap.server`: `company`, `ldap_server`, `ldap_server_port`, `ldap_base`, `ldap_filter`, `ldap_binddn`, `ldap_password`, `ldap_tls`, `create_user`, `user` (the template), `sequence`; no name field. Live 2026-10-13 (t/24, 39/39); the admin reads `ldap_password` back over RPC | not probed (the instance shares the host's one spare alias with 18) | same fields, live 2026-10-13 (t/24, 39/39, after `module-install demo18.localhost auth_ldap`) | same fields, live 2026-10-13 (t/24, 39/39) | — |
| `ir.module.module.update_list` over RPC as the administrator | ACCEPTED, live 2026-10-13 (t/24: a missing addon name triggers it, then is held `unknown-module`) | not probed | ACCEPTED, live 2026-10-13 | ACCEPTED, live 2026-10-13 | — |
| `ir.config_parameter.unlink` over RPC as the administrator | ACCEPTED, live 2026-10-13 (t/24) | not probed | ACCEPTED, live 2026-10-13 | ACCEPTED, live 2026-10-13 | — |
| `fields_get` of `res.partner` for the mapping skeleton | live 2026-10-13 (t/24): relations, selections and magic columns as the skeleton expects | not probed | live 2026-10-13 | live 2026-10-13 | — |
| read_group row count key `<field>_count` | live (crm.inspect) | — | — | — | — |
| API key minted over the web session (make_key → identitycheck → run_check), then password spent | live 2026-09-28 | — | — | — | — |
| send via composer (mass_mail on one lead) | source | — | — | — | — |

## 10. Onchange and x2many (SM747 seam)

Writes never invoke onchange (mapper decision, `docs/USAGE.md`): the
tools set only stored fields they name, and a created lead is what the
API creates, not what a form would. x2many values go through
`Odoo::Commands`; operations add tags by `(4, id)` and never replace a
set unless told to (`on_match: overwrite`).

## Open

- Live verification on the v16 CRM account (pending).
- Session transport for OA2.
- Descriptor comparison with the data extension.
