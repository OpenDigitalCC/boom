---
title: "Build specifications"
subtitle: "What an implementing agent needs to know before touching this repository"
brand: plain
---

# Purpose

Each file beside this one specifies one piece of work filed against OOM and accepted into `docs/PLAN.md`. This file holds what every piece shares: the conventions, the test harness, the live instances, the documentation that must change with the code, and the finish condition. Read it in full before starting a specification. Where a specification and the code disagree, the code is the truth and the specification says what to change; where a specification is silent, follow the nearest existing operation.

Read `docs/PURPOSE.md` before this file. OOM is a layer that exposes Odoo outside Odoo, with thin helpers; the calling program runs the workflow. A spec that would make OOM decide for the caller, predict what Odoo will refuse, or guess about the server is out of scope: fix the missing or wrong fact instead, or say in the guide how the caller does it. When a spec asks for a decision like that, build the fact and report the rest. Do not build the decision.

The record of the guide-only try-outs is `docs/tryouts.md`. Specs written before the shipped documents were rewritten name its sections as sections of `docs/use-cases/mailshot.md`. The shipped documents state OOM as it stands and keep no history; history is in `debian/changelog` and the try-out record.

# The repository

`/srv/projects/odoo/boom`, branch `main`, Perl 5.36. Rules that bind every change:

