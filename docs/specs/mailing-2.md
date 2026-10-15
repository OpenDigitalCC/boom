---
title: "Mailing, second pass: primitives only, with the try-out's asks"
subtitle: "Items 8, 9, 10, 18 of docs/use-cases/mailshot.md, mailing.delete and archive, and the test-before-send rule leaving the pack for the tools"
brand: plain
---

# Where this comes from

The try-out of 2026-10-15 (`docs/use-cases/mailshot.md`, "What the orchestrator needs from OOM") and the owner's ruling of the same day: OOM stays contained (the mapper, the operations as model primitives); workflow and business logic live in tools and helpers that use it, packaged on their own. The mailing pack built that morning (`docs/specs/mailing.md`) carried one business rule, `mailing.send`'s `require_test`, which belongs to the mailshot tool. This piece makes the pack a clean set of primitives and gives it what the try-out could not do.

Read first: `docs/specs/README.md`; `docs/specs/mailing.md`; every module under `lib/Odoo/Ops/Mailing/`, `profiles/mailing/16.yaml`, `t/42-mailing.t`, `t/lib/Odoo/Test/MailingFixture.pm`, `t/85-mailing-live.t`; the four friction items verbatim; and in the 16.0 source inside the container (`docker exec odoo-cluster-odoo16-a-1 cat /opt/odoo/custom/src/odoo/addons/mass_mailing/models/mailing.py`) the rendering path a test send takes (what the wizard calls to render `body_html` for one recipient, and whether any public method renders without sending), `unlink` and `active` on `mailing.mailing`, and the trace model's ids.

# The rule leaves the pack

`mailing.send` drops `require_test`. It sends (or queues) what it is given, refusing only what Odoo would refuse or what is plainly wrong (`not-draft`, `no-recipients`, `over-max`). Its documentation says: whether a mailing was tested first is a workflow rule, and `oom-mailshot` (the tools package) enforces it from the run registry. `t/42` and `t/85` lose the `untested` assertions; the run registry code that found the test run stays where the tool can reach it (`Odoo::Ops::Runs->find(op => 'mailing.test', param => { mailing => $id }, since => $write_date, state => 'applied')` or the equivalent, as a documented method, if it is not one already).

# email= on subscribe (item 8)

`mailing.subscribe` takes `email` (one address or a comma-separated list) in every mode as an alternative to rows: each becomes a row with `email` and no name. For `subscribe` mode a new contact made from `email` alone gets its name from the local part (the plan note says so); for `unsubscribe` and `remove` the row only needs to match. `rows`, `records` and `email` together refuse by name.

# Trace ids and a preview (item 9)

`mailing.status --set traces=1` rows carry `id` (the trace), `mail_id` (`mail_mail_id`, absent once Odoo deleted the mail), `contact_id` (`res_id` when the model is `mailing.contact`) and the datetimes they already have. The status report's `fields` block explains each.

`mailing.preview` (read): `mailing` (id, required), `email` or `contact` (optional: a recipient to render for; default the first reachable subscription). Returns `subject`, `from`, `reply_to`, `html` and `text` as close to what Odoo sends as the 16.0 source allows over RPC: read the source and record in MAPPER-SPEC 9 which method renders for one recipient (if `mail.render.mixin`'s rendering is only reachable through private methods, the fallback is: `body_html` with the unsubscribe anchor rewritten the way `mailing.py` rewrites it for that recipient and with the tracking image and tracked links described as placeholders, and `text` derived as Odoo's `html2plaintext` would, with the report saying `rendered_by: oom` instead of `rendered_by: odoo`). The read also returns the URLs an agent needs: `unsubscribe_url` for that recipient and, after a send, `tracking_url` (the `/mail/track/<mail id>/...` image) when the trace's mail still exists. Never sends anything.

# The text part (item 10)

`mailing.create` adds a plan note: the unsubscribe anchor is rewritten in the HTML part only; Odoo derives the text part from the HTML at send time and the raw `/unsubscribe_from_list` URL stays in it (16.0, proved by the try-out). MAPPER-SPEC 9 gets the row. No hold: nothing the author can do about it in the body.

# One shape for status (item 18)

`mailing.status` returns `rows`, one per mailing, and each row holds its own `traces` (list) and `queue` (list of `{ state, count, failure_reason? }`) when asked for; `queue_due` stays at the top (it is per instance, not per mailing). No map keyed by id strings.

# Deleting and archiving (the ruling)

The owner's position, assumed on 2026-10-15 and open to change: a sent mailing is the record of what went out and is kept. So:

- `mailing.delete` (write): `mailing` (id). Plans an `unlink` of a mailing in `draft` or cancelled-back-to-draft state (bucket `delete`, before-image, reversible by the runner's undo of an unlink as far as it can recreate the record: say in the docs that the recreated mailing has a new id); a mailing in `in_queue`, `sending` or `done` holds (`sent-kept`: "a sent mailing is kept as the record of what went out; archive it with mailing.archive") and the hold names the traces and the contacts they point at.
- `mailing.archive` (write): `mailing` (id), `active` false (bucket `archive`, reversible); `restore` by `--set active=1`. Read operations take `archived=1` to include archived mailings, as `mailing.lists` does.

# Tests and documentation

Offline `t/42-mailing.t` extended (email= in three modes, trace ids, preview with both rendering paths as the fixture allows, status shape, delete and the `sent-kept` hold, archive and restore); live `t/85` extended on 16 (preview against a real mailing before and after a send; delete a stamped draft; archive the stamped sent mailing and restore it; and now the try-out's own leftover: mailing 24 stays as it is, do not touch it). Docs: `docs/OPS.md` (the mailing section), `docs/use-cases/mailshot.md` steps that change (the run-book stays the user's view; the tool piece will add its own), MAPPER-SPEC 9, TEST-RESULTS, `debian/changelog` under `0.13 UNRELEASED` (open at the top; other pieces add their own bullets in parallel). `matrix.yaml` gains rows for `mailing.preview`, `mailing.delete` and `mailing.archive` (live on 16 with the test and date, refused 17 to 20), or `t/43` fails.

# Out of scope

The mailshot tool itself (`oom-mailshot`, the tools package piece), profiles for 17 to 19, A/B tests and campaigns.
