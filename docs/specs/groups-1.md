---
title: "groups-1: does the signed-in person hold these groups? (core.has_groups)"
subtitle: "From inbox/2026-10-18-lazysite-has-groups-as-the-person.md (lazysite SM1160, L3): asked of Odoo as the person, on their own session, by xml id"
brand: plain
---

Read first:
- the filing;
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- `lib/Odoo/Ops/Core/Whoami.pm`;
- `lib/Odoo/Client.pm` (`session_groups_report`);
- `lib/Odoo/Transport/Session.pm`;
- Odoo's `res.users.has_group` and `res.users.has_groups` (or their equivalents) on 16, 18 and 19, through `./scripts/cluster.sh src <series> ...`.

# Survey first

For 16, 18 and 19, find whether `res.users.has_group` (and `has_groups` where it exists) is callable over RPC (JSON-RPC `execute_kw` and the web session's `call_kw`) by:
- an ordinary internal user, on their own record;
- a portal user, on their own record.

Also find:
- its signature on each series (model method, or a method on the user record);
- what it answers for an xml id that does not exist (an error, or false).

If it is private or refused on a series, find what the web client itself uses to know the user's groups (`session_info`, `user_context`, `res.users` `groups_id` read on one's own record) and whether that gives xml ids to an ordinary user. Write every answer as a row in `docs/MAPPER-SPEC.md` section 9, with evidence.

# The operation

`core.has_groups`, a read, run as the person (their session or key), never as another login:
- **Parameter:** `groups`, a comma list of xml ids (`module.name`), at most 50; each must have that form, else `usage`.
- **Answer:** `{ "groups": { "<xmlid>": 1 | 0 }, "unknown": [ ... ] }`. An xml id Odoo does not know is answered `0` and also listed under `unknown`, so the caller can tell "not held" from "no such group". Where Odoo's method raises for an unknown id, OOM catches that one id and lists it.
- **One request for the whole list.** Where the series has a multi-group method, it is used. Otherwise it is one call per id within the operation, measured.
- **No `ir.model.data` read** and no administrator right. If a series gives an ordinary user no public path, the operation is refused on that series with `refused/not-applicable` naming the series and what was found, and the guide says so.
- **The audit** records the operation and the count of groups asked, not which groups (they are the caller's configuration, not a secret, but the list is not needed).

# Tests

- **Offline:** shapes, the cap, malformed ids, unknown ids, and the per-series path.
- **Live on 16, 18 and 19 and hr18:** a stamped internal user and a stamped portal user each sign in with their own session and ask for `base.group_user`, `base.group_portal`, `sales_team.group_sale_salesman` and a made-up `x_none.group_x`, and the answers match their groups. Remove the users. Do not use `lzs16`.

# Documentation

- `docs/OPS.md`.
- `docs/AGENT-GUIDE.md`: no new line.
- `debian/changelog`: a bullet under the open 0.33 entry.
- Rebuild the registry index (a new module).
- State the behaviour as it stands.
