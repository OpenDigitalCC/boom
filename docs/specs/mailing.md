---
title: "Mailing: lists, contacts, a mailshot, its test, its send and its progress"
subtitle: "A mailing pack over Odoo's own mass mailing, first on series 16, driven from outside by a person or an orchestrating agent through oom-ops"
brand: plain
---

# Where this comes from

The owner, 2026-10-15: "mailing list contacts and email shot. i would like the oom to enable management of the contacts, then to create a mailshot, that can then be tested and sent to the recipients, then through oom, check progress. first run on an odoo 16. this is something i want to try out first, and it will be orchestrated by a claude directly to the oom. it will likely create new feedback to optimise oom, and also how to develop mcp."

So the shape matters as much as the function: every step is one `oom-ops` command whose output a person or an agent reads and acts on, every write is a plan behind the approval gate, and the progress read tells the truth from Odoo's own counters. `comms.send` (`lib/Odoo/Ops/Comms/Send.pm`) is one-to-one follow-up through the composer and says itself that bulk marketing belongs in Odoo's mass mailing with its unsubscribe handling; this pack is that.

Read first: `docs/specs/README.md` in full; `lib/Odoo/Ops/Comms/Send.pm` and `lib/Odoo/Ops/Core/Import.pm` (rows from a Source, buckets, holds, `unique_by`); `lib/Odoo/Ops/Stock/Dispatch.pm` (the `custom` change with `apply_custom`/`undo_custom`); `lib/Odoo/Ops/Runs.pm` (the registry a later operation can consult); `profiles/crm/16.yaml` and `behaviours/crm.lead/16.yaml` for the shapes. Odoo's 16.0 source is inside the running container (`docker exec odoo-cluster-odoo16-a-1 cat /opt/odoo/custom/src/odoo/addons/mass_mailing/models/mailing.py` and the files beside it); read the model, the test wizard (`wizard/mailing_mailing_test.py`, model `mailing.mailing.test`, field `email_to`, method `send_mail_test`) and `data/ir_cron_data.xml` before writing a line.

# The instance

`demo16.localhost` (ops config `/srv/projects/odoo/oom/tmp/ops-local16.conf`) now has `mass_mailing` installed (with `mass_mailing_crm`, `mass_mailing_sale` and `link_tracker`, which Odoo installed alongside) and one outgoing mail server, `mailcatcher` (host `mailcatcher`, port 1025, no encryption): a Mailpit container on the cluster that keeps every mail any slot sends. Its inbox and JSON API are on the host at `http://127.0.0.1:8025` (`/api/v1/info`, `/api/v1/search?query=...`, `/api/v1/message/<ID>`); a live test proves delivery by asking it. Nothing leaves the host.

Facts from the 16.0 source, to be confirmed live and recorded in MAPPER-SPEC section 9:

- `mailing.mailing`: `subject`, `email_from`, `reply_to`, `body_html` (the body as sent; the editor keeps `body_arch`), `state` (draft, in_queue, sending, done), `mailing_model_id` (an `ir.model`; a mailing to lists uses the model `mailing.list`, and `mailing_model_real` is then `mailing.contact`), `contact_list_ids`, `schedule_date`, `sent_date`, and the computed counters `expected`, `scheduled`, `canceled`, `sent`, `delivered`, `opened`, `clicked`, `replied`, `bounced`, `failed`, `received_ratio`, `opened_ratio`. Actions: `action_put_in_queue` (draft to in_queue), `action_cancel` (back to draft), `action_send_mail` (sends to the remaining recipients now, creating `mail.mail` rows and traces), `action_retry_failed`, `action_test` (opens the wizard). `_process_mass_mailing_queue` is private, so over RPC the queue is pushed through the cron record `mass_mailing.ir_cron_mass_mailing_queue` and `ir.cron.method_direct_trigger`, which on 16 runs the job in the caller's request.
- The mass-mailing queue cron runs once a DAY and the mail queue cron (`mail.ir_cron_mail_scheduler_action`, `mail.mail.process_email_queue`) once an HOUR on this instance. A try-out cannot wait for either, so the pack must be able to push both.
- `mailing.contact`: `name`, `email`, `email_normalized`, `company_name`, `tag_ids`, `list_ids`, `subscription_list_ids`, `is_blacklisted`. `mailing.contact.subscription`: `contact_id`, `list_id`, `opt_out`, `unsubscription_date`. `mailing.list`: `name`, `active`, `contact_count`, `contact_ids`, `subscription_ids`. `mailing.trace`: `trace_status` (outgoing, sent, open, reply, bounce, error, cancel), `failure_type`, `email`, `mass_mailing_id`, `mail_mail_id`, `sent_datetime` and the open/reply/click datetimes (read the model for their names). `mail.blacklist`: `email`, `active`, created by an administrator over RPC (confirm).
- The body's unsubscribe link: Odoo 16 rewrites an anchor whose `href` is `/unsubscribe_from_list` into the recipient's own unsubscribe URL at send time (find the exact rewrite in `mailing.py`). A body without one goes out with no way to opt out.

