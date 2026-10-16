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

To take people off, run the same file with `--set mode=unsubscribe` (they stay on the list, flagged opted out) or `--set mode=remove` (the subscription goes). For a few people, `--set email=a@example.com,b@example.com` in place of the file works in every mode (a new contact made from an address alone is named from its local part, and the plan says so). To stop Odoo mailing an address at all, `mailing.blacklist` (`--set email=a@example.com --set reason="asked by phone"`; `mode=remove` brings it back).

# 3. Make the mailshot

```bash
oom-ops run   mailing.create --conf C --set subject="Autumn news" \
    --set lists=Newsletter --set body_file=docs/examples/mailing/newsletter.html
oom-ops approve --conf C --plan P
oom-ops apply   --conf C --plan P
oom-ops run mailing.status --conf C --set subject="Autumn news"
```

The body must carry an anchor whose `href` is `/unsubscribe_from_list` (the example does): Odoo swaps it, at send time, for each recipient's own unsubscribe page. A body without one is held (`no-unsubscribe-link`). The plan's note says how many addresses would receive the mailing now; the status shows `draft`, and `expected` 0, because Odoo's `expected` counts traces and a send makes them. `recipients` is Odoo's own `total`: every contact of the lists, opted-out and blacklisted included. The plan also notes that the unsubscribe anchor is rewritten in the HTML part only: Odoo derives the plain-text part from the HTML and its `/unsubscribe_from_list` link stays as written, so a text-only reader has no working link. Run the same command again and it is held `exists`, with the id; `--set mailing=ID` changes that draft instead.

# 4. Test it, and read it as a recipient would

```bash
oom-ops run   mailing.test --conf C --set mailing=ID --set to=you@example.com
oom-ops approve --conf C --plan P
oom-ops apply   --conf C --plan P
curl 'http://127.0.0.1:8025/api/v1/search?query=subject:%22Autumn%20news%22'
```

The test goes at once, through Odoo's own test wizard, under the mailing's own subject (no prefix), and moves no counter. On the catcher, `GET /api/v1/message/<ID>` has the HTML: look for the unsubscribe link (Odoo has rewritten it to `/mailing/ID/confirm_unsubscribe?...`; in a test it carries `res_id=0`, so it is for reading, not for using) and for your own words. This is the moment to read the mail.

`mailing.preview --set mailing=ID [--set email=you@example.com]` gives the same mail without sending anything: the subject, sender, reply-to, HTML and text Odoo renders for that recipient, and the URLs (`unsubscribe_url`, whose token is a placeholder because Odoo signs it at send time; after a send, `tracked_links`). Reading it before the test costs nothing. `mailing.send` itself does not check that a test was done: that is a workflow rule, and the mailshot tool (`oom-mailshot`) enforces it from the run registry.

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

A sent mailing is the record of what went out and is kept (the owner's position, 2026-10-15, open to change). `mailing.delete --set mailing=ID` deletes a draft (a revert recreates it with a new id) and holds anything else as `sent-kept`, naming the traces and the contacts they point at, because Odoo deletes a mailing's traces with it. `mailing.archive --set mailing=ID` takes a sent mailing out of the default lists and keeps its traces and counters; `--set active=1` restores it; the reads take `archived=1` to include archived mailings.

# With the tool

The seven steps above are `oom-ops` commands, one primitive at a time; what
to do first, what must be true before a send and when the three-command loop
may collapse into one belong to a workflow, so they live in `oom-mailshot`
(the package `odoo-oom-tools`, beside the mapper and not in it). It composes
the same operations, behind the same plans, run registry, approval line and
journal: nothing it does is invisible to `oom-ops runs` and `oom-ops show`.
`C` is the ops config as before; two optional keys serve the tool:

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
oom-mailshot status     --conf C --mailing ID --traces                   # 7. the record
oom-mailshot open-check --conf C --mailing ID --email a@example.com      # 6. see opened move
oom-mailshot click-check --conf C --mailing ID --email a@example.com     # 6. see clicked move
oom-mailshot cleanup    --conf C --stamp TOKEN --check                   #    what a cleanup would remove
oom-mailshot cleanup    --conf C --stamp TOKEN                           #    remove what a test made
```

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
exits 0, but the list is short by it: before `ids:` it prints one line per kind,
with the count and the addresses (`held: 1 blacklisted (a@example.com): Odoo
never mails it; mailing.blacklist mode=remove first if it should be on the
list`), and `--json` carries the same as `held` (`kind`, `count`, `addresses`,
`text`, and the plan's `rows`). A blacklist add reports its row under
`created: mail.blacklist ID` (or `written:` when an archived row came back),
and a removal names the row it archived under `written:`.
`test` is `mailing.test` followed by the mail itself: the catcher's copy when
the config names one (subject, sender, the first lines of the text part, the
unsubscribe link with its token left out), else `mailing.preview`'s rendering,
and it says which; `--to` is always named, `--to me` being the connected
user's own address on purpose. `send` carries the rule `mailing.send` no longer has: it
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
what it would do, by id and name, and changes nothing; `cleanup` deletes what a stamp made (drafts deleted, a queued mailing
cancelled and deleted, blacklist rows found with `mailing.blacklisted` and
removed, whether or not a contact has the address, the lists and contacts of
a `mailing.subscribe` run reverted: found by the stamp in its parameters and by the
records its journal touched, so a run that named its list by id is found too; from 0.22 a run in any state that wrote something is found, a partly-applied one included, and `--check` says `would hold` for a list a mailing still names) and then deletes outright, with
`mailing.delete`, any stamped contact or list no `mailing.subscribe` run in this
registry touched, naming each in its report (a list a mailing still names is held and stays,
with the hold as the reason). It archives a sent mailing, or leaves it live
with `--keep-sent`; it reports what stayed and why: a sent mailing is the
record of what went out. Its `removed:` block names the lists, contacts and
tags of each revert by id and name, and with a catcher in the config it removes
the catcher's mails of the stamp (`catcher: removed N`; `--keep-mail` leaves
them).

From 0.22 the tool answers the eighth try-out's five findings (a user with only the
mass-mailing group, on 16). `send --now` as that user is applied: the
push of the mails Odoo left outgoing reads `mail.mail`, which the user may not,
and Odoo's refusal is a note (`note: ... mail.mail needs Administration/Settings`)
and a send that is not verified, not a failed change; the run reads `applied`.
`test` ends with `then: oom-mailshot send --conf C --mailing ID` and the line
`send without --now: this user may not read mail.mail ...` for such a user, and
`... --now` only for one who can read the mail queue (`send_now` in `--json`).
A contacts file whose tags column names a tag that does not exist is held
`tag-not-allowed` for a user who may not create partner tags (the `held:` line
names the addresses; the other rows and the mailing are made, nothing fails
after the list is made); an administrator makes the tag first, or the column is
left empty. When a change fails part-way, `prepare`, `send` and `cleanup` print
the same `fix:` line as `oom-ops apply` and end with `then: oom-ops resume
--conf C --journal J`. `cleanup` finds a `mailing.subscribe` run in any state
that wrote something, `partly-applied` too, and reverts it; a run an operator
made is reverted only under that operator's login (a journal is bound to the
login that wrote it), so an administrator's cleanup says whose run it is, keeps
it, and removes the stamped list outright when only stamped mailings name it
(`would delete list 186 ... named only by mailing 429, 430`; the mailings are
archived and keep their traces, and lose the list), or predicts the hold
(`would hold list N (...): ... named by mailing M`) when another mailing names it.
`prepare` and `mailing.archive` print the `standing:` lines under
`side effects: N standing`, as `oom-ops run` does.

# What the orchestrator needs from OOM

Filled in by a try-out on 2026-10-15 (token `tryout-1015`: a list of five `@example.com` contacts, mailing 24, one test, a send with `now=1`, one open, one unsubscribe, the reverts), driven by an agent that had `oom-ops`, its help, this note, `docs/OPS.md`, `docs/USAGE.md` and the example files, and nothing else. Each item is the command, what was seen, and the ask.

1. `oom-ops run --help` (and every other subcommand's `--help`). Prints `oom-ops: Mandatory parameter 'conf' missing in call to "eval"` above the help and exits 1. Ask: help with no config and exit 0.

2. `oom-ops --help`. One usage line. It does not say that `list` names the operations, that `describe <op>` gives their parameters, or that `run --set` keys come from `describe`; `run --help` says only "parameter as name=value". The agent found `list` by trying it. Ask: two lines in the top help pointing at `list` and `describe`, and `run --help` naming them.

3. `oom-ops describe mailing.subscribe`. Worked well: JSON with every parameter, its type, default, help and whether it is required, plus the read and write scopes. What it lacks is the buckets and holds the operation can produce (`exists`, `untested`, `already-subscribed`, `irreversible`), which the agent had to read `OPS.md` for. Ask: `buckets` and `holds` in the describe output, each with its one-line meaning.

4. `oom-ops apply` of `mailing.subscribe` and of `mailing.create`. The result gives counts (`done: 8`, `verified: 8`) and never the ids it made. Mailing 24 was found by reading `journal.jsonl` (`after.id`) and again by `mailing.status --set subject=`; list 8 by `mailing.lists --set name=`. Every later step needs the id. Ask: the apply result, on stdout and in `result.json`, to carry the ids created per model (`created: { "mailing.mailing": [24], "mailing.list": [8], "mailing.contact": [32, 33, 34, 35, 36] }`).

5. `oom-ops run mailing.create` and `mailing.send`. The plan's `notes` are the lines a reviewer needs ("audience now: 5 reachable address(es) of 5 subscription(s); 0 opted out, 0 blacklisted", "tested by run 20261015101658-mailing.test at ...", "a send cannot be taken back"), and they are only in `plan.json`; stdout shows buckets, a fingerprint and the two next commands. `oom-ops show` prints them, `run` does not. Ask: notes on stdout under the plan summary.

6. A plan with nothing to apply. The second `mailing.subscribe` run (`already-subscribed: 5`), the second `mailing.create` (`exists: 1`), and `revert` of the send and of the test (`irreversible: 1`) all print `PLAN ONLY - nothing was written ... then: approve ... apply ...`, report `changes: 5` or `changes: 1`, exit 0, and put the only useful line (`a draft with this subject and these lists exists: mailing 24; pass mailing=24 to change it`; `a mailing that was sent cannot be taken back`) in the file. The agent had to open each plan to learn it was a hold. Ask: when every row is a hold or a skip, print the reasons, do not print the approve and apply commands, and set `nothing_to_apply: 1` (or a distinct exit code). Also `revert`'s stdout prints only the approve command where `run` prints both; make them the same.

7. Vocabulary in the output. `changes: 5` counts five rows that will not be written; `buckets` sum to 8 where `input_count` is 6 (tags are support rows); on `mailing.lists`, `contacts` means subscriptions; on `mailing.status`, `recipients` is Odoo's `total` (opted-out included) and `expected` is traces, so a draft shows `recipients: 5, expected: 0` and, after its list was removed, `recipients: 0, sent: 5`. The run-book explains each; the output does not. Ask: a plan summary split into `will_write`, `skip`, `hold`; and the `fields` block that reads already print to carry the same one-line meanings the run-book has (reachable does; recipients and expected do not).

8. `oom-ops run mailing.subscribe --set mode=unsubscribe --set email=...`. Refused `unknown parameter 'email' (known: create_list, list, mapping, mode, records, rows)`. To opt one person out the agent wrote a one-row CSV with the four-column header, while `mailing.blacklist` takes `email=` directly. Ask: `email=` (one or comma-separated) on `mailing.subscribe` for all three modes.

9. Reading the mail. Confirming the test and finding the tracking image meant Mailpit's API and a regular expression over the HTML (`https://[^"]*blank\.gif`, the `/r/<code>/m/<trace id>` links, the `confirm_unsubscribe` link), outside the tool. `mailing.status --set traces=1` gives each trace as `email`, `status`, `sent`, `opened` and no trace id or mail id, so the tracking and click paths cannot be built from the tool's own read. Ask: `id` (the trace) and `mail_id` on each trace row, and a read (`mailing.preview --set mailing=ID [--set email=...]`) that returns the rendered HTML and text as Odoo would send them, so the agent can read the mail without a catcher.

10. The plain-text alternative of the test mail still carries `https://ai-dev:8443/unsubscribe_from_list`, unrewritten (Odoo rewrites the HTML anchor only), while the HTML has the recipient's `/mailing/24/confirm_unsubscribe?...` link. `mailing.create` held nothing and said the body "carries an anchor". A text-only recipient gets a dead link. Ask: a note on the create plan that the rewrite applies to the HTML part, or a check of the text part Odoo derives.

11. `oom-ops revert --journal .../20261015101626-mailing.create/journal.jsonl` on the sent mailing. The plan is `undo-create: 1` (an unlink of mailing 24) with a before-image taken from the journal (`state: draft`); `apply` refuses `refused/stale: plan is stale: live data differs from the before-image of change(s) 1 - re-plan`. A re-plan reads the same journal and makes the same plan, so the advice loops; the message names neither the field (`state`, draft against done) nor the rule (a create is only undone while the record is as it was made). No other operation deletes a mailing, so mailing 24 stays. Ask: the revert plan to hold the row at plan time as `changed-since` and name the fields; the stale refusal to name the differing fields; and a ruling on sent mailings: either a `mailing.delete` that says what goes with it (traces, the record of who was mailed) or a hold that says a sent mailing is kept on purpose.

12. `oom-ops revert` of the subscribe run (`undo-create: 8`). It unlinked the five contacts, the list and two tags, one of them `trade`, which any other record could have been given since; the plan did not say that mailing 24's five traces would be left pointing at deleted contacts (its status now shows `lists: []`, `recipients: 0`, five traces by email), nor that a tag made as a support row is deleted with the rest. The result is `verified: 0, not_verified: 8` and says "Verify against Odoo itself", which took three more reads. Ask: an undo-create of a record referenced since (traces, mailings, other contacts on the tag) to say so in the plan as `effects` do on creates; and a revert's apply to read back absence and count it verified.

13. Orphan run folders. Every planned-but-not-applicable run (the `already-subscribed` check, the `exists` check, both `irreversible` reverts, the stale revert and its re-plan) stays in `runs_dir` as `planned` or `superseded`, and there is no way to close one. Ask: `oom-ops withdraw <run-id>`, or a `--check` on `run` and `revert` that plans without a folder.

14. `oom-ops runs`. No `--actor` (`Unknown option: actor`), no filter by the record a run touched; the listing of the day mixed the try-out's 20 runs with some 80 `live-test` ones, and a row never says which Odoo ids it touched (`mailing 24` is only in the plan's notes or the journal). `--since 2026-10-15T10:15:00` worked. Ask: `--actor`, `--record mailing.mailing:24`, and a `touched` column from the journal.

15. Three commands per write. Nine writes took twenty-seven commands, each pasting the same long plan path twice; the printed next commands made that bearable but an agent that approves its own plans gains nothing from the round trips. Ask: `oom-ops run ... --approve --apply` (or `--yes`) behind a config switch, keeping the same run record, journal and approval line.

16. `oom-ops doctor`. Clear and useful, and the run-book never says to run it first. Its `warn tls.chain ... expires 2026-10-15T16:01:48Z (0 days)` exits 1, so a script treating non-zero as failure would stop on a healthy instance. Ask: the run-book's first step to be `doctor` with its exit codes stated.

17. Reads print the full `fields` descriptor block on every call (seven entries for `mailing.contacts`, nine for `mailing.lists`), the same each time, before the rows; a program strips it, a person scrolls past it. The plan for five contacts repeats the same two `effects` paragraphs on each row (12 KB). Ask: `fields` only on request (`--set fields=1` or a `--schema`), and effects stated once per model in the plan with the rows pointing at them.

18. Shapes. `rows` is a list; `queue` is keyed by mailing id as a string (`{"24": {"states": {}}}` when empty); `queue_due` is keyed by cron; `traces` is a flat list across mailings with a `mailing` column. Ask: one shape, rows under the mailing they belong to.

19. What worked well. `doctor` first; `describe` as JSON; plan-first with the next commands printed; the `exists` hold naming `mailing=24`; the `untested` gate and the send plan naming the test run and the audience; the counters moving exactly as section 6 says (`opened` 1, trace `open`, 20%) after one `curl --cacert` of the tracking image; `show` printing notes and held rows; `no operation 'mailing.delete' (known: ...)`, `unknown parameter 'email' (known: ...)` and `no mailing 99999` all naming the known set or the id; the opt-out read showing `since`.

