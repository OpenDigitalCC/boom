---
title: "perf-53: key-only logins for services"
subtitle: "From perf-52 (docs/TEST-RESULTS.md, 2026-12-01): Odoo cannot clear a password, but a login with two-factor on is held to its API key over RPC and skips the ~1 s password hash. The owner, 01/12/2026: connection and service logins never have a human using them, so they need no interactive access"
brand: plain
---

Read first: `docs/specs/README.md`; the perf-52 entry of `docs/TEST-RESULTS.md` and its `docs/MAPPER-SPEC.md` section 9 rows (the check order, two-factor's `_rpc_api_keys_only`, what two-factor breaks); `lib/Odoo/Ops/Core/User.pm` (actions `totp`, `api-key`, `api-key-revoke`; perf-52's `expiration`); `lib/Odoo/Ops/KeyCost.pm`; `lib/Odoo/Tools/Accounts.pm` and `bin/oom-accounts` (`provision`, `probe`, `rotate`; `two_factor` in the accounts file); `docs/OPS.md` "Speed".

# The ruling

The owner, 01/12/2026, on connection and service logins: they hold an API key for service operations and never have a human using them, so they need no interactive access.

boom calls that state **key-only**. Its mechanism is Odoo's two-factor switch:
- boom enables TOTP with a random secret;
- it confirms the secret once, and keeps no copy;
- nobody ever holds a code.

Odoo then:
- accepts only the API key over RPC, skipping the password hash (measured: a cold check on 18 falls from 0.9–1.2 s to 19–114 ms);
- refuses web sign-in.

The word "two-factor" stays out of the operator's way: the state is key-only.

# K-1: `core.user` action `key-only`

- **`key-only: on`** for a login that holds an API key and has a password file (the identity check needs it).
  - It turns two-factor on through the existing `totp` path. The secret is generated, used once and never written anywhere: not a file, not a plan, not a journal.
  - It holds `no-key` when the login holds no key, and `two-factor-on` when it is already on, which is `unchanged`.
  - The plan says what it makes impossible: web sign-in, and minting a key without an administrator.
  - It cannot be reverted except by `key-only: off`.
  - Name the series where `auth_totp` is installed. Where it is not, the action is refused `not-applicable`, naming the module.
- **`key-only: off`.** An administrator turns two-factor off. This needs an administrator config with `credential = password`, as perf-52 found. Hold `admin-password-needed` otherwise.
- **Reporting.** `oom-ops doctor`'s `auth.key_cost` reports a key-only login as `ok (key-only)` where the state can be read through the public API (`totp_enabled` on `res.users` as administrator, or the user's own read). Fall back to the timing perf-52 built.

# K-2: rotating a key-only login's key, one plan

`api-key` (and `oom-accounts rotate`) on a key-only login is one run:
1. turn two-factor off, as administrator;
2. mint the new key (honouring `duration` or `expiration`);
3. revoke the old key, where the row asks;
4. turn two-factor on again, with a fresh secret, never kept.

If a step fails, the apply stops, and the journal says exactly which state the login is in. Re-running the same plan finishes it: every step reads the login's state first and is idempotent. Test the failure at each step offline.

# K-3: `oom-accounts provision`: key-only by default for connection and service logins

- The accounts file gains a field naming an account's use. Check what the file has now and reuse it if a field already serves. The values are `person`, `connection` and `service`. A login with no use stays as today, which keeps existing files working.
- **`connection` and `service` end key-only by default:**
  - provision creates the login, sets its password, mints its key, then turns key-only on;
  - `key_only: off` in the file opts out.
- **`person`** never gets key-only.
- `oom-accounts probe` reports key-only, or warns about a key login that still pays the hash: perf-52's key-cost line.
- `oom-accounts handover` lists key-only logins as "API key only; no web sign-in".
- Document it in the tools guide and `docs/OPS.md`.

# Proof

**Offline:**
- the action's plans and holds;
- the rotate sequence, including a failure at each step and the re-run;
- the provision default and the opt-out;
- doctor and probe lines;
- that the secret never appears in any file the run writes.

**Live on lab18:**
- use the copy login perf-52 made, `lab-keyonly@lab18.local`, and make fresh copies (`lab-*@lab18.local`) as needed;
- prove on, rotate under key-only, off, and provision of a new `service` account;
- measure a cold check before and after, as perf-52 did.

**Live on 16 or 19** where `auth_totp` is installed.

Do not change the lab's own logins. The BOOM Lab owner adopts key-only with these tools.

The full offline suite passes with each JSON encoder.

# Documentation

- `docs/OPS.md`: key-only, the cost it removes, rotation.
- The tools guide.
- `docs/AGENT-GUIDE.md`: a row for every new refusal code.
- `docs/MAPPER-SPEC.md`: any new series fact.
- `docs/TEST-RESULTS.md`.
- `debian/changelog`: a new 0.53 UNRELEASED entry on top. 0.52 is being released now.

# Out of scope

- Clearing a password: Odoo offers no public way.
- SQL of any kind.
- Changing Odoo or the cluster.
