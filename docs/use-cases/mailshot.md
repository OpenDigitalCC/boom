---
title: "A mailshot from the command line"
subtitle: "Lists, contacts, a draft, a test, the send and the progress read - the mailing pack, driven by a person or an agent through oom-ops"
brand: plain
---

# Purpose

Odoo's mass mailing sends one message to a list of people with a way to opt out. The mailing pack puts that behind `oom-ops`, so that a person, or an agent that has nothing but `oom-ops` and this note, can look after the contacts, make a mailshot, test it, send it and then check how it is getting on from Odoo's own counters. Every step is one command whose output is read and acted on; every write is a plan behind the approval gate; the progress read says only what Odoo holds. `docs/OPS.md` has every operation and parameter; this note is the order to do them in.

The pack works on Odoo 16 and 18. The examples assume a development instance of either with a mail catcher behind its outgoing mail server (Mailpit, whose inbox and JSON API are at `http://127.0.0.1:8025` on that host), so nothing leaves the machine. Series 17, 19 and 20 are refused by name. Where 18 differs the text says 18; everywhere else the two behave alike. Examples are generic: `@example.com` addresses and a made-up list.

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

To take people off, run the same file with `--set mode=unsubscribe` (they stay on the list, flagged opted out) or `--set mode=remove` (the subscription goes). For a few people, `--set email=a@example.com,b@example.com` in place of the file works in every mode (a new contact made from an address alone is named from its local part, and the plan says so). To stop Odoo mailing an address at all, `mailing.blacklist` (`--set email=a@example.com --set reason="asked by phone"`; `mode=remove` brings it back).

# 3. Make the mailshot

```bash
oom-ops run   mailing.create --conf C --set subject="Autumn news" \
    --set lists=Newsletter --set body_file=docs/examples/mailing/newsletter.html
oom-ops approve --conf C --plan P
oom-ops apply   --conf C --plan P
oom-ops run mailing.status --conf C --set subject="Autumn news"
```

The body must carry an anchor whose `href` is `/unsubscribe_from_list` (the example does): Odoo swaps it, at send time, for each recipient's own unsubscribe page. A body without one is held (`no-unsubscribe-link`). The plan's note says how many addresses would receive the mailing now; the status shows `draft`, and `expected` 0, because Odoo's `expected` counts traces and a send makes them. `recipients` is Odoo's own `total`: every contact of the lists, opted-out and blacklisted included. The plan also carries one line when the plain-text part will keep the placeholder: Odoo makes the text part before it swaps each recipient's own link into the HTML part, so the text part's unsubscribe link will 404 on 16 (on 18 it redirects to a login page and unsubscribes nobody), while the HTML part and the `List-Unsubscribe` header work. Run the same command again and it is held `exists`, with the id; `--set mailing=ID` changes that draft instead.

# 4. Test it, and read it as a recipient would

```bash
oom-ops run   mailing.test --conf C --set mailing=ID --set to=you@example.com
oom-ops approve --conf C --plan P
oom-ops apply   --conf C --plan P
curl 'http://127.0.0.1:8025/api/v1/search?query=subject:%22Autumn%20news%22'
```

The test goes at once, through Odoo's own test wizard, and moves no counter. On 16 it goes under the mailing's own subject (no prefix); on 18 the subject begins `[TEST] `. On the catcher, `GET /api/v1/message/<ID>` has the HTML: look for the unsubscribe link and for your own words. On 16 Odoo has rewritten the link to `/mailing/ID/confirm_unsubscribe?...` (in a test it carries `res_id=0`, so it is for reading, not for using); on 18 a test mail keeps Odoo's generic `.../unsubscribe_from_list` link, because there is no recipient to sign one for, and each recipient's own link (`confirm_unsubscribe?document_id=...&email=...&hash_token=...`) appears in the sent mail. This is the moment to read the mail. With `mailcatcher` in the config, `mailing.test` reads the mail back itself and answers with both parts, the `List-Unsubscribe` and `List-Unsubscribe-Post` headers and, for the text part, a verdict per link (`text_links`: `unsubscribe-placeholder` and `view-placeholder` are the links that do not work, `ok` the rest); `oom-mailshot test` prints those under `text part links:` and `List-Unsubscribe:`. Without a catcher the answer says the read-back was not made. A test mail is not a recipient's: its HTML link is the test link (16) or the generic one (18), and its text part keeps the generic link.