20. Where an MCP surface is plainly better than the CLI. One call per write that plans, approves and applies under the same gate and returns the ids and the notes; reads that return rows without the descriptor block; a `preview` or `test` that returns the rendered mail instead of a catcher and a regular expression; run lookup by record; and errors as structured `{ code, reason, fix }` (today `refused/stale ... re-plan` is text to parse, and the fix it names does not work for item 11).

# Answered by the second pass (0.13)

Items 8, 9, 10, 11 and 18 above, in the order they were asked: `mailing.subscribe` takes `email=` in every mode; `mailing.status --set traces=1` carries `id`, `mail_id` and `contact_id` on each trace and `mailing.preview` returns the rendered mail (the unsubscribe token, the tracking image and the shortened links are the three things it cannot carry, and it says so); `mailing.create` notes that the rewrite reaches the HTML part only; `mailing.delete` and `mailing.archive` are the ruling on sent mailings (item 11's revert-of-a-send remains the `cli-ergonomics` piece's: a changed-since hold and a stale refusal that names its fields); and `mailing.status` is one shape, each mailing's `traces` and `queue` inside its row. The `untested` gate item 19 praises moved to the mailshot tool: `mailing.send` no longer checks.

# Second try-out, with the guide only

Run on 2026-10-15 (stamp `t2-1309`) by an agent that had `oom-ops guide`, the file it names, the two tools' `--help`, the config `ops-local16.conf` and nothing else: no OPS.md, no run-book, no source. With `oom-mailshot`: `prepare` (list 35, contacts 118 119 120, mailing 103), `audience`, a deliberate `send` before any test, `test` (twice: once with the given config, once with a working copy that adds `mailcatcher`), `send --now`, `watch`, `status --traces --queue`, `open-check` (opened 0 to 1), a second `prepare` after the send (mailing 106), `cleanup --stamp t2-1309`. With the primitives: `mailing.subscribe --check`, a recorded `mailing.subscribe` (list 39), `apply` unapproved on purpose, `approve`, `apply`, a second plan withdrawn and then applied on purpose, `mailing.create --json` (mailing 105), `mailing.test`, the catcher's search API, `mailing.send now=1`, `mailing.status traces=1`, `mailing.preview` before and after a send, `mailing.delete --check` on a sent mailing, `revert --check` on a send. Along the way `doctor`, `matrix --conf` and `matrix --name`, `list`, `describe`, `runs --record`, `runs --state`, `runs --since`, `show`. Final counters: 103 done, recipients 3, expected 3, sent 3, delivered 3, opened 1; 105 done, recipients 3, expected 3, sent 3, delivered 3, opened 0. Cleanup deleted draft 106, archived 103 and 105, reverted both subscribe runs (lists 35 and 39, contacts 118 119 120, tags 36 37, subscriptions 135 136 137); reads afterwards show no list, contact or blacklist row carrying the stamp. Left on demo16: the two archived sent mailings with their six traces (now `recipients: 0`, `sent: 3` each); in the catcher, nine caught mails.

1. `oom-mailshot test --conf ops-local16.conf --mailing 103 --to test@t2-1309.example.com --yes`. Applied, then printed `no mailcatcher in the config: mailing.preview's rendering instead`. Nothing before that said whether the config had a catcher: `doctor` prints no line for `mailcatcher` whether the key is absent or present (checked on both configs), and section 3 lists what `doctor` checks without it. The guide also says "Ask for a config you do not have; do not build one from another", so with the guide alone the agent would have stopped here and asked; the task's standing permission for a working copy got it past. Ask: a `doctor` line `config.mailcatcher` (absent, or the URL and whether it answers), and one sentence in 7.1 saying a test may be run again after adding the key.

   Done in 0.14: `oom-ops doctor` has a `config.mailcatcher` line (`info` when the key is absent, `ok` with the URL when the catcher answers, `warn` when it is set and silent; the exit code ignores `info`), `oom-mailshot test` says the same sentence without a catcher, and the guide allows adding that one key to a copy of the config given and running `test` again.

2. `oom-mailshot status --conf C --mailing 999999`. `oom-mailshot: usage: mailing.status: no mailing 999999` with `fix: oom-mailshot status --conf C`; that command fails with `usage: status: --mailing is required` and `fix: oom-mailshot status --help`. With `--json` the object has `"code": null`. Ask: a fix that finds ids (`oom-ops run mailing.status --conf C` lists the mailings) and a code for a missing record.

   Done in 0.14: a usage error carries `code: usage` in `--json` (a code is never null: with no finer one it is the kind); every `no mailing N` refusal in the tool fixes with `oom-ops run mailing.status --conf C lists the mailings`; t/46 collects the `then:` and `fix:` lines the tool prints and checks that each names a command that exists with its required options.

3. `oom-mailshot prepare` again, same list and subject, after mailing 103 was sent. The contacts step was `skip 3 already-subscribed`, not recorded, as the guide says; the mailing step made a new draft 106 under the same subject without a word about the sent 103. The guide covers the draft case only ("it finds the draft the `exists` hold names and updates it"). Ask: a note on the create plan naming the sent mailing with that subject and date, so a reviewer sees the repeat before approving.

   Done in 0.14: `mailing.create` adds a plan note `sent before: mailing N (done, <date>) has this subject and these lists; this plan makes a new draft`, and `oom-mailshot prepare` prints it under `ids:`; its `then:` line is unchanged.

