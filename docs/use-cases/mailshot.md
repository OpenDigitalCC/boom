---
title: "A mailshot from the command line"
subtitle: "Lists, contacts, a draft, a test, the send and the progress read - the mailing pack, driven by a person or an agent through oom-ops"
brand: plain
---

# Purpose

Odoo's mass mailing sends one message to a list of people with a way to opt out. The mailing pack puts that behind `oom-ops`, so that a person, or an agent that has nothing but `oom-ops` and this note, can look after the contacts, make a mailshot, test it, send it and then check how it is getting on from Odoo's own counters. Every step is one command whose output is read and acted on; every write is a plan behind the approval gate; the progress read says only what Odoo holds. `docs/OPS.md` has every operation and parameter; this note is the order to do them in.

It is written for Odoo 16 and was run on a disposable 16 with a mail catcher behind its outgoing mail server (Mailpit, whose inbox and JSON API are at `http://127.0.0.1:8025` on that host), so nothing left the machine. Series 17 to 19 are refused by name until their profiles are probed. Examples are generic: `@example.com` addresses and a made-up list.

Throughout, `C` is the ops config (`allow_writes = 1`, a `runs_dir`), `P` is a run's `plan.json`.

# 1. See what is there

```bash
oom-ops run mailing.lists    --conf C
oom-ops run mailing.contacts --conf C --set list=Newsletter
```

`mailing.lists` gives each list with `contacts` (the subscriptions), `subscribed`, `opted_out`, `blacklisted`, `reachable` and `mailings`. `mailing.contacts` gives each contact with its tags, whether it is blacklisted and `lists`, each `{ name, opt_out, since }`; it says `matching` and `shown` so a cut-off is never silent.

# 2. Put the contacts on a list

A file of people (`docs/examples/mailing/contacts.csv`; the header row is `name,email,company,tags`):

```bash
oom-ops run   mailing.subscribe --conf C --set list=Newsletter \
    --set rows=docs/examples/mailing/contacts.csv
oom-ops approve --conf C --plan P
oom-ops apply   --conf C --plan P
oom-ops run mailing.contacts --conf C --set list=Newsletter
```

The plan is the review. A list that does not exist is made in the same plan (`create_list`, on by default); a contact is found by its normalised address, not its name; tags are made when absent. Read the buckets: `contact-create`, `subscribe`, `resubscribe`, `contact-update`, `already-subscribed`, and the holds, each with its reason: `blacklisted` (Odoo would never mail the address), `invalid-email`, `duplicate-in-input`, `ambiguous`. Run the same command again: `already-subscribed` throughout means the load is the file.

To take people off, run the same file with `--set mode=unsubscribe` (they stay on the list, flagged opted out) or `--set mode=remove` (the subscription goes). To stop Odoo mailing an address at all, `mailing.blacklist` (`--set email=a@example.com --set reason="asked by phone"`; `mode=remove` brings it back).

# 3. Make the mailshot

```bash
oom-ops run   mailing.create --conf C --set subject="Autumn news" \
    --set lists=Newsletter --set body_file=docs/examples/mailing/newsletter.html
oom-ops approve --conf C --plan P
oom-ops apply   --conf C --plan P
oom-ops run mailing.status --conf C --set subject="Autumn news"
```

The body must carry an anchor whose `href` is `/unsubscribe_from_list` (the example does): Odoo swaps it, at send time, for each recipient's own unsubscribe page. A body without one is held (`no-unsubscribe-link`). The plan's note says how many addresses would receive the mailing now; the status shows `draft`, and `expected` 0, because Odoo's `expected` counts traces and a send makes them. `recipients` is Odoo's own `total`: every contact of the lists, opted-out and blacklisted included. Run the same command again and it is held `exists`, with the id; `--set mailing=ID` changes that draft instead.

# 4. Test it, and read it as a recipient would

```bash
oom-ops run   mailing.test --conf C --set mailing=ID --set to=you@example.com
oom-ops approve --conf C --plan P
oom-ops apply   --conf C --plan P
curl 'http://127.0.0.1:8025/api/v1/search?query=subject:%22Autumn%20news%22'
```