`mailing.preview --set mailing=ID [--set email=you@example.com]` gives, on 16, the same mail without sending anything: the subject, sender, reply-to, HTML and text Odoo renders for that recipient, and the URLs (`unsubscribe_url`, whose token is a placeholder because Odoo signs it at send time; after a send, `tracked_links`). `text` is the plain-text part as Odoo will derive it (a port of Odoo's `html2plaintext`), with `text_links`: each link of that part and whether it will work. The unsubscribe and view links in the text part are Odoo's placeholders and do not work (404 on 16, a redirect to a login page on 18); the recipient's own links are in the HTML part and in the `List-Unsubscribe` header. Reading it before the test costs nothing. Odoo 18 has no public method that renders a mass mail, so there `mailing.preview` says `rendered_by: none` and gives the recipient, the state and, after a send, the tracking and the tracked links, and a `text` derived from the stored body (unpersonalised, without the layout; `text_basis` says so) with the same `text_links`: the test mail is how you read the mail on 18. `mailing.send` itself does not check that a test was done: that is a workflow rule, and the mailshot tool (`oom-mailshot`) enforces it from the run registry.

# 5. Send it

```bash
oom-ops run   mailing.send --conf C --set mailing=ID --set now=1
oom-ops approve --conf C --plan P
oom-ops apply   --conf C --plan P
oom-ops run mailing.status --conf C --set mailing=ID --set traces=1 --set queue=1
```

Read the plan's notes first: how many will be mailed, how many opted out or blacklisted. It refuses by name `not-draft`, `no-recipients`, `over-max` (default 500; raise it deliberately). With `now=1` the apply sends at once: Odoo makes a trace and a mail per recipient and hands the mails to the mail server. The status then shows `done` with `sent` equal to the number reachable; `traces=1` puts a `traces` list in the mailing's row, one entry per recipient with its `id` (the trace), `contact_id` and `status` `sent` (a recipient that was opted out, blacklisted or a repeat address is `cancel` with `failure_type` `mail_optout`, `mail_bl` or `mail_dup`, and no mail); `queue=1` puts a `queue` list in the row (`{ state, count, failure_reason? }`), which is empty once the mails are delivered because a mass mail deletes its row. The catcher holds one message per recipient. A send cannot be taken back.

Without `now` the mailing is put in Odoo's queue instead. Odoo makes a one-off cron trigger for it at once (at its schedule date, if it has one), so a running cron worker sends it within seconds; the queue cron's own interval (a day) matters only with no cron worker. A mailing scheduled ahead (`--set schedule="2026-11-01 08:00:00"` on `mailing.create`, UTC) stays `in_queue` until then; `mailing.cancel` returns it to `draft`. `mailing.status` shows `queue_due`: each cron's interval, next call and pending triggers, so a reader can tell why `in_queue` is not moving. `mailing.process` pushes both Odoo queues from here, for an instance with no cron worker, or for a mailing whose schedule has passed; its plan names every queued mailing Odoo's job will take, not only yours.

# 6. What moves the counters afterwards

- An open is a GET of the tracking image in the mail (`/mail/track/<mail id>/<token>/blank.gif` under the instance's base URL). `opened` and `opened_ratio` move and the trace's status becomes `open`.
- A click is a GET of a tracked link (`/r/<code>/m/<trace id>`, a redirect to the real address with campaign parameters). `clicked` moves. After a send the path needs no catcher: `mailing.preview` lists the `tracked_links` (each with its `short_url`) and `mailing.status --set traces=1` gives each trace's `id`, so a click is the `short_url` followed by `/m/` and the trace id.
- A bounce is a reply to the bounce address Odoo's mail gateway reads; `bounced` and a `bounce` trace status. A reply the same way: `replied`.
- An unsubscribe is the link in the footer; the contact's subscription is flagged opted out (`mailing.contacts --set opted_out=1` shows it, with `since`), and a later send skips the address.

To see an open without a mail client, take the tracking URL out of the catcher's copy of one message and fetch it through the instance (the path only, on the instance's own address, with the config's CA):

```bash
curl -s 'http://127.0.0.1:8025/api/v1/message/<ID>' | grep -o 'https://[^"]*blank.gif'
curl --cacert <ssl_ca_file> -s -o /dev/null -w '%{http_code}\n' https://<instance>/mail/track/<...>/blank.gif
oom-ops run mailing.status --conf C --set mailing=ID --set traces=1
```

`t/85-mailing-live.t` does exactly this and asserts `opened` becomes 1. (The tracking image's path carries a token that only Odoo can sign, so an open still needs the mail itself; a click does not.)

# 7. For the record

`mailing.status` with `traces=1` is the record of who was mailed and what became of it. The run registry keeps the whole trail of the commands:

```bash
oom-ops runs --conf C --op mailing.send
oom-ops show <run-id> --conf C
```

Each run folder holds the plan, the approval, the journal and the result; the test run is there too, and the mailshot tool (`oom-mailshot send`, below) finds it with `Odoo::Ops::Runs->find( op => 'mailing.test', param => { mailing => ID }, since => <the mailing's write_date>, state => 'applied', ok => 1 )`.

# 8. Keeping, archiving and deleting

A sent mailing is the record of what went out and is kept. `mailing.delete --set mailing=ID` deletes a draft (a revert recreates it with a new id) and holds anything else as `sent-kept`, naming the traces and the contacts they point at, because Odoo deletes a mailing's traces with it. `mailing.archive --set mailing=ID` takes a sent mailing out of the default lists and keeps its traces and counters; `--set active=1` restores it; the reads take `archived=1` to include archived mailings.

# 9. One message in parts, by country

A message that goes out in several parts, each part to one region of the same lists and each at its own time, is one mailing per part: the same subject, body and lists, and a country filter each. The filter is on the contact's own country (`mailing.contact.country_id`; a list contact need not have a partner, and a partner is not consulted).

```bash
oom-ops run   mailing.contact_country --conf C --set rows=countries.csv          # email,country (ISO code)
oom-ops run   mailing.partition --conf C --set lists=Distributors,Customers \
    --set parts_file=parts.json --set check=1
oom-ops run   mailing.create --conf C --set subject="Autumn news" \
    --set lists=Distributors,Customers --set body_file=body.html \
    --set country_in=AU,JP,SG --set schedule="2026-11-02 02:00:00"
oom-ops run   mailing.create --conf C --set subject="Autumn news" \
    --set lists=Distributors,Customers --set body_file=body.html \
    --set country_not_in=AU,JP,SG,US,CA --set schedule="2026-11-02 10:00:00"
```

`mailing.contact_country` writes the country on the contacts that have each address, through the usual plan, approve and apply (`set`, `same`, `no-contact`, and the holds `unknown-country`, `ambiguous`); a contact without a country is in no `country_in` part, and is in every `country_not_in` part. `parts.json` is a list of `{ "name": ..., "country_in": [...] }` or `{ "name": ..., "country_not_in": [...] }`. `mailing.partition` reads whether the parts cover every contact of the lists once: each part's contacts (Odoo's own count for its domain), the lists' contacts, and the addresses of any contact in no part or in two, and of any address held by contacts of different parts, who would get a mail from each. With `check=1` a problem is refused `not-a-partition`. Run it before the parts are scheduled, and again when contacts or their countries change.

`mailing.create` with `country_in` or `country_not_in` writes the mailing's `mailing_domain`: Odoo's default for the lists and the clause on `country_id`. The plan states the filter in words, the domain, and the number of contacts Odoo's own domain gives (the mailing's `total`); an unknown code is refused, naming it. Parts of one message are drafts of the same subject and lists that differ in the filter, so none is held `exists` or noted `sent before` because of another. The mailing is read back for its domain, and `mailing.status` shows `domain`, `recipients` (Odoo's total for the part) and `recipients_now`. `mailing.send` counts the part, not the lists, for `over-max` and its note. An unsubscribe through a part's link opts the address out of every list the mailing names, whatever the part.

# 10. Sending in chunks

A mail server may allow only so many mails an hour. Odoo 16 sends a whole mailing at once, in slices of `mail.batch_size` (default 500) within one run; Odoo 18 hands a mailing of more than `mail.mail.force.send.limit` (default 100) recipients to its mail queue, which drains it without a pause. Neither keeps under an hourly limit. `mailing.send` with `chunk` sends the next N recipients of a mailing and leaves the rest:

```bash
oom-ops run   mailing.send --conf C --set mailing=ID --set chunk=400
oom-ops approve --conf C --plan P
oom-ops apply   --conf C --plan P
oom-ops run   mailing.status --conf C --set mailing=ID --set remaining=1
```

The plan says how many go now and how many will remain; the apply sends exactly those and reads their traces back (`traces_made`, `traces_by_status`, `remaining`). The mailing is `done` after each chunk, because Odoo ends every send that way, and `remaining` in `mailing.status` says how many are still to go. Odoo's mass-mailing queue job takes mailings that are `in_queue` or `sending` and never a `done` one, so it does not send the rest between chunks: nothing but the next chunk does. A mailing already `in_queue` is refused (`mailing.cancel` first). The mail of the rest does not exist until its chunk, so Odoo's mail queue has nothing of it to send either.

`oom-mailshot drip` repeats the chunk (below). A caller that has its own scheduler runs it with `--once` from a cron line or a systemd timer, one chunk each time; `--every` is the least number of minutes between two chunks, kept in a record under the config's `runs_dir`, so a call that comes early sends nothing and says when the next is due. A cron line for 400 recipients an hour:

```
7 * * * *  oom-mailshot drip --conf /etc/oom/ops.conf --mailing 24 --chunk 400 --every 60 --once --yes
```

and the same as a systemd timer, `mailshot-drip.timer` with `OnCalendar=hourly` and a service that runs the command (`Type=oneshot`; the lock below makes an overlapping start harmless). The first chunk of a draft needs the test that `send` needs; `--force-untested` overrides it.

# 11. A part in slices, each in Odoo's queue

A part can be too big to leave in one mailing: a mail server that allows so many mails an hour needs it in slices an hour apart. Every mail leaves from Odoo's own queue at a time set in advance, with no agent connected and no cron line or timer of ours: each slice is its own draft mailing, scheduled and put in the queue with `mailing.send` (no `now`), and Odoo's mass-mailing cron sends it at its schedule date. (Odoo 16 and 18 take a mailing that is `in_queue` or `sending` whose `schedule_date` has passed, and mail the contacts of its stored domain that have no trace.)

Odoo's domains have no modulo, so a slice is a contact id range: `('id', '>=', from)` and `('id', '<', before)`. `mailing.partition` with `slices` cuts a part there:

```bash
oom-ops run   mailing.partition --conf C --set lists=A,B --set parts_file=parts.json --set slices=400
oom-ops run   mailing.create --conf C --set subject="Winter news" --set lists=A,B \
    --set body_file=body.html --set country_not_in=AU,JP,SG \
    --set 'slice={"from_id":4812,"before_id":9001}' --set schedule="2026-12-08 11:00:00"
```

Each part reports `slices`, a list of `{ n, from_id, before_id, count, first_email, last_email }`. The contacts Odoo's domain gives for the part now are taken in id order and cut every N; a slice ends where the next begins, the first has no `from_id` and the last no `before_id`, so every contact of the part is in exactly one slice, and a contact made after the cut points were read falls in the last. `slices_note` says so and gives the last slice's headroom: contacts added before the send can take it over N, and the plan of that slice shows the count at plan time only. An address held by contacts in two slices gets a mail from each (Odoo drops a repeated address within one mailing only), so `addresses_in_several_parts` holds it and `check=1` refuses it. Without `parts` the whole of the lists is one part, `all`.

`mailing.create` with `slice` writes the mailing's `mailing_domain`: Odoo's default for the lists, the country clause when there is one, and the id clause. The plan states the range in words and the number of contacts Odoo's own domain gives, and the domain is read back. Slices of one message share subject and lists and differ in the range, so none is held `exists` or noted `sent before` because of another. Odoo recomputes a domain when the lists change, so the slice is written with the lists or asked for again.

`oom-mailshot prepare --parts parts.json --part london --slices 400 --first "2026-12-08 10:00:00" --every 60` does the whole: it runs the partition and refuses `not-a-partition` unless the parts cover the lists once, prints one plan for all the slices (each slice's range, Odoo's contact count, the addresses it would mail and its time, the first plus `--every` minutes for each slice before it), makes one draft per slice with the same subject, lists, body and country filter, and with `--yes` queues each. `--max` (default 500) applies to each slice, and with `--yes` a slice over it is refused `over-max` before any draft is made. Without `--yes` the drafts are made when the approval allows and the `then:` lines are the `mailing.send` of each slice. A slice is named `SUBJECT [part NAME, slice k of m]` in the tool's record only; the subject the recipient sees is unchanged. `mailing.cancel` returns a queued slice to draft. `status` of any slice lists all the slices of its part with their state and schedule, and says when their ranges do not meet end to end. A repeat of `prepare --yes` after the slices are queued is refused `sent-before`; a slice Odoo refuses to queue (nobody to mail) is said, the others are queued, and the exit is 1.

# With the tool

The seven steps above are `oom-ops` commands, one primitive at a time; what
to do first, what must be true before a send and when the three-command loop
may collapse into one belong to a workflow, so they live in `oom-mailshot`
(the package `odoo-oom-tools`, beside the mapper and not in it). It composes
the same operations, behind the same plans, run registry, approval line and
journal: nothing it does is invisible to `oom-ops runs` and `oom-ops show`.
`C` is the ops config; two optional keys serve the tool:

```
approval = self                        # the tool may approve the plan it has just made (oom-ops still treats it as required)
mailcatcher = http://127.0.0.1:8025    # a Mailpit behind a development instance's outgoing mail
```

Without `approval = self` a writing command takes `--yes`; with neither it
plans, stops and prints the `oom-ops approve` and `oom-ops apply` lines for a
person (`cleanup` applies several plans in one call, so it lists what it would
do and then refuses `needs-approval`). Every command ends with `then:` lines naming the next one, takes
`--json`, and fails as `oom-mailshot: kind/code: message` and a `fix:` line
(`{ "error": { kind, code, message, fix } }` with `--json`). Exit 0 ok, 1
refused, held, failed or timed out, 2 usage or configuration, 3 a change
failed part-way.

```bash
oom-mailshot audience   --conf C --list Newsletter                       # 1. what is there
oom-mailshot prepare    --conf C --list Newsletter --subject "Autumn news" \
    --contacts docs/examples/mailing/contacts.csv \
    --body docs/examples/mailing/newsletter.html                         # 2 and 3. contacts, then the draft
oom-mailshot test       --conf C --mailing ID --to you@example.com       # 4. test it, read the mail (--to is required; --to me)
oom-mailshot send       --conf C --mailing ID --now                      # 5. send it
oom-mailshot watch      --conf C --mailing ID --until done               #    (without --now: wait for the queue)
oom-mailshot drip       --conf C --mailing ID --chunk 400 --every 60 --once   # 10. one chunk, for a cron line or a timer
oom-mailshot drip       --conf C --mailing ID --chunk 400 --every 60          # 10. every chunk, waiting between them
oom-mailshot status     --conf C --mailing ID --traces                   # 7. the record
oom-mailshot open-check --conf C --mailing ID --email a@example.com      # 6. see opened move
oom-mailshot click-check --conf C --mailing ID --email a@example.com     # 6. see clicked move
oom-mailshot partition  --conf C --list A,B --parts parts.json --check   # 9. do the parts cover the lists once
oom-mailshot prepare    --conf C --list A,B --subject "Autumn news" \
    --body body.html --parts parts.json --part apac                      # 9. one part: partition first, then the draft
oom-mailshot partition  --conf C --list A,B --parts parts.json --slices 400   # 11. where each part is cut into slices
oom-mailshot prepare    --conf C --list A,B --subject "Winter news" --body body.html \
    --parts parts.json --part london --slices 400 \
    --first "2026-12-08 10:00:00" --every 60                             # 11. a draft per slice; --yes queues each
oom-mailshot cleanup    --conf C --stamp TOKEN --check                   #    what a cleanup would remove
oom-mailshot cleanup    --conf C --stamp TOKEN                           #    remove what a test made
```

`prepare` with `--country-in` or `--country-not-in`, or with `--parts FILE
--part NAME` (the filter taken from that part of the parts file), makes one
part of a message; `--list` may then name several lists (comma-separated, and
not with `--contacts`). `--parts` first runs `mailing.partition` and refuses
`not-a-partition` unless the parts cover the lists once, printing the counts
before anything is planned. The audience line is Odoo's count for the
mailing's domain, with the domain, and not the lists' own counts.
`partition` prints the same read without a draft; `--check` refuses
`not-a-partition` (exit 1).
`watch --until done` waits for the mailing to be `done` and for no trace to be
`outgoing`: Odoo calls a mailing `done` once every recipient has a trace, with
mail possibly still to go, so when the time ends on a done mailing it says
`Odoo calls mailing N done, but M trace(s) are still outgoing`, names the first
addresses and what moves it (`mailing.process`), exit 1. Traces in `error` and
mail in `exception` are told on reaching and on `status`, and do not change
the exit status.
`drip` is `mailing.send` with `chunk`, repeated: the next N recipients each time, never two chunks closer than `--every` minutes, until none remain (`--until done`, the only value). The time of the last chunk and a lock are kept in `drip/` under the config's `runs_dir`: a second `drip` of the same mailing while one runs is refused `drip-busy`, and a call earlier than `--every` after the last chunk sends nothing (with `--once` it says `not due` and when the next is, and exits 0; without it, it waits). A mailing in the queue is refused `queued`. A done mailing with traces still `outgoing` (Odoo 16 leaves the rest of a chunk outgoing when the mail server drops the SMTP session) stops the drip with the `still_to_go` lines and exit 1, and sends no further chunk until they have gone (`oom-ops run mailing.process` pushes them) or `--despite-outgoing` says to go on; traces in `error` do not stop it. It needs an approval that asks no person (`--yes` or `approval = self`): without one it plans the first chunk and prints the approval lines. `status` shows `remaining: N` on a done mailing that has recipients left.
`audience` prints the list's counts (subscriptions, subscribed, opted out,
blacklisted, reachable: the addresses a send would mail) and a table of name,
email and state. `prepare` is `mailing.subscribe` then `mailing.create`, each
planned and applied in the call, and prints the ids made (list, contacts,
mailing) and the reachable audience; run again with the same subject and list
it finds the draft the `exists` hold names and updates it, saying so; after a
send an approved `prepare` is refused `sent-before` (`--new-draft` makes the
second mailing), and `ids:` names the contacts an earlier call applied.
A row the contacts file named that was held (an address on the blacklist, two
contacts with one address, a bad address) does not fail the call, which still
exits 0, but the list is short by it, and a held row makes no contact: before
`ids:` it prints one line per kind, with the count and the addresses, then each
reason as the hold wrote it (`held: 1 blacklisted (a@example.com)` and under it
`a@example.com is on the blacklist: Odoo never mails it, ...`), and `--json`
carries the same as `held` (`kind`, `count`, `addresses`, `text`, and the
plan's `rows`). A blacklist add reports its row under
`created: mail.blacklist ID` (or `written:` when an archived row came back),
and a removal names the row it archived under `written:`.
`test` is `mailing.test` followed by the mail itself: the catcher's copy when
the config names one (subject, sender, the first lines of the text part, the
unsubscribe link with its token left out; on 18 the generic link a test mail keeps, which it says), else `mailing.preview`'s rendering (on 18 there is none, and it says so),
and it says which; `--to` is always named, `--to me` being the connected
user's own address on purpose. `send` carries the rule that a mailing is tested before it is sent: it
refuses `untested` unless the run registry holds an applied `mailing.test`
for this mailing since the mailing was last written (a later edit voids the
test), refuses `over-max`, prints the audience from the plan's notes and then
sends; `--force-untested` overrides the first and the approval note of the run
records that it did. `watch` polls `mailing.status` and prints each change of
counters until `done` (or, with `--until sent`, until some mail has gone and
none waits); exit 0 reached (`(already)` when it held at the first read), 1 on
timeout with what moves a stuck queue.
`open-check` fetches the tracking image of a recipient's caught mail through
the instance (the config's `url` and `ssl_ca_file`) and reads the counters
back, after reading the traces so that no trace is `not-recipient` and a
cancelled one says why; `click-check` follows a tracked link for a recipient's
trace the same way and shows `clicked` move (and `opened`, which a click also
marks). `status --archived` reads an archived mailing. `cleanup --check` lists
what it will plan, by id and name, and changes nothing. `cleanup` reverts the
stamp's `mailing.subscribe` runs and deletes the stamp's other records: drafts
deleted, a queued mailing cancelled and deleted, blacklist rows found with
`mailing.blacklisted` and taken off (whether or not a contact has the
address), and any stamped contact or list no revert covered deleted outright
with `mailing.delete`, each named in the report. A subscribe run is found by the run
registry's record index (a run whose journal holds a stamped list or
contact, in any state that wrote something, a partly-applied one included) and
by the stamp in its parameters. It archives a sent mailing, or leaves it live
with `--keep-sent`; it reports what stayed and why: a sent mailing is the
record of what went out. Where the runner or `mailing.delete` refuses a step (a
run another login made, reverted by that login's config or an administrator's;
a list a mailing still names, which `oom-ops run mailing.delete --set list=N
--set force=1` deletes), cleanup prints the refusal with its `fix:` line under
`stayed:`, carries on with the rest, and exits 1. Its `removed:` block names
the lists, contacts and tags of each revert by id and name, and with a catcher
in the config it removes the catcher's mails of the stamp (`catcher: removed
N`; `--keep-mail` leaves them).

`send --now` as a user with only the mass-mailing group is applied: the
push of the mails Odoo left outgoing reads `mail.mail`, which the user may not,
and Odoo's refusal is a note (`note: ... mail.mail needs ...`, the groups
Odoo's text names) and a send that is not verified, not a failed change; the run
reads `applied` and the exit is 0, so a script reads the run's state and the
mailing's counters. `test` always ends with `then: oom-mailshot send --conf C
--mailing ID`, and prints a line saying that `send --now` pushes the mails left
outgoing, which reads `mail.mail`, and that without `--now` Odoo's cron worker
sends the mailing. A contacts file whose tags column names a tag that does not
exist is held `tag-not-allowed` for a user whom Odoo's access check says may not
create partner tags (the `held:` line names the addresses and the reason; the
other rows and the mailing are made, nothing fails after the list is made);
the tag is made with a config that may, or the column is left empty. When a
change fails part-way, `prepare`, `send` and `cleanup` print the same `fix:`
line as `oom-ops apply` and end with `then: oom-ops resume --conf C --journal J`.
`prepare` and `mailing.archive` print the `standing:` lines under
`side effects: N standing`, as `oom-ops run` does.
