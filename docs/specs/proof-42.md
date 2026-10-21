---
title: "proof-42: a release proof that is green when nothing is wrong"
subtitle: "Every release run since 0.38 has carried the same known failures, so a green run needed a reader. Each file gets the config and gates it needs, and a check the login may not make is said, not failed"
brand: plain
---

Read first: `docs/specs/README.md`; `scripts/live-proof.sh`; `tmp/live-041.sh` in the main checkout (the 0.41 runner, untracked); the logs it wrote, `/srv/projects/odoo/oom/tmp/live-041-proof16.log`, `-proof18.log` and `-proofhr18.log` (failures listed in each "Test Summary Report").

# P-1: t/90 and t/93 get their config

Under `./scripts/live-proof.sh 16` (and 18, hr18) both die with `cannot read api_key_file /srv/projects/odoo/dispatch-reconciliation/tmp/odoo-api-key` and no plan: they fall back to an old default config path. Make `live-proof.sh` export the series' live config (`tmp/live-local<S>.conf`, as `docs/specs/README.md` names it) under the variable these files read, and make both files skip with the reason (never die without a plan) when the config or its key file cannot be read. `t/93` is the JSON-2 test: on a series without `/json/2` (16, 18) it must skip saying so, as its own checks allow.

# P-2: the accounting gates and the report session in live-proof

`live-proof.sh` sets every gate a release needs: add `ODOO_OOM_LIVE_ACCT40=1`, and for a series run `ODOO_OOM_LIVE_REPORT_CONF` pointing at `tmp/ops-session<S>.conf` when that file exists. `t/153-acct40-live.t` then takes its session from `ODOO_OOM_LIVE_REPORT_CONF` for the core.mail send on 18 (rendering needs a web session) when its ops config is a key config, so the 18 send is proved in the one run. Keep the present skip only when no session config is given.

# P-3: hr18 t/60, checks the login may not make

As the stamped test login on hr18, `t/60-hr-coverage-live.t` fails 7 checks in the shift-planning part (`generate_shifts applied` answers `Odoo Server Error: False`; tests 153-156, 158-160 in `tmp/live-041-proofhr18.log`). With `LIVE_AS_ADMIN=1` they pass. Find from the module's source (hr18's custom addons; `./scripts/cluster.sh src` and `find`) what generating shifts needs: a group, or a right on a model. Before that part, the test asks with `core.has_groups` (or a read of the model) whether the login has it. Without it, the part is skipped with a `diag` naming the group and saying it is proved by `LIVE_AS_ADMIN=1`. With it, the part runs as now. A check that fails for another reason still fails.

# P-4: one runner in the repository

Add `scripts/release-proof.sh`: the 0.41 runner made a committed wrapper. It runs the offline suite, then for 16 and 18 `live-series.sh` and `live-proof.sh` with every live test and the crm_page live test, the credit and recon pack live tests, then hr18 (key login, then t/60 as admin), and shop16. It logs to `tmp/proof-<version>-*.log` (the version from `debian/changelog` line 1) and prints one line per step with its exit. It ends with `release-proof: PASS` or `release-proof: FAIL` and the failing files by name. No network beyond the local cluster; no inline expansion in the commands it prints.

# Tests and documentation

- Run `./scripts/release-proof.sh` in full from the worktree. It must end PASS. If a failure remains that is not one of the above, report it with its log lines; do not hide it.
- `docs/specs/README.md` (the release step names `release-proof.sh`), `docs/AGENT-GUIDE.md` section 10 only if a line can be replaced (it is at its cap), and `debian/changelog` under the open 0.42 entry.
