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

# Chunked send (owner, 2026-10-20)

Odoo 16 sends a whole mailing at once, in slices of `mail.batch_size` (default 500) within one run. Odoo 18 queues a mailing to more than `mail.mail.force.send.limit` (default 100) recipients, but its scheduler runs the mail queue up to 10 times in a row and then reschedules it as soon as possible, so the queue still drains without a pause. Neither keeps under a mail server's hourly limit. `mailing.mailing.action_send_mail(res_ids)` is public on both and sends only the recipients given; Odoo then works out who remains from the traces (`_get_remaining_recipients`). Check that from the source on both series and record it.

- **`mailing.send chunk=N`.** Sends the next N of the mailing's remaining recipients (the same remaining set Odoo computes), and reports how many it sent and how many remain. The mailing stays `sending` until none remain, then is `done` as Odoo sets it. Without `chunk`, it behaves as today.
  - The plan names the N recipients' count and the remaining count.
  - The apply reads the new traces back.
  - It is planned, approved and applied like `mailing.send`.
  - Odoo must not send the rest on its own in the meantime. If a mailing put `in_queue` would be picked up by Odoo's queue job, the chunked path leaves the mailing in a state the job does not take, and says which, with the source.
- **`oom-mailshot drip --chunk N --every MINUTES [--until done]`.** Repeats `chunk` until no recipient remains, waiting between chunks.
  - It is meant to run under the caller's own timer: a cron line or a systemd timer, given in the docs, with `--once` sending one chunk and exiting.
  - It never sends two chunks closer together than `--every`, even if run twice at once: a lock in the tool's state directory.
  - On 16, an SMTP disconnect mid-chunk leaves the rest of that chunk `outgoing`. `drip` reports it (mail-37's `still_to_go`) and does not send the next chunk until it has gone, or a person says so.
- **Tests.** Offline: chunk counts, remaining, the lock, the stop on `still_to_go`. Live on demo16 and demo18: a stamped mailing to 25 contacts in chunks of 10. Show that 10, then 10, then 5 reach the catcher, that nothing else leaves in between (read the traces after each chunk and again after the mail queue job has run), and that the mailing ends `done`.
