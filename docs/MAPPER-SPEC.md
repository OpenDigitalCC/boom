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
(ValidationError, UserError), `missing` (MissingError), `other`, and
`second_factor`: the credentials were accepted and no session was opened
(two-factor is on for the user). That last one has no Odoo exception
class: `Odoo::Transport::Session->authenticate` raises it with the
class `oom.NoSession` when the web login answers with no session cookie
and no uid, and `Odoo::Error->is_no_session` is true for exactly it
(live 2026-10-13 on 16, 18 and 19: the two-factor account is
`second_factor`, a wrong password for the same account `credential`).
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
users cannot complete a password session login (Odoo opens no session):
category `second_factor`, `Odoo::Error->is_no_session`. Groups are not
in the identity: `Odoo::Client->session_groups` (and the read operation
`core.whoami`) read `res.users` (in the Guard's base scope) with the
field chosen from `fields_get` (`groups_id` to 18, `group_ids` on 19)
and the names from `res.groups` (`full_name`); a user who may not read
the names gets the empty list with `groups_readable` 0, not a fault.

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
| crm profile | live 2026-09-28 (16.0-20250909): 42/42 fields, restricted CRM user; live 2026-10-13 (local cluster): 43/43 | not probed | live 2026-10-13: the 16 profile validates 43/43 (loader warns it is the 16 file) | live 2026-10-13: the 16 profile misses `crm.lead.mobile` (removed); `profiles/crm/19.yaml` maps it to `~` and validates 42/42 | — |
| `crm.inspect` and `crm.export` (counts by type/stage/tag/source/team/salesperson; rows + descriptors with portable types, no faults) | live 2026-10-13: 9 leads, 31 fields | not probed | live 2026-10-13: 6 leads, 31 fields | live 2026-10-13: 12 leads, 30 fields (no `mobile`); same run over json2: inspect ok | — |
| crm profile | live 2026-09-28 (16.0-20250909): 42/42 fields, restricted CRM user; live 2026-10-13 on the local 16: 9 models, 50 fields with `res.partner` mapped (`core.check`) | 16 file validates live (TEST-RESULTS, series 17 and 18) | live 2026-10-13: `profiles/crm/18.yaml`, 9 models, 50 fields | live 2026-10-13: `profiles/crm/19.yaml`, 9 models, 49 fields; `crm.lead.mobile` is absent on 19 (the 16 file named it) | — |
| `/jsonrpc` + `execute_kw`, API-key auth | live (reference clone; local cluster 16.0 2026-10-13) | — | — | live 2026-10-13 (19.0, odoo-cluster) | — |
| `copy` answers a list of ids (multi-record since 18) | single id | — | — | live 2026-10-13: `Model->copy` returns one id for one id on every series | — |
| html field written as plain text reads back wrapped in `<p>` | verbatim | — | — | live 2026-10-13 | — |
| `res.partner.date` | present | — | — | absent, live 2026-10-13 | — |
| read/write/unlink/x2m commands/verify_credentials (t/98, t/99) | live (reference clone; local cluster 16.0 2026-10-13) | — | — | live 2026-10-13 | — |
| a pallet moved into `WH/Output` by a validated internal transfer reads fully reserved | not seen: the relocate-and-return test ran clean (t/94, 2026-10-13) | not probed | not probed | observed 2026-10-13 (t/94): `reserved_quantity` 8 of 8 after the transfer; cause not isolated | — |
| the opposite transfer of a transfer that left a package split is refused (a package in two places) | refusal reproduced offline only (t/33, the stock fixture); the live mirror undo was not run in this piece; the relocate undo applied live 2026-10-13 (t/94) | not probed | not probed | the relocate undo applied live 2026-10-13 (t/94); the mirror undo not run live | — |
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
| API key duration for a non-administrator (`core.user` api-key `duration`) | no expiry, live 2026-10-13 | not probed | not probed | default one day; `duration` accepted up to 90 ("You cannot exceed 90.0 days" above that), live 2026-10-13 | — |
| root product category name | `All` (live 2026-10-13) | — | — | `Goods` (live 2026-10-13) - resolve categories by name only with that in mind | — |
| serving slot after an external module install | needs a restart to see new models (live 2026-10-13); the cluster's module-install does it | — | — | same | — |
| `auth_ldap` server model | `res.company.ldap`, not `ldap.server`: `company`, `ldap_server`, `ldap_server_port`, `ldap_base`, `ldap_filter`, `ldap_binddn`, `ldap_password`, `ldap_tls`, `create_user`, `user` (the template), `sequence`; no name field. Live 2026-10-13 (t/24, 39/39); the admin reads `ldap_password` back over RPC | not probed (the instance shares the host's one spare alias with 18) | same fields, live 2026-10-13 (t/24, 39/39, after `module-install demo18.localhost auth_ldap`) | same fields, live 2026-10-13 (t/24, 39/39) | — |
| `ir.module.module.update_list` over RPC as the administrator | ACCEPTED, live 2026-10-13 (t/24: a missing addon name triggers it, then is held `unknown-module`) | not probed | ACCEPTED, live 2026-10-13 | ACCEPTED, live 2026-10-13 | — |
| `ir.config_parameter.unlink` over RPC as the administrator | ACCEPTED, live 2026-10-13 (t/24) | not probed | ACCEPTED, live 2026-10-13 | ACCEPTED, live 2026-10-13 | — |
| `fields_get` of `res.partner` for the mapping skeleton | live 2026-10-13 (t/24): relations, selections and magic columns as the skeleton expects | not probed | live 2026-10-13 | live 2026-10-13 | — |
| two-step delivery (`delivery_steps` = `pick_ship`): what confirming a sale order makes | a pick and a delivery, live 2026-10-13 (t/93) | not probed | the pick only; the delivery is made when the pick is validated, by the route's push rule `Output -> Customers`, live 2026-10-13 (t/93) | the pick only, as 18; `stock.rule` action `push` listed, live 2026-10-13 (t/93) | — |
| writing `delivery_steps` back to `ship_only` | not probed | not probed | REFUSED while the output location holds stock ("You can't disable locations WH/Output because they still contain products"), live 2026-10-13 | not probed | — |
| a pick's reserved move lines: who makes and writes them | created by user 1, written by the confirming user in the same second, live 2026-10-13 (t/93, first run) | not probed | not probed | not probed | — |
| domain term `product_id != 0` on `stock.move.line` | matches no record (0 rows where lines existed), live 2026-10-13; name the product | not probed | not probed | not probed | — |
| lot of a product with `use_expiration_date` and `expiration_time` 0 | `expiration_date` = `create_date`, live 2026-10-13 | not probed | same, live 2026-10-13 | same, live 2026-10-13 | — |
| `expiry.picking.confirmation` on validating a pick that draws such a lot | opened once the clock passed the creation time (SC4), live 2026-10-13 | not probed | not probed | asked for a lot with `expiration_date` 2030 and `removal_date` at creation, after the backorder wizard; none once all four lot dates were 2030, live 2026-10-13 | — |
| reservation of a lot whose lot dates are past, orders made seconds after the lots | not observed (reserved) | not probed | not probed | the second and third orders' picks stayed `confirmed`, nothing reserved; with the dates in 2030, `assigned` with the reservation, live 2026-10-13 (observed together, not isolated) | — |
| `process_cancel_backorder` on a pick or delivery validated below demand | closes it, no backorder picking left, live 2026-10-13 | not probed | same, live 2026-10-13 | same, live 2026-10-13 | — |
| adding a line (`picking_id`, `qty_done`/`quantity`, no `move_id`) to a done pick (SA3) | a done move with no `sale_line_id`, no `move_dest_ids`; `qty_delivered` unmoved, live 2026-10-13 | not probed | same, live 2026-10-13 | same, live 2026-10-13 | — |
| the same on the done delivery, then `write` of `sale_line_id` and `move_orig_ids` `(4, stranded)` | `qty_delivered` rises by the quantity (SC1); the stranded move gains its `move_dest_ids`, live 2026-10-13 | not probed | same, live 2026-10-13 | same, live 2026-10-13 | — |
| `date_done` on a validated picking, `date` on its moves and lines (SC6) | writable, live 2026-10-13 | not probed | same, live 2026-10-13 | same, live 2026-10-13 | — |
| `message_post` on `stock.picking` with `author_id`, `email_from`, `subtype_xmlid` `mail.mt_note` (SD1) | posts as a Note, live 2026-10-13 | not probed | same, live 2026-10-13 | same, live 2026-10-13 | — |
| an order with a draft invoice (a fixed-amount down payment) | `invoice_ids` readable by an accounting user; held `invoiced`, live 2026-10-13; the access error for a user without accounting rights not reproduced | not probed | same, live 2026-10-13 | same, live 2026-10-13 | — |
| read_group row count key `<field>_count` | live (crm.inspect) | — | — | — | — |
| read_group row count key (V14) | `<field>_count` for a lazy grouping, `__count` for `lazy=false`; live 2026-10-13 (crm.lead by type, tag_ids, stage_id) | not probed | same as 16, live 2026-10-13 | same as 16, live 2026-10-13 - not a series difference; `crm.inspect` reads either key | — |
| API key minted over the web session (make_key → identitycheck → run_check), then password spent | live 2026-09-28 | — | — | — | — |
| send via composer (mass_mail on one lead, V15) | live 2026-10-13 (t/91 16/16): composer driven by context `active_ids`, field `auto_delete_message` off; copy in the lead's history is `message_type` `email`; mail.mail in state `exception` with no outgoing server (sent at once) | source (17.0 composer: as 18); sender implemented, plan says so | live 2026-10-13 (t/91 16/16): `res_ids` text, `force_send` off; copy is `email_outgoing`; mail.mail `outgoing`, queued | live 2026-10-13 (t/91 16/16, also over json2): as 18 | — |
| composer fields `mail.compose.message` | `res_id`, `auto_delete_message` present; `res_ids`, `auto_delete_keep_log`, `force_send`, `use_exclusion_list` absent (live 2026-10-13) | `res_ids`, `auto_delete_keep_log`, `force_send` in the source; no `auto_delete_message` | `res_id` and `auto_delete_message` absent (a create naming `auto_delete_message` is refused: "Invalid field"); `res_ids` (text, a list), `auto_delete`, `auto_delete_keep_log`, `force_send`, `use_exclusion_list`, `partner_ids` present (live 2026-10-13) | as 18, and `composition_comment_option`, `notify_*` fields added (live 2026-10-13) | — |
| `/json/2/<model>/<method>` (V5) | absent: 404 HTML page (live 2026-10-13) | not probed | absent: the unauthenticated request is redirected (303) to the login page; no `json/2` in the 18.0 source (live 2026-10-13) | present (module `rpc`, `rpc/controllers/json2.py`), live 2026-10-13 | — |
| `/json/2` authentication | n/a | not probed | not probed (no API key minted on 18 for this) | `Authorization: Bearer <API key>` only (route `auth='bearer'`): no header 401 "User not authenticated, use an API Key with a Bearer Authorization header."; the password as bearer 401 "Invalid apikey"; the web session cookie 401 "Missing Authorization or Sec-headers"; live 2026-10-13 | — |
| `/json/2` database selection | n/a | not probed | not probed | header `X-Odoo-Database: <db>`; optional with one database (live 2026-10-13, the instance has one); the 19.0 `test_webjson2` suite: more than one database and no header, or a wrong one, answers a 404 HTML page | — |
| `/json/2` error shape | n/a | not probed | not probed | HTTP status plus JSON `{name, message, arguments, context, debug}` (`debug` is a traceback, never copied by the transport). Missing record 404 `odoo.exceptions.MissingError`; unknown model 404 `werkzeug.exceptions.NotFound`; unknown method 404 (the message names `model.method`); `UserError` 422; bad field in a create or domain 500 `builtins.ValueError`; bad argument name 500 `builtins.TypeError`; missing argument 422 `UnprocessableEntity`; ids given to a model method 422; live 2026-10-13 | — |
| `/json/2` calling convention | n/a | not probed | not probed | the body is the method's keyword arguments by name, plus `ids` (record methods) and `context`; no positional arguments (`default_get` takes `fields`, `write` takes `ids` and `vals`, `create` takes `vals_list`); `create` answers a list of ids, `copy` a list, `write` true; `common.version` is not served here: `/web/webclient/version_info` answers unauthenticated; the key owner's uid comes from `res.users/context_get`; live 2026-10-13 (t/93 18/18, t/95 7/7, t/98 and t/99 45/45 over `transport = json2`) | — |
| `properties` fields (V3): `crm.lead.lead_properties` (definition on `crm.team.lead_properties_definition`, type `properties_definition`) | present, live 2026-10-13: `fields_get` type `properties`, stored; a read answers a list of definition hashes each with its `value`; create and write take a list of `{name, value}`; the default read, `search_read`, `find` and a Record read it without a fault; `Portable::describe` gives no type; filtering by `lead_properties.<name>` faults ("'Properties' object has no attribute 'auto_join'"); writing a dict `{name: value}` replaces the whole set, unlisted values reading `0` (t/92 11/11) | not probed | as 16, except that a domain on `lead_properties.<name>` works (t/92 11/11) | as 18, except that after a dict write the unlisted values are absent from the read (t/92 11/11) | — |
| `project.task` (the other properties model named in V3) | not installed | not probed | not installed | not installed | — |
| send via composer (mass_mail on one lead) | source | — | — | — | — |
| composer field for keeping a copy in the record's history | `auto_delete_message` (source 16.0 mail.compose.message) | `auto_delete` + `auto_delete_keep_log` (source origin/17.0) | same as 17 (source 18.0) | same as 17 (source 19.0) | — |
| a sender with no email address and `message_post` (a lead note) or a lead created for another salesperson | REFUSED "Unable to send message, please configure the sender's email address", live 2026-10-13 (`tmp/probe-noemail.pl`); the same create under `mail_auto_subscribe_no_notify` ACCEPTED | refused (source origin/17.0 `_message_compute_author` raises); not probed, 17 unreachable | REFUSED, live 2026-10-13, as 16 | ACCEPTED both, live 2026-10-13 (source 19.0: `_message_compute_author` has no `raise_on_email`) | — |
| `button_validate` subscribes the validating user | yes (source 16.0) | yes (source origin/17.0) | yes (source 18.0) | no (source 19.0: no `message_subscribe` in `stock_picking.py`) | — |
| the "package in two places" refusal counts | every quant of the package with a quantity or a reservation, negative ones too (source 16.0 `stock_move._action_done`; the mirror reversal REFUSED, live 2026-10-13) | only quants with a positive quantity (source origin/17.0) | same as 17 (source 18.0) | same as 17 (source 19.0; the mirror reversal ACCEPTED, live 2026-10-13) | — |
| `crm.lead` unarchive: clears `lost_reason_id`, re-scores | in `toggle_active` (source 16.0) | in `toggle_active` (source origin/17.0) | in `toggle_active` (source 18.0) | in `action_unarchive`; no `toggle_active` on the lead (source 19.0) | — |
| `mail.activity` refuses an assignee who cannot read the record when the activity is not automated | yes, `_check_access_assignation` (source 16.0) | method kept but deprecated and not called (source origin/17.0 docstring) | no such method (source 18.0) | no such method (source 19.0) | — |
| `activity_schedule` marks the activity `automated` unless `automated` is passed | yes (source 16.0) | yes (source origin/17.0) | yes (source 18.0) | yes (source 19.0) | — |
| `crm.note` through the lead's `message_post` route (`subtype_xmlid mail.mt_note`), message id read back | not run | not run | not run | live 2026-10-13: applied, verified 1 (`ODOO_OOM_BEHAVIOURS` pointing at a one-route file) | — |
| apply invariants: `probability-manual` and `lot-totals-internal` read around an apply | live 2026-10-13: `crm.tag` apply, 10 open leads follow their automated score before and after (preexisting, not the apply's); `stock.net` t/94 31/31 | not run (unreachable) | live 2026-10-13: `crm.tag` apply, 10 before and after; t/94 31/31 | live 2026-10-13: `crm.tag` apply, 17 before and after; t/94 31/31 on the third run (see TEST-RESULTS: the first two failed when another session moved stock the sum read) | — |
| `res.partner` address written on a company reaches its children of type contact, not those of another type; written on a contact it stays there | live 2026-10-13 (t/92, 28/28) | source origin/17.0 (no upstream step); not live | live 2026-10-13 (t/92, 28/28) | the contact's address is also written on the company: live 2026-10-13 (t/92, 28/28; source 19.0 `_fields_sync` "To UPSTREAM") | — |
| `res.partner` vat written on a company replaces its non-company children's; written on a contact | stays on the contact, live 2026-10-13 | source origin/17.0 (as 16); not live | stays on the contact, live 2026-10-13 | written on the company too (`vat` is a synced commercial field), live 2026-10-13 | — |
| `res.partner` Tax ID check (`base_vat`) on an invalid number | REFUSED at write and create, with or without a country, accepted under `no_vat_validation`, live 2026-10-13 (`base_vat` installed on the local 16 for the run) | not probed | same as 16, live 2026-10-13 (`base_vat` installed for the run) | REFUSED with a country; ACCEPTED when the partner has no country (source 19.0 `_run_vat_checks` returns at once), live 2026-10-13. `base_vat` was already installed there | — |
| `res.partner` `company_type` (writes `is_company`), `commercial_partner_id`, `display_name` "Company, Contact", website `http://`, `email_normalized` lower-cased and a malformed address accepted | live 2026-10-13 (t/92) | not probed | live 2026-10-13 (t/92) | live 2026-10-13 (t/92) | — |
| `res.users.has_group` over RPC (doctor's group test) | a model method: `execute_kw(res.users, has_group, [group])` answers; with ids first it faults "takes 2 positional arguments but 3 were given" (live 2026-10-13, `oom-ops doctor`) | not probed | not probed | a record method: `[[uid], group]` (live 2026-10-13, `oom-ops doctor`) | — |
| `common.db.list` over `/jsonrpc` (LIST_DB) | refused: `odoo.exceptions.AccessDenied`, code 200 (live 2026-10-13, the local cluster, `oom-ops doctor`) | not probed | not probed | refused: `AccessDenied` "Access Denied", code 0 (live 2026-10-13, as 16) | — |
| `/web/login` through the cluster proxy | HTTP 200 with a `Date` header (live 2026-10-13) | not probed | not probed | HTTP 200 with a `Date` header (live 2026-10-13) | — |
| portal user made the way Odoo's portal does (core.user, 0.09): `portal.wizard` create with `partner_ids`, its computed `portal.wizard.user` line, `action_grant_access` on the line; the user's login is the line's email, normalised | live 2026-10-13 (t/35-core-user-live.t 40/40); the wizard exists, `portal.mail_template_data_portal_welcome` | source origin/17.0: as 16 (the modal action loses `view_type`); 17 unreachable, not probed | live 2026-10-13 (40/40); source 18.0: a revoked user is archived and kept in the portal group; the grant always writes `active` and the portal group | live 2026-10-13 (40/40); source 19.0: `group_ids`; the invitation is `auth_signup.portal_set_password_email` sent to the user | — |
| the portal wizard's invitation email | sent at the grant, `force_send`; with no outgoing server the `mail.mail` is left in state `exception` and the grant succeeds, live 2026-10-13 | not probed | same as 16, live 2026-10-13 | a `mail.mail` in state `exception` with no `email_to` (the recipient is the partner), live 2026-10-13 | — |
| `res.users` created with no groups named | gets the template user's groups: the local 16 gives a new user Sales, Inventory, Invoicing, Expenses and Employees administrator groups among others (live 2026-10-13); naming `groups_id` `(6, 0, [base.group_user])` gave a user who cannot read `crm.lead` (t/36-core-attach-live.t) | not probed | not probed | the new user held "Role / User" only (live 2026-10-13) | — |
| `password` written on `res.users` by the administrator over RPC | ACCEPTED; `common.authenticate` with it answers the user's uid, and answers false once the user is archived, live 2026-10-13 | not probed | ACCEPTED, live 2026-10-13 | ACCEPTED, live 2026-10-13 | — |
| API key minting path (core.user `api-key`): a web session as the user; `res.users.apikeys.description` create `{name}` + `make_key` answers the identity-check action (`res.users.identitycheck`, `res_id`); the check reads the password, then `run_check` answers the action `res.users.apikeys.show` whose `context.default_key` is the key. The acting user needs the identity check (10 minutes per session) | the password is written to the wizard's `password` field, then `run_check`; live 2026-10-13 (40/40) | same as 16 (source origin/17.0); not probed | same as 16, live 2026-10-13 (40/40); the wizard adds `duration` and `expiration_date` | the password goes in the call's context (`context.password`; the wizard's `password` field is not stored), then `run_check`; live 2026-10-13 (40/40) | — |
| who may mint an API key | internal users (`user_has_groups('base.group_user')`, source 16.0); a portal user is refused | source origin/17.0: as 16 | source 18.0: `_is_internal()` | source 19.0: `_is_internal()`; live: the plan holds a portal user `not-internal` before any call | — |
| default expiry of a key minted by a user who is not an administrator | none (no expiry field on `res.users.apikeys`), live 2026-10-13 | none (source origin/17.0 `_generate(scope, name)`) | the day after the creation date at midnight (`expiration_date`; the user's groups' `api_key_duration` allows one day), live 2026-10-13 | the same, live 2026-10-13 | — |
| `action_reset_password` on a user with an email, no outgoing mail server | FAILS: "Unable to connect to SMTP Server" (the call sends with `raise_exception`), live 2026-10-13 | not probed | applied, live 2026-10-13 | applied, live 2026-10-13 | — |
| `ir.attachment.checksum` and `file_size` | `checksum` is the SHA-1 (hex) of the raw bytes, `file_size` their count; both set at create, live 2026-10-13 (t/36-core-attach-live.t 37/37) | not probed | same, live 2026-10-13 (37/37) | same, live 2026-10-13 (37/37) | — |
| attachment access for a user who cannot read the record the attachment is on (an internal user holding only `base.group_user`, an attachment on a `crm.lead`) | `read` REFUSED: "You are not allowed to access 'Lead/Opportunity' (crm.lead) records" (category access); `search_read` by id answers an empty list; `/web/content/<id>?download=true` with the user's web session answers HTTP 404; an attachment on a partner is read normally. Live 2026-10-13 | not probed | the same checks pass, live 2026-10-13 | `read` REFUSED ("Uh-oh! Looks like you have stumbled upon some top-secret records."), search empty, `/web/content` 404, live 2026-10-13 | — |
| binary path of an attachment | `read` of `datas` over RPC answers base64 of the content; `/web/content/<id>?download=true` with a session cookie answers the bytes (HTTP 200, same SHA-1), live 2026-10-13 | not probed | same, live 2026-10-13 | same, live 2026-10-13 | — |
| two-factor models and methods (`auth_totp`): `res.users.totp_enabled` (boolean, readable by the user and by an administrator), `res.users.totp_secret` (NO_ACCESS: absent from `fields_get`, never readable over RPC), `auth_totp.wizard` (`user_id`, `secret`, `url`, `qrcode`, `code`), `res.users.action_totp_enable_wizard`, `res.users.action_totp_disable` | live 2026-10-13 (t/87-accounts-live.t, t/39-totp.t): all present | not probed (source origin/17.0: the same, `code` a stored wizard field) | live 2026-10-13: all present | live 2026-10-13: all present | — |
| turning two-factor on as the user (core.user `totp`): web session as the user, `action_totp_enable_wizard` answers the identity-check action; `run_check` runs it and answers the `auth_totp.wizard` action (`res_id`); the user reads the wizard's `secret` (base32 in groups of four); `enable` with the RFC 6238 code (HMAC-SHA1, 30 s, 6 digits) | the code is written to the wizard's `code` field, then `enable`; live 2026-10-13 | not probed | same as 16, live 2026-10-13 | the code goes in the call's context (`context.code`; the wizard's `code` is not stored), then `enable`; the password in `run_check`'s context; live 2026-10-13 | — |
| a user with two-factor on: web login with the right password | opens no session: no cookie, no uid (`second_factor`); a wrong password is `credential`; `common.authenticate` by password answers false, live 2026-10-13 | not probed | the same, live 2026-10-13 | the same, live 2026-10-13 | — |
| turning two-factor off (`action_totp_disable`) | refused over `/jsonrpc` ("This method can only be accessed over HTTP"); works over the administrator's own web session with the identity check, live 2026-10-13 | not probed | the same, live 2026-10-13 | the same, live 2026-10-13 | — |
| an API key as the password of `/web/session/authenticate` | REFUSED (credential), live 2026-10-13 (a key minted for a test user) | not probed | REFUSED, live 2026-10-13 | REFUSED, live 2026-10-13 | — |
| removing an API key | an administrator's `unlink` of another user's key is REFUSED ("You are not allowed to delete 'Users API Keys'"); `remove` over `/jsonrpc` is "only accessible over HTTP"; the owner removes it over a web session with the identity check, after which the key is refused by `common.authenticate`, live 2026-10-13 | not probed | the same, live 2026-10-13 | the same, live 2026-10-13 | — |
| the groups field of `res.users` and what a person's read of it holds | `groups_id`, many2many `res.groups`; includes the groups implied by those assigned: the test person (one assigned group, Sales / User: Own Documents Only) reads 7, live 2026-10-13 | not probed | `groups_id`; the same person reads 4, live 2026-10-13 | `group_ids`; holds the groups assigned directly (`all_group_ids` is the closure): the same person reads 1, live 2026-10-13 | — |
| group names for a signed-in person (`res.groups.read` of `full_name`) and group xml ids (`ir.model.data`) | an internal person reads the names ("Sales / User: Own Documents Only"); `ir.model.data` is REFUSED to a person (so `xmlid` is absent); live 2026-10-13 | not probed | the same, live 2026-10-13 | the same, live 2026-10-13 | — |
| group names for a portal user's session | the read of `res.groups` is REFUSED: `session_groups_report` answers the empty list, `groups_readable` 0, live 2026-10-13 | not probed | the same, live 2026-10-13 | the same, live 2026-10-13 | — |
| expiry of a key minted with `duration` 90 by a non-administrator | no expiry field on `res.users.apikeys`: `duration` is ignored, never expires, live 2026-10-13 | not probed | expires at creation + 90 days (2027-01-11), live 2026-10-13 | the same; a longer duration is refused ("You cannot exceed 90.0 days"), live 2026-10-13 | — |
| how groups are grouped (`res.groups`) | `category_id` (many2one `ir.module.category`), `implied_ids`, `rule_groups`, `model_access`; live 2026-10-14 (t/86-roles-live.t) | not probed | as 16, live 2026-10-14 | `category_id` is gone: `privilege_id` (many2one `res.groups.privilege`: `name`, `category_id`, `sequence`, `description`, `placeholder`); `users` is `user_ids`; the name is unique within a privilege; live 2026-10-14 | — |
| `ir.model.data` created over RPC by an administrator (`module` `__oom__`, `model`, `res_id`, `noupdate`) to give a created group, `ir.model.access` row, `ir.rule`, category or privilege an xml id | ACCEPTED, and `ir.model.data` search by module and name finds it; live 2026-10-14 | not probed | ACCEPTED, live 2026-10-14 | ACCEPTED, live 2026-10-14 | — |
| unlinking a record that has an `ir.model.data` row | the row goes with it (no `__oom__` row left after the records were unlinked), live 2026-10-14 | not probed | the same, live 2026-10-14 | the same, live 2026-10-14 | — |
| an administrator creating an `ir.module.category` | REFUSED: `check_access_rights('create')` is false (source: `group_erp_manager` read only); live 2026-10-14 | source origin/17.0: read only | refused, live 2026-10-14 | REFUSED: "You are not allowed to create 'Application' (ir.module.category) records. No group currently allows this operation."; live 2026-10-14 | — |
| an administrator creating a `res.groups.privilege` | — (no such model) | — | — | ACCEPTED (`group_erp_manager` has full access to it); live 2026-10-14 | — |
| a group created over RPC with no category (16, 18) or a privilege with no category (19) | created and assignable by xml id; live 2026-10-14 (t/86-roles-live.t: users held it, the probe passed) | not probed | the same, live 2026-10-14 | the same (the privilege has no category, so the user form's group selection does not offer it, from source: `view_group_hierarchy` lists only privileges of a category); live 2026-10-14 | — |
| a rule domain Odoo cannot read (`ir.rule` create and write) | ValidationError "Invalid domain: ..." from `_check_domain`: an unclosed bracket "'(' was never closed (, line 1)"; an unknown field "Invalid field sale.order.no_such_field_x in leaf ('no_such_field_x', '=', 1)"; an unknown name `NameError: name 'foo' is not defined`; a non-list "Domains to normalize must have a 'domain' form: a list or tuple of domain components"; live 2026-10-14 | not probed | the same; a non-list domain says "'int' object is not iterable"; unknown field "in leaf"; live 2026-10-14 | the same; unknown field "in condition (...)"; a non-list says "Domain() invalid argument type for domain: 2"; live 2026-10-14 | — |
| `ir.rule.global` | readonly, computed from `groups`: a rule written with `groups` is 0; live 2026-10-14 | not probed | the same, live 2026-10-14 | the same, live 2026-10-14 | — |
| what a user holding `base.group_user` and one role group (access rows and a group rule on `sale.order`) can do (t/86-roles-live.t) | the table is what `check_access_rights` says for read, create, write and unlink on product.product, sale.order, sale.order.line, res.partner and the canaries res.users and ir.rule (create refused); reads products and a partner; creates, edits and (once unlink is given) deletes its own draft quotation; its line needs `product_id` ("Missing required fields on accountable sale order line" without one); another user's quotation is not found by `search_read` and is refused on write; creating a product is refused; live 2026-10-14 | not probed | the same checks pass (a line without a product is accepted), live 2026-10-14 | the same checks pass, live 2026-10-14 | — |
| mailing profile (`profiles/mailing/16.yaml`): `mailing.mailing`, `mailing.list`, `mailing.contact`, `mailing.contact.subscription`, `mailing.trace`, `mail.blacklist`, `mail.mail`, `mailing.mailing.test`, `ir.cron`, `ir.cron.trigger`, `res.partner.category`, `mail.message`, and from the second pass `mail.compose.message` and `link.tracker` | live 2026-10-15 (demo16, `core.check --set pack=mailing`): 14 models, 93 fields, none missing (12 models and 79 fields before the second pass) | not probed | not probed | not probed | — |
| `expected` and `total` of a draft mailing | `expected` counts traces, so 0 until a send makes them; `total` is every contact of the lists, opted-out and blacklisted included (`mailing_domain` is `[('list_ids', 'in', [...])]`: for lists Odoo adds no blacklist term); live 2026-10-15 (t/85: `expected` 0, `total` 5). Who will be mailed is therefore worked out from the subscriptions | not probed | not probed | not probed | — |
| `email_from` left unset on `mailing.mailing` create | ACCEPTED: filled from the creating user's formatted email (`"Administrator" <admin@example.com>`), `reply_to_mode` `new` and `reply_to` the same address, so the user must have an email; live 2026-10-15 (t/85) | not probed | not probed | not probed | — |
| the test wizard (`mailing.mailing.test`: `email_to` text, one address per line, `mass_mailing_id`; `send_mail_test`) | sends at once, not through the mail queue, under the mailing's own subject with no prefix, and deletes its `mail.mail` rows afterwards; it makes no `mailing.trace`, so no counter moves; the outcome is logged on the mailing's chatter ("Test mailing successfully sent to ..."), a failure is logged and not raised; the unsubscribe link in it carries `res_id=0`; live 2026-10-15: t/85 asserts the copy in the catcher, its subject, the rewritten link and that no trace is made; the deletion of the wizard's rows (Odoo's log) and the `Reply-To` and `List-Unsubscribe` headers (the catcher) were read during the build, not asserted | not probed | not probed | not probed | — |
| the unsubscribe rewrite | an anchor `href="/unsubscribe_from_list"` is rewritten at send time to `<web.base.url>/mailing/<id>/confirm_unsubscribe?res_id=<contact>&email=<address>&token=<hash>`, and a `List-Unsubscribe` one-click header (`/mail/mailing/<id>/unsubscribe_oneclick?...`) is added; a body with no such anchor goes out with no way to opt out. Live 2026-10-15 (t/85, from the catcher's copies) | not probed | not probed | not probed | — |
| who may create `mail.blacklist` rows | an administrator (Settings) and an Email Marketing user (`ir.model.access`: create, write, unlink for both); an administrator created, unarchived (`active` write) and unlinked rows; `create` returns the existing row for an address already listed and normalises the address; live 2026-10-15 (t/85) | not probed | not probed | not probed | — |
| `mailing.contact` and its subscriptions | created with `subscription_list_ids` as a one2many create (one subscription per list); `email_normalized` lower-cased and `is_blacklisted` follow the blacklist; setting `opt_out` on a subscription stamps `unsubscription_date`; an address typed in capitals is stored as typed and matched by `email_normalized`; live 2026-10-15 (t/85) | not probed | not probed | not probed | — |
| a send's traces for an opted-out, a blacklisted and a repeated address | opted out of every list it is on: trace `cancel`, `failure_type` `mail_optout`, no mail; blacklisted: `cancel`, `mail_bl`; the counters then read `sent` 3, `canceled` 2, `expected` 5 for 5 contacts (live 2026-10-15, t/85); a second contact with an address already mailed is `cancel` `mail_dup` (source only, not run live) | not probed | not probed | not probed | — |
| `action_send_mail` on a draft | makes a trace and a `mail.mail` per recipient and hands the mails to the mail server itself in the same call; the mailing ends `done`; a delivered mass mail deletes its `mail.mail` row, so the queue is empty after (t/85: five messages in the catcher, five `sent` traces, `queue` empty); live 2026-10-15 | not probed | not probed | not probed | — |
| `action_put_in_queue` and the cron | the state becomes `in_queue` and a one-off `ir.cron.trigger` is made for the mass-mailing queue cron, due at once (at `schedule_date` for a scheduled mailing); a running cron worker answers it within seconds, so the daily interval (`ir_cron_mass_mailing_queue`: every 1 days; `ir_cron_mail_scheduler_action`: every 1 hours) matters only with no cron worker; t/85: a mailing queued without `now` was `done` within 30 s, one scheduled five days ahead stayed `in_queue` with its trigger at the schedule date. Every mailing create also makes triggers for the (inactive) A/B-testing cron | not probed | not probed | not probed | — |
| `action_put_in_queue` then `action_send_mail` in one request | RACES the cron worker: the worker starts the queue job within milliseconds of the queueing and sends the same mailing in its own transaction; one recipient was mailed twice and the loser logged "could not serialize access due to concurrent update". Observed once on demo16 on 2026-10-15 while building the pack (not a test); `mailing.send now=1` therefore sends the draft directly and never queues it first | not probed | not probed | not probed | — |
| `ir.cron.method_direct_trigger` | runs the job in the caller's request: a queued mailing whose `schedule_date` was moved into the past (so no trigger was made for it) stayed `in_queue` for five seconds, then one `method_direct_trigger` of `mass_mailing.ir_cron_mass_mailing_queue` (found through `ir.model.data`) left it `done` with `sent` 3 when the call returned; it takes every due queued mailing, not only the one named; live 2026-10-15 (t/85, `mailing.process`) | not probed | not probed | not probed | — |
| `=ilike` and the LIKE wildcards | the value is a LIKE pattern: `_` and `%` are wildcards (`OOMRn_a@x` matched `OOMRnXa@x`, `OOMRn%@x` matched it too); a backslash escapes either (`OOMRn\_a@x` matched only an underscore, and still folded case against `OOMRn_A@OOM.example`); live 2026-10-15 (t/84, evidence grade: live) | not probed | not probed | not probed | — |
| `ir.model.fields` for inbound references | `relation`, `ttype`, `on_delete` (`set null`, `cascade`, `restrict`, empty for many2many) and `store` answer a search by `relation`: 83 stored many2one/many2many fields point at `res.partner` here; `crm.lead.partner_id` is `set null`, `res.partner.category.parent_id` is `cascade`; a `many2one_reference` field (`res_id`: `mailing.trace`, `calendar.event`, `mail.message`, ...) has no `relation` and no `relation_field`, so the model name beside it (`model` or `res_model`) is by convention; live 2026-10-15 (t/84, evidence grade: live) | not probed | not probed | not probed | — |
| `read` of a deleted id | `read([id], ['id'])` returns `[{id}]` without touching the database; `read([id], ['display_name'])` returns `[]`; so absence is read with `display_name`; live 2026-10-15 (probe, then t/84, evidence grade: live) | not probed | not probed | not probed | — |
| `action_cancel` | a queued mailing returns to `draft`, `schedule_type` `now`, `schedule_date` cleared; live 2026-10-15 (t/85) | not probed | not probed | not probed | — |
| open and click tracking | a GET of `/mail/track/<mail id>/<token>/blank.gif` through the instance answers 200 and the trace becomes `open` (`opened` 1); a GET of the tracked link `/r/<code>/m/<trace id>` answers 301 to the real address with `utm_` parameters and `clicked` becomes 1; the mail's tracking image and tracked link use `web.base.url`; live 2026-10-15 (t/85) | not probed | not probed | not probed | — |
| a mail left on the catcher by Odoo 16 | `From` read `notifications@example.com` (the system sender) while the mailing's `email_from` was `admin@example.com`; `Reply-To` stayed the mailing's; live 2026-10-15 (cause not isolated) | not probed | not probed | not probed | — |
| `ir.cron.trigger` | present on 16 with `cron_id` and `call_at`; the pack reads it for `queue_due` and the live test removes the ones its stamp made; live 2026-10-15 | not probed | not probed | not probed | — |
| rendering one recipient's mail over RPC | the `mail.render.mixin` methods are private (`mailing.mailing._render_field` and `_get_unsubscribe_url` answer "Private methods ... cannot be called remotely"), but `mail.compose.message.get_mail_values(res_ids)` is public and is the method Odoo's own send calls per recipient. A transient composer made as `action_send_mail` makes it (`composition_mode` `mass_mail`, `model` `mailing.contact`, `mass_mailing_id`, `mailing_list_ids`, `body`, `subject`, `email_from`, `reply_to_force_new`), asked with `context.active_ids` for one contact, returns `subject`, `email_from`, `reply_to`, `email_to`, `body` (the rendered body with links absolute) and `body_html` (inside the mass-mailing layout), plus the `mailing_trace_ids` create command it would make. It creates no `mail.mail`, no `mailing.trace` and no `link.tracker`; so `mailing.preview` is `rendered_by: odoo` for the subject, sender, reply-to and HTML. Live 2026-10-15 (t/85 preview before and after a send; the previewed HTML equals the caught mail's but for the unsubscribe token, the shortened tracked link and the tracking image) | not probed | not probed | not probed | — |
| what a preview cannot carry | the unsubscribe URL's token is `hmac.sha512(database.secret, repr((dbname, mailing id, res_id, email)))` and the tracking URL's token an HMAC under the same secret, both computed in private methods at send; OOM does not read `database.secret`, so the preview shows the real URL shape with the token left as a marked placeholder. The composer's `body` keeps `<base>/unsubscribe_from_list` unrewritten (the rewrite is in `mail.mail._send_prepare_values`, at send); tracked links are shortened only when the composer runs with the mailing's `post_convert_links` context, which makes `link.tracker` rows, so a preview leaves them as written; the tracking image is appended to the sent body by `mail.mail._send_prepare_body`. Source 16.0 (mass_mailing mail_mail.py, mailing.py); live 2026-10-15 | not probed | not probed | not probed | — |
| the plain-text part of a sent mailing | Odoo derives it from the HTML at send time and the unsubscribe rewrite reaches the HTML part only, so the text part keeps the raw `<base>/unsubscribe_from_list` URL; seen in the try-out of 2026-10-15 (mailing 24's caught mail) and kept by `mailing.preview`'s derived text and `mailing.create`'s plan note. The text is derived by OOM (a close imitation of `html2plaintext`), not rendered by Odoo | not probed | not probed | not probed | — |
| `get_base_url` on `mailing.mailing` | public over RPC; returns `web.base.url` (`https://ai-dev:8443` on demo16, which is not the host name the ops config reaches it by); live 2026-10-15 (probe, then t/85) | not probed | not probed | not probed | — |
| `link.tracker` for a mailing | rows (`url`, `short_url` `<base>/r/<code>`, `count`, `mass_mailing_id`) exist only after a send (none after a preview or a test); the click path for a recipient is `short_url` + `/m/<trace id>`, which answered 301 and moved `clicked` and the link's `count` to 1 (t/85, built from `mailing.preview` and `mailing.status` alone and equal to the link in the caught mail). A second click on another recipient's trace from the same address did not raise `clicked` (observed in the first run of this pass, when the test did it; not asserted: Odoo counts one click per address and link). Live 2026-10-15 | not probed | not probed | not probed | — |
| `mailing.trace.mail_mail_id` after delivery | cleared when Odoo deletes the delivered mass mail, so `mailing.status traces=1` has no `mail_id` for a sent trace; the field is set while the mail is waiting or failed. Live 2026-10-15 (t/85 asserts the absence after a send; the presence is asserted offline only) | not probed | not probed | not probed | — |
| `unlink` on `mailing.mailing` | allowed for the administrator on a draft and on a `done` mailing with traces (`in_queue` and `sending` not probed); the traces go with it (`mailing.trace.mass_mailing_id` is `ondelete='cascade'`: five traces before, none after). So a sent mailing's record of who was mailed is destroyed by a delete, which is why `mailing.delete` deletes drafts only and holds the rest as `sent-kept`. Live 2026-10-15 (t/85: a stamped draft deleted through `mailing.delete`, a done mailing unlinked raw) | not probed | not probed | not probed | — |
| `active` on `mailing.mailing` | writable on a `done` mailing (other states not probed); false takes the mailing out of the default `search_read` (it is read by id, or with `active in [true, false]`) and out of the queue cron's search, and keeps its traces (five) and counters; true restores it. Live 2026-10-15 (t/85: a done mailing archived, read with `archived=1`, restored) | not probed | not probed | not probed | — |
| where the blacklist reason lives | on the `mail.blacklist` row's own thread as a `mail.message` and nowhere else: `message_post(body="Blacklisting Reason: ...", message_type="comment", subtype_xmlid="mail.mt_note")` (what `mailing.blacklist` posts; Odoo's own remove-with-reason posts "Unblacklisting Reason: ...") reads back as a `comment` with an HTML body (`<p>Blacklisting Reason: ...</p>`), subtype Note, author the acting user. The row has no reason field. Creating a row also posts a `notification` "Mail Blacklist created", so a thread holds that and the reason (two messages), and `mailing.blacklisted` takes the last message whose text begins with either reason prefix. Live 2026-10-15 (t/85 third pass, demo16) | not probed | not probed | not probed | - |
| `unlink` on `mailing.contact` | allowed for the administrator; the contact's `mailing.contact.subscription` rows go with it (`contact_id` is `ondelete='cascade'`: two subscriptions before, none after) and the lists stay; `mailing.trace` rows that pointed at it (`res_id`, model `mailing.contact`; `res_id` is no foreign key) stay with their `email` and the old id, so they lose the contact and nothing refuses the delete; its address's `mail.blacklist` row is untouched. Live 2026-10-15 (t/85 third pass, `mailing.delete contact=` and `email=`) | not probed | not probed | not probed | - |
| `unlink` on `mailing.list` | allowed for the administrator on a list a draft mailing names; the list's subscription rows go with it (`list_id` is `ondelete='cascade'`) and the contacts stay; the mailing stays and drops the list from `contact_list_ids` (the many2many row cascades). Odoo does not refuse a list a mailing uses; `mailing.delete` holds it `in-use` unless `force=1`. Live 2026-10-15 (t/85 third pass) | not probed | not probed | not probed | - |
| a revert of a contact or list delete | the runner holds a plain `unlink` as irreversible, so `mailing.delete` plans a `custom` change whose revert is a create: a contact is recreated with `subscription_list_ids` as `[0, 0, { list_id, opt_out }]` commands and comes back on its lists, opted out where it was (the opt-out date is Odoo's, the revert's); a list is recreated with `subscription_ids` as `[0, 0, { contact_id, opt_out }]` commands. Both get new ids. Not restored: the traces that pointed at the old contact id, and the list a mailing lost under `force=1`. Live 2026-10-15 (t/85 third pass) | not probed | not probed | not probed | - |
| `write_date` and `create_date` on `mailing.mailing` and `create_date` on `mail.blacklist` | read by `search_read` as `YYYY-MM-DD HH:MM:SS` UTC text; `mailing.status` returns the mailing's two as `write_date` and `create_date` and `mailing.blacklisted` the blacklist row's as `created`. Live 2026-10-15 (t/85 third pass) | not probed | not probed | not probed | - |
| a `many2one_reference` after its record is unlinked (`mailing.trace.res_id`) | Odoo does not clear it: after the contacts were unlinked by a revert, the traces still carried their `res_id` (`contact_id` 118, 119, 120 in `mailing.status traces=1`) and their `email`, and the mailing read `recipients: 0` with `expected: 3`, `sent: 3`, `delivered: 3`. Graded: observed in a read of the second try-out (stamp `t2-1309`, 2026-10-15), not provoked by a test of its own; t/83 asserts `recipients_now` 0 and `sent` 5 after a cleanup. The wording of the plan effect follows it: `N traces of mailing M keep its id and email; the contact is gone` | not probed | not probed | not probed | - |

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