# The pack

`profiles/mailing/16.yaml`: logical models `mailing`, `list`, `contact`, `subscription`, `trace`, `blacklist`, `mail`, `test_wizard`, with the fields above under logical names (`trace.status`, `mailing.counters.*`, and so on), so a later series only changes the profile. Series 17, 18 and 19 have no profile yet: every operation refuses them by name as not probed (and `docs/OPS.md` says so). Behaviours `behaviours/mailing.mailing/16.yaml` and `behaviours/mailing.contact/16.yaml`: what a create or an action does beyond the record (traces made, `email_normalized` computed, the blacklist consulted at send, the unsubscribe rewrite).

Ten operations, pack `mailing`, all under `oom-ops run mailing.<name> --conf <ops conf> --set k=v`; the write operations plan and apply through the runner and the approval gate like every other. Every held row names its reason; buckets sum to `input_count`.

## Reads

`mailing.lists` (`name` filter optional, `archived` bool): one row per list with `id`, `name`, `contacts` (the subscriptions), `subscribed` (not opted out), `opted_out`, `mailings` (mailings that use the list).

`mailing.contacts` (`list` by name or id, `email`, `name`, `opted_out` bool, `blacklisted` bool, `limit` default 200): one row per contact with `id`, `name`, `email`, `company`, `tags`, `blacklisted`, and `lists` as a list of `{ name, opt_out, since }`. Report shape `rows` + `fields` as the crm reads do.

`mailing.status` (`mailing` id, or `subject`, or neither for the latest 20; `traces` bool; `queue` bool): per mailing `id`, `subject`, `state`, `lists`, `schedule_date`, `sent_date`, and every counter (`expected`, `scheduled`, `sent`, `delivered`, `opened`, `clicked`, `replied`, `bounced`, `failed`, `canceled`, `received_ratio`, `opened_ratio`) exactly as Odoo computes them, plus `queue_due` (the next call of the two crons, so a reader knows why `in_queue` is not moving). With `traces`, one row per recipient (`email`, `status`, `failure_type`, `sent`, `opened`, `clicked`, `replied`, `bounced` as datetimes or absent). With `queue`, the `mail.mail` rows of this mailing by `state` with `failure_reason` where set. This is the read the owner called "check progress"; it must not invent a number Odoo does not hold.

## Contacts

`mailing.subscribe` (write): rows from a Source (`source`, `file`, `records` as `core.import` takes them) with `name`, `email`, `company` (optional), `tags` (optional list of names), into `list` (name or id; a missing list is created in the same plan when `create_list` is on, the default), in `mode` `subscribe` (default), `unsubscribe` (opt out, keeps the subscription) or `remove` (the subscription row goes). Matching is by normalised email (trimmed, lower-cased) against `email_normalized`; an input with the same email twice holds both after the first (`duplicate-in-input`); an email that is not one holds (`invalid-email`). Buckets: `list-create`, `contact-create` (with `unique_by` email), `contact-update` (name, company or tags differ; before-image), `subscribe`, `resubscribe` (was opted out), `already-subscribed`, `unsubscribe`, `already-unsubscribed`, `remove`, `not-subscribed`, `blacklisted` (held in subscribe mode: the contact is made or found but Odoo will never mail it; the hold says to use `mailing.blacklist` first if that is wanted), `invalid-email`, `duplicate-in-input`. `input_count` is the number of rows plus one when the list is created. A second run of the same file plans `already-subscribed` throughout. Tags are `res.partner.category` by name, created when absent (counted inside `contact-create`/`contact-update`, named in the plan note).