- Plain packages with `use feature qw(signatures)`; no Moo, no Moose, no new CPAN dependencies without a line in `debian/control` (Depends or Recommends) and a reason in the commit.
- Errors are `Odoo::Error->throw( kind => ..., message => ... )`; kinds in use: `usage` (a caller's mistake), `config` (a file or mapping is wrong), `fault` (Odoo said no), `transport`, `refused` (with `code`). A refusal names the thing by name.
- British English in prose; no em-dashes; code comments say why, not what.
- Nothing is printed that is a secret; nothing is pushed; `tmp/` is git-ignored and holds live configs and keys.
- Commit on your branch with a message in the house shape (a summary line, a blank line, paragraphs saying what and why) and the trailer `Assisted-by: Claude Sonnet 5.5`. Never `Co-Authored-By`. Commit messages go through a file: write `tmp/commit-msg.txt`, then `git commit -F tmp/commit-msg.txt`.

# The operations layer

`perldoc lib/Odoo/Ops/Operation.pm` is the contract. An operation declares `op_name`, `summary`, `pack` (a profile pack or `undef`), `params` (typed: str int bool json list path; `required`, `default`, `help`), `read_scope` and `write_scope` (logical model names from the profile, or physical dotted names); the guard refuses any call outside the declared scope, so declare honestly. A read operation implements `report`, a write operation `plan`. Both run under `run`.

A plan (`Odoo::Ops::Plan`) is a list of changes added with `$plan->add(%change)`. A change carries `bucket`, `action` (`create`, `write`, `unlink`, `call`, `custom`, `skip`, `hold`), `key`, and for writes `model`, `id`, `vals`, `before` (the before-image, compared at apply so a stale plan is refused), `reason`. A `call` carries `method`, `ids`/`id`, `args`, `kwargs` and optionally `verify => { model, fields, ids? }`. A `custom` change carries `kind` and `handler` (the op name) and is applied by the operation's `apply_custom($class, $client, $change)`, which returns `{ id, after, returned }` - `after` undef means not verified. A create may carry `unique_by` (a field re-checked at apply so a record made since planning is reused) and `readback` (fields to read back). Buckets must sum to `input_count` (`feedback: buckets sum`); every held row has a reason a person acts on. `$plan->note($text)` adds a line.

`Odoo::Ops::Runner->apply($ctx, $plan, dir => $dir)` is the only writer: refuses without `allow_writes = 1`, refuses a stale plan, journals every change, reads back, stops at the first failure. `revert_plan` undoes creates and writes from a journal. The stock operations show the `custom` pattern (`Odoo::Ops::Stock::Transfer`).

Profiles (`profiles/<pack>/<series>.yaml`) map logical names to physical fields per series; `$self->profile`, `$p->field(model => logical)`, `$p->to_logical`. Behaviours (`behaviours/<model>/<series>.yaml`, `Odoo::Ops::Behaviour`) record what a model does when touched; every plan is annotated with them.

# Tests

- Offline: `t/NN-name.t` against `t/lib/Odoo/Test/FakeOdoo.pm` (a strict fake: only a real boolean means empty, domains with `| & !`, `=ilike`, `=like`, `in`, `child_of` is not supported, `read_group` in the 16 shape, one2many creates point back at their parent when the field declares `relation_field`). Stock tests use `t/lib/Odoo/Test/StockFixture.pm`, which moves quants on `button_validate` and refuses a package put in two places. Add behaviour to the fake when a test needs it; keep it strict. The whole suite: `./scripts/run-tests.sh` (must stay green).
- Live: gated test files, never run by accident: `t/95`-`t/99` take `ODOO_OOM_TEST_CONF=<live conf>`; `t/94` and `t/96` take `ODOO_OOM_OPS_CONF=<ops conf>` plus `ODOO_OOM_LIVE_STOCK=1` / `ODOO_OOM_LIVE_IMPORT=1`. Follow that shape for new live tests: a test seeds what it needs under a fresh stamp and asserts on that. The wrappers in `scripts/` (section 10 of `docs/AGENT-GUIDE.md`) run as `./scripts/<name>` from the worktree root with nothing around them: `run-tests.sh --summary` for the offline suite, `live-proof.sh 16 [t/file...]` for the mailing and mailshot live tests (it finds the main checkout's config when the worktree has no `tmp/`). The release step is `./scripts/release-proof.sh`, run once from the worktree after the offline suite passes: it runs the offline suite and every live proof on 16, 18, oomhr18 and shop16, logs to `tmp/proof-<version>-*.log`, prints one line per step and ends `release-proof: PASS` or `release-proof: FAIL` with the failing files.
- A live claim in a document names the series, the date and the test or run that proved it. An unprobed series is written as not probed, never assumed.

# Live instances

Disposable Odoo instances on the odoo-cluster of the tenant machine aidev-ctr-1 (since 10 December 2026; the ai-dev cluster no longer serves them). Each is `https://<name>.aidev-ctr-1.aidev-lan.lab.hps` on port 443, behind the tenant's Caddy; the CA is `/srv/projects/odoo/hosting/tmp/ctr1-ca.pem` (`ssl_ca_file` of every config; the configs before the move are kept beside them as `<name>.aidev`). The instances are `demo16`, `demo17`, `demo18`, `demo19` (database `demo19`), `oomhr18`, `shop16`, `shop18` and `lab18`. The mail catcher (Mailpit) is `https://mail.aidev-ctr-1.aidev-lan.lab.hps`: `live-proof.sh`, `live-series.sh` and `release-proof.sh` set `ODOO_OOM_MAILCATCHER` to it and `SSL_CERT_FILE` to the CA, so the tests' HTTP::Tiny verifies the certificate (set either to use another). No hosts line is needed on ai-dev: the names resolve. They were brought in with `instance-import --mode rehearse` (neutralised, a new database uuid and secret, the catcher as the outgoing mail server), so a login's password or API key is that of the instance before the move, except the administrator's: the import sets a new generated administrator password (kept on the host, never returned), so it was set again to the one the configs name: `dispatcher-run --input-json <0600 file> odoo aidev-ctr-1 odoo-instance user-set-password <domain> admin` (the `live-admin<series>.key` files hold that password; they are no API key rows). Every cron is off after the import (`odoo neutralize`): switch on the ones a test needs (`Mail: Email Queue Manager`, `Mail Marketing: Process queue`, on the shops `payment: post-process transactions`). The ops configs carry no `mailcatcher` key (the tests of the case without a catcher need it absent); the live tests that read the key fall back to `ODOO_OOM_MAILCATCHER`, which the proof scripts set. All with crm, sale_management, account, hr_expense, contacts, portal, stock, sale_stock, product_expiry, stock_account installed. Configs are absolute paths (a worktree has no `tmp/`):

```datatable
columns: Series | ops config | live config | Reachable
widths: 1.5cm | X | X | 3.5cm
bold: 1
---
16 | `/srv/projects/odoo/boom/tmp/ops-local16.conf` | `/srv/projects/odoo/boom/tmp/live-local16.conf` | yes
17 | `/srv/projects/odoo/boom/tmp/ops-local17.conf` | `/srv/projects/odoo/boom/tmp/live-local17.conf` | yes
18 | `/srv/projects/odoo/boom/tmp/ops-local18.conf` | `/srv/projects/odoo/boom/tmp/live-local18.conf` | yes
19 | `/srv/projects/odoo/boom/tmp/ops-local19.conf` | `/srv/projects/odoo/boom/tmp/live-local19.conf` | yes
oomhr18 | `/srv/projects/odoo/boom/tmp/ops-oomhr18-key.conf` (the API key of a stamped login made with `oom-accounts`; `ops-oomhr18.conf` is the administrator's password config and `live-proof.sh oomhr18` hands it to the files that need a session) | none | yes
shop16 | `/srv/projects/odoo/boom/tmp/ops-shop16.conf` (the administrator's; the role configs are `ops-shop16-<role>.conf` in the same directory) | none | yes
shop18 | `/srv/projects/odoo/boom/tmp/ops-shop18.conf` (the administrator's; the role configs, the service login's password and API key are 0600 files in `/srv/projects/odoo/boom/tmp/shop18-secrets/`) | none | yes
```

The cluster is driven through the HPS dispatcher (`/srv/projects/hps-tenant/dispatcher/dispatcher-run odoo aidev-ctr-1 <entry> <verb>`), not by the `odoo-cluster/bin` scripts on ai-dev.

`oom-ops run <op> --conf <ops conf> --set k=v` plans; `oom-ops apply --conf <ops conf> --plan <plan.json>` applies. Everything on these instances may be written, created or installed (`/srv/projects/odoo/hosting/odoo-cluster/bin/odoo-instance.sh module-install <domain> <modules>` installs a module and restarts the slot; domains `demo16.aidev-ctr-1.aidev-lan.lab.hps`, `demo19.aidev-ctr-1.aidev-lan.lab.hps` (19), `demo17.aidev-ctr-1.aidev-lan.lab.hps`, `demo18.aidev-ctr-1.aidev-lan.lab.hps`). `oomhr18.aidev-ctr-1.aidev-lan.lab.hps` is OOM's own Odoo 18 for the HR stages: made fresh with `odoo-cluster.sh instance-add oomhr18.aidev-ctr-1.aidev-lan.lab.hps odoo18 oomhr18 <modules> --force` (no demo data), modules the ten above plus hr, hr_contract, payroll, payroll_account, hr_holidays, hr_expense_invoice, hr_expense_cancel, hr_timesheet_sheet, hr_timesheet_time_control_begin_end, project_timesheet_holidays, hr_attendance, hr_attendance_rfid, hr_dms_field and mass_mailing, then the modules the former hr18 tests check for (purchase, the helpdesk_mgmt modules, hr_payroll_document, hr_expense_tier_validation, hr_holidays_public, hr_shift, resource_booking, hr_appraisal_oca, hr_recruitment, hr_recruitment_survey, hr_course, document_page_approval, hr_contract_update_overtime, hr_contract_renew, hr_timesheet_sheet_autodraft, hr_employee_document), and l10n_us_crm_county, which other databases of the odoo18 pool carry: its Python adds county_id to a list crm shares across every database a worker serves, so a database of the pool without it fails every crm.lead create with "county_id" (keep it installed); its administrator password was set with `odoo-instance.sh user-set-password` from a 0600 file and its stamped test login `oomhr18-test@oom.example` is made with `oom-accounts provision` as the administrator (the groups of the administrator but base.group_portal and base.group_public; a password and an API key into 0600 files under `tmp/oomhr18-secrets/`). `ops-oomhr18-key.conf` names the password file as its `api_key_file`, as the other local configs do, because the tests that open a web session as the login need a password (an API key does not open one). Added to the modules above, for the tests that skip or fail without them: purchase, helpdesk_mgmt, helpdesk_mgmt_sla, helpdesk_mgmt_stage_validation, hr_payroll_document, hr_expense_tier_validation, hr_holidays_public, hr_shift, resource_booking, hr_appraisal_oca, hr_recruitment, hr_recruitment_survey, hr_course, document_page_approval, hr_contract_update_overtime, hr_contract_renew, hr_timesheet_sheet_autodraft, hr_employee_document. The company has an email, the login and the administrator an email, and an outgoing mail server to the catcher; the login has an employee. Nothing else is a target: no production instance, no clone, no other project's credentials.

`shop18.aidev-ctr-1.aidev-lan.lab.hps` is OOM's own Odoo 18.0 for the shop pack (`docs/specs/shop18-48.md`): made fresh with `odoo-cluster.sh instance-add shop18.aidev-ctr-1.aidev-lan.lab.hps odoo18 shop18 website_sale,website_sale_stock,sale_management,sale_stock,stock,delivery,account,payment,product_expiry,stock_account,contacts,portal,auth_signup,payment_stripe,l10n_uk --force` (no demo data, no `crm`, so no `l10n_us_crm_county`; `payment_stripe` is installed, and the seed sets its provider to test mode with placeholder keys marked as such: nothing calls Stripe from this host), its administrator's password set with `odoo-instance.sh user-set-password` from a 0600 file, and seeded by `perl scripts/shop-seed.pl --name shop18 --keys-dir /srv/projects/odoo/boom/tmp/shop18-secrets` (shop16 by `scripts/shop16-seed.pl`, which calls the same script). Its service login `svc.shop18@shop.example` was made with `oom-accounts provision` and holds Sales User, Contact Creation and Billing, and the seed adds it to "OOM: read payment providers" (the read-only group on `payment.provider` that `pay.record` needs, pay-48 S-6). The seed also makes the provider's journal and method line and turns on Odoo's post-processing cron. Without `--keys-dir` the seed writes new customer passwords. The pay tests run on it with `ODOO_OOM_LIVE_PAY=1 ODOO_OOM_OPS_CONF=<tmp>/ops-shop18.conf ODOO_OOM_PAY_DIR=<tmp>/shop18-secrets`. The live refund to Stripe is proved on the explore platform with Stripe sandbox keys, never here (the owner, 30/11/2026). The shop tests run on it with `ODOO_OOM_SHOP_NAME=shop18 ODOO_OOM_OPS_CONF=<tmp>/ops-shop18.conf ODOO_OOM_SHOP_DIR=<tmp>/shop18-secrets`. A shop is disposable: nothing else is a target.


Series facts already known are in `docs/MAPPER-SPEC.md` section 9 - read it before probing; add a row for every new fact with the evidence grade.

# Documentation that changes with the code

- `docs/OPS.md`: a section (or a paragraph in the existing one) for every new operation or parameter, in the voice of the file.
- `docs/TEST-RESULTS.md`: an entry per live run, with counts and findings.
- `docs/MAPPER-SPEC.md` section 9: a row per series fact.
- `debian/changelog`: a bullet under the open entry at the top (append after the existing bullets; do not change the version line).
- POD on every new module in the shape of its neighbours.

# Finish condition

The piece is done when: the offline suite is green; the live runs the specification names have passed on the reachable series and are recorded; the documents above are updated; everything is committed on the branch; and the final report names the commits, the counts, every finding, and anything the specification asked for that could not be done and why. Do not widen the piece; file what you notice beyond it as a note in the report.
