---
title: "mail-38: the mailing pack on Odoo 18"
subtitle: "Owner, 2026-10-20: add mailing on 18 (the owner now focuses on 16 and 18)"
brand: plain
---

Read first: `docs/PURPOSE.md`; `docs/specs/README.md`; the mailing pack as it stands on 16 (`lib/Odoo/Ops/Mailing/`, `profiles/mailing/16.yaml`, `behaviours/mailing.*`, `docs/OPS.md` mailing sections, `docs/use-cases/mailshot.md`); `docs/specs/mail-37.md`; the mailshot tool (`lib/Odoo/Tools/Mailshot.pm`); the live tests `t/83`, `t/85`, `t/139` and `t/37-doctor-operator-live.t`.

# What to do

1. **Install `mass_mailing` on demo18.** The OOM agent does this before you start. Its slot also serves hr18, and the install restarts it, so don't install anything yourself.
2. **Survey 18 against 16.** Cover:
   - `mailing.mailing`, `mailing.list`, `mailing.contact` (with `country_id` and its subscription model), `mailing.trace` and `mail.mail` on 18;
   - the send path, the unsubscribe and opt-out routes and their tokens, `mailing_domain` and its default;
   - the blacklist, and the mass-mailing group.

   Record every difference in `docs/MAPPER-SPEC.md` section 9, with evidence grades.
3. **Add `profiles/mailing/18.yaml` and `behaviours/mailing.*/18.yaml`.** Every mailing operation, including mail-37's, should work on 18 or refuse with `not-applicable`, naming why. Do not refuse a whole operation because one field differs: map the field.
4. **Make the mailshot tool work on 18.**

# Tests

- Offline: the 18 shapes in the fake, for every mailing operation.
- Live on demo16 and demo18:
  - `t/83`, `t/85`, `t/139` and `t/37-doctor-operator-live.t` pass on both.
  - Mail goes only to the cluster's mail catcher.
  - The unsubscribe link works on 18.
  - Remove what the tests made.
- Run live one series at a time.

# Documentation

- `docs/OPS.md` and `docs/use-cases/mailshot.md`: say 18 where they say 16.
- `docs/TEST-RESULTS.md`.
- `debian/changelog`, under the open 0.38 entry.
- No `docs/AGENT-GUIDE.md` line; it is at its 988-line cap.
- State behaviour as it stands.
