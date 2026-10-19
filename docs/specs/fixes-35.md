---
title: "fixes-35: live tests that depend on the instance, not on OOM"
subtitle: "The environment faults left from the 0.33 and 0.34 live proofs"
brand: plain
---

Read `docs/PURPOSE.md` and `docs/specs/README.md` first.

Three live failures are the test instances, not OOM. Each test must assert what OOM does whatever the instance holds, or seed what it needs under its stamp. Find the cause from the error before changing anything; record each cause in `docs/TEST-RESULTS.md`.

# F-1: t/91 on demo16 (an outgoing mail server exists now)

`t/91-comms-live.t` line 90 expects the composed mail in state `exception` ("no outgoing server, nothing leaves"); demo16 now has a working outgoing server (the cluster's mail catcher), so the mail is `sent`. The test reads which outgoing servers the instance has (`ir.mail_server`, active) and expects `sent` or `exception` accordingly, saying in a diag which it saw. Do not add or remove a mail server on the instance.

# F-2: demo18 refuses any partner create (`county_id`)

A partner create on demo18 fails on a field `county_id`. Find what declares it (`ir.model.fields` for `res.partner`, the module that owns it, its state), and why a create fails (a required field, a broken compute, a half-installed module). Then:
- if it is an instance fault (a half-installed or broken module), fix the instance with `/srv/projects/odoo/hosting/odoo-cluster/bin/odoo-instance.sh` (upgrade or uninstall the module; demo18 is disposable), and say what you did;
- if it is a module legitimately installed, the tests that create partners on 18 still pass and OOM's behaviour file for `res.partner` on 18 records the fact.

Never write SQL to the database. Never restart the shared db container. Rerun the 18 live set (`./scripts/live-series.sh 18` and `./scripts/live-proof.sh 18 t/*live*.t`) after.

# F-3: t/36 and t/48 on hr18 under the API-key login

On hr18 `live-proof.sh hr18` hands the files the key config of the stamped test login `td34-hr18-test`. `t/36` and `t/48` fail there. Find the cause from the errors:
- where the file needs a right the test login does not hold, the file says so in a skip naming the right, or `live-proof.sh` runs it with `LIVE_AS_ADMIN=1` (as t/60 is), whichever matches what the file proves;
- where it is OOM's fault, fix OOM.

Do not widen the test login's rights.

# Finish

`./scripts/run-tests.sh` green; the live runs named above pass on the instances named; `debian/changelog` bullets under the open 0.35 entry; `docs/TEST-RESULTS.md` entries. Run live sets one at a time, never two series at once.
