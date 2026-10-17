---
title: "packs-1: packs as modular libraries, loaded from pack_dirs, shipped as odoo-oom-packs"
subtitle: "The owner's ruling of 2026-10-17 (docs/reviews/packs-and-oomd-design-2026-10-17.md, sections 'A pack', 'One project, not many', 'The first packs'): base OOM stays generic, packs can be replaced and updated without altering OOM, and everything stays in one repository"
brand: plain
---

Read first:
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- the design review, in full;
- `lib/Odoo/Ops/Registry.pm` and its index (perf-1);
- `lib/Odoo/Ops/Operation.pm`;
- `lib/Odoo/Ops/Behaviour.pm` and `Profile.pm` (search roots);
- `debian/control`, `debian/rules`, `debian/*.install`;
- the lab's pack at `/srv/projects/odoo/oom/lazysite-oom-dev/apps/oom-crm/lib/` (read-only; it is the lab's working code).

# What to build

## The pack format

```text
packs/<name>/
  pack.yaml                         name, version, oom_min, series (list), summary, namespace
  lib/Odoo/Pack/<Name>/*.pm         its operations
  behaviours/<model>/<series>.yaml  optional
  profiles/<pack>/<series>.yaml     optional
  t/                                its tests
  CHANGES                           its own history (not shipped docs; no history rule does not apply here)
```

- `pack.yaml` is checked when it is loaded:
  - `name` matches the directory;
  - `version` is dotted numbers;
  - `oom_min` is not newer than the running OOM (else the pack is refused by name: `pack crm-page needs OOM 0.31, this is 0.30`);
  - `namespace` is `Odoo::Pack::<Name>`;
  - `series` is a list.
- A pack's operations have names `<name>.<op>` (for example `crm-page.lead`), so they never clash with core's. A clash between two packs is refused, naming both.

## Loading

- **Config:** `pack_dirs` (colon list) in an ops config, or `ODOO_OOM_PACK_DIRS`. Each entry is a directory holding pack directories. The default is the installed `/usr/share/odoo-oom/packs` when `odoo-oom-packs` is installed, plus nothing else. `pack = a,b` limits which packs of those directories load; the default is all.
- **The registry** reads every `pack.yaml` in the configured directories and indexes each pack's operations, with a scan cached in the user's cache directory like perf-1's namespace index, keyed by pack version and file times. Packs load lazily, the operation asked for only.
- **Search roots:** the pack's `lib/` is added to `@INC` for that pack only when one of its operations loads. Its `behaviours/` and `profiles/` are added to the search roots after core's. A pack's behaviour file for a model core also lists is refused at load ("core lists hr.leave; a pack may not replace it"). A pack adds models and actions; it does not change core's.
- **`list`, `describe` and `matrix`** show pack operations with their pack and version. `doctor` reports each pack loaded, its version and its `oom_min`, and any refused pack with its reason.

## The contract and its lint

A pack may use only OOM's public interface. Write that list in the POD of a new `Odoo::Ops::Pack` module:
- `Odoo::Ops::Operation` and its documented methods;
- `Odoo::Ops::Plan`'s change kinds;
- `Odoo::Error`;
- the documented helpers in `Odoo::Ops` (`json`, `iso_time`);
- calling core primitives through the documented composition helper, if one is needed. Read how the stock pack composes, and expose only what a pack needs, documented.

A test lint (`t/` in core) reads every `packs/*/lib/**.pm` and fails on any `use` or `require` of an `Odoo::` module not on the list, or any call into a core module's `_private` sub.

## Testing a pack

`./scripts/run-tests.sh --pack <name>` runs that pack's `t/` with core's harness and fake. The full suite runs every pack's offline tests as well. Live tests in a pack are gated as core's are.

## Packaging

A new binary package `odoo-oom-packs` in `debian/control` (Depends on `libodoo-oom-perl` at the same version or newer, which a pack's `oom_min` narrows). It installs `packs/*` to `/usr/share/odoo-oom/packs/`, without each pack's `t/`. Lintian stays clean. `release.sh` builds and checks the three debs, and the clean-container smoke test installs `odoo-oom-packs` and lists the pack operations.

## The first pack: crm-page

- Copy the lab's `LzLab::Ops::Crm` into `packs/crm-page/` as `Odoo::Pack::CrmPage`: the pipeline, one lead, move stage, notes, new lead (the lab's set).
- Rewrite it to stand on the public interface and the new core primitives (record-1's `core.get`, `core.set` and `core.make`) where they already do the job. It keeps only what is CRM-page-shaped.
- Give it `pack.yaml`, tests (offline, plus a live test on 16 using demo16, not lzs16) and `CHANGES`.
- Do not change the lab's own files. Leave a note in `/srv/projects/odoo/oom/lazysite-oom-dev/inbox/` saying `crm-page` exists, how to point the extension at it (`pack_dirs`), and what differs from the lab's pack.

The extension's `odoo_packs` setting names namespaces today. A lazysite site that wants `pack_dirs` needs the extension to pass it. Note that in the inbox note for the sites agent, and in the report, as a lazysite item.

# Tests and documentation

- **Offline:** loading, refusals (oom_min, a clash, a core behaviour file replaced, a bad `pack.yaml`), lazy load, the lint (with a sabotaged pack that must fail it), `--pack`, `doctor`, `list`.
- **Live:** `crm-page` on 16, and the usual core files on 16, 18 and 19 and hr18 still green.
- **Docs:**
  - `docs/OPS.md`, a "Packs" section;
  - `docs/AGENT-GUIDE.md` at most one line, joined into an existing one (cap: 988 or fewer by `wc -l`);
  - a shipped `packs/README.md` stating the format and the contract;
  - `debian/changelog` bullets under the open 0.30 entry.
- State the behaviour as it stands, with no history (except each pack's own `CHANGES`).
