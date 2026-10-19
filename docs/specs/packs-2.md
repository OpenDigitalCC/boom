---
title: "packs-2: pack names a lazysite binding accepts"
subtitle: "From inbox/2026-10-18-crm-page-names-are-refused-by-lazysite-bindings.md (the lazysite-sites agent, the OOM Lab)"
brand: plain
---

Read `docs/PURPOSE.md`, `docs/specs/README.md`, `docs/specs/packs-1.md`, `lib/Odoo/Ops/Pack.pm` and `packs/README.md` first.

# Why

lazysite lists the `crm-page.*` operations but refuses to save a binding to one: its rule for an operation name is `[a-z][a-z0-9_]*` per dotted segment, so the hyphen fails. Core operation names already fit that rule. The owner ruled (2026-10-19) that OOM owns the rule and that pack names fit it.

# P-1: the rule

- A pack's name (its directory name and the `name` in `pack.yaml`, if it carries one) matches `^[a-z][a-z0-9_]*$`.
- A pack whose name does not match is refused at load, like any other refused pack, with a reason that names the pack, the rule and a fix (`pack crm-page: a pack name is lower case letters, digits and _, starting with a letter (rename it crm_page)`). The fix replaces each `-` with `_`, lower-cased.
- Every operation a pack declares has an `op_name` of `<pack name>.<segment>`, each segment matching `[a-z][a-z0-9_]*`. The lint (`Odoo::Ops::Pack` lint, `oom-ops pack lint` or whatever exists) refuses any other `op_name`, naming it.
- Core's own operation names are checked against the same rule by a test, so a core name never breaks a binding either.

# P-2: crm-page becomes crm_page

- Rename `packs/crm-page/` to `packs/crm_page/` (`git mv`), its operations to `crm_page.*`, its `pack.yaml`, tests, `CHANGES` (a new version line: 2.0.0, the operation names changed), and every mention in `lib/`, `bin/`, `scripts/` (`deb-install-test.sh`), `debian/` (control, install paths), `docs/` and `packs/README.md`.
- No alias for the old name: the pack has one user (the lab), which cannot bind it yet.
- The Perl namespace `Odoo::Pack::CrmPage` stays.
- Do not edit anything under `lazysite-oom-dev/` (the sites agent's tree); the OOM agent tells the lab.
- Shipped documents state the pack as it stands (t/47): no "was crm-page".

# Tests

- Offline: the rule (good names, a hyphen, a capital, a leading digit, an empty segment) at load and in the lint; core names; the renamed pack's own tests.
- Live: `packs/crm_page/t/20-crm-page-live.t` (rename the file to `20-crm_page-live.t`) on 16, 18 and 19 through `./scripts/live-proof.sh <series> packs/crm_page/t/20-crm_page-live.t`. Do not use `lzs16`.
- `./scripts/deb-install-test.sh` style checks still pass for the new path (the release runs it; run the build only if it is quick, else say so).

# Documentation

`docs/OPS.md` (the pack section: the name rule), `packs/README.md`, `debian/changelog` bullets under the open 0.35 entry, no new `docs/AGENT-GUIDE.md` line (it is capped). Rebuild the registry index (`perl scripts/build-registry-index.pl`).
