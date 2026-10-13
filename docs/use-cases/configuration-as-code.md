---
title: "Configuration as code"
subtitle: "An instance brought to a declared state with core.configure"
brand: plain
---

# Purpose

A new instance - a cluster slot, a client's stack, a rehearsal clone - needs the same modules, parameters, settings, company facts, users and languages every time. One YAML file declares the state; `core.configure` plans the difference from the live instance and applies it like any plan. Run twice, the second plan is empty. Proven on the local Odoo 16 and 19 stacks on 13 October 2026 (`t/16-core-configure.t` offline, `docs/TEST-RESULTS.md` live).

# The file

```yaml
modules:
  install: [contacts, sale_management, crm, account]
params:
  mail.catchall.domain: example.com
  oom.configure.marker: applied
settings:
  group_multi_currency: true
company:
  name: Example Ltd
  email: hello@example.com
  country: GB
  currency: GBP
  chart: generic
users:
  - login: ops@example.com
    name: Operations
    groups: [base.group_system]
  - login: leaver@example.com
    active: false
languages: [en_GB]
```

```bash
oom-ops run   core.configure --conf site.conf --set file=configure.yaml
oom-ops apply --conf site.conf --plan runs/<stamp>-core.configure/plan.json
```

# What each section does

modules
: `button_immediate_install` on each module not yet installed, verified by the module row's state. An unknown name is held `unknown-module`. The serving container of a consumer still needs its restart after an install to see new models (the cluster's `module-install` does that).

params
: `ir.config_parameter` created or written, with a before-image; revertible.

settings
: the Settings page's switches, compared through `default_get` and applied as one executed `res.config.settings` record. An unknown field refuses the plan by name.

company
: plain fields written with before-images; `country` and `currency` by code (inactive currencies included); the currency is its own row and is held `currency-locked` once journal items exist, because Odoo refuses the change then; `chart: generic` loads a chart where there is none - a module on 16, a template on 17+.

users
: created without a password and without the reset mail (`no_reset_password`); renamed; groups added by xml id, held ones kept; `active: false` deactivates, never deletes. A password is the instance tool's job (`odoo-instance.sh user-set-password` on the cluster writes a generated one to a file), never a plan's.

languages
: `base.language.install` for each inactive language.

# Why a plan

The plan is the review: every row in one bucket (`install`, `param-write`, `settings`, `company`, `user-create`, `language`, `unchanged`, the holds), the before-image beside each write. Nothing moves until `apply`; the journal records what did; module, settings, chart and language installs are marked irreversible, the rest revert.

# In a migration

The configure step runs first, so the data loads find the modules and the company they need - and so the facts that decide what Odoo validates (`base_vat`, a localisation) are declared rather than discovered at apply. See the migration note.
