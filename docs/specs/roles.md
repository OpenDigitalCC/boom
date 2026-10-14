---
title: "Roles: an external app declares the Odoo rights its user needs, and oom-accounts applies them"
subtitle: "Groups, model access and record rules as a file the app ships; set up and upgrade by running the tool as the administrator - nobody opens Odoo to set permissions"
brand: plain
---

# Where this comes from

The owner, 2026-10-14: "for most installations, there will need a read-only user with some permissions or groups set. to make this easier, having a file structure that can hold these, created by whichever made the external app, and then to set up, just need to log in as admin user, and apply the create user with perms, and the user can be set up. same as upgrade. this should be in the accounts tool. therefore noone has to log in to odoo and set all perms, it can be done with the tool."

Today `oom-accounts` (`docs/specs/accounts-and-session.md`, shipped 0.10) creates users with built-in groups by xml id. The lazysite hand-over of 2026-10-13 had to use Sales / User: Own Documents Only because no closer group existed, and said so. This piece lets the app ship the exact rights. Read `bin/oom-accounts`, `lib/Odoo/Accounts.pm`, `lib/Odoo/Ops/Core/User.pm`, `lib/Odoo/Ops/Core/Configure.pm` (the difference-planning shape), `t/38-accounts.t`, `t/87-accounts-live.t`, and Odoo's own definitions of groups, access and rules per series: `res.groups` (`implied_ids`; on 19 groups were restructured - `res.groups.privilege`, `category_id` replaced? read 19.0 `base/models/res_groups*.py` and the running image), `ir.model.access` (`perm_read/create/write/unlink`, `group_id`), `ir.rule` (`domain_force`, `groups`, `perm_*`, `global`), `ir.model.data` (what makes a record addressable by xml id).

# The role file

One YAML per role, written by whoever builds the external app and shipped with it (in its package, or beside its `accounts.yaml`):

```yaml
role: lazysite-connection                 # stable id; xml id __oom__.role_lazysite_connection
name: lazysite connection                 # the group's name as Odoo shows it
implied: [base.group_user]                # groups this one implies, by xml id (internal user; or base.group_portal)
access:                                   # ir.model.access rows; a model not listed is not granted by this role
  - { model: product.product, read: true }
  - { model: product.template, read: true }
  - { model: sale.order, read: true, create: true, write: true }
  - { model: sale.order.line, read: true, create: true, write: true, unlink: true }
  - { model: res.partner, read: true }
rules:                                    # ir.rule rows for this group
  - label: own-draft-quotations
    model: sale.order
    domain: "[('create_uid', '=', user.id), ('state', 'in', ['draft', 'sent'])]"
    read: true, write: true, create: true, unlink: false
  - label: own-quotation-lines
    model: sale.order.line
    domain: "[('order_id.create_uid', '=', user.id)]"
    read: true, write: true, create: true, unlink: true
```

A role is the truth for what it names: an access row or rule in Odoo that carries the role's xml id but is no longer in the file is removed; rows the file lists are created or brought to the file's values. Nothing outside the role's xml ids is touched. Models and implied groups that do not exist on the instance hold the row by name (`unknown-model`, `unknown-implied-group`); a domain that Odoo refuses holds the rule `invalid-domain` with Odoo's message.

# core.access

A write operation `core.access` with `file` (one role file) or `dir` (every `*.yaml` in it), planning the difference per role:

- the group: `res.groups` found by xml id (`ir.model.data` module `__oom__`, name `role_<role>` with dots and dashes mapped to underscores); created with its `ir.model.data` row when absent (bucket `role-create`), name and `implied_ids` brought to the file (`role-update`, before-images), else `unchanged`. Where the series groups groups into a category or privilege, one category/privilege "External applications" is created once by xml id `__oom__.category_external` and used for every role (record what 19 needs).
- access rows: `ir.model.access` by xml id `__oom__.access_<role>_<model>`, `name` `oom:<role>:<model>`, `group_id` the role's group; `access-create`, `access-update`, `access-remove` (unlink with before-image), `unchanged`.
- rules: `ir.rule` by xml id `__oom__.rule_<role>_<label>`, `name` `oom:<role>:<label>`, `groups` the role's group only, `global` false; `rule-create`, `rule-update`, `rule-remove`, `unchanged`.

Buckets sum to the number of groups + access rows + rules named by the files (plus removals). Every create and write reverts through the runner as usual (a removed row's before-image lets the revert recreate it). A second run plans `unchanged` throughout. Two roles with the same `role` id in one run refuse by name.

# oom-accounts

- `accounts.yaml` gains `roles: [paths or a directory]` and an account gains `role: <role id>` (one role; `groups:` may add built-in groups beside it). `provision` runs `core.access` for the roles as stage 0, then the user stages as today, so an account's group list resolves to `__oom__.role_<role>` once it exists. `upgrade` is an alias of `provision`: the same file, applied again, brings roles and accounts to the file - that is the upgrade path, and it is quiet when nothing changed.
- `probe` uses the role's `access` table as the expectation: for every model in it, `check_access_rights` as the account must agree with the file (read/create/write/unlink), and a model the file does not grant must refuse `create`; a disagreement is named and the exit code is 1. So the tool proves the rights the file declared, not a guess.
- `handover` prints the role's access table and rules as the rights summary (replacing today's free text).
- `list` shows each role's group, its access rows and rules as Odoo holds them, and anything under `__oom__` that no file names (`orphan`).

# What ships where

The role file belongs to the app that needs it; this repository ships one example role in `docs/examples/roles/lazysite-connection.yaml` (the table above) and `docs/examples/accounts.yaml` referring to it, and `docs/use-cases/lazysite.md` gains a section: an app that consumes OOM ships its role file(s); its installer or its README tells the operator to run `oom-accounts provision --conf <site> --accounts <file>` as the administrator, once at setup and again at every upgrade; nobody sets permissions in Odoo.

# Tests and documentation

Offline: `t/41-core-access.t` on a fake with `res.groups`, `ir.model.access`, `ir.rule`, `ir.model.data`, `ir.model` (every bucket, the removal of an orphaned access row, invalid domain held, re-run quiet, revert recreates a removed row), `t/38` extended (roles stage, probe against the table, upgrade alias). Live `t/86-roles-live.t` (gated like `t/87`): on 16, 18 and 19 provision the example role and a connection user with it under a fresh stamp, prove with the probe that the user has exactly the table (reads products, creates and edits its own draft quotation, cannot read another user's, cannot create a product, cannot unlink a quotation), change the file (drop `res.partner` read, add `unlink` on lines), upgrade, prove again, revert the upgrade, prove again; clean up. Record per series how groups are structured (16/18 `category_id`; 19) and whether `ir.model.data` creation over RPC is accepted by an administrator. Docs: `docs/OPS.md`, `docs/use-cases/lazysite.md`, MAPPER-SPEC section 9, TEST-RESULTS, the man page of `oom-accounts`, the changelog (open `0.11 UNRELEASED` at the top if absent).

# Out of scope

Field-level groups (`groups=` on fields), menu and view access, multi-company rules, roles for portal users beyond `implied: [base.group_portal]`.
