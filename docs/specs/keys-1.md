---
title: "API keys per person and for scheduled work: the facts proved and the path documented"
subtitle: "The owner's ruling of 2026-10-17: an Odoo API key can stand behind a lazysite sign-in for one person, and runs scheduled tasks; OOM covers both"
brand: plain
---

# Where this comes from

The owner expects that when someone leaves and their Odoo account is disabled, their API keys stop working too. On that basis a per-person API key is an acceptable credential behind a lazysite sign-in (option M3 of `/srv/projects/odoo/headless-projects/warehouse-app-plan.md`), and keys are the credential for scheduled tasks. OOM already:
- authenticates by key (`api_key_file`);
- takes a credential in memory (`Odoo::Ops::Context->new( credential => {...} )`, which lazysite uses);
- issues and rotates keys with a duration (`oom-accounts rotate --api-key`);
- reports a key's expiry (`oom-accounts probe`).

What is missing is the facts proved live, and the two uses documented as paths a caller can follow.

Read first:
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- `lib/Odoo/Ops/Credential.pm`;
- `lib/Odoo/Ops/Context.pm`;
- `lib/Odoo/Tools/Accounts.pm` (rotate, probe, handover);
- `lib/Odoo/Ops/Core/User.pm`;
- `lib/Odoo/Ops/Trail.pm` (the actor);
- Odoo's `res.users.apikeys` (`_check_credentials`, `_generate`, expiry, the scheduled clean-up) for 16, 17, 18 and 19 in the cluster's images.

A sibling spec, session-2, changes `lib/Odoo/Transport/Session.pm`. Do not edit that file.

# Facts to prove, on 16, 18 and 19 (and hr18)

For each one, write the answer as a row in `docs/MAPPER-SPEC.md` section 9, with the series, the date and the test. Read the source first, then prove it live with a stamped user:

1. **A key of an archived user** (`active = false`) is refused, and in Odoo's words.
2. **A key of a user who is active again** works again, or not.
3. **A key of a user whose groups are removed** still authenticates, but is refused at the model. That is Odoo's rights doing its work.
4. **A key of a user with Odoo two-factor on** works for RPC.
5. **Key expiry:**
   - whether keys carry an expiry date on each series (16 has none, as far as the source shows);
   - what an expired key is answered;
   - whether Odoo deletes expired keys on a schedule.
6. **Revocation:**
   - a key deleted by an administrator stops at once;
   - a key deleted by the user themselves stops at once;
   - a session already open by password is not affected by a key's deletion.
7. **What a user can read of their own keys** (name, scope, expiry, creation date), and what an administrator can read of others'. This decides what OOM can report without the key itself.

# What OOM adds

- **The refusal says why.** When Odoo refuses a key, the `credential` fault adds the fact OOM can read. With an administrator config, `oom-accounts probe` reads whether the login is archived or the key expired. The plain refusal says only what Odoo said, plus a `fix:` naming `oom-accounts probe`. No guess.
- **`core.whoami` reports the login's own keys**, when the user may read them (fact 7): names, scope and expiry, never a key value. It also reports which credential this context uses (`api_key`, `password`, `session`).
- **A key in memory.** `Odoo::Ops::Context->new( config => ..., credential => { api_key => ..., login => ... } )` is documented in its POD as the way a calling program runs as a person whose key it holds. It is already lazysite's path. The key is never logged (test it), and the audit's `login` is that person.
- **Scheduled work.** `docs/OPS.md` gains a section "Scheduled runs". It is a path, not a scheduler: OOM runs no timer.
  - The config: a dedicated login, a key file with a duration, `approval = none` or `self`, `audit_log`, and `audit_required = 1` recommended.
  - Stamping the actor: `--actor scheduled:<job>`, or `ODOO_OOM_ACTOR`.
  - What the caller checks afterwards: the exit status, `runs --state`, and the audit lines.
  - Rotating the key before it expires with `oom-accounts rotate --api-key`.
  - What happens when the key expires mid-schedule: the refusal, as above.
  - A live test runs a plan, apply and revert in that shape, with a key and `approval = none`, and asserts the audit's actor.

# Tests

- **Offline:**
  - the key in memory never appears in output, journal or audit;
  - `whoami`'s keys block, with values absent;
  - the refusal's `fix:` line.
- **Live:** a new file covering facts 1 to 7 and the scheduled shape, on 16, 18, 19 and hr18. Stamp the users and keys, and remove them at the end.
- `./scripts/live-proof.sh` on each series with the new file and the usual files.

# Documentation

- `docs/OPS.md`: "Scheduled runs", the key in memory, and `whoami`'s keys.
- `docs/AGENT-GUIDE.md`: at most two lines (cap 990).
- `docs/MAPPER-SPEC.md` section 9: the seven facts per series.
- `debian/changelog`: bullets under the open entry.
- State the behaviour as it stands, with no history.
