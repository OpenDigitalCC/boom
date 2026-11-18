---
title: "hrlab-46: OOM's HR live tests run on an instance OOM owns"
subtitle: "an OOM-owned Odoo 18 instance with the HR and payroll modules replaces a client project's instance in the live and release proofs"
brand: plain
---

Read first: `docs/specs/README.md`; `scripts/live-proof.sh` and `scripts/release-proof.sh` (the `hr18` stages and `SKIP_HR18`); the live test files that name `hr18` (`grep -l hr18 t/*.t packs/*/t/*.t`); `docs/AGENT-GUIDE.md` and `docs/OPS.md` wherever they name hr18; `/srv/projects/odoo/hosting/odoo-cluster/README.md` on `instance-add`, and `bin/odoo-instance.sh` (no arguments prints its verbs: `module-install`, `user-add`, `user-set-password`, `user-list`).

# Why (owner, 17 November 2026)

OOM's release proof ran stages against `hr18.localhost`, an instance a client project owns, with a test login and key that project manages. When that key died, OOM's release stopped. The owner: "why does the release depend on client implementation, that is a bug". A component's live and release proofs run only on instances the component owns, made fresh, with logins the component makes. After this piece OOM names no client instance anywhere in its scripts, tests or shipped documents.

# H-1: the instance

Make `oomhr18.localhost` on the local cluster (`/srv/projects/odoo/hosting/odoo-cluster/bin/odoo-cluster.sh instance-add oomhr18.localhost odoo18 oomhr18 <modules> --force`; `--force` skips the DNS check for a `.localhost` name; the verb answers `JOB <id>` with `--job`, otherwise it runs in the foreground: allow it the time). It is a fresh database with no demo data (the cluster initialises every database with `--no-demo`; that stays), nothing copied from any other instance: a test that needs records (employees, contracts, structures, projects) makes them under its stamp, as the other live tests do. Its modules: what the demo instances carry (crm, sale_management, account, hr_expense, contacts, portal, stock, sale_stock, product_expiry, stock_account) and every module the HR live tests check for with `installed(...)`: `hr`, `hr_contract`, `payroll`, `payroll_account`, `hr_holidays`, `hr_expense_invoice`, `hr_expense_cancel`, `hr_timesheet_sheet`, `hr_timesheet_time_control_begin_end`, `project_timesheet_holidays`, `hr_attendance`, `hr_attendance_rfid`, `hr_dms_field`, `mass_mailing`, and any further module a test that ran on hr18 needs (read each test's skips). The OCA modules come from the odoo18 stack's custom addons (`odoo-cluster.sh addons-list odoo18` shows what is linked); a module the stack lacks is reported, not added to the stack. `module-install` restarts the odoo18 pool: never while another live run is in progress on 18.

Its credentials, in `/srv/projects/odoo/oom/tmp/` (git-ignored, mode 0600, never printed):

- `ops-oomhr18.conf`: the administrator, `credential = password`, a password you set with `odoo-instance.sh user-set-password oomhr18.localhost admin password-file=<a 0600 file you write and delete>`, in the shape of `ops-local18.conf` (same `ssl_ca_file`, `allow_writes = 1`, `approval`);
- `ops-oomhr18-key.conf`: a stamped test login made the way the hr18 one was (find how in `docs/` and `t/`: `oom-accounts` with the administrator config, the login's groups as the HR tests need, an API key file of mode 0600), in the shape of the hr18 key config.

Record the instance (domain, modules, how its logins were made, never a secret) in `docs/specs/README.md`'s live instances table and in `docs/TEST-RESULTS.md`.

# H-2: the proofs point at it

- `scripts/live-proof.sh`: the named instance becomes `oomhr18` (reading `ops-oomhr18.conf` and `ops-oomhr18-key.conf`); `hr18` is no longer a name it knows.
- `scripts/release-proof.sh`: its HR stages run on `oomhr18`; `SKIP_HR18` and every hr18 line go; the header comment says the HR stages run on OOM's own instance.
- Live tests: every `hr18` in `t/` and `packs/*/t/` becomes the OOM instance (names in skip messages, comments, config lookups).

# H-3: the tests on the new instance

Run every live test that ran on hr18 on `oomhr18` (`./scripts/live-proof.sh oomhr18 <files>`, and `t/60-hr-coverage-live.t` as the release proof runs it, with `LIVE_AS_ADMIN=1` set inside the script, not on your command line). Include `t/179-delete46-live.t`: its payslip, payslip batch and timesheet blocks have never run live.

A test that passed on hr18 only because of that instance's own configuration or data (for example record rules made by hand there, `ir.rule` 477 to 480 locking a done payslip with an entry, or records only that instance held) is rewritten to make what it needs under its stamp, or, where what it proved is that instance's configuration rather than Odoo's or the OCA modules' behaviour, the assertion is dropped and the report says which and why. Behaviour files keep their dated hr18 evidence lines as history (they are true records of what was run where); add a new evidence line for each fact re-proved on `oomhr18`, and change the payslip, payslip batch and timesheet `delete` evidence from "not run live" to the run that proved it.

# Documents

`docs/specs/README.md` (live instances table: `hr18` row replaced by `oomhr18`), `docs/AGENT-GUIDE.md` and `docs/OPS.md` wherever they name hr18 as OOM's instance (history in `debian/changelog` stays), `docs/TEST-RESULTS.md` (an entry for the runs), `debian/changelog` (a bullet under the open 0.46 entry).

# Finish condition

As in `docs/specs/README.md`, plus: `grep -rnw hr18 scripts/ t/ packs/*/t/` finds nothing (whole word: `oomhr18` contains the string); `./scripts/release-proof.sh` ends `release-proof: PASS` with no skipped stage. If a stage fails for a reason outside this piece, report it with its log path and leave it.