4. `curl .../api/v1/search?query=subject:...` (section 7.2's hint, used for the primitives path). The JSON's `total` is every mail in the box (25, later 28), the matches are `messages_count`; the guide names neither key. On the tool path no curl was needed at all: `oom-mailshot test` shows the caught copy. Ask: name `messages_count`, or say that only a flow of primitives needs the API.

   Done in 0.14: the guide (7.2) names `messages_count` as the matches and `total` as the whole box, and says that only a flow of primitives needs the API.

5. `oom-ops run mailing.status --set mailing=103 --set archived=1` after cleanup. `recipients: 0, expected: 3, sent: 3, delivered: 3, opened: 1`, and each trace still carries `contact_id: 118`, `119`, `120` although those contacts were unlinked by the revert whose effects said the traces would "keep the email and lose the contact". Section 4 defines `recipients` as "every contact of the lists" and does not say it falls to 0 once the lists are reverted. Ask: a sentence in section 4 or 7.1 ("after cleanup a sent mailing reads `recipients: 0`; `expected` and `sent` are the record"), and the trace row to show what it really holds once the contact is gone.

   Done in 0.14: the effect of an unlinked contact that traces point at reads `N traces of mailing M keep its id and email; the contact is gone` (Odoo does not clear a `many2one_reference`, MAPPER-SPEC section 9); `mailing.status` rows carry `recipients_now` beside `recipients`; the guide says a done mailing reads `recipients: 0` after cleanup while `sent` and `expected` are the record. A trace row keeps showing the `contact_id` it holds, which is what the effect now says.

6. `oom-mailshot cleanup` output. Each delete and archive step prints `applied <run>: done 1, verified 1, not verified 0`; each revert step prints `applied <run>: ok` and no counts, so the reverts are the only writes of the trial without a verified count on the screen (the registry shows `undo-create=6` and `undo-create=4`, both `applied`). Ask: the same line for a revert.

   Done in 0.14: a revert step of `cleanup` prints `applied <run>: ok, undone N, verified N, not verified 0 (undo-create N)`.

7. `oom-ops runs --since 2026-10-15T13:09:00Z`. The try-out's 17 runs sit between some 20 `live-test` runs planned in the same minute, with ids of another shape (`mailing-g3M4`); `--record` and `--actor` cut them out, and the guide names both, so this is a note rather than an ask: an agent on a shared instance should filter by actor or record from the start, and the guide could say so in the registry section.

   Done in 0.14: guide section 2 says to filter `runs` by `--actor` or `--record` from the start on a shared instance.

8. `oom-mailshot audience` on a list already used by a mailing ends with `then: oom-mailshot prepare ... --subject <subject>`, the step that would make a second draft. Ask: when the list is used by a mailing, the `then:` line to name `status --mailing <id>` instead.

   Done in 0.14: `audience` of a list a mailing already uses ends with `then: oom-mailshot status ... --mailing <id>` for the newest such mailing and says a new `prepare` makes a new draft.

9. `oom-ops run mailing.status` (and every read). Each read leaves a run folder with `report.json` and prints two hint lines on stderr about the `fields` block; six folders for this try-out's reads. The guide says a read is recorded. No ask beyond noting that `--check` exists for writes and not for reads.

   Done in 0.14: `oom-ops run <read> --check` keeps no run folder and no `report.json`; the config key `record_reads = 0` does the same for every read (default `1`, as before); the two stderr hint lines print once per invocation.

10. Nothing in the guide says that `approve` prints `approved. Apply with: ...` on stderr and the approval JSON on stdout; it was found by redirecting. Harmless; worth one clause in the machine-readable section.

   Done in 0.14: `approve` prints `approved. Apply with: ...` on stdout and then the record; `--json` prints the record alone; guide section 2 has one table of which stream carries what for every command.

What worked well, with the guide alone: `--yes` carried every tool step in one call and still left a plan, an approval and a journal per step in the registry; every `then:` line carried the full config path and the id, so the next command was a paste; the `untested` refusal, its fix and the send's `tested by run ...` line; `--check` on `run` and `revert`; `withdraw` and the refusal that follows; `runs --record mailing.mailing:103`; `describe` as JSON without a config; the `created` block with ids in every apply result; `show` printing the notes, the effects once per model and the held rows; `revert --check` holding a send as `irreversible` with the `mailing.cancel` alternative; `mailing.delete --check` on a sent mailing naming its three traces and contacts; `mailing.preview` after a send carrying `tracked_links` and `tracking`; the catcher copy of the test showing the text part's unrewritten unsubscribe URL exactly as 7.1 warns; `cleanup` reporting `removed` and `stayed` with the reason.

Guide sentences that were wrong or incomplete:

- "Run `prepare` again with the same subject and list and it finds the draft the `exists` hold names and updates it" (7.1): true of a draft only; after a send, a second `prepare` makes a new draft under the same subject and says nothing of the sent one (item 3).
- "Start with `doctor`. It checks the config, the key file, TLS, the server, the login, the profiles and the modules, one line each" (section 3): the one config key a trial depends on, `mailcatcher`, has no line (item 1).
- "Ask for a config you do not have; do not build one from another" (section 3) against 7.1's "It shows the catcher's copy when the config has `mailcatcher`": with the guide alone the two leave an agent whose config lacks the key with no next step but to ask (item 1).
- "With `--json` it is `{ "error": { "kind", "code", "message", "fix" } }`" (section 5): `code` is null on `usage` errors from the tool (item 2).
- "`recipients` on a mailing is Odoo's `total`: every contact of the lists, opted-out and blacklisted included" (section 4): incomplete after a cleanup, when it reads 0 beside `sent: 3` (item 5).
- "`http://127.0.0.1:8025/api/v1/search?query=subject:...` lists caught mail as JSON" (7.2): incomplete; the count of matches is `messages_count`, and `total` is the whole box (item 4).
- "Errors are `oom-mailshot: kind/code: message` and `fix:`" (7.1): true, but the fix for `no mailing` is a command that itself fails (item 2).

Verdict: the guide alone was enough to run the whole mailshot both ways, with no other document opened; the one stop it would have forced is the missing `mailcatcher` key, which the guide forbids adding and `doctor` does not report.

# Third try-out, with the guide only (0.14)

Run on 2026-10-15 (stamp `t3-1705`) by an agent that had `oom-ops guide` (the 0.14 guide), the tools' `--help`, the config `ops-local16.conf`, the catcher's URL as its one extra fact, and nothing else. It copied the config and appended the one permitted key, as the guide now allows. With `oom-mailshot`: `audience` on an absent list (refused), `prepare` plan only, `approve` and `apply` by hand, `prepare --yes` (list 59, contacts 172 173, tags 46 47, mailing 147), `send --now --yes` before any test (refused `untested`), `status --mailing 999999`, `test --mailing 999999`, `test` with no `--to` (sent to the connected user), `test --mailing abc`, `test --to test@t3-1705.example.com --yes`, the catcher's search and message API, `send --now --yes`, `watch --until done`, `status --traces --queue`, `open-check` (ann, then an address never mailed), `prepare --yes` again after the send (mailing 148, the sent-before note printed), `cleanup` without `--yes` (refused), `cleanup --yes`. With the primitives: `mailing.subscribe --check`, `rows` and `email` together (refused), `email=` (list 60, contacts 174 175), `apply` unapproved (refused), `approve`, `apply`, `mailing.create` approved then `withdraw`, `apply` of the withdrawn plan (refused), `withdraw` again (refused `state`), a new plan applied (mailing 149), `mailing.create` again (held `exists`), `mailing.preview`, `mailing.test`, the caught copy, `mailing.send` without `now` (done within a second of apply), `watch`, `mailing.status traces=1 queue=1`, `mailing.preview` after the send, `open-check`, `mailing.delete` of the sent mailing (held `sent-kept`), `runs`. Final counters: 147 done, recipients 2, expected 2, sent 2, delivered 2, opened 1; 149 the same. Cleanup deleted draft 148, reverted both subscribe runs (lists 59 and 60, contacts 172 to 175, tags 46 and 47; undone 5 and 3, all verified), archived 147 and 149. Reads afterwards: no list, contact or blacklist row with the stamp; with `archived=1` both mailings read `recipients: 0, recipients_now: 0, expected: 2, sent: 2`, traces still readable. Left on demo16: the two archived mailings with their traces; in the catcher, seven stamped mails. No BUG: nothing was broken, only awkward.

1. `oom-mailshot test --conf C --mailing 147 --yes` with no `--to`. Printed `test of mailing 147 ('Try-out t3-1705') to admin@example.com` and sent. The guide says "Give `--to` every time", but the tool accepts the omission and mails the connected user's address, a real shared mailbox on a real instance. Ask: refuse a missing `--to` unless the address is named on purpose.

   Done in 0.15: `oom-mailshot test` refuses a missing `--to` (`usage`, exit 2, a fix naming `--to <address>` and `--to me`); `--to me` mails the connected user's address on purpose and the line printed says `to <address> (the connected user)`.

2. `oom-mailshot test --conf C --mailing 999999 --to x@t3-1705.example.com --yes`. Printed `oom-mailshot: usage: mailing.status: no mailing 999999`, exit 2, naming an operation the agent did not call; `status` prints the same text. Ask: name the tool command that failed, and exit 1 for a missing record, since the guide says 2 is for command-line mistakes.

   Done in 0.15 (OOM side): an id with no mailing behind it is `refused/unknown-mailing` (exit 1) with the fix `oom-ops run mailing.status --conf <conf> lists the mailings`, not `usage`; `usage` stays for the command line and the parameters.

3. `oom-mailshot test --conf C --mailing abc --to ...`. Printed `Value "abc" invalid for option mailing (number expected)` then `oom-mailshot: usage: test: oom-mailshot test [-chmy] [long options...]`, the synopsis jammed into the message. Ask: one line, "mailing must be a number, got abc".

   Done in 0.15: a bad option value is one line for every numeric option of every command (`oom-mailshot: usage: test: mailing must be a number, got abc`, exit 2, fix `oom-mailshot test --help`).

4. `oom-mailshot cleanup --conf C --stamp t3-1705`. Printed `refused/needs-approval: cleanup applies several plans in one call and the tool is not allowed to approve them`. There is no way to see what cleanup would remove before it removes it: no `--check`, and the plan-only mode refuses; the guide warns against a stamp that matches real records and gives no way to check the match. Ask: `cleanup --check` listing what it would take, recording nothing.

   Done in 0.15: `oom-mailshot cleanup --check` lists what it would do (each revert with its records, each delete and archive, the blacklist rows, the catcher's mails of the stamp by count and subject) and records nothing; without `--yes`, `cleanup` prints the same listing and then refuses `needs-approval`.

5. Cleanup removed the tag `trade`, which carries no stamp; `prepare` made it and the revert deleted it, rightly, but the `removed:` block names only runs, not records. Ask: list the lists, contacts and tags removed, by id and name.

   Done in 0.15: the `removed:` block of `cleanup` names the records of each revert by id and name (`list 59 "T3-1705 List"`, `contacts 172 173`, `tags 46 "t3-1705" 47 "trade" (made by this run)`); a record the run made that carries no stamp is marked.

6. `oom-mailshot prepare ... --yes` a second time after the send printed the sent-before note and applied it: mailing 148 was created with no stop, so a repeated script run makes a draft each time. Ask: with `--yes`, require a flag when a sent mailing matches, or exit 1 as the `exists` hold does.

   Done in 0.15: when the create plan carries the sent-before note, an approved `prepare` (`--yes` or `approval = self`) stops with `refused/sent-before` (exit 1) and applies nothing; `--new-draft` makes the second mailing; without approval the plan is shown with the note.

7. `oom-ops runs --conf C --actor claude --since ...` listed ten `live-test` runs too: `--actor` matches planner, approver and applier, and the applier is the same OS user for everyone on the host. Ask: say so in the guide and prefer `--record`, or add a filter per role.

   Done in 0.15: `runs --actor X` matches a run X planned or approved (the applier is the OS user and no longer counts); `--planned-by`, `--approved-by` and `--applied-by` match one role each.

8. `oom-ops run mailing.subscribe ... --set email=a,b --set rows=contacts.csv` printed `usage: mailing.subscribe: give exactly one of rows, records, mapping, email (got rows email)` with no `fix:` line. Ask: a fix line.

   Done in 0.15: every parameter usage error carries `fix: oom-ops describe <op> lists the parameters`; `t/44` walks the registry and provokes one per operation.

9. `mailing.preview` printed `"from": "\"Administrator\" <admin@example.com>"` while the caught mail came from `notifications@example.com`. The preview does not show the address mail leaves from. Ask: show it, or say where it comes from.

   Done in 0.15: `mailing.preview` carries `sent_from` (the `From` header after Odoo's sender rewrite, worked out from the outgoing servers' `from_filter` and `mail.default.from` / `mail.catchall.domain`) and `from_note` (which case applied); `from` stays the mailing's `email_from`. Proved on 16 against the catcher (`t/85`).

10. `mailing.preview` prints the whole HTML (about 4 KB of layout CSS) as one JSON string; the body is buried. Ask: a way to leave the layout out, or the text part first.

   Done in 0.15: `mailing.preview` prints `text` before `html`; `html=0` leaves the html string out and `html=inner` returns the mailing body without the layout wrapper.

11. The guide says a click is "a GET of `<short_url>/m/<trace id>`"; there is no tool command for it as there is `open-check` for an open, and the GET needs the CA from the config. Not tried; `clicked` stayed 0. Ask: `oom-mailshot click-check`.

   Done in 0.15: `oom-mailshot click-check --mailing N --email A [--link URL]` follows the tracked link for the recipient's trace through the config's CA and prints `clicked: 0 -> 1`, the trace, and that a click also marked it opened; proved on 16 by `t/83`.

12. Every read prints to stderr `fields (what each row key means) not shown: --schema or --set fields=1 prints them; they are in <runs dir>/.../report.json`: the fields are said to be "in" a file the agent is told not to read, and each read leaves a run folder that fills `runs` listings. Ask: say in the guide that reads are registered, and point the hint at `--schema` only.

   Done in 0.15: a read prints one stderr line, `fields (what each row key means): oom-ops run <op> --schema --conf <conf>`; the run folder is no longer named.

13. `oom-mailshot watch --until done` on a done mailing printed `[+2s] mailing 147: done; ...` then `reached: done`; the `+2s` implies a wait that did not happen. Ask: "already done".

   Done in 0.15: `watch` reads once before it waits; a mailing that already holds the state prints `mailing N: done; ... (already)` and `reached: done`, with no `[+Ns]` prefix.

14. `oom-mailshot open-check --conf C --mailing 147 --email nobody@t3-1705.example.com` printed `refused/no-mail: the catcher holds no mail for 'Try-out t3-1705' to nobody@...`, fix "a recipient who was opted out or blacklisted has no mail". The address was never on the list, and the message did not tell the cases apart. Ask: check the traces and say "not a recipient of mailing 147".

   Done in 0.15: `open-check` and `click-check` read the traces before the catcher: no trace is `refused/not-recipient` (`A is not a recipient of mailing N: no trace`), a `cancel` trace is `refused/no-mail` saying opted out, blacklisted or a repeat address, and only a mailed address with no caught mail is `no-mail`, naming the catcher.

15. The catcher is never cleaned: after `cleanup`, the search for the stamp gives `messages_count: 7`. The guide says cleanup "reports what stayed and why" and never mentions the catcher. Ask: say what stays in the catcher and what an agent may do about it.

   Done in 0.15: `cleanup` removes the catcher's mails that match the stamp (by id; subject or recipient) and reports `catcher: removed N`; `--keep-mail` leaves them (`catcher: kept N`); without a catcher in the config it says nothing of one. The guide says so.

16. After cleanup, `oom-ops run mailing.status --conf C --set mailing=149` printed `usage: mailing.status: mailing 149 is archived; pass archived=1 to read it`, as the guide says, but as a usage error; `oom-mailshot status` has no flag for archived mailings. Ask: `--archived` on `status`, and a refused kind for the message.

   Done in 0.15 (OOM side): an archived mailing read without `archived=1` is `refused/archived` (exit 1) with the fix `pass --set archived=1`.
   Done in 0.15: `oom-mailshot status --archived` reads an archived mailing; without the flag the tool refuses `refused/archived` (exit 1) with the fix `oom-mailshot status --conf C --mailing N --archived`, whichever way the primitive says it.

17. `oom-ops withdraw` of a withdrawn run printed `refused/state: run ... is withdrawn; only a planned or approved run can be withdrawn`, fix "nothing to do". `refused/state` is not in the table in section 5, nor are `refused/needs-approval`, `no-mail` and `untested`. Ask: add them.

   Done in 0.15: the guide's error table (section 5) has a row for every code the tools print, `refused/state`, `needs-approval`, `untested` and `no-mail` among them, and `t/47` fails naming any code that lacks one.

What worked well, with the guide alone: the loop was the same everywhere and every refusal provoked on purpose named the thing and a fix (untested send, unapproved apply, withdrawn plan, bad id, missing list); the guide's quoted outputs matched line for line, including the held `exists` and `sent-kept` text, the untested refusal and the queue note about cron; the caught copy in `test` equalled what the catcher's API held, with the real unsubscribe link in the HTML part and the raw one in the text part as 7.1 warns; `open-check` moved opened 0 to 1 and the trace showed it; a send without `now` was done in one second; `prepare` after the send said it made a new draft; cleanup reverted both subscribe runs, deleted the draft, archived both sent mailings and left their traces readable, and the guide's statement of `recipients: 0` beside `expected: 2` was true on both.

Guide sentences that were wrong or incomplete:

- "Without `--yes` or `approval = self` in the config a writing command plans, stops and prints the `oom-ops approve` and `oom-ops apply` lines for a person" (7.1): true of `prepare`, `test` and `send`; `cleanup` does not plan, it refuses (item 4).
- "Give `--to` every time: without it the test goes to the connected user's address" (7.1): accurate, and the tool allows it silently (item 1).
- The `ids:` example `ids: list 21, contacts 81 82, mailing 71` (7.1): when the contacts were applied in an earlier call, `prepare --yes` printed `ids: list 59, mailing 147`, the contact ids only in that earlier result.
- "On a shared instance filter by `--actor` or `--record` from the start" (sections 2 and 4): `--actor` alone does not isolate an agent whose applier is the shared OS user (item 7).
- The error table (section 5) has no `refused/state`, `refused/needs-approval`, `refused/untested` or `refused/no-mail` (items 4, 17).
- "copy that file, append `mailcatcher = http://127.0.0.1:8025`" (section 3): does not say on its own line; a config without a final newline would merge the key into the last one.
- "It reports what stayed and why" (7.1, cleanup): the stayed mailings only; nothing of the catcher mail, nor of the unstamped tag it removed (items 5, 15).

Verdict: the guide alone was enough to run the whole mailshot both ways, and nothing had to be asked of a human. Without the catcher URL the agent would have stopped at the `test` step of the primitive flow (`doctor` says "no mailcatcher key"; the URL appears only in the config section and 7.2) and would have asked whether `mailing.preview` is proof enough before a send. It would also have asked before `cleanup` (no way to see what it matches, item 4) and about the seven mails left in the catcher (item 15).

# Fourth try-out, with the guide only (0.16): the mailshot and the documents

Run on 2026-10-15 (stamp `t4-2017`) by an agent that had `oom-ops guide` (the 0.16 guide), the tools' `--help`, the 16 configs for an API key and for a password credential, the catcher's URL as its one extra fact, and nothing else. Two tasks: the mailshot both ways, and three documents (an invoice, a sale order, a purchase order) printed to local files.

The mailshot: `doctor` on both configs (one warning: the proxy certificate expires in 0 days); `audience` on an absent list (refused); `prepare --yes` (list 102, contacts 286 287 288, tags 66 67, mailing 243); `send` before a test (refused `untested`); `test` with a bad id (refused `unknown-mailing`, exit 1), with no `--to` (usage, nothing sent), with `--mailing abc` (one line, usage); `test --to qa@t4-2017.example.com --yes` and the caught copy read through the catcher (HTML unsubscribe link real, text part raw, as 7.1 says); `send --now --yes`; `watch` (`(already)`); `status --traces --queue`; `open-check` (ann), `click-check` (ben), `open-check` on an address with no trace (refused `not-recipient`); a repeat `prepare` after the send (refused `sent-before`, no run recorded). Primitives: `mailing.subscribe email=` (list 103, contacts 289 290), `apply` unapproved (refused), `mailing.create` (244), `mailing.test` without `to` (planned to the connected user; withdrawn), `mailing.send` before any test (planned without a note; withdrawn), approve and apply of the withdrawn plan (refused `state`, `withdrawn`), `mailing.test to=`, `mailing.preview`, `mailing.send now=1`, `mailing.status traces=1`, open and click checks on 244. Final counters: 243 recipients 3, sent 3, opened 2, clicked 1; 244 recipients 2, sent 2, opened 2, clicked 1. `cleanup --check` listed 2 archives, 2 reverts, the tag `trade` as made by the run, 7 catcher mails; without `--yes` it listed and refused; with `--yes` it did all of it and a second `--check` said `would do nothing`. Left: 243 and 244 archived with their traces, by the ruling; nothing in the catcher.

The documents, with the password config: `core.import` with `key=` made partner 163, product 67, sale order 83 and its line (a second import with `key=order_id` and a `lookup`), purchase order 3 and its line, draft invoice 23 and its line. No primitive confirms an order or posts an invoice, so the three prints are a quotation, a draft purchase order and a draft invoice: `core.reports` then `core.report source=render` wrote three PDFs of one page each, mode 0600 (24,985 bytes, 25,823, 32,095), the invoice with `stored: 248`; `source=attachment` on it gave `checksum_ok: 1` and the same sha1. Through the API-key config: render refused `needs-session` with its fix; `source=attachment` on the sale order refused `no-stored-copy`; `source=auto` on the invoice returned the stored copy without a session. Cleanup: eight `revert` runs; the purchase order's revert FAILED ("In order to delete a purchase order, you must cancel it first") and `apply` printed `failed 1` with no reason on stdout; the partner's revert held `referenced` while the order stood; the agent set the order's state to cancel through `core.import on_match=overwrite` (a direct state write, which it flagged for a ruling), then `resume` unlinked the order and a fresh revert removed the partner. Nothing of the stamp is left.

1. `core.import` with a nested `order_line` printed `oom-ops: config: core.import: 'order_line' is a one2many field; load sale.order.line with its own import` then the config fix line (`check the config file ... oom-ops doctor`), exit 2; the same fix on a text key and on an existing output file. The message is right, the kind and fix are wrong. Ask: usage kind, a fix that matches.

Done in 0.17: `core.import`'s refusals of a one2many field, a text key and an existing output file are `usage` with fixes that match (`load <model> with its own import: oom-ops describe core.import`, `use a char, integer or many2one field as key`, `pass overwrite=1`), as is every other refusal in an operation about the parameters or the data (rows and mapping files, readers, output paths); `config` stays for the config file, credentials, behaviours, profiles and the transport.

2. Lines need their own import with `key=order_id` (or `move_id`), found by trial; the plan said `existing records considered: 91` (every line of every order), and a many2one key means a second line for the same order matches the first. Ask: a worked order-with-lines example in the guide, and a key that suits more than one line per order.

   Done in 0.17 (the guide half): section 4 of the guide has the worked order with lines, from nothing to three PDFs, with `key=order_id,product_id` for a line and a note that a many2one key alone suits one line per order; the key itself is the other piece's (docs/specs/primitives-4.md).
Done in 0.17 (the key half): `core.import key=order_id,product_id` works as a composite end to end: one existence match over all key fields (a many2one part resolved to the id), `unique_by` carrying the composite at apply, `existing records considered` counting only the lines of the orders the rows name, `no-key` naming the empty field. The composite key existed in part (the plan joined a composite for its existence index) and was made to work end to end here: a row's many2one part is resolved to the id Odoo's records carry, the existing records are scoped to the orders the rows name, and `unique_by` carries the composite. Proved offline (t/17) and live on 16 and 19 (t/96). The worked example is the guide's.

3. No primitive confirms an order or posts an invoice; section 4 says "confirm it first, or the title is a quotation's" and names nothing. Ask: say none exists, or add one.

   Done in 0.17 (the sentence): section 4 no longer says "confirm it first" and stops; it names `sale.confirm`, `purchase.confirm` and `account.post` (the operations are docs/specs/documents-pack.md).
   Done in 0.17: `sale.confirm`, `purchase.confirm` and `account.post` run Odoo's own actions, with `sale.cancel`, `purchase.cancel`, `account.cancel` and `account.draft` beside them (`docs/OPS.md`, "Confirming, cancelling and posting"); `t/48-core-report-live.t` now confirms and posts through them.

4. BUG: `oom-ops apply` of a revert whose single change failed printed `done 0 verified: 0 not verified: 0`, `failed 1` and no reason; Odoo's message was only in `journal.jsonl`. Ask: print the failed change (model, id, message) under the summary and a `fix:` naming `resume`.

Done in 0.17: `apply` prints `failed: <model> <id>: <Odoo's message, first line>` for each failed change and a `fix:` line naming `oom-ops resume --journal ... --conf ...` (with the cancel-first sentence on Odoo's state rule on a delete); `--json` carries `failed_changes` (t/44).

5. A revert of a purchase order cannot succeed unless the order is cancelled first, and the plan did not warn (the partner's did, `referenced`). Ask: hold with a state reason naming the cancel.

   Done in 0.17: the revert of a create holds `state` when the record is in a state Odoo does not delete from, with the reason naming the state and the operation (`purchase.order 3 is in state purchase; Odoo deletes an order only from cancel: oom-ops run purchase.cancel --set order=3`).

6. Cleaning up task 2's data has no tool; `cleanup --stamp` finds mailing data only; section 6 says `revert` undoes creates but not that order matters (lines, headers, product, partner). Ask: a cleanup for imported data, or a note on revert order.

   Done in 0.17: section 6 of the guide gives the order of reverts for imported data (lines, headers, product, partner), the `state` hold on an order and the operation that clears it, and says plainly that no stamp cleanup for imported data exists yet.

7. `mailing.test` without `to` planned `test of mailing 244 ... to admin@example.com`; `describe` says `default your own`. Ask: a plan note that the address is a real mailbox, as the tool says for `--to me`.

Done in 0.17: `mailing.test` without `to` plans with the note that the address is the connected user's own mailbox, a real one on a real instance, and that `to=` names a test address (t/42, t/85).

8. `mailing.send now=1` before any test planned with no note. Ask: a plan note `no applied mailing.test in this registry`.

Done in 0.17: `mailing.send` notes `no applied mailing.test of mailing N since it was last written is in this registry (oom-mailshot send refuses to send untested; this primitive does not)` when the registry holds none newer than the mailing's `write_date`; a note, not a hold (t/42, t/85).

9. Setting `state=cancel` on a purchase order through `core.import on_match=overwrite` is a direct state write, not Odoo's cancel; used only because the revert could not otherwise finish. Ask: say whether that is allowed, or give a cancel primitive.

   Done in 0.17: the ruling is that a state is changed through Odoo's own action, never written. `purchase.cancel` is the cancel primitive, and `core.import` holds a row that sets `state` on `sale.order`, `purchase.order` or `account.move` as `state-field`, naming the operation.

10. `mailing.subscribe email=` names contacts by the address's local part (`dee`, `eli`), with no stamp in the name. Ask: `name=` beside `email=`, or say the address is enough.

Done in 0.17: `mailing.subscribe` takes `names=` beside `email=` (same order, one per address; a different count is usage); without it the name stays the local part and `describe` says so (t/42, t/85).

11. The guide's example tag `trade` was created unstamped and cleanup removed it as made by the run; had it existed, it would have been shared. Ask: a note in 7.1.

   Done in 0.17: section 7.1 says the example tag `trade` is not stamped, that a tag that exists already is shared, and to stamp the tags in a trial.

12. `runs --actor claude` returned earlier try-outs' runs too: every config here has the same actor. Ask: suggest `--since`, or an actor that carries the stamp.

   Done in 0.17: section 2 says `actor` in a config copy may carry the stamp (`actor = t4-2017`), that `--since` narrows a shared registry, and that `--record` is the surest filter.

13. `cleanup --check` on a clean instance printed `would do nothing` and then a `then:` line for `--yes`. Ask: no `then:` when nothing would be done.

   Done in 0.17: `oom-mailshot cleanup --check` that finds nothing prints `would do nothing` with no `then:` line, and plain `cleanup` with nothing to do says the same and exits 0 without the `needs-approval` refusal; `t/46` covers both.

14. Retracted by the agent: `mailing.status subject=` is a known key; an unknown key is refused as usage.

15. `pages` (approximate) matched `pdfinfo` on all three; `file` reports 0 pages for these PDFs. Nothing to ask.

16. `doctor` prints the key file's and the password file's paths with their modes. Not secret. Ask: nothing, or the base name only.

   Done in 0.17: section 3 of the guide says `doctor` names the credential files by path and mode and that a path and a mode are not secrets; the output is unchanged.

17. `core.report` of a DRAFT invoice stored a copy (`stored: 248`), and `source=auto` returned that draft print; once posted, the stored copy would still be the draft's. Ask: say whether Odoo regenerates it (MAPPER-SPEC: it does not), or warn on a draft.

Done in 0.17: `core.report` of a draft record with a stored copy carries the note that the copy is the draft's and that Odoo does not refresh it after posting; `fields` says so for `stored`, and a row with a stored copy carries `stored_at` (its `create_date`) to compare with the record's `write_date` (t/48, t/48-core-report-live).

Guide sentences that were wrong or incomplete:

- Section 4: "confirm it first, or the title is a quotation's": no way to confirm is given (item 3).
- Section 4: "`docs/use-cases/documents.md` has the whole story": the file is in the repository, not the installed package.
- Section 4: a partner, an order and a draft invoice "can be made through `core.import`": lines are not covered (item 2).
- Section 5, `config`: "an unknown key, an unreadable file / correct the config file" does not match what the tool uses the kind for (item 1).
- Section 2, `--actor` with the config's actor: separates nobody when every config says `claude` (item 12).
- Section 6: what a revert can undo, but not that Odoo's state rules (cancel before delete) fail the apply (item 5).

What now works that used to be awkward, checked by the agent against the guide's own text: `unknown-mailing` exit 1 in both tools; `test` without `--to` refused before anything is sent; `untested`; `sent-before` with no run recorded; `already-subscribed` on a repeat prepare; `watch` `(already)`; `open-check` and `click-check` moving the counters; `cleanup --check` with the made-by-this-run tag and the catcher subjects, and the catcher purge; `--archived`; `core.report` files with size, sha1 and pages; the `needs-session` refusal with its fix; a withdrawn plan refused by name on approve and apply.

What worked well: the loop never failed (every apply's `verified` equalled `done`); the `then:` and `fix:` lines carried the whole mailshot without a guess; the test shows the caught mail as a recipient sees it; the cleanup listing let the agent check before removing; `resume` repaired the failed revert; `revert` held the partner correctly while the order stood; the documents path was two commands and three PDFs with a checksum that matched the stored copy.

Verdict: the guide alone was enough for the mailshot both ways, with no human needed. For the documents it printed the three PDFs, but only after trial and error on lines, and it could not reach a confirmed order or a posted invoice. Stops for a human: confirming and posting (no primitive), the purchase order that would not delete until cancelled (the direct state write needs a ruling), and the cleanup order for imported data.

# Fifth try-out, with the guide only (0.17): the documents end to end

Run on 2026-10-16 (stamp `t5-0510`) by an agent that had `oom-ops guide` (the 0.17 guide), the shipped documents use case, the tools' `--help`, the two 16 configs, and nothing else, while another agent worked live on the same cluster. It made partner 189, products 99 and 100, sale order 135 (S00134), purchase order 25 (P00024) and invoice 54 (INV/2026/00005), each with two lines, every write under a config copy with `actor = t5-0510` so `runs --actor` found only its runs; re-ran a line import (`skip 2 unchanged`); `sale.confirm`, `purchase.confirm`, `account.post` (the number read back); the wrong things (a second confirm, a second post, cancelling a posted move, a bad id, a bad name, a bad report, an unknown and a missing parameter, `state` in a row, a reprint onto an existing file, a render over the API key), each refused by name with a fix and no write; `core.reports`, `core.report` for the three (26,296, 31,746 and 34,342 bytes, one page each, `pdfinfo` and `sha1sum` agreeing with the rows; the invoice with `stored: 270` and `stored_at`), the stored copy read back with both configs, same sha1, `checksum_ok: 1`. Then the reverts: the three line runs each planned clean and FAILED on apply (Odoo: a line of a posted entry, of a confirmed sale order, of a confirmed purchase order cannot be deleted); `account.draft`, `sale.cancel`, `purchase.cancel`, then `resume` finished them; the three headers reverted; the partner held `changed-since` (`customer_rank: 1 -> 2`, bumped by the confirm) and the products held `referenced` (three cancelled stock moves each, made by the confirms); both archived through `core.import on_match=overwrite` with `active=0`; twelve all-held or nothing-to-apply runs withdrawn by hand. Left on demo16: the archived partner and products, the cancelled moves and pickings, the consumed numbers.

1. BUG: `revert` of a line run (invoice lines, invoice posted) planned `will write 2 undo-create` with no hold and applied `failed: account.move.line 150: You cannot delete an item linked to a posted entry`, exit 3; the same for the lines of a confirmed sale order and of a confirmed purchase order. Section 6's "the revert reads state at plan time and holds" is true of headers only. Ask: a line's revert looks at its parent's state and holds `state` naming `account.draft`, `sale.cancel` or `purchase.cancel`.
   Done in 0.18: the behaviour files of `sale.order.line`, `purchase.order.line` and `account.move.line` (16, 18, 19) carry `unlink_requires: { parent: order_id | move_id, state: [...] }`; the revert of a created line reads the parent's state at plan time and holds `state` with the reason `account.move.line 150: its move INV/2026/00005 (54) is posted; Odoo deletes a line only from draft or cancel: oom-ops run account.draft --set move=54`; with the parent in a state Odoo deletes from, the revert plans the delete and it applies. Proved offline (t/50) and live on 16, 18 and 19 (t/49-documents-pack-live.t, 2026-10-16). `core.import` deletes nothing, so it takes no such look; `mailing.delete` is unchanged.

2. BUG: `runs --op revert` shows the three failed reverts as `applied` with TOUCHED `-`, though they applied nothing and exited 3. Ask: `failed` or `partly-applied`.
   Done in 0.18: a run that ended with a change failed or not attempted reads `failed` (none applied) or `partly-applied` (some applied first), `applied` only when nothing failed; `runs` shows the state and TOUCHED lists what was applied; a run.json written earlier is read the same way (t/31, t/50).

3. BUG: after `resume` removed the lines, `runs --op core.import` still shows the three line runs as `applied`; the header runs show `reverted`. Ask: mark the original run reverted when the resume completes the undo.
   Done in 0.18: `resume` of a revert carries the run it undoes and the run it resumes (`run.json` `reverts`, `resumes`); when it leaves nothing failed the original reads `reverted` (`partly-reverted` when a change stays held), the revert run it finished reads `applied` (`resumed_by` names the resume) (t/50).

4. `revert` of the partner held `changed-since: res.partner 189 has moved on since (customer_rank: 1 -> 2)`: `sale.confirm` bumps the rank, so a partner that had an order confirmed can never be reverted, and the guide's own walk always ends here. Ask: leave Odoo's counters out of the comparison, or say the partner is archived.
   Done in 0.18: the `res.partner` behaviour file (16, 18, 19) names `volatile` fields, and the changed-since comparison leaves them out. The source and a live probe on 16, 18 and 19 show the rank is bumped by posting an invoice or bill (`account_move._post`), not by `sale.confirm` or `purchase.confirm`: no field of the partner moved on a confirm, `customer_rank` went 0 to 1 on a post. `product.product` has no counter a confirm or a post touches (only `write_date`, which is left out already), so it has no volatile fields.

5. `revert` of the products held `referenced: 3 stock.move row(s) point at product.product 100 ... ondelete restrict`; the fix "remove or repoint them first" names nothing OOM can do; the guide says "archive it or leave it" and names no operation. The agent found `core.import on_match=overwrite` with `active=0`. Ask: name that route or add an archive operation; say in section 4 that confirming an order makes products undeletable. Done in 0.18: `core.archive` and `core.unarchive` (Odoo's `action_archive`, never a write of `active`); the revert's fix line naming it is the runner piece's.

   Done in 0.18: the guide (section 6) walks lines, headers, then product and partner archived with `core.archive`, and says the archived partner and products, cancelled moves and pickings and consumed numbers are the expected end of a trial that confirmed anything; section 4 says confirming makes products undeletable (the operation is docs/specs/primitives-5.md).

6. `core.skeleton` prints one JSON object whose `mapping` is an escaped string; nothing is written; `--help` also lists `mapping-skeleton`. Ask: write the file or print plain text; one name.
6. `core.skeleton` prints one JSON object whose `mapping` is an escaped string; nothing is written; `--help` also lists `mapping-skeleton`. Ask: write the file or print plain text; one name. Done in 0.18: `skeleton` is the one listed command (`mapping-skeleton` still works, unlisted); plain text on stdout, JSON only with `--json`, `--set out=FILE` writes it (0600).

7. `sale.confirm` planned `will write 1 transition: 1` and `side effects: 2 standing`; neither the summary nor `show` prints the state before and after, and the order number appears only in the apply line. Ask: `sale.order 135 (S00134): draft -> sale` in the plan. Done in 0.18: the plan summary and `--json` carry the transition line (`sale.order 135 (S00134): draft -> sale`).

8. A plan that holds everything or has nothing to apply stays `planned` in `runs` and counts as live; twelve of them were withdrawn by hand. Ask: a closed state for nothing-to-apply runs, or `withdraw` taking several ids.
   Done in 0.18: a plan with nothing to apply is recorded in state `nothing` (closed; `runs --all` or `--state nothing` lists it), `approve` and `apply` of it say so and exit 0 without a write; `withdraw` takes several `--run` ids (or a comma list) and `--planned-by X [--since T]` for every planned run of an actor, one line each.

9. `core.import --check` is the only way to read an order, invoice or line back (`unresolved: unknown order_id ...`). Ask: a plain `core.read`, or say the import's `--check` is the read. Done in 0.18: `core.read`, the plain read (an import's `--check` is not).

   Done in 0.18: the guide (section 4) names `core.read` as the plain read and says an import's `--check` is not one.

10. `stored` is `270`, an id; the guide says it "names the copy" and the use case names `INV_2026_00005.pdf`. Ask: print the name, or word it as an id.
10. `stored` is `270`, an id; the guide says it "names the copy" and the use case names `INV_2026_00005.pdf`. Ask: print the name, or word it as an id. Done in 0.18: the row carries `stored_name` beside `stored` (the id).

11. `matrix --conf C --series 16` refused `--series and --conf both name a series; give one`; the matrix lists the seven state operations after `behaviours` and `portal-user`, and the two report reads before `core.check`. Ask: accept both when they agree; order by pack. Done in 0.18: `--conf` and `--series` are accepted when they agree; the listing is in pack order, `core.report` and `core.reports` among the core reads.

12. `doctor` on both configs exits 1: `warn tls.chain verifies; expires 2026-10-16T16:01:48Z (0 days)`. The proxy leaf expires today. Ask: renew it (an operator item, not OOM's).

   Done in 0.18: the guide (section 3) says a short `tls.chain` expiry on a development cluster whose proxy uses an internal CA is expected and renews itself, that `doctor` exits 1 on the warning and the agent carries on, and that on a real instance a short expiry is the operator's to look at.

13. The re-run of the invoice-line import reported `existing records considered: 4` for two lines: Odoo added the receivable and tax lines. Correct, but section 4 says it "counts only the lines of the orders in your file". Ask: one clause.

   Done in 0.18: the guide (section 4) says `existing records considered` counts the lines Odoo added too (receivable and tax lines).

14. The same product on both lines of a document is held `duplicate-in-source` under the composite key; the agent made a second product. Ask: say so beside the example.

   Done in 0.18: the guide (section 4) says the same product twice on one document is held `duplicate-in-source`, so a trial uses two products.

15. The reprint refusal (`cannot write ...: it exists; overwrite=1 replaces it`) exits 2 as `usage` though the call was right. Ask: a refusal.
15. The reprint refusal (`cannot write ...: it exists; overwrite=1 replaces it`) exits 2 as `usage` though the call was right. Ask: a refusal. Done in 0.18: the reprint is `refused/exists`, exit 1, fix `pass --set overwrite=1`.

Guide sentences that were wrong or incomplete:

- Section 6: "the lines, then the headers (cancel an order first if the `state` hold says so)": for lines the hold never fires (item 1); and the walk ends with the product and partner held (items 4, 5).
- Section 6: "The earlier run then shows `reverted` in `oom-ops runs`": not after a failed revert and `resume` (item 3).
- Section 4: "one change in the bucket `transition`, with the state before and after": not printed (item 7).
- Section 4: "`core.skeleton` writes a commented mapping": it prints JSON (item 6).
- Section 4: "its row's `stored` names the copy": an id (item 10).
- Section 4: "the state operations are written to their specification": they ran and the matrix says `live`.
- Section 6 and the use case: `account.draft` before the invoice lines can go is not named.

What now works that used to be awkward: a print from nothing with the password config, size, sha1 and pages agreeing with `pdfinfo` and `sha1sum`; composite line keys for both `order_id,product_id` and `move_id,product_id`, a re-run skipping, a duplicate held by name; `lookup` by `ref` and `default_code` so no id is needed anywhere; the state operations by `name=` or id, `already`, `posted`, `unknown-sale.order` each with a fix, `account.post` reading back the number; `state` in a row held `state-field` naming the operations; the stored copy over the API key with `checksum_ok`, render and `auto` refusing `needs-session`; a failed change printed with Odoo's message and a `resume` fix, `resume` replanning only the rest; the actor stamp in a config copy isolating the runs; the reverts in the guide's order taking away six lines and three headers.

What worked well: every step had a plan, a read-back and a `then:`; errors uniform; every wrong thing answered by name with no write; the revert holds precise and quoting the field values; `core.report` the best part, a PDF with sha1, size and pages in one call and the stored copy matching the render byte for byte; `show` and `runs --record` finding each journal.

Verdict: the guide alone was enough to reach three printed files, the stored-copy comparison, every provoked refusal and most of the cleanup. Three stops for a human: the first failed line revert (the plan said clean); the partner and products held with no named archive operation (the agent judged the `core.import` overwrite inside the rules; a stricter agent would have stopped); and the end state (archived records and cancelled moves remain, which the guide does not say is expected).

# Sixth try-out, with the guide only (0.19): the documents to the end state and a mailshot

Run on 2026-10-16 (stamp `t6-1016`) by an agent that had `oom-ops guide` (the 0.19 guide), the shipped use cases, the tools' `--help`, the two 16 configs, and nothing else, while another agent worked live on the same cluster.

## The run

I ran everything from a copy of the password config (`<scratchpad>/t6.conf`, mode 0600) with two lines added as the guide allows: `mailcatcher = http://127.0.0.1:8025` and `actor = t6-1016`. The password credential did everything, including the imports, so I never needed the API-key config except for its `doctor`. Commands in order: `oom-ops doctor` on both configs, `oom-ops matrix --series 16`, then `core.import` for res.partner (partner 250), product.product (113, 114), sale.order (161, S00160), purchase.order (38, P00037), account.move (74), then the three line imports (sale lines 220 221, purchase lines 41 42, invoice lines 210 213; Odoo added tax line 211 and receivable line 212). Each was run, approved, applied. Then `sale.confirm order=161`, `purchase.confirm order=38`, `account.post move=74` (INV/2026/00005), `core.read` on all three and on the lines, `core.reports` and `core.report` x3 with `source=render`, a second `core.report source=attachment` of the invoice, and the wrong-things tests (section 2). Teardown: `sale.cancel 161`, `purchase.cancel 38`, `account.draft 74`, `revert` of the three line runs, `revert` of the three header runs, `core.archive` of products 113,114 and of the partner by `record=ref=t6-1016-cust`. Mailshot: `oom-mailshot prepare --yes` (list 150, contacts 418 419 420, tag 82, mailing 346), `mailing.subscribe mode=unsubscribe` for the -c address, `audience`, `mailing.preview`, `send` before test (refused), `test` with no `--to` (refused), `test --to t6-1016-test@example.com`, `send` (queue, no `--now`), a `mailing.status traces=1 queue=1` poll loop, `watch --until done`, `status --traces --queue`, `cleanup --check`, `cleanup --yes`, `status --archived`.

Files on disk (all one page, `pdfinfo` present):

- `.../scratchpad/out/sale.report_saleorder-161.pdf`, 26416 bytes, 1 page, sha1 `2a30627770902d14d5b38cf21af7290a88b11ed2` (this is the overwritten file; the first print had sha1 `d06d87e84d492190e550e9eaa5c130432fbe7d53`, same size). No stored copy.
- `.../scratchpad/out/purchase.report_purchaseorder-38.pdf`, 32294 bytes, 1 page, sha1 `68be8bedf9ebe5fe4e87ef48b559841001bb9b12`. No stored copy.
- `.../scratchpad/out/account.report_invoice_with_payments-74.pdf`, 34590 bytes, 1 page, sha1 `8b50a8cd904a44ee74a685f5162a5365acba55b4`, `stored` 279, `stored_name` INV_2026_00005.pdf, `stored_at` 2026-10-16 11:38:06.
- `.../scratchpad/out-stored/account.report_invoice_with_payments-74.pdf`, 34590 bytes, 1 page, same sha1, `cmp` says identical, `checksum_ok: 1`.

(Full directory prefix is `<scratchpad>/`.)

Final mailing 346 counters: done; recipients 3, expected 3, sent 2, delivered 2, opened 0, clicked 0, bounced 0, cancelled 1, failed 0. After cleanup (read with `--archived`): recipients 0, expected 3, sent 2, delivered 2, cancelled 1. Traces 985 (a, sent), 986 (b, sent), 987 (c, cancel, mail_optout). The catcher held three mails for the stamp: a, b and the test to `t6-1016-test@example.com`. The two expected deliveries arrived.

Removed: the three line runs and three header runs were reverted (all six run records read `reverted`); sale order, purchase order and invoice rows are gone (reads return 0 rows). Cleanup archived mailing 346, reverted both subscribe runs (list 150, contacts 418-420, tag 82), and removed 3 catcher mails (search for `t6-1016` now returns 0). Left on the instance: archived partner 250, archived products 113 and 114, three cancelled pickings (337 WH/PICK/00179, 338 WH/OUT/00114, 339 WH/IN/00046) and six cancelled stock moves, consumed numbers S00160, P00037, INV/2026/00005, and the archived sent mailing 346 with its traces. This is the end state the guide describes. The registry shows 8 closed `nothing` runs (the provoked holds), no live planned run, and every other run `applied` or `reverted`; `runs --since 2026-10-16T11:36:00Z --actor t6-1016` showed them all in the expected states. The product and partner import runs stay `applied` (they were archived, not reverted), as the guide implies.

## Friction items

1. `oom-ops doctor --conf <either config>`. Printed `warn    tls.chain   verifies; expires 2026-10-16T16:01:48Z (0 days)` and exit 1. The guide covers this on a dev cluster, so it was expected. Ask: none. Note that both configs also print `info config.mailcatcher no mailcatcher key`, as the guide says, and my copy with the key printed `ok http://127.0.0.1:8025 answers /api/v1/info`. The JSON summary of that copy says `"info" : 0` while the text form of the same check counts info lines separately; consistent. Nothing else unexpected in `doctor` or in `matrix --series 16`. In `matrix`, `core.rights`, `core.whoami`, `transport.xmlrpc` and most `crm.*` are `-` (unprobed) on 16; `behaviours` is `src`.

2. `oom-ops run account.post --conf $C --set move=74` (draft). The plan line printed `account.move 74: draft -> posted`, with no number, whereas `sale.order 161 (S00160): draft -> sale` has one. The guide says the plan prints "the record, its number and the state before and after". A draft invoice has no number yet, so this is right, but the guide could say "a draft invoice has none until it is posted". Ask: one clause in section 4.

3. `oom-ops run core.report ... --set source=attachment` on the invoice. The row has `"source" : "attachment 279"`, `"stored_at"` and a `note` "the newest PDF on the record: the report's attachment expression is not a plain string", but no `stored` and no `stored_name`, which the guide leads the reader to expect on a print row. The note is not in the guide and reads oddly for a report that has a plain-looking expression. Ask: either put `stored`/`stored_name` on the attachment row, or document that they appear only on a render row, and explain the note.

4. The stored copy and the print are the same thing. `core.report source=render` of the posted invoice created attachment 279 at 11:38:06 (the time of my print, 26 seconds after posting), and `source=attachment` returned it byte for byte. So step 6 (compare stored copy with your print) cannot show anything but equality when the first print is made after posting. The guide's warning (print after posting, never before) is right and worked. Ask: say that the first render is what gets stored, so a comparison is only informative if a print was made earlier, or if the stored copy is older than a change.

5. Reprint of an unstored report with `overwrite=1`. `core.report` of the sale order twice gave sha1 `d06d87e8...` then `2a306277...` with the same size 26416. A re-render is not byte-stable (Qt 4.8.7 puts a creation date in the PDF). The overwrite also loses the earlier file. Ask: add to section 4 that sha1 is stable only for a stored copy (Producer: Odoo) and not for a re-render.

6. `oom-ops run core.report ... dir=<existing file's dir>` without overwrite. Printed `oom-ops: refused/exists: cannot write .../sale.report_saleorder-161.pdf: it exists; overwrite=1 replaces it` then `fix: pass --set overwrite=1`, exit 1. Good. No ask.

7. Wrong things, each exact:
   - `sale.confirm --set order=161` on a confirmed order: hold `already [sale.confirm:sale.order 161]: sale.order 161 (S00160) is already in state sale`, `nothing to apply`, exit 0.
   - `account.post --set move=74` on a posted invoice: hold `already ... account.move 74 (INV/2026/00005) is already in state posted`, exit 0.
   - `revert` of the invoice-line import while posted: `hold 2 state: 2`, `state: account.move.line 213: its move INV/2026/00005 (74) is posted; Odoo deletes a line only from draft or cancel: oom-ops run account.draft --set move=74`. Exactly as the guide says.
   - Bad id `order=99999999`: hold `unknown-sale.order ... no sale.order matches '99999999'`, exit 0. Bad name `order=name=S99999`: same hold. A bare word `purchase.confirm --set order=nonsense`: `oom-ops: usage: purchase.confirm: 'nonsense' is neither an id nor name=<text>` with `fix: pass --set order=12 or --set order=name=<number>`, exit 2. So a missing record is a hold (exit 0) but a malformed reference is a usage error (exit 2). Defensible, but an agent that checks only the exit code sees a missing record as success. Ask: one sentence in the guide that a hold exits 0 so the script must read `hold`/`nothing_to_apply`.
   - Row setting `state` through `core.import`: `hold 1 state-field: 1`, `state-field [src:row1]: sale.order state is changed through Odoo's own action, never written: oom-ops run sale.confirm, oom-ops run sale.cancel; take state out of the row`. The row asked for `draft`; no operation names the way back to draft for a sale order (`sale.cancel` goes to cancel). Ask: say what resets a cancelled order to draft, or that nothing does.
   - Rerun of line imports (sale and invoice): `skip 2 unchanged: 2`, `existing records considered: 2` (sale) and `4` (invoice), `nothing to apply`. Exactly as the guide says.
   - Approve and apply of a `nothing` run: both printed `run 20261016113850-account.post has nothing to apply: every row is held or skipped, so it is closed and nothing was written`, exit 0. Works as the guide says.

8. A same-second plan got the id `20261016113855-core.import-2`. The suffix is not described in the guide. Harmless. Ask: mention it in the run-registry section.

9. `oom-ops revert --journal <header run>` for the invoice. Hold text: `account.move 74 is in state posted; Odoo deletes an move only from draft or cancel`. BUG: typo, "an move". Also the sale-order header hold says "draft or cancel" while its lines say "draft or sent or cancel"; harmless.

10. After `account.draft` the invoice header revert was NOT blocked by Odoo's posted-before rule and the draft invoice (name INV/2026/00005 kept) was unlinked and verified. The guide's text on the sequence ("a consumed number stays consumed") is confirmed; nothing in the guide mentions that a once-posted invoice can still be deleted here. Ask: none needed, but say so, because an agent with Odoo knowledge expects `You cannot delete an entry which has been posted once`.

11. Partner at the end. `revert --check` of the partner import, planned after the invoice was gone, showed `will write 1 undo-create: 1`, `hold 0`: the partner could have been deleted, not archived. Before the invoice was removed it was held `referenced: 1 account.move row(s) point at res.partner 250`. The guide step 3 says partner and product "held referenced ... archive them instead" and the expected end state lists the partner as archived. I archived it, as told. Ask: say that a partner is held only while a document points at it, and that after the headers are gone `revert --check` may allow a real delete; decide which the expected end state is.

12. `mailing.test` and `mailing.send` plans via `oom-mailshot ... --yes`. All fine. `send` without `--now` completed inside the apply (the output already read `mailing 346: done`), so `watch` printed `(already)`. The send note says the next mass-mailing cron call is `2026-10-17 09:16:42 UTC` "with no cron worker", yet delivery was immediate because Odoo made a one-off cron trigger. Ask: none; the note is accurate but alarming. A later `mailing.status` shows `queue_due.mass_mailing.triggers: ["2027-01-01 08:00:00"]`, which belongs to someone else's scheduled mailing and is correctly not mine.

13. `oom-ops run mailing.status --set mailing=346 --set traces=1 --set queue=1` and `oom-mailshot status --traces --queue`. Printed `mail queue: cancel 1` and `"queue": [ { "count": 1, "state": "cancel" } ]`; trace 987 carries `mail_id: 1240`. The guide says `--queue` is "the mail still waiting (empty once delivered: a mass mail deletes its row)". The opted-out recipient leaves a cancelled mail row. Ask: say that opted-out, blacklisted and duplicate recipients leave a `cancel` row in the queue view, which is not a stuck mail.

14. `oom-mailshot cleanup --check` listed `would revert 20261016114133-mailing.subscribe` and `...114129...`, newest first, with the tag `82 "t6-1016"` not marked "(made by this run)" because it carries the stamp. Good: stamping the tag, as the guide advises, removed the unstamped-tag note. Cleanup removed 3 catcher mails. No ask.

15. `mailing.preview` output carries a very long `html` string after the other keys; I piped to `head` and cut it. With `--json` it is one line. Ask: none.

16. The first `core.import` plans print `existing records considered: 148 (archived included)` for partner but `67` for sale.order and `17` for account.move (no move_type filter). Harmless. No ask.

## Guide sentences that were wrong or incomplete

- "`--queue` the mail still waiting (empty once delivered: a mass mail deletes its row)". True for delivered mails. An opted-out recipient leaves a `cancel` row, so the queue read `cancel 1`.
- "Only a report whose `attachment` is set stores a copy (the invoice on 16): its row's `stored` is the id of the copy and `stored_name` its file name ... and `source=attachment` returns the first print, with `checksum_ok`." The render row had `stored`, `stored_name`, `stored_at`; the attachment row had `source: "attachment 279"`, `stored_at`, `checksum_ok` and an extra `note`, but no `stored` or `stored_name`.
- "A partner or product that something still points at is held `referenced` ... Archive them instead" (step 3 of the reverse order) and "the expected end ... the partner and the products archived". The partner was held only while the invoice existed; once the invoice header was reverted the partner revert was plannable with no hold. Archiving still matched the stated end state, but the wording suggests the partner can never be removed.
- "the plan prints it as a line, `sale.order 135 (S00134): draft -> sale`, the record, its number" is true for orders and for a posted-to-draft invoice, but a draft invoice prints no number (`account.move 74: draft -> posted`).
- "`hold N` ... A hold is never written" with "exit code is 0" for `nothing to apply`: true, but the guide does not say that a bad id or name on a state operation is such a hold and exits 0, while a malformed reference exits 2.
- Not wrong but missing: no operation resets a cancelled sale order to draft; a re-rendered PDF is not byte-stable; the `-2` suffix on a same-second run id.

## What now works that used to be awkward

The guide's own text names the awkward things of the earlier tries, and I could check them. The whole documents walk ran with this guide alone: every `core.import` header and line import took the composite keys and `lookup` as written, with no dead end. The state operations name records by id or `name=`, hold with a named reason on a repeat, and `revert` turns the order of teardown into a series of readable holds that each name the operation to run (`sale.cancel`, `purchase.cancel`, `account.draft`), so I never had to guess. The `nothing` state closes provoked holds without a `withdraw`, and `approve`/`apply` on such a run say so and exit 0. `core.report` renders with the password credential, refuses an existing file by name with a fix, and gave size, sha1, page count and the stored-copy fields in one row. `core.skeleton`, `core.read` with `_name` columns, `core.archive` with `record=ref=...` all behaved as documented. On the mailshot side, the `mailcatcher` copy of the config, `--to` being required, `untested` refusal, a draft-to-done send in one call, `watch (already)`, `--traces --queue` in both tools, `cleanup --check` with catcher removal and `--archived` reads all matched the text. The `actor` stamp in the config copy made `runs --actor t6-1016` return exactly my runs on a shared registry.

## What worked well

The plan, approve, apply loop was identical across every operation, and the apply read-backs (`verified: N`) made it unnecessary to check each write by hand. The hold texts are written for an agent: they say what, why and which command next. The shipped error table matched every code I met (`refused/exists`, `refused/untested`, `usage`, `hold/state`, `hold/state-field`, `hold/already`). The `--check` forms of `revert` and `cleanup` let me see consequences before approving. The provoked mistakes were all safe: nothing was written by a wrong call. The stamp on tag, list, contacts, subject and addresses let `cleanup` find and remove everything of the mailshot, including the catcher mails, in one call, and the instance shows no leftover of mine in mailing data.

## Verdict

Yes, the guide alone was enough for both tasks. No human step was needed. I never read anything under the OOM tree beyond the two configs, and every command I used is in `oom-ops guide`, the AGENT-GUIDE and `--help`. I found no BUG that blocks a task; the one real defect is the "an move" typo in the revert hold text, and the rest is wording: the queue's `cancel` row, the attachment row's missing `stored` keys, the partner archive-or-delete choice, hold exit codes, and the fact that the stored invoice copy is the first print so the comparison proves little. A human would need to step in only for the things the guide rightly leaves out: a short-lived TLS certificate on a real instance, an OS package, and a decision on whether the expected end state should archive or delete a partner that nothing points at any more. Left behind on demo16 for the owner: archived partner 250 and products 113 114, cancelled pickings 337 338 339 with their cancelled moves, archived mailing 346, and eight closed `nothing` run records under `runs16`.

# Seventh try-out, with the guide only (0.20): the documents on 18 and a mailshot on 16

Run on 2026-10-16 (stamp `t7-1016`) by an agent that had `oom-ops guide` (the 0.20 guide), the shipped use cases, the tools' `--help`, the 16 and 18 configs, and nothing else. It was the first try-out to run the documents walk on 18.

## The run

Documents on 18 (db demo18, config copy with `actor = t7-1016`, password credential). Commands in order: `doctor` on both 18 configs, `matrix --series 18`, then `core.import` of partner (res.partner 145), products (product.product 49 and 50), sale order (83, S00083), purchase order (33, P00033), invoice (account.move 50), then the three line imports (sale.order.line 130 131, purchase.order.line 37 38, account.move.line 107 110). Then `sale.confirm`, `purchase.confirm`, `account.post` (INV/2026/00002), a plain `core.read` of each, `sale.cancel`, `sale.cancel draft=1`, `sale.confirm` again (states read: sale, cancel, draft, sale). Then `core.reports` and `core.report` for the three documents, `core.report source=attachment` and `source=auto` for the invoice. Then the wrong-thing probes (see items). Then the undo: `account.draft` 50, `sale.cancel` 83, `purchase.cancel` 33, `revert` of the three line runs, `revert` of the three header runs, `revert` of the product run (held, `referenced: 2`), `core.archive` of products 49 and 50, `revert` of the partner run (planned clean). Then `core.read` with `archived=1` and `oom-ops runs --actor t7-1016`.

Files on disk, all under `<scratchpad>/t7/`:

- `out/account.report_invoice-50.pdf`, 30510 bytes, 1 page, sha1 5d9121b49456e8446e6d28a9b22280a1fc494662. No `stored`, `stored_name` or `stored_at` key on the row.
- `out/sale.report_saleorder-83.pdf`, 29800 bytes, 1 page, sha1 2077da1849b350e7bba12e52714d16e7bdc94d4e.
- `out/purchase.report_purchaseorder-33.pdf`, 31004 bytes, 1 page, sha1 80f28640e99097a9ee1f4ceb8eea24c6ce58c729.
- `out-stored/account.report_invoice-50.pdf`, 30510 bytes, 1 page, sha1 b1154ea1263710e4d1b78c713599b379ed6a7214. This is a second render (`source=auto`), not a stored copy. Same size, different sha1, as the guide says of re-renders. `pdfinfo` and `sha1sum` agree with the rows.

State on 18 after the undo: partner, three orders, invoice and all lines deleted. Left: products 49 and 50 archived, six cancelled stock moves (130 to 135), and the consumed sequence numbers (S00083, P00033, INV/2026/00002). `runs` shows the 7 reverts and the archive `applied`, the six header/line `core.import` runs and the partner run `reverted`, the product `core.import` run `applied` (its revert was held whole, so it stays), and ten `nothing` runs (the holds) under `--state nothing`.

Mailshot on 16 (db demo16, config copy with `actor` and `mailcatcher`): blacklist add of `t7-1016-c@example.com` (mail.blacklist 110), `oom-mailshot prepare --yes` (list 171, contacts 478 479, tag 90, mailing 398), blacklist remove, `mailing.subscribe` of -c (contact 480), blacklist add again, `audience`, `mailing.preview`, `test --to t7-1016-test@example.com --yes`, `send --now --yes`, `mailing.status` with no filter and with `mailing=398 queue=1 traces=1`, catcher check, `cleanup --check`, `cleanup --yes`, reads afterwards. Final counters of mailing 398 (archived): state done, recipients 0, recipients_now 0, expected 3, sent 2, delivered 2, opened 0, clicked 0, bounced 0, canceled 1, failed 0. Traces: a and b `sent`, c `cancel` with `mail_bl`. The catcher held three mails (a, b and the test address, none to c); cleanup removed all three; a search for `t7-1016` now returns 0. Cleanup archived mailing 398 (kept, with traces), removed the blacklist entry (row 110 is archived, not deleted, visible with `archived=1`), reverted the subscribe run (list 171, contacts 478 479, tag 90) and deleted contact 480. Left on 16: archived mailing 398 and archived blacklist row 110. Left in the catcher: nothing of mine.

## Friction items

1. `oom-ops doctor --conf <local18 or session18>`. Printed `fail    profile.mailing  series 16, 14 model(s), 29 field(s); missing on the server: ...`, summary `1 fail`, exit 2, on both configs. Also `warn behaviour.mailing.*  no mailing.contact behaviour for series 18; using 16`, `warn profile.stock  no stock profile for series 18; using 17`, `warn write.mail_server  no outgoing mail server`, `warn write.catchall`. 18: the guide says exit 2 is "a stop", yet on 18 a documents-only run is fine and exit 2 is permanent, because the mailing pack is refused by name there. Expected: a refused pack reported as `info` (like `config.mailcatcher`), so a healthy 18 exits 0 or 1. Ask: report `profile.mailing` as `info: not probed on 18` when the series is refused by name, and say in the guide that doctor exits 2 on 18 for this reason. The stock profile on 17 used for 18 is a real warning for anyone who confirms orders (confirm creates stock moves); the documents walk worked anyway.

2. `oom-ops run mailing.lists --conf <local18>`. Printed `oom-ops: refused/series: mailing.lists is not probed on Odoo 18: the mailing pack has a profile for series 16 only ...`, exit 1. Matches the guide ("refused by name"). Friction only in that `oom-ops run sale.nope` on 18 lists `mailing.*` among the known operations, and `matrix --series 18` marks them `ref`. Ask: none, or hide refused packs from the known list.

3. 18: `oom-ops run core.reports --conf <session18> --set model=account.move`. Printed three reports: `account.report_invoice_with_payments` (binding false), `account.report_original_vendor_bill` (binding true, attachment `'original_vendor_bill.pdf'`), `account.report_invoice` (binding true). The guide's own printing example uses `account.report_invoice_with_payments`, which is not bound on 18. The guide does say that on 18 the bound invoice report is `account.report_invoice`, but the example command stays on the 16 name. Ask: show the 18 name in the example, or let `core.reports` mark the Print-menu default.

4. 18: `oom-ops run core.report ... --set report=account.report_invoice --set record=name=INV/2026/00002 --set dir=...` printed a row with `pages 1`, `size 30510`, `sha1`, `source render`, and no `stored`, `stored_name` or `stored_at`, exit 0. Then `... --set source=attachment` printed `oom-ops: refused/no-stored-copy: core.report: report account.report_invoice stores no copy (its attachment expression is empty), so source=attachment has nothing to read` and `fix: use source=render ...`, exit 1. 18: the guide says the invoice stores a copy ("the invoice on 16"). On 18 it does not, so the task step "read the invoice's stored copy back and compare" cannot be done. What I did instead: `source=auto`, which rendered again (sha1 b1154ea1... against 5d9121b4..., same size 30510). The refusal text and the fix line are correct and clear. Ask: state in the guide that on 18 the invoice report stores no copy, and that a stored copy needs a report with `attachment` set (the bills report `account.report_original_vendor_bill` has one, for vendor bills).

5. `oom-ops run core.report ... --conf <local18>` (API key). Printed `oom-ops: refused/needs-session: core.report: rendering sale.report_saleorder for record 1 needs a web session ...` with a fix line, exit 1. Matches the guide. Noted because it is the first thing a reader with the API-key config meets; the guide explains it. I ran it against S00001, a record that is not mine, as a read-only probe; nothing was written.

6. `oom-ops run core.read ...` prints on stderr, every time, `fields (what each row key means): oom-ops run core.read --schema --conf ...`. Documented as "the fields hint", but it is repeated on every read and on `core.reports`, `core.report`, `mailing.status`. Ask: none; a way to silence it (`--quiet`) would help scripts that keep stderr.

7. 18, undo. `oom-ops revert --journal <sale lines run> --check` while the order was confirmed printed `hold 2 state: 2` and `state: sale.order.line 131: its order S00083 (83) is in state sale; Odoo deletes a line only from draft or sent or cancel: oom-ops run sale.cancel --set order=83`, exit 0. For purchase lines: `from draft or sent or to approve or cancel`. For invoice lines: `from draft or cancel: oom-ops run account.draft --set move=50`. The guide says "draft or cancel" for all. 18: the allowed states differ (sale lines also `sent`, purchase lines also `sent` and `to approve`). The holds name the right operation, so the walk works. Ask: update the guide sentence to say the list is in the hold.

8. `oom-ops revert --journal <invoice lines run>` plan note: `inbound references not counted (this user cannot read): account.automatic.entry.wizard`. Same kind of note on the products (`stock.warn.insufficient.qty`) and the partner (`hr.employee.base`). The user is `admin` with `system yes`. A system administrator reading "this user cannot read" a model is surprising, and the models are transient or abstract. Not a failure. Ask: skip transient and abstract models in this note, or say why they are unreadable.

9. `oom-ops revert --journal <product import run>` printed `hold 2 referenced: 2`, `referenced: 3 stock.move row(s) point at product.product 50 through product_id with ondelete restrict, so Odoo would refuse the delete ...`, `nothing to apply`, exit 0, and the product run stayed `applied` in `runs`. Matches the guide exactly (archive instead). The six stock moves are all `cancel`: three per product, from the two confirms of the sale order and the one of the purchase order. Ask: none.

10. Plan notes for the state operations print only `side effects: 2 standing, 0 suppressed by context (oom-ops show lists them)`. The guide says "the plan says so" about the consumed number and the cancelled delivery staying. Only `oom-ops show <run-id>` prints the effects (`the sequence is consumed for good`). Ask: print the one-line effect for `account.post`, `sale.confirm` and `purchase.confirm` in the plan itself, or change the guide to say `show`.

11. Two plans with identical content have identical approval fingerprints (the two `sale.confirm` plans for order 83 both show `a43ebe22...`). The fingerprint does not include the run id. Harmless here, since each approval is recorded against its own plan file. Ask: none; mention only so nobody treats the fingerprint as a plan id.

12. 16, order of steps. The task order was list, then blacklist -c instead of opting it out. I blacklisted first (blacklist of an address needs no contact), then `oom-mailshot prepare --yes`. Printed `hold 1 blacklisted: 1`, `blacklisted [row:row3]: t7-1016-c@example.com is on the blacklist: Odoo never mails it, so subscribing it would only look done; run mailing.blacklist mode=remove first if that is wanted`, and prepare went on without comment: list 171 with two contacts, mailing audience note `2 reachable address(es) of 2 subscription(s); 0 opted out, 0 blacklisted`, exit 0. The hold is correct and documented, but `prepare` exit 0 and "ids: list 171, contacts 478 479" hides that one of three rows was not subscribed. To get three contacts with -c blacklisted I had to remove the blacklist row, subscribe -c, and add it again (three extra plans). Ask: have `prepare` print a final line `1 row held (blacklisted)`, or tell the reader in 7.1 to subscribe first and blacklist after.

13. 16, blacklist ids. `mailing.blacklist` apply printed `custom: row:email (blacklist-add): returned 110`, with no `created:` block. The guide says ids are in `created`. Row 110 was found only in the `custom` line. Ask: report the blacklist row under `created: mail.blacklist` (add) or `written` (re-add of an archived row).

14. 16, cleanup. `oom-mailshot cleanup --stamp t7-1016 --check` printed `would delete contact t7-1016-c@example.com outright (no mailing.subscribe run of this registry made them)`, but run `20261016140423-mailing.subscribe` in this registry did make contact 480. That run named the list by id (`list=171`) and the contact by an unstamped name, so the stamp match missed it. The outcome was right (the contact is gone), but the reason printed is wrong. Cleanup applied in four plans and removed the catcher mails (3). Ask: match runs by the touched records as well as by stamp, or reword the line to "no stamped subscribe run".

15. 16, `mailing.status` with no filter printed two mailings (mine and 24), `unreadable_fields: []`, and no `unreadable` key on any row. The task asked to note any `unreadable` field. None appears with the admin key: `unreadable` is only produced for a mass-mailing-only user, which the four configs given do not allow. So that guide paragraph could not be exercised here. Ask: supply a mass-mailing-group config if this should be proved on each try-out.

16. `oom-ops runs --actor t7-1016` lists only the live and finished states. The ten `nothing` runs need `--state nothing`. The guide says so. Noted because `--actor` alone gives a short, tidy list that omits every hold and every refused-by-state probe.

17. `oom-mailshot status --mailing 398` after cleanup printed `oom-mailshot: refused/archived: status: mailing 398 is archived; pass --archived to read it`, exit 1, as the guide shows. `oom-mailshot status --mailing 398 --archived --traces --queue` printed the traces (a, b `sent`, c `cancel (mail_bl)`) and `mail queue: empty`. `mailing.status archived=1` prints `lists: []` and `recipients 0`, as the guide says.

18. Timing. Run ids carry UTC; the host clock in file listings is UTC+1. The cleanup plans carry `150634`, an hour after the send (`140515`). I believe the wait for hand approval of my raw commands accounts for the gap; I did not measure it. No bug; the `mailing.status` `write_date` on 398 reads `15:06:34` after the archive, so the counters can be dated from it.

## Guide sentences that were wrong or incomplete

- "On 18 the bound invoice report is `account.report_invoice`; the draft purchase order's is `purchase.report_purchasequotation`." Incomplete: on 18 the bound purchase report for a confirmed order is `purchase.report_purchaseorder` (bound, id 511); both purchase reports are bound. The guide's printing example commands use the 16 invoice report name (`account.report_invoice_with_payments`), which is unbound on 18.
- "Only a report whose `attachment` is set stores a copy (the invoice on 16)." True, but the walk then reads as if the invoice's stored copy can be read back for everyone. On 18 the invoice report has no `attachment`, so `source=attachment` is `refused/no-stored-copy` and the stored-copy comparison step is impossible. Only `account.report_original_vendor_bill` has an attachment on 18.
- "A line is looked at through its parent: the lines of a posted invoice, a confirmed sale order or a confirmed purchase order are held `state` ... `Odoo deletes a line only from draft or cancel`". On 18 the sale and purchase line holds read `draft or sent or cancel` and `draft or sent or to approve or cancel`. The operation named is still right.
- "Those effects are not all undone by the undo: a consumed number stays consumed and a cancelled delivery stays cancelled, and the plan says so." The plan only says `side effects: N standing (oom-ops show lists them)`; the effect text is in `oom-ops show`.
- "`doctor` exits 0 when everything is ok, 1 when there is a warning, 2 when something failed ... 2 is a stop." On 18 the mailing profile is a `fail` and doctor exits 2 although nothing a documents run needs is broken. The guide says nothing of this for 18.
- "the ids Odoo gave to what you made are in the `created` block of the apply result". The blacklist row id is in `custom` (`row:email (blacklist-add): returned 110`), not in `created`.
- Section 7.1: `prepare` "makes the list when it is absent" and subscribes the contacts file. Incomplete: a row whose address is already blacklisted is held, `prepare` still exits 0 and goes on to make the mailing, and the guide's `blacklisted` hold text does not warn that the list will be one short.
- "`cleanup` finds ... reverts the subscribe runs of the stamp". A subscribe run that named the list by id is not found by stamp; its contacts are deleted outright instead, with a reason line that says no run made them.

## What now works that used to be awkward

The guide says (and I saw) that several earlier hurdles are gone. The state operations run on 18 with no workaround: confirm, cancel, cancel with `draft=1`, confirm again, `account.post`, `account.draft`, `purchase.cancel` all verified, and every read-back state matched. A state set through `core.import` is held `state-field` and names the operation (exit 0). Rows of an import re-run skip as `unchanged` with `nothing to apply`. Line imports key on order plus product and find the header by its own key. Reverts read the parent's state at plan time and name the operation to run, so the fix is in the hold and no apply failed on Odoo's own rule. The partner reverts clean once the documents are gone; the products stay `referenced` and archive through `core.archive`, exactly as the guide predicts. `core.report` writes mode 0600 files with size, sha1 and page count, and the page counts matched `pdfinfo`. A config copy with `actor = t7-1016` made the approvals and `runs --actor` filter exact, with no other agent's runs mixed in. `oom-mailshot cleanup --check` listed everything first, removed the blacklist entry, the list, contacts and tag, archived the sent mailing and emptied the catcher of my three mails in one call. `mailing.status` with `queue=1 traces=1` shows the blacklisted recipient as a `cancel` trace with `failure_type mail_bl` and a `cancel` row in the queue, as the guide describes.

## What worked well

The guide's loop (plan, read, approve, apply, read back) held without surprise on a series it had not been run on. The exit codes matched the guide in every probe: a hold exits 0 (`already`, `unknown-sale.order`, `state`, `state-field`, `posted`, the revert holds), a bad reference form (`order=abc`) exits 2 with a fix line, an unknown operation or parameter exits 2, `refused/series`, `refused/needs-session`, `refused/no-stored-copy` and `refused/archived` exit 1. The refusal text always carried a `fix:` line. A bad id and a bad name both gave `unknown-sale.order` with the value quoted. The error table in section 5 had a row for every code I met. The plan summary lines (`will write`, `skip`, `hold`, `held:` reasons) were enough to decide each approval. The run registry gave a complete trail: each of my runs had a state that matched what I expected. Copying the config and adding one line each for `actor` and `mailcatcher` worked and is within the guide.

## Verdict

The guide alone was enough to run the whole documents walk on 18 and the mailshot on 16, with two exceptions that needed a decision rather than a human: the invoice stored copy cannot be read back on 18 (no attachment on that report), so I compared two renders instead; and the `unreadable` field of `mailing.status` could not be seen with an administrator config. A human would have to step in only for the approvals the owner gives by hand, for a config of a mass-mailing-only user if that paragraph is to be proved, and for the unlisted order of steps in the mailshot (blacklist after subscribing, or the contact is held). Three guide edits would remove the remaining friction: say that on 18 the invoice stores no copy, say that doctor exits 2 on 18 because the mailing pack is refused by name, and say that `prepare` holds a blacklisted address and still exits 0.

# Eighth try-out, with the guide only (0.21): the documents on 19 and a mailshot on 16 as a mailing operator

Run on 2026-10-16 (stamp `t8-1016`) by an agent that had `oom-ops guide` (the 0.21 guide), the shipped use cases, the tools' `--help`, the 16 and 19 configs, and nothing else. It was the first to run the documents walk on 19, and the first to run a mailshot as a user with only the mass-mailing group, made by itself from the guide.

Stamp t8-1016. OOM 0.21. Guide read in full (`/usr/share/doc/libodoo-oom-perl/AGENT-GUIDE.md`).

## The run

Part A, Odoo 19 (demo19__202610061502). I ran `oom-ops doctor` on both 19 configs (exit 1 each, only the `tls.chain` warn) and `oom-ops matrix --series 19`. I ran `core.reports` for account.move, sale.order and purchase.order. I imported a partner (res.partner 302, ref t8-1016-cust), two products (product.product 126 and 127), three headers (sale.order 183 = S00183, purchase.order 44 = P00044, account.move 93) and their lines (sale.order.line 268 269, purchase.order.line 50 51, account.move.line 223 226), each as `core.import`, approved and applied. I ran `sale.confirm` 183, `purchase.confirm` 44 and `account.post` 93 (number INV/2026/00011), and read each back with `core.read`. I ran `purchase.cancel` (state cancel), `purchase.cancel --set draft=1` (state draft) and `purchase.confirm` again (state purchase), reading the state each time. I printed with `core.report`, source render, using the password config: `account.report_invoice`, `sale.report_saleorder` and `purchase.report_purchaseorder`. I tried `source=attachment` and plain render with the API-key config. I then ran the wrong things (below, all `--check`), then `sale.cancel` 183, `purchase.cancel` 44, `account.draft` 93, then `revert` of the three line runs, the three header runs and the partner run, then `core.archive` of products 126 and 127. Every plan was read, approved and applied through `oom-ops approve` and `apply`.

Files on disk, all in `<scratchpad>/out/`, mode 0600, `pdfinfo` present:
- `account.report_invoice-93.pdf`, 30490 bytes, 1 page, sha1 e604f3689c6282cfe69e6a56b156a2b090451b4c
- `sale.report_saleorder-183.pdf`, 30211 bytes, 1 page, sha1 8c0d779a2f874b86e8a70248ac8a9f89c8de4e54
- `purchase.report_purchaseorder-44.pdf`, 30906 bytes, 1 page, sha1 04742f774f8991cfa57c3d454cdc1218e22ad151

(The same directory also holds three older PDFs from an earlier try-out, `-74`, `-38`, `-161`. They are not mine.) The stored copy on 19: `source=attachment` of the invoice is `refused/no-stored-copy`, as the guide says. Nothing to compare.

What the reverts left. On 19 the lines, the three headers and the partner were deleted. The two products stay, archived (126, 127, `active` 0). Left behind by Odoo: six cancelled stock moves in three pickings (WH/PICK/00263, WH/IN/00062, WH/IN/00063; the receipt was made twice because I cancelled and re-confirmed the purchase), and the consumed number INV/2026/00011. `oom-ops runs --since` shows my 24 runs; the six header and line imports and the partner import read `reverted`, the product import reads `applied`. That is the end state the guide describes.

Part B, Odoo 16 (demo16). I made user res.users 108 `t8-1016-op@example.com` with `core.user`, in two plans (create, then password). I copied the 16 API-key config to `op16.conf` in the scratchpad (login, `credential = password`, `password_file`, `actor = t8-1016`, `mailcatcher`), mode 0600, and ran `oom-ops doctor` as the user. `oom-mailshot prepare` failed once on a tags column (list 186 was made, then `tag-create` was refused). `prepare` again with an empty tags column made contacts 517 518 519 and mailing 429. `mailing.blacklist` of -c made mail.blacklist 119. Then `mailing.preview`, `oom-mailshot audience`, `send` (refused untested, as the guide says), `test --to t8-1016-a@example.com`, `send --now` (mail went, but the apply reported FAILED, exit 3), `watch`, `status --traces --queue`. I read `mailing.status` for 429 and with no filter. To test the queue path I made mailing 430 with `prepare --new-draft`, tested it to -b, and sent it without `--now`: clean, done at once, exit 0. Cleanup was `oom-mailshot cleanup --stamp t8-1016 --check`, then `--yes`, as the operator. The user was deactivated with `core.user` action `deactivate` on the admin config.

Final counters, both mailings the same: state done, recipients 3 (0 after cleanup, as the guide says), expected 3, sent 2, delivered 2, opened 0, clicked 0, bounced 0, cancelled 1, failed 0. Traces: a and b `sent`, c `cancel` with `mail_bl`.

Catcher: six mails arrived under the stamp (two tests, four sends: a and b twice), none to -c. Cleanup removed all six; a search for t8-1016 now returns none.

Left on 16: user 108 archived; mailings 429 and 430 archived (kept, as the ruling says); mail.blacklist 119 made inactive; list 186 `t8-1016 List` still active and empty (cleanup held its delete as `in-use`); run 20261016170511-mailing.subscribe stays `partly-applied`; run 20261016170610-mailing.send stays `failed` though the mail went. The password file `t8-1016-op.password` and `op16.conf` are still in the scratchpad (mode 0600). Contacts 517-519 were deleted.

## Friction items

1. 19: `oom-ops run core.reports --conf ops-local19.conf --set model=account.move` prints, for `account.report_invoice_with_payments`, `"note" : "Odoo's Print menu offers this one first for account.move"`. Exit 0. The guide's table says for 19 "19 names them as 18 does", and gives `account.report_invoice` for 18. I chose `account.report_invoice` ("PDF without Payment") because the guide says to choose by document, and it printed fine. A reader who follows the `note` gets the other report. Ask: add a 19 column to the table, and say that on 19 and 16 the note points at `with_payments`.

2. 19: `oom-ops matrix --series 19` lists `mailshot.*` as `-` (not probed) and `mailing.*` as `ref` (refused by name). Exit 0. The guide says the mailing operations are refused by name on other series, and the tool is not mentioned. I did not try `oom-mailshot` on 19, so that is unproved. Ask: mark `mailshot.*` as `ref` on 19, or say they are unprobed.

3. 19: `oom-ops run core.read --conf ops-local19.conf --set model=stock.move --set fields=name,state,picking_id` printed `oom-ops: usage: core.read: stock.move has no field 'name'`, with a fix line naming `core.skeleton`. Exit 2. On 16 the same field exists. The error was clear and I used `reference` instead. Ask: one line in the guide that stock.move has no `name` on 19.

4. `oom-ops run core.user --conf ops-local16.conf --set rows=users.jsonl --check` with a `create` row and a `password` row for the same login printed `hold 1 unknown-user: 1` and `unknown-user [src:row2]: no user 't8-1016-op@example.com'`. Exit 0. The guide says the operator is made with "a `create` row (...) and a `password` row" but not that they need two plans, nor the row shape (`action`, `groups` as a list of xml ids). I guessed `{"action":"create","login":...,"name":...,"email":...,"groups":["mass_mailing.group_mass_mailing_user"]}`; it worked. The helper the guide names, `t/lib/Odoo/Test/MailOperator.pm`, is in the repository, which I may not read. Ask: put the two example rows and the words "two plans, create first" in section 7 or 8.

5. OPERATOR: `oom-ops doctor --conf op16.conf` printed 9 `warn` lines and `summary: 45 ok, 9 warn, 0 fail, 1 skipped, 3 info, series 16, uid 108, exit 1`. The warns: six `probe.module:*` ("unreadable"), `modules` ("ir.module.module is not readable by this user"), `write.base_url`, and a `skipped write.catchall`. The three `probe.rights:*` `info` lines were as the guide says and a `probe.rights:ir.mail_server` was `ok`. The guide says only that an `info` is what to expect. Nothing says a mailing operator's doctor always exits 1. Ask: have doctor turn these into `info` when the user lacks the group, or say in the guide that a mailing operator sees about nine warns and exit 1.

6. OPERATOR: `oom-mailshot prepare --conf op16.conf --yes --list "t8-1016 List" --subject "Try-out t8-1016" --body body.html --contacts contacts.csv` (the contacts file with `t8-1016` in the tags column, as the guide's example has) printed `applied 20261016170511-mailing.subscribe: done 1, verified 1, not verified 0, FAILED 1, not attempted 3` and `FAILED tag-create tag:t8-1016: Odoo Server Error: You are not allowed to create 'Partner Tags' (res.partner.category) records. ... Extra Rights/Contact Creation ... Sales/User: Own Documents Only`. Exit 3. The list was made (186), no contacts. No `fix:` line and no `resume` hint were printed, unlike the guide's section 5 text. The guide's operator paragraph says the pack works for this user. Ask: say that tags need a group a mailing operator lacks, or have `prepare` hold a tags column up front with a message; and print the `fix:` line.

7. OPERATOR, BUG: `oom-mailshot send --conf op16.conf --mailing 429 --now --yes` printed `applied 20261016170610-mailing.send: done 0, verified 0, not verified 0, FAILED 1` and `FAILED send send:mailing 429: Odoo Server Error: You are not allowed to access 'Outgoing Mails' (mail.mail) records. ... Administration/Settings`, then `mailing 429: done; recipients 3, expected 3, sent 2, delivered 2 ...`. Exit 3. The mail did go (two in the catcher, mailing `done`), but the run reads `failed` in `oom-ops runs` and TOUCHED is `-`. The guide says a failed change is not retried, so an agent would stop with a sent mailing recorded as failed. Without `--now` (mailing 430) the same user got `done 1, verified 1`, exit 0. The `then:` line printed after a `test` recommends `send ... --now`, which is the broken path for this user. Ask: make the `--now` apply not read `mail.mail` (or treat a refused read-back as an unverified, not failed, change), and say in the guide that a mailing operator sends without `--now`.

8. OPERATOR: `oom-mailshot cleanup --conf op16.conf --stamp t8-1016 --check` printed `would delete list 186 (t8-1016 List) outright (no mailing.subscribe run in this registry touched it)`. But run 20261016170511-mailing.subscribe (partly-applied) lists `mailing.list:186` in TOUCHED. The apply then printed `in-use: list 186 (...) is named by mailing 429 (...); mailing 430 (...); delete or re-point those mailings first, or force=1 ...` and the list stays. Exit 0. The listing said "would delete" and the result was a hold. The reason in the listing is wrong. I left the list rather than use `force=1` on a kept record. Ask: make `--check` predict the `in-use` hold, and find a list through a partly-applied run.

9. `oom-mailshot prepare` and `mailing.archive` print `side effects: 6 standing, 0 suppressed by context (oom-ops show lists them)` with no `standing:` lines under it. The guide says from 0.21 one `standing:` line follows each. On 19, `sale.confirm` and the rest did print them. Ask: print them in the mailshot plans too, or say they are `oom-ops show` only for the pack.

10. `oom-ops revert --check` of the product import printed `referenced: referenced: 3 stock.move row(s) point at product.product 127 ...`. The word is doubled in the held line. Cosmetic.

11. `oom-ops run core.report ... --set source=attachment` into a directory that already holds the file printed `refused/exists` before it looked at the report, so the `no-stored-copy` and `needs-session` answers only show with a fresh `dir`. Exit 1. I used a new directory. Minor. Ask: check the report before the file.

12. The scratchpad directory was shared with earlier try-outs. The Write tool said "updated", not "created", for `print.sh`, `rv.sh`, `wrong.sh`, `mkconf.sh` and `mail1.sh`, so I may have overwritten earlier scripts with the same names. Nothing of OOM; a note for whoever runs the next one: give the files a stamped name.

13. Not friction, a check: `oom-ops runs --since 2026-10-16T16:59:00Z` and `--actor t8-1016` (stamp in the config copy) both gave only my runs; the approvals on 16 recorded `by t8-1016`. The guide's advice works.

## Guide sentences that were wrong or incomplete

- "16 and 19 bind all three invoice reports (19 names them as 18 does)." True for the bound set. But the table has no 19 column, and on 19 the `core.reports` note marks `account.report_invoice_with_payments` as the one Print offers first. Use `account.report_invoice` for a customer invoice on 19.
- "The pack works for a user with the mass-mailing group and none of an administrator's, an accountant's or an access-rights administrator's rights (proved on 16, 2026-10-16 ...)." True of the reads, preview, test, queue send, watch and cleanup. Not true of `prepare` with a tags column (partner tags need Contact Creation) and not true of `send --now` (reads `mail.mail`, run recorded `failed` though the mail went).
- "`core.user` ... makes the user with a `create` row (...) and a `password` row (...)". The password row is held `unknown-user` when planned with the create row. It needs its own plan after the create is applied. The row shape is not given.
- "A warning (...) exits 1 on a healthy instance" and the operator paragraph on `probe.rights`. For a mailing operator `doctor` also gives nine `warn` lines (module probes, `modules`, `write.base_url`) and exit 1. The guide only mentions `info`.
- "`prepare` ... `then: oom-mailshot test ...`" and, after the test, `then: oom-mailshot send ... --now`. For an operator `--now` fails (item 7).
- "It reverts the subscribe runs of the stamp (the lists, contacts and tags they made), and from 0.21 also a subscribe run that touched a stamped list". A subscribe run that stopped part way (`partly-applied`) is not reverted, and the list it made is not found as touched.
- Section 7 and the task say to "remove or archive the operator user the way the guide says". The guide has no sentence on removing a user. `oom-ops describe core.user` lists the `deactivate` bucket; I used a row `{"action":"deactivate","login":...}` with the admin config.
- "A cleaned-up sent mailing ... `recipients: 0`." True, confirmed on 429 and 430.

## What now works that used to be awkward

The guide says a mailing operator used to meet faults on `mailing.status` and `mailing.preview`; now they come back as nulls with notes. I saw it: `queue` and `queue_due` null with `queue_note` and `queue_due_note`, `sent_from` with `from_note` on the preview, and `unreadable_fields: []`. `doctor` names the three missing rights as `info` lines. A blacklisted address subscribed first and blacklisted after is skipped with `mail_bl` and the audience note counts it. `prepare` after a send is refused `sent-before` and `--new-draft` is the way out. A held blacklisted row now prints a `held:` line before `ids:`. The `--quiet` flag and the fields hint stay out of the way. On 19, `doctor` no longer fails on the mailing pack: it is an `info`, and the run is exit 1 only for the certificate. The plans of `sale.confirm`, `purchase.confirm`, `account.post`, `purchase.cancel` and `account.draft` print their `standing:` lines. The revert holds name the parent and the operation to run, with the right state lists per model (sale line, purchase line, invoice line). A partner revert plans clean once the documents are gone, and a draft invoice put back from posted reverts like any draft. `runs --actor` with a stamped config copy separates my runs from everyone's.

## What worked well

The loop held for every step: run, read, approve, apply, read back with `core.read`. The 19 plans said what Odoo does beside the values, and `account.post` showed no number in the plan and the number (`INV/2026/00011`) in the apply. Every wrong thing I tried gave the answer the guide predicts: confirming twice, posting a posted invoice, a bad id and a bad name are holds (`already`, `unknown-sale.order`, `unknown-account.move`, exit 0), a reference that is neither is `usage`, exit 2; the line reverts held `state` with the operation to run; a row with `state` was held `state-field` naming `sale.confirm` and `sale.cancel`; a re-run of the line import skipped 2 as `unchanged`. The print step gave the file, size, page count and sha1, and the refusals for a stored copy and for a missing session each carried a useful fix line. The mailshot order (audience, draft, test, read, send) is enforced, and `untested` and `sent-before` appeared exactly as written. The cleanup listing before `--yes` is clear, and the catcher removal worked.

## Verdict

On 19 the guide alone was enough. The whole documents walk ran start to finish, including the state changes, the prints, the wrong things, the reverts and the archive, with no human step, and nothing on 19 differs from the guide beyond the report table (item 1) and a stock.move field (item 3). For a mailing operator the guide alone was not quite enough. A human would have had to step in for three things: the user rows (the row shape and the two plans), the `warn` lines in `doctor` (to know they are fine), and the `send --now` failure, where the mail went but the run says failed and the guide gives no way to know that. The tag refusal is smaller: dropping the tags column fixes it, but the guide's own example file has one. The leftover empty list 186 and the partly-applied run are the cost of that early failure and need an owner's word (`force=1`) or a fix in cleanup. With the `--now` apply made tolerant of the missing `mail.mail` right, and those few sentences added, an operator could run the mailshot from the guide alone.

# Ninth try-out, with the guide only (0.22): a mailing operator end to end on 16, and a vendor bill's stored copy on 18

Run on 2026-10-16 (stamp `t9-1016`) by an agent that had `oom-ops guide` (the 0.22 guide), the shipped use cases, the tools' `--help`, the 16 and 18 configs, and nothing else.

1. The run

Part A on Odoo 16. Commands in order: `core.user` with a create row and a password row (run 20261016190912, user 131, partner 335), then `doctor` as the operator (exit 1, only the tls.chain warn plus 11 info and 1 skipped). An administrator `mailing.subscribe` of one seed row tagged `t9-1016-known` (run 20261016190950: list 226, contact 614, tag 108). Operator `oom-mailshot prepare --yes` with four rows (run 20261016191007: list 227, contacts 615 616 617, mailing 521; row b held `tag-not-allowed`, so b was never made). Operator `mailing.blacklist` of d (run 20261016191017, mail.blacklist 140). Operator `mailing.preview`, `oom-mailshot test --yes` to `t9-1016-test@example.com`, `oom-mailshot send --now --yes` (run 20261016191056, exit 0, one note line), `watch` (already done), `oom-ops runs`, `mailing.status` with traces=1 and queue=1 with and without a subject filter. Catcher check. Administrator `revert` of the operator's subscribe run (run 20261016191750-revert: undo-create 4, contacts 617 616 615 and list 227). `cleanup --check`, `cleanup --yes` (runs 191827 archive, 191830 unblacklist, 191838 revert), then `core.user` deactivate (run 20261016191850). Part B on Odoo 18, with the password config copy: `core.reports`, `core.import` of partner 184, product 71, bill 92 and its two lines 200 and 203, `account.post` (BILL/2026/10/0001), `core.report` with `account.report_invoice` (my own PDF), `core.attach` (attachment 893), `core.import` to set the bill's main attachment, `core.report` with `account.report_original_vendor_bill` three times, then a customer invoice 93 with line 204 for the wrong-report test. Teardown: reverts, `account.draft`, reverts of lines, moves, product, partner.

Mailing 521 final counters (read archived): state done, recipients 0, recipients_now 0, expected 3, sent 2, delivered 2, opened 0, clicked 0, bounced 0, canceled 1, failed 0. Traces: a sent, c sent, d cancel (mail_bl). The catcher showed exactly 3 mails before cleanup: to a, to c and the test to `t9-1016-test@example.com`; none to b or d. Mailing 24 was only read.

Files on disk in `<scratchpad>/t9/t9-out/`: `t9-1016-source.pdf` 29985 bytes, 1 page (account.report_invoice, my source PDF, sha1 7c7cb596...); `t9-1016-orig.pdf` 37650 bytes, 1 page; `t9-1016-orig2.pdf` 37650 bytes, 1 page (original-bill report, same sha1 7d9a4e9d... both times). All mode 0600.

What the removals took: the revert took contacts 615 616 617 and list 227 (the sent mailing's list). Cleanup archived mailing 521, took d off the blacklist (row 140 is archived, not deleted), reverted the seed run (list 226, contact 614, tag 108) and removed 3 catcher mails. The operator user 131 is archived. What is left on 16: mailing 521 (archived, done), mail.blacklist 140 (inactive), user 131 (archived) and its partner 335 (still active, "Operator t9-1016"); run folders. The password file and operator config copy are deleted. Catcher: 0 mails with the stamp. What is left on 18: nothing readable by stamp (moves, lines, partner, product and attachment all absent); the consumed number BILL/2026/10/0001 and run folders stay.

2. Friction items

1. BILL: `oom-ops run core.report --set report=account.report_original_vendor_bill --set model=account.move --set record=92 --set source=render` on a posted bill with no file attached. Printed `oom-ops: transport: core.report: report account.report_original_vendor_bill for account.move 92: HTTP 400 Bad Request: No original purchase document could be found for any of the selected purchase documents.` then `fix: check the url, the CA file and that the instance answers`. Exit 1. Expected: the guide says what this report needs; it does not. Odoo's answer is a data problem, not transport. Ask: say in section 4 that the original-bill report needs a PDF as the record's main attachment, and classify an HTTP 400 with Odoo's message as a refusal with a fix that names the missing attachment.

2. BILL: BUG: `core.attach` of my PDF onto bill 92 (`{"model":"account.move","record":"92","file":...,"mimetype":"application/pdf"}`) applied and verified (ir.attachment 893), yet the original-bill print still failed with the same HTTP 400. `core.read` showed `message_main_attachment_id: null`. The report reads the main attachment, and `core.attach` does not set it. Ask: have `core.attach` set the main attachment (an option, `main=1`), or document it. I got past it with `core.import` on account.move, key=ref, a column `message_main_attachment_id` with value the attachment name and `lookup={"message_main_attachment_id":"name"}`. That works but the guide does not say so, and a bare id is held `unresolved: unknown message_main_attachment_id '893'`.

3. BILL: BUG: `core.report ... account.report_original_vendor_bill ... source=render` after the attachment was the main one. It printed a row with no `stored`, `stored_name` or `stored_at`, exit 0. Then `source=attachment` printed `oom-ops: refused/no-stored-copy: core.report: account.move 92 holds no stored pdf copy of report account.report_original_vendor_bill` with `fix: render it once (source=render stores a copy on a report that has attachment set), or use source=auto`, exit 1. I had rendered it. The fix is circular. `core.read` of ir.attachment by name `original_vendor_bill` found nothing, and the bill held only my attachment 893. So on this 18 the original-bill report stores no copy, although `core.reports` says `stores_copy: true` and the guide says it is the one report that stores a copy. Ask: either find why 18 does not store (the report's `attachment` expression is only used when Odoo's own print controller path runs), or change `stores_copy` and the guide. The comparison asked for (stored copy against print) could not be made. The second print (`source=auto`, then `source=render` with `overwrite=1`) gave the same sha1 7d9a4e9d... and size 37650 both times, so there was nothing to change.

4. BILL: `core.report --set report=account.report_original_vendor_bill --set record=93` (a draft customer invoice). Printed the same HTTP 400 text as item 1, `transport:` kind, exit 1. Expected a clear "this is not a vendor bill" refusal. The no-attachment case and the wrong-document case cannot be told apart. Ask: check `move_type` before rendering and say which it is.

5. BILL: `core.report ... record=92 --set name=t9-1016-orig.pdf` a second time. Printed `oom-ops: refused/exists: cannot write .../t9-1016-orig.pdf: it exists; overwrite=1 replaces it`, `fix: pass --set overwrite=1`, exit 1. As the guide says. With `overwrite=1` it replaced the file, exit 0. Good.

6. BILL: the original-bill output (37650 bytes) differs from the attached PDF (29985 bytes, 1 page each). Odoo rewrites the PDF. The guide says "the stored copy is your print"; here nothing is stored, so nothing can be compared. Ask: say what the report returns (a rewrite of the attached file).

7. BILL: `core.import` of `account.move.line` with `key=move_id,product_id` and two lines of one product. The second row was held `duplicate-in-source [src:row2]: same move_id+product_id as source row #1`. The guide says so. The task asked for one product on two lines. I withdrew the plan and used `key=move_id,name`, which planned 2 creates. Ask: the guide could name `key=move_id,name` as the way when a product repeats.

8. BILL: reverting the `core.attach` run: `oom-ops revert --journal .../20261016192100-core.attach/journal.jsonl` printed `held: irreversible: core.attach has no inverse (e.g. a sent email)`, exit 0. Yet the attachment is gone after the bill's revert (Odoo deletes attachments with the record). The text is wrong for a plain attachment on a record that is to be deleted. Ask: make `core.attach` revertible (unlink what it made), or say the hold goes when the record goes. Also the revert of the bill did not note the attachment among its `inbound references`.

9. OPERATOR: the guide says "an administrator's prepare makes it" for the tag, but there is no way to make only a tag. I made a seed list, a seed contact and the tag with an administrator `mailing.subscribe`. Cleanup then had to remove a list and a contact that exist only to carry the tag. Ask: an administrator-only way to make a partner tag (a `core.import` of `res.partner.category` works, but is not in the guide), or document that.

10. OPERATOR: `oom-ops run mailing.subscribe` (admin, 1 row) printed `of which    1    support rows, made for the others and outside the 2 input row(s)` for a file of one row. Expected "1 input row". Ask: fix the count in the line.

11. OPERATOR: `oom-mailshot prepare` with row b held for the new tag. The hold is on the whole row, so contact b is not made at all and is not in the list; the guide says "the other rows ... are done", and it does not say the held row is not subscribed. Printed `held: 1 tag-not-allowed (t9-1016-b@example.com): ...`, exit 0. Ask: say in 7.1 that a held row makes no contact; and offer a way to subscribe it without the tag.

12. OPERATOR: `oom-mailshot send --now --yes` printed `applied 20261016191056-mailing.send: done 1, verified 0, not verified 1` and `note: the push of the mails left outgoing not readable by this user ...`, exit 0. As the guide says, but `not verified 1` beside exit 0 reads like a failure to a script. The `oom-ops runs` state was `applied`. Counters were right at once (sent 2, delivered 2). Ask: print `verified 1` for the send and report the unread push on its own line, or document that a script reads the counters.

13. OPERATOR: `mailing.status --set traces=1` showed d's cancel trace with `mail_id: 1814` and `failure_type: mail_bl`. The guide says a cancel trace has "no mail". The row carries a mail id (the cancelled mail.mail, unreadable to the operator). Ask: correct the sentence or leave out the id.

14. OPERATOR: `oom-ops run mailing.status --set traces=1 --set queue=1` with no filter by the operator returns the stamped mailing 521 and also mailing 24 (another agent's), count 2. Reads of other records are allowed, but `--quiet` output of an unfiltered read is a thing to keep to a filter in a shared registry. No bug; the filter by `subject=t9-1016` and by `mailing=521` gave the same one row.

15. OPERATOR: `oom-ops revert` by the administrator of the operator's subscribe run. Plan note: `this run was applied by t9-1016-op@example.com; you revert it as an administrator (admin)`. No hold. It unlinked list 227 although sent mailing 521 names that list; the mailing then read `recipients 0, lists:` with `state done`. `cleanup` holds a list a mailing names (`in-use`), but `revert` did not. Ask: have the revert plan note that a mailing names the list, as cleanup does. Original run state after: `reverted`.

16. OPERATOR: `cleanup --check` listed `would unblacklist` for d and the apply did it, as predicted; everything it predicted happened (archive 521, unblacklist, revert of the seed run, catcher 3). It does not mention the operator user or the operator's partner 335, and the user's `core.user` create is not reverted. The partner stays active after `deactivate`. Ask: say in 7.3 that the partner stays, and give the archive step (`core.archive` of the partner).

17. OPERATOR: `doctor` as the operator: 6 `probe.module:*` info lines for modules and 3 `probe.rights:*`, plus `modules`, `write.base_url`, and a `skipped write.catchall`. Exit 1 from the tls warn only. The guide says 7.3 names these. It lists three `probe.rights` models but also `ir.mail_server`; the operator printed no line for `ir.mail_server`. Minor.

18. OPERATOR: copying the admin config and appending `login`, `credential`, `password_file`, `actor` and `mailcatcher` worked even though the copy already held an `api_key_file` line. The guide does not say whether a duplicate or leftover key is allowed. Ask: say that the later line wins, or that `api_key_file` stays harmless.

3. Guide sentences that were wrong or incomplete

- "On 18 and 19 only the original-bill report has (it stores a copy for vendor bills)". Report row says `stores_copy: true` and `attachment: 'original_vendor_bill.pdf'`, but on 18 here a render stored no copy: no new attachment, no `stored` fields, `source=attachment` refused.
- "The row of a render and the row of `source=attachment` both carry `stored` ... `stored_name` ... `stored_at`". The render row of the original-bill report carried none of the three.
- `refused/no-stored-copy ... render once with source=render, or source=auto` (table and the fix line). I did; it still refused.
- "A model with more than one kind of document has more than one bound report: on 18 the first one of `account.move` is `account.report_original_vendor_bill`". True. Incomplete: the guide never says the report needs a main-attachment PDF on the bill, nor how to set it.
- "`core.attach` ... Attach files to records of any model" (and the table of what is irreversible). It is irreversible by revert, and the file is not a main attachment, so the bill report does not see it.
- "A cancel trace is `cancel` ... and no mail" (7.2). The cancel trace of d had `mail_id` 1814.
- 7.1: "A user who may not create partner tags has the rows that need a new tag held `tag-not-allowed`; the other rows ... are done." True, but the held row makes no contact at all.
- 7.3: "make the tag first with an administrator's config (an administrator's `prepare` makes it)". There is no tag-only step; it needs a list and a contact.
- 7.3: "take the user away ... It archives the user". True; the user's partner stays active, the guide is silent.
- The `then:` line after `test` says `send` alone for this user, while the task and 7.3 ask for `send --now`. `--now` worked (the guide is right that it does).

4. What now works that used to be awkward

The 0.22 guide says cleanup finds a run in any state and that a run is found by `--record`; cleanup now predicted exactly what it did, including the unblacklist, the seed list and the tag (made by a run) and the catcher mails, with no surprise. An administrator's revert of the operator's run needed no extra step and said whose run it was. `send --now` for a user who may not read `mail.mail` worked with a plain note, and `mailing.status` gave null with a note, not a fault. `doctor` for the operator gave only info lines and the tls warn. The held tag was reported on the `prepare` output and in the `held:` line, exit 0, and the registry's BUCKETS column showed `tag-not-allowed=1`. `core.reports` marks `stores_copy` and the first bound report with a note. The duplicate-line hold is as the guide says, and `overwrite` refusals name their fix. The 18 state operations (`account.post`, `account.draft`), the `core.import` teardown order and the end state (a consumed number only) went as described.

5. What worked well

The loop (plan, approve, apply) was the same for every write in both parts, and the plan text was enough to decide. The error table matched every refusal I met (`exists`, `no-stored-copy`, `tag-not-allowed`). The wrapper scripts and `--since`/stamp filtering kept me away from the other agent's mailing 24. The catcher check in `test` and `cleanup` made the delivery proof easy. The reverts of imports in the guide's order left 18 clean, even the attachment.

6. Verdict

For a mailing operator end to end, the guide alone was enough, with three small human steps: someone has to say a user may be made, the tag needs an administrator (and an awkward seed list and contact, since no tag-only step exists), and the operator's leftover partner needs a decision. Every command I needed was in the guide, and the outputs matched it. For a vendor bill's stored copy, the guide alone was not enough. It never says the original-bill report needs a main-attachment PDF; `core.attach` does not set it; I found the `core.import` route myself. After that the report printed, but 18 stored no copy, which contradicts the guide, and the stored-copy comparison and the second-print check could not be made. A human would have had to decide whether the report is meant to store on 18, and fix the HTTP 400 wording, which reads as a transport fault.
