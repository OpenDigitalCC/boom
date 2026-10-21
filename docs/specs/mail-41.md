---
title: "mail-41: slices of one part, each scheduled in Odoo's queue"
subtitle: "From inbox/2026-10-20-scheduled-slices-of-a-mailing-part.md (the marketing session; the owner's rule: batching only through Odoo's scheduler, with no agent connected)"
brand: plain
---

Read first: the filing; `docs/PURPOSE.md`; `docs/specs/README.md`; `docs/specs/mail-37.md` (country parts, `mailing.partition`); the mailing pack (`lib/Odoo/Ops/Mailing/`, `docs/OPS.md` mailing sections, `docs/use-cases/mailshot.md`); `odoo-oom-tools`' mailshot tool (`prepare`, `partition`).

# The rule this keeps

Every mail leaves from Odoo's own queue at a time set in advance. Nothing in OOM or the tool runs later: each slice is its own draft mailing, scheduled and queued with `mailing.send` (no `now`), and Odoo's mass-mailing cron sends it. The caller chooses N, the first time and the interval; OOM supplies the cut points and checks coverage.

# What Odoo does (read from its source; prove live on 16 and 18)

- A list mailing's recipients at send time are the `mailing.contact` records its stored `mailing_domain` gives then (`_get_remaining_recipients`), less those with a trace. The domain is recomputed only when the lists change, so a clause written after the lists stays until the send.
- Odoo domains have no modulo, so a slice is a contact id range: `('id', '>=', from)` and `('id', '<', before)`.

# S-1: `mailing.partition` gives slice cut points

New parameter `slices` (an integer N, at least 1) on `mailing.partition`, with the parts as today or with no parts (the whole lists as one part). For each part, the recipients Odoo's domain gives now, in id order, cut every N. The answer adds, per part, `slices`: `[{ n, from_id, before_id, count, first_email, last_email }]`.

- The first slice has no `from_id` and the last no `before_id` (both open), so a contact made after planning falls in the last slice and every contact of the part is in exactly one slice.
- `slices_note` says so, and gives the last slice's headroom (N less its count). Contacts added before the send can take it over N; the plan for that slice shows the count at plan time only.
- `addresses_in_several_parts` is extended to slices: an address held by contacts in two slices gets two mails, as across parts.

# S-2: `mailing.create` takes a slice clause

`slice` = `{ from_id, before_id }` (either may be absent, not both), with or without a country filter. The domain written is the lists' default AND the country clause (as M-1) AND the id clause. The plan shows the clause in words ("contacts 1 to 4,812 of the part", the ids) and the recipient count Odoo's own domain gives at plan time. Apply reads back `mailing_domain`; a rewritten domain is reported. Refused, `usage`: `from_id` not below `before_id`; a mailing that is not to lists.

# S-3: the tool prepares the slices

`oom-mailshot prepare --parts FILE --part NAME --slices N --first "YYYY-MM-DD HH:MM:SS" --every MINUTES` (with `--list`, subject and body as today):

- Runs `mailing.partition` with `slices=N` first and refuses unless the parts cover the lists once (as today).
- Makes one draft per slice: the same subject, lists, body and country filter, with its slice clause and its schedule (`--first` plus k times `--every`), named "SUBJECT [part NAME, slice k of m]" in OOM's own record only; the subject the recipient sees is unchanged.
- One plan for all slices: each slice's clause, recipient count and schedule; `max` applies per slice.
- `--yes` queues each slice with `mailing.send` (no `now`). Without it, the drafts are made and the plan prints the `mailing.send` line for each.
- `mailing.status` already lists each slice with its `state`, `queue_due` and `still_to_go`; the tool's `status` groups them under the part.

# Tests and documentation

- Offline against the fake: cut points, open ends, a contact added after planning lands in the last slice, an address on two contacts in two slices, the clause written and read back, the refusals.
- Live on demo16 and demo18: a stamped list of about 30 contacts across two countries; two parts, `--slices 7`; each slice's recipient count against Odoo's `search_count` with its stored domain; one contact added after planning reaches the last slice; the slices queued with a schedule in the future, then cancelled (`mailing.cancel`), so nothing is sent; or one slice sent to the cluster's catcher only. Remove what the test made.
- `docs/OPS.md`, `docs/use-cases/mailshot.md`, `debian/changelog` under the open 0.41 entry. State behaviour as it stands.
- Never touch office.example.com or any config outside the main checkout's `tmp/`.
