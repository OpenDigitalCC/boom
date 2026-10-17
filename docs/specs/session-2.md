---
title: "Odoo's two-factor step through the session transport"
subtitle: "The owner's ruling of 2026-10-17: Odoo-centric sign-in, one Odoo login per person whatever the interface, with Odoo's own TOTP as the second factor (option M1 of /srv/projects/odoo/headless-projects/warehouse-app-plan.md)"
brand: plain
---

# Where this comes from

`Odoo::Transport::Session` exchanges a login and password for Odoo's web session. For a user with Odoo's two-factor authentication (`auth_totp`) on, Odoo accepts the password but opens no session until the authenticator code is given at `/web/login/totp`. Today the transport dies with a fault, and lazysite's extension refuses such accounts by name (`two-factor`, 403). lazysite asked OOM for a distinct fault for this case (SM747 slice B).

The owner ruled on 2026-10-17:
- sign-in is Odoo-centric, with one Odoo login per person for every interface;
- a person who shares a signed-in device stays responsible for what is done under their login;
- the second factor is Odoo's own TOTP, completed through OOM.

lazysite will ask for the code in its sign-in dialog (filed there as L4).

Read first:
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- `lib/Odoo/Transport/Session.pm` (`authenticate`, `post_form`, cookies, `_classify` in lazysite's `Lazysite::Odoo::Session` for what the caller reads);
- `lib/Odoo/Ops/Totp.pm` and `lib/Odoo/Ops/Core/User.pm`'s `totp` action (enrolment, used here to make a two-factor test user);
- `lib/Odoo/Ops/Context.pm` (the session credential);
- Odoo's `auth_totp` controllers and `res.users` `_mfa_url` / `_totp_check` for 16, 17, 18 and 19, in the cluster's images.

# What the transport does

1. **`authenticate($db, $login, $password)`** of a user whose password is right but who needs a second factor:
   - does not die as a plain fault;
   - returns `{ second_factor => 'totp', pending => 1 }`;
   - keeps the half-open session's cookies, so the next step continues it.

   A wrong password stays the `credential` fault it is now.
2. **`complete_totp($code, remember => 0|1)`** finishes the sign-in. It:
   - reads the TOTP form;
   - posts the code with the form's CSRF token through `post_form` (on 18 and 19 this is `/web/login/totp`; read each series' route and fields, do not assume them);
   - reads the session back (`/web/session/get_session_info`);
   - returns the identity as `authenticate` does for a one-factor user.

   A wrong code is a fault of the new category `second-factor`, with Odoo's words. The pending session stays open, so the caller can ask again. Odoo's own rate limit on codes is Odoo's: OOM does not count tries.
3. **`remember => 1`** asks Odoo to trust the device: the checkbox Odoo's own form offers, which sets Odoo's trusted-device cookie. The transport returns that cookie's name and value to the caller as `trusted_device` and never stores it. A later `authenticate` given `trusted_device => VALUE` sends it, and Odoo skips the code if it still trusts the device. When Odoo no longer trusts it, the answer is again `second_factor => 'totp'`. Whether to offer this on a shared device is the caller's decision.
4. **A pending session not completed** ends with the transport (no persistence). The caller carries `session_id` and the pending flag if the code is asked for in a later request, as lazysite will. `resume_pending(session => SID)` builds a transport that can take `complete_totp`.

# Context and audit

- An `Odoo::Ops::Context` with a session credential whose sign-in needs the second factor dies with `kind => 'fault'`, category `second-factor-required`, and a `fix:` line. The fix says the caller asks the person for their Odoo authenticator code and completes the sign-in with `complete_totp`. This is the distinct fault lazysite asked for.
- The audit (audit-1) records the sign-in as now, plus `second_factor: totp` and the outcome of the code step. The code, the password and the trusted-device value are never logged.

# Tests

- **Offline:** the TOTP step against a fake HTTP server in the shape of each series' form, covering:
  - right code;
  - wrong code, then right code;
  - remember, and the trusted-device cookie on a later sign-in;
  - an expired pending session;
  - the new fault categories;
  - nothing secret in the audit.
- **Live on 16, 18 and 19 (and hr18)**, with a stamped test user given TOTP through `core.user`'s `totp` action. The code is computed by `Odoo::Ops::Totp` from the secret the enrolment returns, and the secret is kept in a 0600 file under `tmp/` and removed. Cover:
  - sign-in to `second_factor`;
  - `complete_totp`;
  - a read as that user;
  - wrong code;
  - remember;
  - sign-out.

  Remove the user at the end.
- `./scripts/live-proof.sh` on each series with the new file and the usual files.

# Documentation

- `docs/OPS.md`: the session transport section describes the two steps, the fault categories and `trusted_device`.
- `docs/AGENT-GUIDE.md`: at most two lines (cap 990 lines).
- `docs/MAPPER-SPEC.md` section 9: a row per series for the TOTP route, its fields and the trusted-device cookie.
- `debian/changelog`: bullets under the open entry.
- State the behaviour as it stands, with no history.
