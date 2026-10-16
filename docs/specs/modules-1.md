---
title: "OOM is the shape of the installed modules: what is absent is not applicable here, never a failure"
subtitle: "From docs/reviews/hr18-survey-2026-10-16.md, section 5. Built after actions-1, whose behaviour files carry `module:`"
brand: plain
---

# Where this comes from

The owner: "ideally the oom will be the same shape as the modules, so with less modules, functions still work where applicable." The survey's section 5 lists where OOM is not: a missing module makes `doctor` fail, gives a `usage` error, blames the series, or calls a missing pack a config error.

This spec makes the absence of a module a stated fact everywhere: `not applicable here: module X is not installed`. It is never a failure, and the rest still works. It runs on the tree with actions-1 merged: behaviour files carry `module:` for a model and for each action.

Read first:
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- the survey, section 5;
- `lib/Odoo/Ops/Core/Doctor.pm`;
- `lib/Odoo/Ops/Core/Check.pm`;
- the profile loader and `profiles/stock/17.yaml`;
- `lib/Odoo/Ops/Behaviour.pm`;
- `lib/Odoo/Ops/Matrix.pm`, and `bin/oom-ops` (`list`, `describe`, `matrix`);
- `lib/Odoo/Ops/Mailing/Common.pm` (`ready`);
- the core read paths that say "Odoo has no model".

Write documentation as the behaviour stands, with no history.

# One fact, read once

OOM reads the installed modules once per run, from `ir.module.module` `state = installed`. It reads them only when a decision below needs them, and caches them in the context. A user who may not read `ir.module.module` gets the module checks as `info` with Odoo's text, and the operations run as if every module were present: Odoo's answer then decides.

# Where it applies

1. **A model from an absent module.** `core.read`, `core.import`, `core.skeleton`, `describe` and `core.action` of a model Odoo does not have are refused `not-applicable` with `model fleet.vehicle is not on this server: module fleet is not installed`. The module comes from the behaviour file, or the profile, when OOM knows it. When OOM does not know which module provides it, the refusal says `no model 'x' on this server (no installed module provides it, or this user may not read it)`. That is still `not-applicable`, exit 1, not `usage`. A model that exists but this user may not describe keeps Odoo's access text.
2. **Profiles.** A profile field or model can carry `module:`. Mark at least `stock.lot.expiration_date` with `product_expiry`, and check the other profiles for fields that come from optional modules. In `doctor` and `core.check`, a missing field whose module is not installed is `info` (`lot.expiration: not applicable here, module product_expiry is not installed`), not `fail`. A missing field whose module is installed, or that has no module, stays `fail`.
3. **A pack's own module.** A pack names the module it needs: `mailing` needs `mass_mailing`, `sale` needs `sale`, `purchase` needs `purchase`, `account` needs `account`, `stock` needs `stock`, `crm` needs `crm`. Where the module is absent, `doctor` says `info profile.<pack> not applicable here: module X is not installed`. The pack's operations are refused `not-applicable` with that reason before the series check, so `mailing.*` on hr18 names `mass_mailing`, not the series.
4. **A pack OOM does not have.** `core.check pack=hr` says `no hr pack: OOM has no profile for hr; core.read, core.import and core.action reach its models`, as `usage`. It is not a `config` error.
5. **`list`, `describe`, `matrix` with `--conf`.** With a config they read the instance's modules and mark each operation and each `core.action` method `applies` or `not applicable here (module X)`. Without a config they show everything, as now.
6. **`doctor`'s module probes.** They come from what the behaviour files and profiles name, not a fixed list. Show one line per module named, installed or not, as `ok`/`info`. Remove the fixed list if one remains.

Declare `not-applicable` (t/99), and add it to the guide's section 5 table: that one table edit is allowed.

# Tests and checks

- Offline: the fake with a module list, covering each of the six.
- Live:
  - `live-proof.sh hr18` with a test that runs `doctor` (no `fail` from `product_expiry`), `core.read model=fleet.vehicle` (`not-applicable`, names `fleet`), `mailing.lists` (names `mass_mailing`) and `list --conf` (HR actions apply, mailing does not);
  - `live-proof.sh 16` and `18` with `t/48`, `t/49`, `t/85` on 16, and `t/37-doctor-operator-live.t` on 16, so nothing changed where modules are present.
- `./scripts/run-tests.sh --summary`. `t/47` and `t/99` pass.

Docs: OPS.md, MAPPER-SPEC, TEST-RESULTS, and a `debian/changelog` bullet under `0.24 UNRELEASED` (append). On hr18 never change or delete an existing record.

# Also: the old "0 means empty" guards

`Odoo::Client` now gives an empty value as `undef` (primitives-10). The CRM, Mailing, Documents and Comms packs still carry their own guards that read `'0'` as empty, and would read a real `"0"` the same way. Remove them, and let `undef` mean empty. Run `t/85`, `t/83`, `t/49` and the CRM live tests on 16 after.