The test goes at once, through Odoo's own test wizard, under the mailing's own subject (no prefix), and moves no counter. On the catcher, `GET /api/v1/message/<ID>` has the HTML: look for the unsubscribe link (Odoo has rewritten it to `/mailing/ID/confirm_unsubscribe?...`; in a test it carries `res_id=0`, so it is for reading, not for using) and for your own words. This is the moment to read the mail.

`mailing.send` will not plan until a successful test of this mailing exists in the run registry since the mailing was last written (`untested`; the refusal gives the command). Editing the mailing afterwards makes it untested again.

# 5. Send it

```bash
oom-ops run   mailing.send --conf C --set mailing=ID --set now=1
oom-ops approve --conf C --plan P
oom-ops apply   --conf C --plan P
oom-ops run mailing.status --conf C --set mailing=ID --set traces=1 --set queue=1
```

Read the plan's notes first: how many will be mailed, how many opted out or blacklisted, and the test run it found. It refuses by name `not-draft`, `no-recipients`, `over-max` (default 500; raise it deliberately). With `now=1` the apply sends at once: Odoo makes a trace and a mail per recipient and hands the mails to the mail server. The status then shows `done` with `sent` equal to the number reachable; `traces=1` gives each recipient with `status` `sent` (a recipient that was opted out, blacklisted or a repeat address is `cancel` with `failure_type` `mail_optout`, `mail_bl` or `mail_dup`, and no mail); `queue=1` shows the `mail.mail` rows of the mailing, which is empty once the mails are delivered because a mass mail deletes its row. The catcher holds one message per recipient. A send cannot be taken back.

Without `now` the mailing is put in Odoo's queue instead. Odoo makes a one-off cron trigger for it at once (at its schedule date, if it has one), so a running cron worker sends it within seconds; the queue cron's own interval (a day) matters only with no cron worker. A mailing scheduled ahead (`--set schedule="2026-11-01 08:00:00"` on `mailing.create`, UTC) stays `in_queue` until then; `mailing.cancel` returns it to `draft`. `mailing.status` shows `queue_due`: each cron's interval, next call and pending triggers, so a reader can tell why `in_queue` is not moving. `mailing.process` pushes both Odoo queues from here, for an instance with no cron worker, or for a mailing whose schedule has passed; its plan names every queued mailing Odoo's job will take, not only yours.

# 6. What moves the counters afterwards

- An open is a GET of the tracking image in the mail (`/mail/track/<mail id>/<token>/blank.gif` under the instance's base URL). `opened` and `opened_ratio` move and the trace's status becomes `open`.
- A click is a GET of a tracked link (`/r/<code>/m/<trace id>`, a redirect to the real address with campaign parameters). `clicked` moves.
- A bounce is a reply to the bounce address Odoo's mail gateway reads; `bounced` and a `bounce` trace status. A reply the same way: `replied`.
- An unsubscribe is the link in the footer; the contact's subscription is flagged opted out (`mailing.contacts --set opted_out=1` shows it, with `since`), and a later send skips the address.

To see an open without a mail client, take the tracking URL out of the catcher's copy of one message and fetch it through the instance (the path only, on the instance's own address, with the config's CA):

```bash
curl -s 'http://127.0.0.1:8025/api/v1/message/<ID>' | grep -o 'https://[^"]*blank.gif'
curl --cacert <ssl_ca_file> -s -o /dev/null -w '%{http_code}\n' https://<instance>/mail/track/<...>/blank.gif
oom-ops run mailing.status --conf C --set mailing=ID --set traces=1
```

`t/85-mailing-live.t` does exactly this and asserts `opened` becomes 1.

# 7. For the record

`mailing.status` with `traces=1` is the record of who was mailed and what became of it. The run registry keeps the whole trail of the commands:

```bash
oom-ops runs --conf C --op mailing.send
oom-ops show <run-id> --conf C
```

Each run folder holds the plan, the approval, the journal and the result; the test run that allowed the send is there too.

# What the orchestrator needs from OOM

To be filled in by the try-out. One line each: what was awkward or missing when an orchestrating agent drove this with `oom-ops` alone, and what it would have wanted instead.

-
-
-
