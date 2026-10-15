---
title: "Mailing, third pass: the three primitives the mailshot tool had to work around"
subtitle: "write_date on status rows, a read of the blacklist, and deleting contacts and lists outright"
brand: plain
---

# Where this comes from

The tools-package build (2026-10-15, `docs/specs/tools-package.md`) reported three primitives it needed and did not have: `send` has to know when a mailing was last written to apply the tested-since rule, and no read returns it, so the tool opened its own read-only scope on `mailing.mailing`; no read lists `mail.blacklist` rows, so `cleanup` finds them only through contacts and misses a stamped row with no contact; nothing deletes contacts or lists outright, so `cleanup` can only revert this registry's own `mailing.subscribe` journals. The owner, the same day: "add those three primitives now." The ruling of the day holds: these are model primitives; the tool keeps the rules.

Read first: `docs/specs/README.md`; `docs/specs/mailing.md`, `mailing-2.md`, `tools-package.md`; `lib/Odoo/Ops/Mailing/Status.pm`, `Blacklist.pm`, `Delete.pm`, `Subscribe.pm`; `lib/Odoo/Tools/Mailshot.pm` (the three work-arounds, to be replaced); `t/42-mailing.t`, `t/46-mailshot-tool.t`, `t/83-mailshot-tool-live.t`, `t/85-mailing-live.t`; the runner's inbound-reference listing (`lib/Odoo/Ops/Runner.pm`, from `docs/specs/runner-fixes.md`) because a delete of a contact must say what points at it.

# write_date on status rows

`mailing.status` rows carry `write_date` and `create_date` (Odoo's, UTC, as the other datetimes) with their one-line meanings in the `fields` block. `Odoo::Tools::Mailshot` reads `write_date` from the status row and drops its private scope.

# A read of the blacklist

`mailing.blacklisted` (read): `email` (one, or a comma-separated list; a filter by normalised email), `contains` (a substring, for a stamp), `archived` (bool, include removed rows), `limit` (default 200). One row per `mail.blacklist` row: `id`, `email`, `active`, `created`, `reason` (the last message on its thread posted by `mailing.blacklist`, when there is one; read the 16 model and `mail.message` to find where the reason went, since `mailing.blacklist` posts it there), and `contacts` (the `mailing.contact` rows with that normalised email, as `{ id, name }`). `Odoo::Tools::Mailshot`'s cleanup uses it and so finds a stamped row with no contact.

# Deleting contacts and lists

`mailing.delete` grows beyond mailings. Exactly one of `mailing`, `contact` (ids, comma-separated), `email` (addresses, matched on normalised email), `list` (names or ids) is given; two together refuse by name. For contacts: one `unlink` per contact in bucket `delete` with its before-image, including its subscriptions (they cascade: say so in the behaviour file and in the plan's effects); a contact that `mailing.trace` rows point at (the trace's `res_id` with model `mailing.contact`) still deletes but the change carries the effect ("N traces of mailing M keep the email and lose the contact"), as the runner does for a revert. For lists: one `unlink` per list in bucket `delete` with its before-image; its subscriptions cascade (effect: the contacts stay, their subscription rows go); a list that a mailing still names in `contact_list_ids` holds (`in-use`, naming the mailings) unless `force=1`, in which case the plan's effect says the mailing will lose the list. An unknown id, email or list name holds (`unknown-contact`, `unknown-email`, `unknown-list`). The runner undoes an unlink by recreating from the before-image (new id); the change's `effects` say the subscriptions are not recreated unless the before-image carries them: carry them (`list_ids` on a contact, the subscription rows' `opt_out` for a list) so a revert restores the memberships, and prove it. `undo_custom` is not needed if plain `unlink` changes already revert through the runner; use plain changes.

`Odoo::Tools::Mailshot`'s cleanup uses `mailing.delete` with `email=<stamp match>` and `list=` for what its own journals do not cover, after the reverts, and reports what it deleted outright.

# Tests and documentation

`t/42-mailing.t` (status dates; blacklisted read with and without a contact, archived; delete of contacts with traces, of a list in use and forced, holds, and the revert restoring memberships), `t/46` and `t/83` (the tool using the three), `t/85` live on 16 (all three against demo16 under a fresh stamp; do not touch mailing 24, tryout-1015, live-test, OOMT or OOMM records). Buckets and holds declared on the operations (t/99 checks). `matrix.yaml` row for `mailing.blacklisted` (live on 16, refused 17 to 20). `docs/OPS.md`, `docs/use-cases/mailshot.md` where it names cleanup, MAPPER-SPEC 9 (where the blacklist reason lives; what cascades on a contact and a list unlink on 16), TEST-RESULTS, changelog bullet under `0.13 UNRELEASED`.

# Out of scope

Deleting mailings beyond drafts (ruled: kept and archived), merging duplicate contacts, anything on 17 to 19.
