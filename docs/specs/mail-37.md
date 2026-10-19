---
title: "mail-37: a list mailing to one region of its lists"
subtitle: "From inbox/2026-10-19-mailing-to-one-region-of-its-lists.md (the marketing session; the owner's ruling of 2026-10-19: every Xi mailing in three regional parts)"
brand: plain
---

Read first: the filing; `docs/PURPOSE.md`; `docs/specs/README.md`; the mailing pack (`lib/Odoo/Ops/Mailing/`, `docs/OPS.md` mailing sections, `docs/use-cases/mailshot.md`); `odoo-oom-tools`' mailshot tool; `behaviours/mailing.mailing/16.yaml`, `mailing.contact`.

# What Odoo 16 does (read from its source; prove live)

`mailing.mailing.mailing_domain` is stored and writable (`readonly=False`), computed from the model's default domain when the lists change. For a list mailing (`mailing_model_name = mailing.list`) the recipients are `mailing.contact` records matching it, and the default is the lists' contacts (`list_ids in contact_list_ids`) with the blacklist clause. `mailing.contact` has `country_id`. Unsubscribe works from the mailing's lists as for any list mailing, whatever the domain holds. Changing the lists recomputes the domain, so the filter is written after the lists.

# M-1: a country filter on a list mailing

- `mailing.create` (and the mailshot tool's create) take `country_in` or `country_not_in`, a list of ISO country codes (one of the two, not both). `country_not_in` also takes the contacts with no country (the "every other country, and every contact with no known country" part).
- The domain written is Odoo's default for the lists, AND the clause on `mailing.contact.country_id` (`in`, or `| ('country_id','=',False) ('country_id','not in',ids)`). The plan shows the clause in words and the number of recipients Odoo's own domain gives at plan time (a `search_count` of `mailing.contact` with the domain, as the person).
- An unknown code is refused, `usage`, naming it. Codes are resolved through `res.country`.
- Apply reads back `mailing_domain` and the recipient count; a domain Odoo rewrote is reported, not hidden.
- The filter is on the contact's own country. A contact's linked partner is not consulted (a list contact need not have a partner).

# M-2: setting contacts' country in bulk

`mailing.contact_country`: rows (`email`, `country` as ISO code), from a CSV or JSON rows file like `mailing.subscribe`. For each row, the list contacts with that email (case-insensitive) get the country. Buckets: `set`, `same` (already that country), `no-contact`, `unknown-country`, `ambiguous` (an email on more than one contact with different countries now: held, named). Planned, approved and applied as every mailing write; reverted to the before value.

# M-3: the parts cover every contact once

`mailing.partition` (read): given the lists and the parts (each a name and `country_in` or `country_not_in`), it reports for each part its recipient count, and for the whole: contacts of the lists (after the blacklist), contacts in no part, contacts in more than one part, with up to 20 emails of each problem. With `--check` it exits non-zero when any contact is in no part or in two. The mailshot tool runs it before scheduling the parts of one mailing and says so in the plan.

# M-4: a mailing `done` with mail still to go

`mailing.status` (and `watch --until done`) report, for a mailing Odoo calls `done`, its traces still `outgoing` and in `error` (and `exception` mail), counts and the first few emails. `watch --until done` waits until none is outgoing, or says why it stopped. Document what the filing saw (an SMTP disconnect ends Odoo 16's queue run; the rest waits for the next run of the mail queue cron) in `docs/OPS.md` as a fact of 16, with the evidence grade.

# Tests and documentation

- Offline: M-1 to M-4 against the fake.
- Live on demo16 (and 18, 19 where the mailing pack runs; `mass_mailing` is not installed on 19): a stamped list of contacts across countries and none; three parts; the partition check; a mailing per part created, never sent (or sent only to the cluster's mail catcher); the recipient counts against Odoo's; an unsubscribe through a part's link opts the contact out of the list. Remove what the test made.
- `docs/OPS.md`, `docs/use-cases/mailshot.md`, `docs/MAPPER-SPEC.md` section 9, `debian/changelog` under the open entry, no `docs/AGENT-GUIDE.md` line. State behaviour as it stands.
- Never touch office.example.com or any config outside the main checkout's `tmp/`.