`mailing.blacklist` (write): `email` (one) or rows from a Source, `mode` `add` (default) or `remove`, `reason` (kept in the record's message, read the 16 model for where). Buckets `add`, `already-listed`, `remove`, `not-listed`, `invalid-email`. A removal archives (`active` false) so the revert restores it; an addition is a create.

## The mailshot

`mailing.create` (write): `subject` (required), `lists` (names or ids, at least one), `body_file` (a path to HTML) or `body` (a string; one of the two), `from` (`email_from`, optional: absent leaves Odoo's default), `reply_to` (optional), `schedule` (optional datetime, UTC, `schedule_date`). Plans one create in bucket `mailing-create` with `mailing_model_id` the `ir.model` of `mailing.list`, `contact_list_ids` set, `body_html` and `body_arch` both the given body, read back with `expected` so the plan shows how many will receive it. Refusals and holds: a list that does not exist (`unknown-list`, held); an existing mailing in draft with the same subject and the same lists (`exists`, held, with its id, so a re-run does not make two: pass `mailing=<id>` to update it instead); a body without an anchor whose `href` is `/unsubscribe_from_list` (`no-unsubscribe-link`, held; `allow_no_unsubscribe=1` lets it through and the plan note says so). With `mailing=<id>`: update that draft (`mailing-update`, before-images of the changed fields, or `unchanged`); a mailing that is not in draft refuses by name (`not-draft`).

`mailing.test` (write): `mailing` (id, required), `to` (list of addresses; default the connected user's email). One `custom` change (`kind` `test-send`) whose `apply_custom` creates the wizard `mailing.mailing.test` with `mass_mailing_id` and `email_to` and calls `send_mail_test`, then returns the `mail.mail` ids it produced and their states (read the wizard: on 16 it sends at once, and the subject it uses is to be recorded). Allowed while the mailing is draft or in_queue; refuses `done` by name. `undo_custom` holds: a test that went out cannot be recalled. The run is recorded in the registry as every run is; `mailing.send` reads it back.

`mailing.send` (write): `mailing` (id, required), `now` bool (default off), `require_test` bool (default on), `max` (default 500). Planning refuses by name when the mailing is not in draft (`not-draft`), has no remaining recipients (`no-recipients`), expects more than `max` (`over-max`), or when `require_test` is on and the run registry of this config (`Odoo::Ops::Runs` over `runs_dir`) holds no applied `mailing.test` run for this mailing id since the mailing was last written (`untested`: the refusal says which command to run). One `custom` change (`kind` `send`) carrying the counts seen at planning as the before-image (`expected`, `state`), so a mailing edited between plan and apply is stale. `apply_custom`: `action_put_in_queue`; with `now`, then `action_send_mail` and `mail.mail.process_email_queue`, so the mails reach the SMTP server in the same apply; returns the after-image (`state`, `sent`, `failed`, `scheduled`). Without `now` the mailing waits for Odoo's daily cron and the plan note says so, with the next call time. `undo_custom` holds: sent is sent.

`mailing.process` (write): `mailing` (optional id, informational), pushes the two queues now: one `call` change on the cron record `mass_mailing.ir_cron_mass_mailing_queue` (`method_direct_trigger`) and one on `mail.mail` (`process_email_queue`), both verified by reading the mailing's counters after. For a mailing that was queued without `now`, or to flush mails left `outgoing`. Not reversible, and says so.

`mailing.cancel` (write): `mailing` (id) in `in_queue` back to draft through `action_cancel` as a verified `call`; any other state refuses by name.

## Series discipline

Everything above is written for 16 from its source and proved live on 16. The operations consult the profile for every field and action name so that 17, 18 and 19 are a profile and a probe away; the agent does not write those profiles in this piece. MAPPER-SPEC section 9 gets a row for every 16 fact proved (the cron intervals, the unsubscribe rewrite, who may create a blacklist row, whether `method_direct_trigger` runs in-request, what the test wizard sends and under which subject, whether `email_from` may be left unset).

# The orchestration run-book

`docs/use-cases/mailshot.md`: the sequence a person or an agent follows with nothing but `oom-ops` and this document, in the voice of the other use-cases and kept generic (no customer, no real address: `docs/examples/mailing/contacts.csv` with a handful of `@example.com` rows and `docs/examples/mailing/newsletter.html` carrying the unsubscribe anchor):

1. `mailing.lists` and `mailing.contacts` to see what is there.
2. `mailing.subscribe` from the CSV into a list; `oom-ops approve`; `oom-ops apply`; `mailing.contacts` to confirm.
3. `mailing.create` with the HTML; approve; apply; `mailing.status` shows `draft` and `expected`.
4. `mailing.test` to one address; approve; apply; the catcher shows it (`curl http://127.0.0.1:8025/api/v1/search?query=subject:...` on this host) and that is the moment to read the mail as a recipient would.
5. `mailing.send now=1`; approve; apply; `mailing.status` shows `done` with `sent` equal to `expected`; with `traces=1` every recipient; the catcher holds one message per recipient.
6. What moves the counters afterwards: an open is a GET of the tracking image in the mail (`/mail/track/...` on the instance's base URL), a click is a GET of a tracked link, a bounce is a reply to the bounce alias, an unsubscribe is the link in the footer; the run-book shows the open through the catcher's copy of the mail so that `opened` is seen to move.
7. `mailing.status` for the record, and where the run registry keeps the whole trail (`oom-ops runs`).

The run-book ends with a short section "What the orchestrator needs from OOM", left as a list the try-out fills in: a place for the feedback the owner expects this exercise to produce.

# Tests and documentation

Offline `t/42-mailing.t` on the fake (teach it `mailing.list`, `mailing.contact`, `mailing.contact.subscription`, `mailing.mailing` with the state machine and counters, `mailing.trace`, `mailing.mailing.test`, `mail.blacklist`, `mail.mail`, `ir.cron`, keeping it strict): every bucket of `mailing.subscribe` in all three modes, the re-run that plans `already-subscribed`, the blacklist hold, `mailing.create` holds (`exists`, `no-unsubscribe-link`, `unknown-list`) and the update path, `mailing.send` refusals (`untested` against a registry with and without a test run, `not-draft`, `no-recipients`, `over-max`), the `now` path's calls in order, `mailing.status` with traces and queue, `mailing.cancel`, reverts of the reversible operations, and the series refusal for a profile that does not exist. Test files are executable (`chmod +x`).

Live `t/85-mailing-live.t`, gated like `t/94` (`ODOO_OOM_OPS_CONF` and `ODOO_OOM_LIVE_MAILING=1`) and taking `ODOO_OOM_MAILCATCHER` (default `http://127.0.0.1:8025`; `HTTP::Tiny` is enough): under a fresh stamp, subscribe five stamped `@example.com` contacts to a stamped list, create the mailing from the example HTML with the stamp in the subject, test it to a stamped address and find that message in the catcher, prove `mailing.send` refuses before the test and sends after it with `now=1`, find five messages in the catcher, read `mailing.status` with `traces=1` and `queue=1` and assert `sent` is 5 and every trace is `sent`; then fetch the tracking image URL out of one caught message through the instance's base URL (the ops config's `url` and `ssl_ca_file`) and assert `opened` becomes 1; unsubscribe one contact and show `mailing.contacts` reflects it; cancel a second, queued mailing; clean up what the stamp made (lists, contacts, mailings, blacklist rows). Record the run in `docs/TEST-RESULTS.md` with counts.

Docs: `docs/OPS.md` (a section for the pack: every operation, parameter, bucket and refusal, in the voice of the file), `docs/use-cases/mailshot.md` (above) and a line in `docs/use-cases/README.md`, `docs/MAPPER-SPEC.md` section 9 rows, the two example files, `debian/changelog` with `0.12 UNRELEASED` opened at the top, `t/00-load.t` for the new modules, `debian/libodoo-oom-perl.install` needs nothing new (profiles and behaviours directories ship whole). `oom-ops --help`'s list of operations comes from the registry.

# Out of scope

A/B testing, mailing campaigns (`utm.campaign`), scheduled sends beyond `schedule`, mailing to models other than lists (leads, partners: the 16 model allows it; a later piece), the 17 to 19 profiles, HTML authoring or templating (the body is a file; `comms.render` exists for templating one-to-one mail), the catcher outside the development cluster.
