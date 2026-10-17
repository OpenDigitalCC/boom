---
title: "cred-1: a credential change with nothing stored (password and two-factor)"
subtitle: "The owner's ruling of 2026-10-17 on the lab finding O-6: a non-journalled operation, applied at once, storing and echoing nothing, audited by name and outcome only"
brand: plain
---

# Where this comes from

An app's preferences page cannot change a password or turn on two-factor through OOM's plan model. The plan and its journal are written to disk, so the old and new passwords would be kept at rest. `res.users.change_password` is also a model method: actions-4's `on: model` can now call one, but the plan would still store the arguments.

The owner ruled: a narrow operation, applied at once, storing and echoing nothing, audited by name and outcome only. **Password change and two-factor only.**

Read first:
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- `lib/Odoo/Ops/Core/User.pm` (its `totp` action and `reset-take`, which already avoid echoing secrets);
- `lib/Odoo/Ops/Totp.pm`;
- `lib/Odoo/Transport/Session.pm`;
- Odoo's `res.users.change_password` and `auth_totp`'s enable and disable wizard and identity check (`res.users.identitycheck`) per series.

# What to build

`core.credential`, an operation of a new kind, `immediate`.
- **It is never planned to disk**, and it has no run folder, journal or plan file. It runs as the person, on their own session or credential: you change your own password, not someone else's.
- **Actions:**
  - `change-password`: the old password and the new one, given on stdin as two lines or by the caller in memory (a library call); never as `--set` values, which would sit in shell history. It calls Odoo's own `change_password(old, new)` as the user.
  - `totp-enable`: the current password (Odoo's identity check) and the code from the authenticator, after OOM returns the secret and the provisioning URI once, to the caller only, for the person to scan. This is Odoo's own enable wizard path, as `core.user`'s `totp` action does for provisioning.
  - `totp-disable`: the current password through Odoo's identity check.
- **What it answers:** what is now true, read back where Odoo allows (two-factor on or off) and Odoo's answer for a password change. It never answers any secret, except the TOTP secret and URI at the one point the person must see them.
- **The audit records** `event: credential`, the action, the login and the outcome: never a value, and not the length of one.
- **Refusals in Odoo's words:** a wrong old password, a password Odoo's policy refuses, a wrong code.
- **lazysite** calls it through the library (in memory) for its preferences page. The command-line form exists for an operator at a terminal.

A change to the runner is not needed: the operation is a separate kind, run by its own path. If `Odoo::Ops::Operation` needs a flag (`immediate => 1`) so that `oom-ops run` and the registry treat it rightly, add it with the minimum change.

# Tests

- **Offline:** nothing written to disk (the test watches the runs and cache directories), nothing echoed (stdout, stderr, audit), each action, and each refusal.
- **Live on 16, 18 and 19 (and hr18):** a stamped user changes their password, and the new one signs in while the old one does not; turns two-factor on with a computed code and signs in through OOM 0.27's TOTP step; turns it off. Remove the user at the end.

# Documentation

- `docs/OPS.md`: "Credential changes".
- `docs/AGENT-GUIDE.md`: at most one line (cap 990).
- `debian/changelog`: bullets under the open 0.29 entry.
- State the behaviour as it stands.
