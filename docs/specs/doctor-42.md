---
title: "doctor-42: tls.chain judges expiry against the certificate's own lifetime"
subtitle: "A short-lived certificate (Caddy's internal CA: 12 hours) is not near expiry because it has under a day left"
brand: plain
---

Read first: `docs/specs/README.md`; `lib/Odoo/Ops/Core/Doctor.pm` (`_default_tls_probe`, `_tls_chain`); `t/37-doctor.t`; the doctor section of `docs/OPS.md` and `docs/AGENT-GUIDE.md` (read only: it is at its cap).

# What happens

`tls.chain` warns when the leaf has under 14 days left, and states the time in whole days. On the local cluster the proxy is Caddy with its internal CA: every leaf lasts 12 hours and Caddy renews it at about a third of its life left (checked 21/10/2026 on the cluster's proxy log). So the doctor always reads "(0 days)" and warns, and the doctor exits 1 on that warn alone, on a healthy server.

# D-1: the rule

- The probe also returns `not_before` (epoch), read like `not_after`.
- Lifetime = not_after - not_before; left = not_after - now.
- `fail` when left is below 0 (expired), as now.
- `warn` when left is below a sixth of the lifetime: ACME clients renew at about a third left, so under a sixth means renewal is overdue. For a 90-day certificate that is 15 days, close to the 14 used today.
- Otherwise `ok`.
- Without `not_before` (the probe could not read it), keep today's rule: under 14 days warns.

# D-2: the wording

- The time left in the unit that reads: hours (one decimal place under 10 hours) when under 2 days, else whole days. Example: `verifies; subject ...; expires 2026-10-22T01:04:15Z (8.2 hours left of a 12-hour certificate)`.
- A warn says why: `renewal is overdue: under a sixth of its lifetime is left`.

# Tests and documentation

- Offline in `t/37-doctor.t` through the injectable `tls` probe and `now`: a 12-hour leaf with 8 hours left (ok), with 1 hour left (warn), expired (fail); a 90-day leaf with 20 days (ok) and 10 days (warn); a probe with no `not_before` (the 14-day rule).
- Live: `oom-ops doctor` on `tmp/ops-local16.conf` and `tmp/ops-local18.conf` shows `tls.chain` ok with hours left.
- `docs/OPS.md` where tls.chain is described; `debian/changelog`: open an entry `libodoo-oom-perl (0.42) UNRELEASED; urgency=medium` above 0.41, trailer `Stuart Mackintosh <sjm@opendigital.cc>` with the current date from `date -R`. State behaviour as it stands; no `docs/AGENT-GUIDE.md` line.
