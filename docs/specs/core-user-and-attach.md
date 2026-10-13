---
title: "core.user and core.attach"
subtitle: "Users and portal users through Odoo's own flows; files in and out of any record"
brand: plain
---

# Where this comes from

`core.configure` creates internal users without a password and the cluster's instance tool sets passwords on the host; the portal use case (`t/95-usecases.t`, `docs/use-cases/headless-erp.md`) creates a portal user by hand with `password` in `create`. `crm.attach` puts a file on a lead; nothing does it for any other model, and nothing fetches one. Read `Odoo::Ops::Core::Configure` (`_plan_users`), `Odoo::Ops::CRM::Attach`, `t/95` (the portal section), `Odoo::Transport::Session` (identity), `docs/MAPPER-SPEC.md` section 9 (API keys, session), and `Odoo::Ops::Credential` (how secrets reach an operation from files, never from plans).

# core.user

One operation, rows in (`rows=` jsonl / `records=` in-process, as `core.import`), one row per user with an `action`:

- `create`: `login`, `name`, `kind` (`internal` | `portal`), `groups` (xml ids, internal only), `partner` (an existing partner by `ref` or `email`, for a portal user; absent: a partner is created from `name`/`email`), `company`, `lang`, `tz`. Portal users are created the way Odoo's portal wizard does (`portal.wizard` + `portal.wizard.user` `action_grant_access` where the series has it, else `res.users` create with the portal group and `no_reset_password`), so Odoo's own invitation rules apply; which path each series takes is a series fact to record. No password in a row, ever.
- `password`: set a password from `password_file` (a 0600 file named in the row; the value never enters the plan or the journal; the journal records the file name and a `verified` from `verify_credentials` afterwards, which proves the password without printing it).
- `reset`: send Odoo's own reset mail (`action_reset_password`), held `no-email` when the user has none.
- `api-key`: mint an API key for the user as that user (the MAPPER-SPEC row: keys minted as the user work over RPC; read how `res.users.apikeys` and `_generate` are reached on each series, and whether the acting user needs `identitycheck` - a series fact), writing it to a 0600 file named in the row (`key_file`), the plan showing the file name only.
- `deactivate` / `activate`: `active`.
- `groups`: add or remove groups by xml id (`add`, `remove`).

Matching by `login` (case-insensitive); holds by name: `unknown-user`, `exists`, `unknown-group`, `unknown-partner`, `no-email`, `password-file-missing`; buckets sum. Plans carry before-images for writes; `create` reads back `login`, `share` (portal users are `share` true), groups. Live on 16 and 19: create an internal and a portal user, set a password from a file, verify it through the session transport (the portal user signs in - the test from `t/95`), mint a key and use it, deactivate. `t/35-core-user.t` offline on a fake with `res.users`, `res.groups`, `ir.model.data`, `res.partner`, the portal wizard models.

# core.attach

Two operations:

- `core.attach` (write): rows `{ model, record (id or a key: field+value, e.g. "ref=C001"), file (path), name?, mimetype?, replace? }`; plans an `ir.attachment` create per row (`res_model`, `res_id`, `datas` base64, `mimetype` by extension or given, `name`), `replace: true` unlinking an existing attachment of the same name first (with its before-image: name, size, checksum). Holds: `unknown-record`, `ambiguous-record`, `file-missing`, `too-large` (a `max_bytes` parameter, default 25 MB), `exists` (same name, no replace). Read-back: id, `file_size`, `checksum`, never the content (`readback`). The plan never carries the file's bytes: it carries the path and the checksum computed at planning; apply re-reads the file and refuses `changed-since-plan` when the checksum differs. Generalise `crm.attach` onto it (keep `crm.attach` as a thin wrapper, logical names).
- `core.fetch` (read): `{ model, record, name? | attachment id, dir }` writes attachments to files under `dir` (mode 0600, names sanitised), reports `rows` of what it wrote (name, size, checksum, path) and never prints content. Both the binary path and the `ir.attachment` access rules per series are facts to record (an attachment on a record the user cannot read is refused by Odoo).

Live on 16 and 19 (`t/36-core-attach-live.t`, gated like `t/96`): attach a PNG and a text file to a partner, fetch them back, compare checksums, replace one, hold a too-large one. Offline `t/36-core-attach.t`.

# Documentation

`docs/OPS.md` (two sections), `docs/use-cases/headless-erp.md` (the portal user and the card now go through named operations - two sentences each), MAPPER-SPEC section 9 rows (portal wizard path per series, API-key minting path per series, attachment access), TEST-RESULTS, the 0.09 changelog bullet (open `0.09 UNRELEASED` at the top if absent).

# Out of scope

Two-factor, OAuth, LDAP users (the `ldap` section covers the server), document versioning.
