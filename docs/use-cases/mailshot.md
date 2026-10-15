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
person. Every command ends with `then:` lines naming the next one, takes
`--json`, and fails as `oom-mailshot: kind/code: message` and a `fix:` line
(`{ "error": { kind, code, message, fix } }` with `--json`). Exit 0 ok, 1
refused, held, failed or timed out, 2 usage or configuration, 3 a change
failed part-way.

```bash
oom-mailshot audience   --conf C --list Newsletter                       # 1. what is there
oom-mailshot prepare    --conf C --list Newsletter --subject "Autumn news" \
    --contacts docs/examples/mailing/contacts.csv \
    --body docs/examples/mailing/newsletter.html                         # 2 and 3. contacts, then the draft
oom-mailshot test       --conf C --mailing ID --to you@example.com       # 4. test it, read the mail
oom-mailshot send       --conf C --mailing ID --now                      # 5. send it
oom-mailshot watch      --conf C --mailing ID --until done               #    (without --now: wait for the queue)
oom-mailshot status     --conf C --mailing ID --traces                   # 7. the record
oom-mailshot open-check --conf C --mailing ID --email a@example.com      # 6. see opened move
oom-mailshot cleanup    --conf C --stamp TOKEN                           #    remove what a test made
```

`audience` prints the list's counts (subscriptions, subscribed, opted out,
blacklisted, reachable: the addresses a send would mail) and a table of name,
email and state. `prepare` is `mailing.subscribe` then `mailing.create`, each
planned and applied in the call, and prints the ids made (list, contacts,
mailing) and the reachable audience; run again with the same subject and list
it finds the draft the `exists` hold names and updates it, saying so.
`test` is `mailing.test` followed by the mail itself: the catcher's copy when
the config names one (subject, sender, the first lines of the text part, the
unsubscribe link with its token left out), else `mailing.preview`'s rendering,
and it says which. `send` carries the rule `mailing.send` no longer has: it
refuses `untested` unless the run registry holds an applied `mailing.test`
for this mailing since the mailing was last written (a later edit voids the
test), refuses `over-max`, prints the audience from the plan's notes and then
sends; `--force-untested` overrides the first and the approval note of the run
records that it did. `watch` polls `mailing.status` and prints each change of
counters until `done` (or, with `--until sent`, until some mail has gone and
none waits); exit 0 reached, 1 on timeout with what moves a stuck queue.
`open-check` fetches the tracking image of a recipient's caught mail through
the instance (the config's `url` and `ssl_ca_file`) and reads the counters
back. `cleanup` deletes what a stamp made (drafts deleted, a queued mailing
cancelled and deleted, blacklist rows found with `mailing.blacklisted` and
removed, whether or not a contact has the address, the lists and contacts of
a `mailing.subscribe` run reverted) and then deletes outright, with
`mailing.delete`, any stamped contact or list no run of this registry made,
naming each in its report (a list a mailing still names is held and stays,
with the hold as the reason). It archives a sent mailing, or leaves it live
with `--keep-sent`; it reports what stayed and why: a sent mailing is the
record of what went out.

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
