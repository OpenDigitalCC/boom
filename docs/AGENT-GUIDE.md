---
title: "Driving OOM and its tools: a guide for an AI agent"
subtitle: "The loop, what each word in the output means, what to do with each error, and the mailshot from end to end"
brand: plain
---

How to read this guide. Every command below was run on Odoo 16 (the disposable instance `demo16`, with a mail catcher) on 2026-10-15 and the output quoted is the real output, trimmed: long paths are cut to `...`, rows are cut where it says so. A command printed in a `bash` block names a real subcommand or operation (a command that is shown failing on purpose is in a `console` block); the output follows in a `text` block. `$C` is the path of the ops config (section 3 says what is in it), `$P` the path of a run's `plan.json` (a plan prints it), `$ID` a mailing's id; `contacts.csv` and `body.html` are the two small files shown in 7.1. Series other than 16 are refused by name for the mailing operations; `oom-ops matrix` says what is known where (section 3).

# 1. What OOM is, and what you do and do not do

- OOM is a layer that exposes Odoo's workings outside Odoo, with some helpers to orchestrate. You, the calling program, are responsible for the workflow and for managing its execution: what to do, in what order, when to stop and how to recover. OOM does what Odoo was asked, says exactly what is now true, refuses what is unsafe, and leaves the decisions to you. `/usr/share/doc/libodoo-oom-perl/PURPOSE.md` says where its work stops.
- OOM is a mapper for Odoo (`libodoo-oom-perl`) and a set of operations over it, run with `oom-ops`. An operation is one named primitive on a model (`mailing.create`, `crm.tag`, `core.user`); `oom-ops list` names them.
- A read operation prints rows. A write operation plans: it prints what it would change and writes nothing. A person or a tool approves the plan; `apply` then writes it once, through a journal, reads each write back and reports `verified` or `not_verified`.
- A tool composes primitives into a workflow and carries the rules around it: `oom-mailshot` (a mailing from contacts to progress) and `oom-accounts` (accounts and roles for an external application) are in the package `odoo-oom-tools`. Every write a tool makes is still a plan in the run registry, with a journal; `oom-ops runs` shows it.
- A plan is a proposal and a result is a fact. Never report a write from a plan (it says `applied: 0`); report it from the apply result, and check it with a read when it matters.
- Never work around a refusal. A refusal names the thing and a `fix:` line; do what the fix says or stop and report. Do not edit `plan.json` (its fingerprint refuses an edited plan), do not look for another route to the same write, do not ask Odoo directly for what an operation refused.
- A hold is information, not a failure: it names a row that waits for a person and says why (`exists`, `sent-kept`, `blacklisted`). Read the reason and act on it or report it.
- A state is changed through its operation, never written. An order is confirmed with `sale.confirm`, cancelled with `sale.cancel`, an invoice posted with `account.post` (section 4 names all seven); `core.import` holds a row that sets `state` on such a model (`state-field`, naming the operation), and you do not get round the hold with another route to the same write.
- Secrets stay in files. The config names the API key's file (`api_key_file`) and never holds the key; nothing OOM prints is a secret, and you do not print the key file or paste a config into a message.
- Touch only what the task names. For a trial, put a stamp (a token such as `g1015a`) in every name, subject and address you make, so that `oom-mailshot cleanup --stamp` can find it.

# 2. The loop: run, approve, apply

```bash
oom-ops run mailing.subscribe --conf $C --set list="G1015a List" --set rows=contacts.csv
```

```text
plan 20261015123133-mailing.subscribe  (mailing.subscribe on demo16, series 16)
  will write  5    contact-create: 2  list-create: 1  tag-create: 2
  skip        0
  hold        0
  of which    2    support rows, made for the others and outside the 3 input row(s)
notes:
  list 'G1015a List' will be created; mode subscribe; 2 rows
  tags created: g1015a, trade
  side effects: 4 standing, 0 suppressed by context (oom-ops show lists them)
then: oom-ops approve --conf $C --plan .../runs16/20261015123133-mailing.subscribe/plan.json
      oom-ops apply   --conf $C --plan .../runs16/20261015123133-mailing.subscribe/plan.json
```

Read it before you approve it. The words:

- `will write N`: changes that would be made (create, write, unlink, call, custom), with the plan's buckets and their counts. Every bucket name is explained by `oom-ops describe <op>` (section 3).
- `skip N`: rows that need nothing (`already-subscribed`, `unchanged`). A second run of a load that is already done is all `skip`.
- `hold N`: rows that wait for a person, with the reason printed under `held:` (ten at most, then `and N more (oom-ops show <run-id>)`). A hold is never written.
- `of which`: support rows the plan adds beyond your input (a tag made for a contact). `will write + skip + hold = input rows + support`.
- `notes:` the lines a reviewer needs (who would be mailed, what cannot be taken back). Read them every time. From 0.21 the `side effects:` line is followed by one `standing:` line per standing effect (`  standing: the sequence is consumed for good`); the example above is 0.20 output and shows the count only.
- `nothing to apply`: `will write` is 0. No `then:` lines are printed, the exit code is 0, and `nothing_to_apply: 1` is in the run's `run.json`. This is not an error: a plan of holds is an answer (the draft exists; the mailing was sent).

Approve and apply. `approve` records who approved the plan (the config's `actor`, else the user); `apply` refuses a plan nobody approved.

```bash
oom-ops approve --conf $C --plan $P --note "contacts for the trial list"
oom-ops apply   --conf $C --plan $P
```

```text
approved. Apply with: oom-ops apply --conf tmp/ops16.conf --plan tmp/runs16/20261015123133-mailing.subscribe/plan.json
{ "approval": { "at": "2026-10-15T12:31:38Z", "by": "claude", "note": "guide try-out", ... }, "state": "approved", ... }
applied. Verify against Odoo itself; journal: .../20261015123133-mailing.subscribe/journal.jsonl
apply 20261015123133-mailing.subscribe  (mailing.subscribe)
  done          5    verified: 5  not verified: 0
  skipped 0, held 0, failed 0, not attempted 0
created:
  mailing.contact: 76 77
  mailing.list: 19
  res.partner.category: 26 27
result: .../20261015123133-mailing.subscribe/result.json
```

The `fingerprint` that `run --json` prints is a hash of the plan's content (instance, operation, parameters and changes), so two plans with the same content share it: it is not a run id.

When to approve: when the summary is what you meant, the notes say nothing you did not expect, and every hold is understood. When not: any count you cannot explain. Withdraw a plan you will not apply (`oom-ops withdraw`, below) so the registry does not keep it as live.

Where ids appear. The ids Odoo gave to what you made are in the `created` block of the apply result, per model, in journal order (`written` and `unlinked` likewise; `custom` holds what a custom change returned). `mailing.blacklist` reports its `mail.blacklist` row there from 0.21 (`created` when Odoo made it, `written` when an archived row was made active again; `remove` names the row it archived). The same is in `result.json` of the run. Reads give `id` on every row. `oom-ops runs --record mailing.mailing:68` finds the runs that touched a record.

`apply` stops at the first failed change; the rest are `not_attempted` and the exit code is 3. `oom-ops resume --journal J` plans the rest. A failed change is not retried by running `apply` again: a run applies once.

## Machine-readable output

`--json` prints one JSON object on stdout, strict JSON in UTF-8 (control characters escaped, the `html` strings included, so a program's own parser reads it without a relaxed mode); the hints and the `report:` lines go to stderr, so stdout parses. `run` of a write:

```bash
oom-ops run mailing.create --conf $C --set subject="Guide try-out g1015a" --set lists="G1015a List" --set body_file=body.html --json
```

```text
{ "applied": 0, "buckets": { "mailing-create": 1 },
  "by_group": { ... }, "changes": 1, "fingerprint": "3813...82f8", "held": [], "hold": 0, "input_count": 1,
  "notes": [ "audience now: 2 reachable address(es) of 2 subscription(s); 0 opted out, 0 blacklisted, 0 without an address", ... ],
  "nothing_to_apply": 0, "op": "mailing.create",
  "plan": ".../runs16/20261015123142-mailing.create/plan.json",
  "run_id": "20261015123142-mailing.create", "skip": 0, "support": 0, "will_write": 1 }
```

`apply --json` prints the result object:

```bash
oom-ops apply --conf $C --plan $P --json
```

```text
{ "applied": 1, "by_bucket": { "mailing-create": { "done": 1 } },
  "counts": { "done": 1, "failed": 0, "held": 0, "not_attempted": 0, "skipped": 0 },
  "created": { "mailing.mailing": [ 68 ] }, "custom": [], "unlinked": {}, "written": {},
  "verified": 1, "not_verified": 0, "stopped_by": null,
  "journal": ".../journal.jsonl", "result": ".../result.json", ... }
```

A read prints `{ "rows": [...], "count": N }` (some reads add `matching` and `shown`, or `queue_due`); its `fields` block, which says what each key means, is printed only with `--schema` or `--set fields=1`; the hint on stderr that names it is dropped with `--quiet` on `oom-ops run` and is never printed with `--json` (from 0.21). A read is recorded too: its `report.json` is in a run folder (`--check` records nothing, and neither does a config with `record_reads = 0`; the default is 1).

## Which stream carries what

Parse stdout; read stderr for hints and errors. Every command:

```text
command                       stdout                                          stderr
run, revert, resume (write)   the plan summary; --json: one object            nothing
run (read)                    the rows; the fields block with --schema        the fields hint and the report: line, once each
apply                         the result (counts, created); --json: object    'applied. Verify ...', INVARIANT lines
approve                       'approved. Apply with: ...', then the record;   nothing
                              --json: the record alone
withdraw, runs, show, doctor, what they print; --json: the records            nothing
list, describe, matrix, guide
oom-mailshot, every command   what it prints; --json: one object              nothing
any command that fails        nothing; --json: { "error": ... }               'oom-ops: kind/code: message', then 'fix:'
```

## The run registry

Every `run`, `apply`, `revert` is a folder under the config's `runs_dir`, with `run.json`, `plan.json`, the approval, `journal.jsonl` and `result.json`. It is the memory you can rely on between calls: a plan path or a run id found there is still good until it expires (24 hours after planning, or `plan_ttl` seconds). Two plans of one operation made in the same second get ids that differ by a suffix: the second is `20261016113855-core.import-2`.

```bash
oom-ops runs --conf $C --record mailing.mailing:68
```

```text
ID                              OP              STATE      BUCKETS           PLANNED                     APPROVED                    TOUCHED
20261015123322-revert           revert          applied    undo-write=1      claude 2026-10-15T12:33:21Z claude 2026-10-15T12:33:22Z mailing.mailing:68
20261015123213-mailing.create   mailing.create  withdrawn  mailing-update=1  claude 2026-10-15T12:32:15Z claude 2026-10-15T12:32:20Z mailing.mailing:68
20261015123211-mailing.create   mailing.create  reverted   mailing-update=1  claude 2026-10-15T12:32:13Z claude 2026-10-15T12:32:20Z mailing.mailing:68
20261015123142-mailing.create   mailing.create  applied    mailing-create=1  claude 2026-10-15T12:31:43Z claude 2026-10-15T12:31:47Z mailing.mailing:68
```

- `runs` filters: `--state` (`planned approved applied failed partly-applied nothing reverted partly-reverted withdrawn expired superseded`), `--op`, `--since`, `--actor`, `--planned-by`, `--approved-by`, `--applied-by`, `--record model:id`; `--json` gives full records. Newest first.
- `--actor X` matches the runs X planned or approved. The applier is the OS user the tool ran as, the same name for everyone on a host, so it does not count under `--actor` (`--applied-by` finds it); `--actor` leaves out the closed `nothing` runs (every hold and refused-by-state probe), which `--state nothing` or `--all` shows; `--planned-by` and `--approved-by` match one role each. `--actor` separates nobody when every config on the host says `actor = claude`: `runs` lists everyone's runs, and other agents' ids have other shapes. Three ways to narrow it. `--record model:id` is the surest filter: it finds the runs that touched that record whoever made them. `--since` (a timestamp) narrows a shared registry to your own session. And `actor` in a copy of your config may carry the stamp (`actor = t4-2017`), the same kind of one-line addition as `mailcatcher`: copy the file, append the line on its own line, use the copy; then `--actor t4-2017` finds your runs and no one else's, and the approvals record the stamp.
- `show <run-id>` prints the record, the plan's notes, the effects (what Odoo does beside the values, once per model) and the held rows. `show` is the way to read a plan before approving it.
- `withdraw --run <id> [--note T]` closes a planned or approved run you will not apply: state `withdrawn`, and `apply` refuses it by name. It takes several runs, `--run A --run B` or a comma list, and `--planned-by X --since T` withdraws every live planned run of an actor since a time, one line each. `run --check` and `revert --check` plan and print without recording a run at all.
- A run that stopped says so: `failed` when its apply ended with a failed change and no applied one, `partly-applied` when some changes applied and one failed (`applied` only when every change applied or was skipped); TOUCHED lists what was applied, and `resume` is the way forward. A plan with nothing to apply (every row held or skipped) is `nothing`: closed, not live, listed only by `--state nothing` or `--all`; `approve` and `apply` of it say so and exit 0 without a write, so it needs no `withdraw`.
- `superseded` means a later plan of the same operation and parameters exists; `expired` means past its time. Both can still be applied if they are not stale, but a newer plan is the one to use.

```bash
oom-ops withdraw --conf $C --run 20261015123213-mailing.create --note "stale, replanning"
oom-ops withdraw --conf $C --run 20261016050901-core.import --run 20261016050903-core.import --note "trial over"
oom-ops withdraw --conf $C --planned-by t5-0510 --since 2026-10-16T05:00:00Z
oom-ops runs --conf $C --state nothing
oom-ops apply --conf $C --plan $P
```

```text
withdrawn 20261015123213-mailing.create  (by claude at 2026-10-15T12:32:22Z); apply will refuse it
oom-ops: refused/withdrawn: run 20261015123213-mailing.create was withdrawn by claude at 2026-10-15T12:32:22Z; it is not applied
fix: plan again with oom-ops run mailing.create ... if the change is still wanted
```

# 3. Finding out before acting

Start with `doctor`. It checks the config (including the `mailcatcher` key and whether that catcher answers), the key file, TLS, the server, the login, the profiles and the modules, one line each.

```bash
oom-ops doctor --conf $C
```

```text
ok      config.writes              allow_writes = 1: apply is permitted on this instance
info    config.mailcatcher         no mailcatcher key: oom-mailshot test shows mailing.preview's rendering instead; on a development cluster add `mailcatcher = http://127.0.0.1:8025`
warn    tls.chain                  verifies; expires 2026-10-16T00:01:48Z (0 days)
ok      reach.version              server_version 16.0, series 16
ok      profile.mailing            series 16, 14 model(s), 93 field(s); every mapped field exists
ok      write.mail_server          1 outgoing mail server(s)
summary: 41 ok, 2 warn, 0 fail, 0 skipped, 1 info, series 16, uid 2, exit 1
```

For the mailing pack `doctor` also prints `probe.rights:<model>` lines for the convenience reads a user with the mass-mailing group and nothing more may not make (`ir.model.data` and `ir.cron`, which `mailing.status` reads for `queue_due`; `ir.mail_server` and `ir.config_parameter`, which `mailing.preview` reads for `sent_from`): `ok` when the user can read the model, `info` naming the group that would (`Administration/Access Rights`, `Administration/Settings`) when not. The operation then answers with a null and a note, never a fault, so an `info` here is what to expect of a mailing operator, not something to fix (7.3 has the rest of what that user meets).

`doctor` exits 0 when everything is ok, 1 when there is a warning, 2 when something failed. An `info` line is a fact (a missing `mailcatcher` key on an instance that has none): it never changes the exit code. `config.mailcatcher` is `ok` with the URL when the catcher answers, `warn` when the key is set and nothing answers. A warning (an expiring certificate, a `runs_dir` not yet made) exits 1 on a healthy instance: read the lines, do not treat 1 as a stop. 2 is a stop. A `tls.chain` warning names the expiry of the proxy certificate. On a development cluster whose proxy uses an internal CA the leaf certificates are short-lived (a day or less) and the proxy renews them itself, so a short expiry there is expected: `doctor` exits 1 on the warning and you carry on. On a real instance a short expiry is the operator's to look at: name it in your report. A pack with no profile for the series is `info` from 0.21, for example `info    profile.mailing  not covered on 18: the mailing pack has a profile for 16 only; its operations are refused by name`, and its `behaviour.mailing.*` lines are skipped or `info` too, so a healthy 18 exits 0 or 1; 0.20 printed `fail profile.mailing` and exit 2 on 18 and on 19 though nothing a documents run needs was broken. Mailing is the one pack that is 16 only (account, crm, purchase and sale have profiles for 16, 18 and 19, stock for 16, 17 and 19). `warn profile.stock  ... no stock profile for series 18; using 17` stays a warning on 18: every field the 17 map names exists on the 18 server, but the map is 17's, so a field Odoo 18 moved shows only when a stock operation or a stock read meets it. A walk that confirms orders makes stock moves and deliveries through Odoo itself (`sale.confirm` reads the sale profile, not the stock one), so it runs, as the seventh try-out's did on 18; read the moves back with `core.read` before you rely on them, and name the warning in your report. `stock.move` has no `name` on 19: ask for `reference` (the picking's name) and `picking_id`, and `core.read` refuses `name` there as an unknown field. 16 and 18 have `name` (the product's name and code) beside `reference` (checked 2026-10-16). Run it first, and again whenever something does not work. It names the credential files (the key file, the password file) by path and mode: a path and a mode are not secrets, and the content of the file is never printed, so you can quote a `doctor` line in a report.

The config is a `key = value` file; unknown keys are refused. Keys: `url`, `db`, `login`, `api_key_file` (a file of mode 0600; never the key itself), `ssl_ca_file`, `transport` (`jsonrpc`), `allow_writes = 1` (without it `apply` refuses), `runs_dir`, `actor` (who approves), `plan_ttl` (seconds), `approval` (`required` by default; `self` lets a tool approve the plan it has just made; `none` turns the gate off), `mailcatcher` (URL of a Mailpit, development only), `record_reads` (`1` by default; `0` leaves no run folder for a read). Ask for a config you do not have; do not build one from another. The one addition that is allowed is the `mailcatcher` key, on a development cluster, to the config you were given: copy that file, append `mailcatcher = http://127.0.0.1:8025` on its own line (a file that ends without a newline would merge the key into its last line: add the newline first), use the copy, and run `oom-mailshot test` again after it. Name the copy with your stamp (`op-t8-1016.conf`), and any script you write the same way (`t8-1016-print.sh`): the scratch directory may be shared with other runs, and a plain name may be a file an earlier run left, which your write would replace.

What is known on this instance:

```bash
oom-ops matrix --conf $C --kind tool
oom-ops matrix --name mailing.preview
```

```text
series 16 (demo16)
operation            16    kind
mailshot.audience    live  tool
mailshot.send        live  tool
...
mailing.preview (operation)
  16  live       t/85-mailing-live.t 2026-10-15: 142/142 on 16 (demo16, mail catcher), second pass
  17  refused    Odoo::Ops::Mailing::Common refuses by name: profile for 16 only (no profiles/mailing/17.yaml)
  18  refused    ...
```

`live` was proved by a named test or run; `src` was written from source and not run; `refused` is refused by name; `-` is not probed (it does not refuse, nobody has tried). An operation marked `-` on your series may work; say so in your report as unproved.

Operations and what they take and produce:

```bash
oom-ops list
oom-ops describe mailing.send
```

```text
mailing.lists        read  Read the mailing lists and how many are on, opted out and reachable
mailing.send         write Plan sending a draft mailing to its lists (now, or into Odoo's queue)
...
{ "op": "mailing.send", "writes": 1, "buckets": [ { "name": "send", "meaning": "..." } ], "holds": [],
  "params": { "mailing": { "type": "int", "required": 1, ... }, "now": { ... "default": 0 }, "max": { ... "default": 500 } },
  "read_scope": { ... }, "write_scope": { ... } }
```

`describe` is JSON and needs no config. `params` are the `--set` keys of `run` (`--set now=1`); `buckets` and `holds` are the names a plan of a write can show, each with its meaning (a hold is a bucket whose rows wait); for a read, `fields` takes their place. A refusal inside the operation (`not-draft`, `over-max`) is an error, not a hold, and is not in `holds`. `oom-ops <command> --help` and `oom-ops --help` need no config; the top help lists the commands and the exit codes.

`--check` plans and prints without recording a run: use it to ask "what would this do" without leaving a folder.

# 4. Reading

A read prints its rows first and keeps its `fields` block back. Start with the rows.

```bash
oom-ops run mailing.lists --conf $C --set name=G1015a
oom-ops run mailing.lists --conf $C --set name=G1015a --schema
```

```text
{ "rows": [ { "active": true, "blacklisted": 0, "contacts": 2, "id": 19, "mailings": 1,
              "name": "G1015a List", "opted_out": 1, "reachable": 1, "subscribed": 1 } ],
  "count": 1 }
```

Words that differ from Odoo's, in one line each (the `fields` block says the same):

- `contacts` on a list is its subscriptions, not people: one person on two lists counts on each.
- `subscribed`: subscriptions not opted out. `opted_out`: the person unsubscribed; the subscription stays and `mailing.contacts` shows `since`.
- `blacklisted`: on Odoo's blacklist, so Odoo never mails the address, whatever the list says.
- `reachable`: valid address, subscribed, not blacklisted. This is who a send would mail, counted once per distinct address.
- `recipients` on a mailing is Odoo's `total`: every contact of the lists, opted-out and blacklisted included. A draft shows `recipients: 5, expected: 0`, and that is right. `recipients_now` is the contacts of the lists today, after any deletes. After a cleanup a done mailing reads `recipients: 0` and `recipients_now: 0`, while `sent`, `expected` and the traces keep the record of who was mailed.
- `expected` is traces made, so 0 until a send. `scheduled` is mail waiting to go; `sent`, `delivered`, `opened`, `clicked`, `bounced` and `failed` are Odoo's counters; `canceled` is recipients skipped because opted out, blacklisted or a repeat address.
- A mailing's states: `draft`, `in_queue` (waiting for Odoo's cron), `sending`, `done`.
- `matching` and `shown` on a read say how many rows matched and how many are shown, so a cut-off is never silent.
- The pack works for a user with the mass-mailing group and none of an administrator's, an accountant's or an access-rights administrator's rights, with one limit: that user may not create partner tags, so a new tag in a contacts file is held (7.3). The reads, preview, test, send (with and without `--now`), watch and cleanup were proved on 16 (`t/85-mailing-live.t` and `t/83-mailshot-tool-live.t`). Every read names its fields, so a module installed beside `mass_mailing` (`mass_mailing_sale` adds a figure computed over `account.move`) cannot add one this user may not compute. What such a user cannot read comes back as null with a note: `queue_due` and `queue_due_note` when `ir.model.data` or `ir.cron` is refused, `queue` and `queue_note` for `mail.mail`, `sent_from` with its `from_note`. The counters are Odoo's own and are all there. A field this user may not compute is null with `unreadable` saying why (`mailing.status` on a mailing to partners filtered by invoices: `recipients` is null, `unreadable.recipients` says its compute reads `account.move`, and `unreadable_fields` at the top lists it); the other fields and the other mailings are read. An administrator's config shows none of this (`unreadable_fields: []`, no `unreadable` key). The user and its config are made as 7.3 says, with the owner's word that a user may be made.

To bring a document to the caller, `oom-ops run core.reports --conf $C --set model=sale.order` lists the reports an instance has for a model (its `report_name` is what you pass on), and `core.report` writes one file per record under `dir` (mode 0600, never printed, never overwritten unless `overwrite=1`), with its size, SHA-1 and, for a pdf, a page count. `source=render` (the default) asks Odoo to render the document, and Odoo answers that to a web session only, so the config needs `credential = password` with `login` and a `password_file`: an API key cannot open a web session, and over `jsonrpc` the call is `refused/needs-session`. `source=attachment` reads the copy a report with `attachment` set stored on the record, whatever the credential, and `auto` takes that copy when there is one and renders otherwise. Where Odoo runs several workers or hosts, a session one of them opened is unknown to the next unless the server gives a sticky session cookie or a shared session directory: the tool sends back every cookie it was given, reopens the session once when it is lost, and then refuses `transport/session-lost` naming that server-side fix. What happens to the file afterwards (printing, a command) is for a later tool.

The three documents asked for most are an invoice, a sale order and a purchase order. A print of a draft is a quotation, a draft invoice or a request for quotation, so the walk below goes from nothing to three PDFs: make the data, bring each document to the state its print needs, print. Stamp every name (section 1); the files (`partner.csv`, `order.csv` and so on) are yours, with the model's own field names as the header: `oom-ops run core.skeleton --conf $C --set model=sale.order` prints a mapping that lists them as plain text, and with `out=<path>` (a `--set`) writes it to that file instead (mode 0600; an existing file is `refused/exists` unless `overwrite=1`); `--json` prints it as JSON. Each `core.import` and each state operation is a plan that you read, approve and apply (section 2). The imports and the prints were run on 16 on 2026-10-15 (the fourth try-out, stamp `t4-2017`); the state operations are live on 16, 18 and 19 (`oom-ops matrix --name sale.confirm` names the test and the date), and the fifth try-out (2026-10-16, stamp `t5-0510`) ran all seven on 16 with this guide alone.

To read records back there is `core.read`: `model`, a JSON `domain` (default `[]`), `fields` (default `id,display_name` and the model's `state` when it has one), `ids`, `limit`, `order` and `archived` for inactive ones; a many2one comes back as its id and `<field>_name`, and `--schema` adds the `fields` block. `oom-ops describe core.read` has the rest. An import's `--check` is not a read: it plans, and answers `unresolved` for what it cannot match. Use `core.read` to see an order, an invoice or a line.

```bash
oom-ops run core.skeleton --conf $C --set model=sale.order.line --set out=lines.mapping.yaml
oom-ops run core.read --conf $C --set model=sale.order --set domain='[["client_order_ref","ilike","t5-0510"]]' --set fields=name,state,partner_id,amount_total
oom-ops run core.read --conf $C --set model=sale.order.line --set domain='[["order_id.client_order_ref","=","t5-0510-so"]]' --set fields=product_id,product_uom_qty,price_unit --schema
```

A partner and a product, keyed by a char field you control:

```bash
oom-ops run core.import --conf $C --set model=res.partner --set key=ref --set rows=partner.csv
oom-ops run core.import --conf $C --set model=product.product --set key=default_code --set rows=product.csv
```

The sale order, the purchase order and the draft invoice, each keyed by a char field of its own (a many2one such as `partner_id` is named by the field `lookup` says, here the partner's `ref`):

```bash
oom-ops run core.import --conf $C --set model=sale.order --set key=client_order_ref --set rows=order.csv --set 'lookup={"partner_id":"ref"}'
oom-ops run core.import --conf $C --set model=purchase.order --set key=partner_ref --set rows=purchase.csv --set 'lookup={"partner_id":"ref"}'
oom-ops run core.import --conf $C --set model=account.move --set key=ref --set rows=invoice.csv --set 'lookup={"partner_id":"ref"}'
```

An invoice file carries `move_type` (`out_invoice`) beside `ref` and `partner_id`. The lines are records of their own models (`sale.order.line`, `purchase.order.line`, `account.move.line`), and a header that carries an `order_line` column is refused `usage` with that very fix: `core.import` loads each model with its own import. A line is identified by its order and its product together, so the second import takes both as the key, the purchase line finding its order through `partner_ref` and the invoice line its move through `ref`:

```bash
oom-ops run core.import --conf $C --set model=sale.order.line --set key=order_id,product_id --set rows=lines.csv --set 'lookup={"order_id":"client_order_ref","product_id":"default_code"}'
oom-ops run core.import --conf $C --set model=purchase.order.line --set key=order_id,product_id --set rows=purchase-lines.csv --set 'lookup={"order_id":"partner_ref","product_id":"default_code"}'
oom-ops run core.import --conf $C --set model=account.move.line --set key=move_id,product_id --set rows=invoice-lines.csv --set 'lookup={"move_id":"ref","product_id":"default_code"}'
```

A re-run recognises each line and skips it, and the plan's `existing records considered` counts the lines Odoo added to your documents too (an invoice of two lines also holds a receivable line and a tax line, so it counts four). A many2one key alone (`key=order_id`) suits one line per order: a second line of the same order would match the first. The same product on two lines of one document meets the composite key and the second is held `duplicate-in-source`, so a trial uses two products. Check the plan's `skip`, `hold` and `existing records considered` before you approve; a line whose order or product is not found is a hold that names it.

Then the states. Three packs, seven operations (`oom-ops list` names them, `oom-ops describe <op>` the parameters): `sale.confirm` and `sale.cancel`, `purchase.confirm` and `purchase.cancel`, `account.post`, `account.cancel` and `account.draft`. Each names its record as `order=` or `move=` (an id, or `name=<number>` for an exact match) and is one change in the bucket `transition`; the plan prints it as a line, `sale.order 135 (S00134): draft -> sale`, the record, its number and the state before and after (`oom-ops show` prints it too). A draft invoice has no number until it is posted: `account.post` of one prints `account.move 74: draft -> posted`, and the number is in the apply read-back. Apply reads the state back and verifies it. They hold on `already` (the record is in the target state), `state` (Odoo does not allow that transition from the record's state: the hold names the states and the operation that gets there; `account.cancel` of a posted move holds `posted` and names `account.draft`), `ambiguous` (`name=` matches more than one record) and `unknown-sale.order`, `unknown-purchase.order`, `unknown-account.move` (no such record). The plan's notes and `oom-ops show` carry the effects: confirming a sale order creates its deliveries where `stock` is installed, confirming a purchase order creates its receipts, posting consumes a sequence number, and `account.post` reads back the number Odoo gave. Those effects are not all undone by the undo: a consumed number stays consumed and a cancelled delivery stays cancelled. The plan prints each standing effect under its `side effects:` line from 0.21 (`  standing: the sequence is consumed for good`), and `oom-ops show` prints them too. Series other than 16, 18 and 19 are refused by name. The three you need, each approved and applied as in section 2:

```bash
oom-ops run sale.confirm --conf $C --set order=name=S00042
oom-ops run purchase.confirm --conf $C --set order=name=P00007
oom-ops run account.post --conf $C --set move=name=INV/2026/00005
```

Never write `state` through `core.import`: that row is held `state-field` and names the operation.

Print them. `core.reports` names the reports of a model, and the one the Print menu uses is a bound one (`binding` true); from 0.21 each row says `stores_copy`, and the bound row with the lowest id, the one Odoo's Print menu lists first, carries a `note`. A model with more than one kind of document has more than one bound report: on 18 the first one of `account.move` is `account.report_original_vendor_bill`, for vendor bills, and on 16 and 19 it is `account.report_invoice_with_payments`. So choose by the document you print, with the names below, and use the `note` only where the model has one kind. `core.report` writes the file; `source=render` (the default) needs the web session of the password credential, `source=attachment` reads a stored copy with any credential, `auto` takes the stored copy when there is one and renders otherwise:

```bash
oom-ops run core.reports --conf $C --set model=account.move
oom-ops run core.report --conf $C --set report=account.report_invoice_with_payments --set model=account.move --set record=name=INV/2026/00005 --set dir=out/
oom-ops run core.report --conf $C --set report=sale.report_saleorder --set model=sale.order --set record=name=S00042 --set dir=out/
oom-ops run core.report --conf $C --set report=purchase.report_purchaseorder --set model=purchase.order --set record=name=P00007 --set dir=out/
```

The three commands above name the 16 invoice report. The names the walks print differ by series (read with `core.reports` on 16, 18 and 19, 2026-10-16):

```text
document        16                                     18                             19
invoice         account.report_invoice_with_payments   account.report_invoice         account.report_invoice_with_payments
sale order      sale.report_saleorder                  sale.report_saleorder          sale.report_saleorder
purchase order  purchase.report_purchaseorder          purchase.report_purchaseorder  purchase.report_purchaseorder
```

On 18 `account.report_invoice_with_payments` exists but is not bound, so the Print menu does not offer it; the bound invoice reports there are `account.report_invoice` and `account.report_original_vendor_bill`. 16 and 19 bind all three invoice reports, and on both the `note` of `core.reports` marks `account.report_invoice_with_payments` as the one the Print menu lists first. `account.report_invoice` ("without payment") prints a customer invoice on all three series, and it is the one to name when the same command must run on 16, 18 and 19. The sale order also binds `sale.report_saleorder_pro_forma`, and a draft purchase order prints as `purchase.report_purchasequotation`, both on all three series. Each row has `id`, `display_name` (the invoice's number), `size`, `sha1`, `pages` and the file under `dir`. Only a report whose `attachment` is set stores a copy, and only the first render of it makes the copy: Odoo keeps it and makes no second one. On 16 the two invoice reports and `account.report_original_vendor_bill` have `attachment` set. On 18 and 19 only the original-bill report has (it stores a copy for vendor bills), and the invoice reports store none; the sale and purchase reports store none on any of the three. So on 18 and 19 `source=attachment` of an invoice report is `refused/no-stored-copy`, and the stored-copy comparison below applies to the invoice on 16 only. The row of a render and the row of `source=attachment` both carry `stored` (the id of the copy), `stored_name` (its file name, `INV_2026_00005.pdf`) and `stored_at` (its creation date, to compare with the record's `write_date`); the attachment row adds `checksum_ok`. Elsewhere `source=attachment` is `refused/no-stored-copy`. The attachment row also carries a `note`: the report names its stored file with an expression OOM does not evaluate (it is Python in the report's definition), so OOM takes the newest PDF on the record. The stored copy of a draft is the draft's: Odoo does not refresh it after posting, so print an invoice after `account.post`, never before; for a draft record the row carries a note saying so. Printed after posting, the stored copy is your print, so comparing the two proves the stored copy is the posted document and can show nothing else. A re-render is not byte-stable: wkhtmltopdf writes the creation time into the PDF, so a second render of the same record has a new `sha1` at the same size (shown on 16, 2026-10-16, a sale order rendered twice). A `sha1` holds for a stored copy read back, not across renders, and `overwrite=1` replaces the earlier file, so keep the earlier sha1 if you need it. Confirming an order or a purchase makes its products undeletable: the stock moves it leaves (cancelled ones stay) point at the product, so a trial's product ends archived, not deleted (section 6). The shipped copy of the use case, `/usr/share/doc/libodoo-oom-perl/use-cases/documents.md`, has the whole story.

# 5. Errors

An error prints on stderr as `oom-ops: kind/code: message`, then `fix: what to do` on the next line. With `--json` it is `{ "error": { "kind", "code", "message", "fix" } }` on stdout, and `code` is never null: a refusal carries its own (`stale`), and an error with none repeats its kind (`usage`). The exit code is 1 for a refusal or a failure, 2 for a usage mistake, 3 for an apply that stopped before the end. A hold exits 0, like `already` and `nothing to apply`. A state operation given an id or `name=` that matches nothing is a hold (`unknown-sale.order`), exit 0; a reference that is neither an id nor `name=<text>` is a usage error, exit 2. A script reads `hold` and `nothing_to_apply` in the `--json` output of the plan, not only the exit code. A config error (`oom-ops: config: ...`) exits 2 in both tools; a transport error (`oom-ops: transport: ...`) exits 1; both carry a fix line pointing at `doctor`.

```bash
oom-ops apply --conf $C --plan $P
```

```text
oom-ops: refused/stale: plan is stale: live data differs from the before-image of change(s) 1 (mailing.mailing 68: reply_to: "Administrator" <admin@example.com> -> a@g1015a.example.com) - re-plan
fix: plan again (oom-ops run): the record changed between planning and applying
```

```text
kind/code           meaning                                         what to do
refused/stale       the record changed after the plan; the message  plan again, read the new plan, approve that one
                    names the fields (old -> new)                   (a re-plan, never a retry of the same plan)
refused/unapproved  no approval is recorded                         read the plan, oom-ops approve, then apply
refused/approval-stale  not the plan that was approved              approve the plan you mean to apply
refused/expired     past its time (24 hours, or plan_ttl)          plan again
refused/withdrawn   closed with withdraw                            plan again if the change is still wanted
refused/fingerprint the plan file was edited after planning         plan again; never edit a plan
refused/read-only   the config lacks allow_writes = 1               ask for a config that permits writes
refused/series      the profile is for another series              none: not probed there (mailing is 16 only)
usage               the call or the data is wrong: an unknown operation  oom-ops list; oom-ops describe <op>; the fix line
                    or parameter (the message names the known set), no    names the one change (overwrite=1, another key,
                    such record, a one2many field in a row, a text key,   the model's own import)
                    an output file that exists, a count that differs
config              the config file, the credential files or the         correct the config file; oom-ops doctor
                    transport setup is wrong: an unknown key, an
                    unreadable file, a key file of the wrong mode
transport           the server did not answer                       oom-ops doctor; try again when it answers
fault               Odoo refused the call                           read the message; do not retry blindly
fault (access)      the user may not read or write a model; the fix  ask the administrator for the group it names, or name one
                    names the model, its groups and the read         record (--set mailing=<id>) so the call does not reach it
error               a failure that is none of the others            read the message; report it
refused/state       the run's state does not allow it (withdraw of a withdrawn one)  oom-ops show <run>; the fix line says what to do
refused/applied     this plan was applied already from its folder   plan again for a new run
refused/instance    the plan or journal is of another instance      use the config of the instance it was made for
refused/plan        resume: the journal is not of this plan.json    resume from the journal beside its own plan.json
refused/exists      a journal for this run is already there         plan again
refused/not-a-plan  the file is a result, not a plan                give the plan.json
refused/changed-since-plan  an attached file changed after planning  plan again
refused/scope       an operation reached outside its declared scope a defect: report it, do not work around it
refused/profile     the profile does not match this server          oom-ops doctor; the series is not probed
refused/max         comms.send: more messages than max              raise max deliberately, naming the number
refused/over-max    mailing.send: more addresses than --max         raise --max N deliberately, naming the number
refused/not-draft   the mailing is not a draft (send, create)       oom-mailshot status; a sent mailing stays sent
refused/not-queued  mailing.cancel: the mailing is not in_queue     oom-mailshot status
refused/not-testable  test: only a draft or queued mailing is tested  oom-mailshot status
refused/not-a-list-mailing  the mailing is not to mailing lists     none: the pack handles list mailings only
refused/no-recipients  nobody on the lists can be mailed           oom-mailshot audience --list L
refused/redirect    the server answered a redirect; OOM follows none  correct the url in the config
refused/oversize    the response is over the size cap               none: narrow the read
refused/http-<status>  a lazysite manager answered that HTTP status  read the message (401: the token expired)
refused/needs-approval  the tool may not approve (cleanup)          --yes, or approval = self; --check lists first
refused/untested    send: no applied test since the mailing was last written  oom-mailshot test, then send; --force-untested only when told
refused/sent-before prepare: a mailing of this subject and lists was sent  --new-draft, or oom-mailshot status
refused/unknown-mailing  no mailing has that id                     oom-ops run mailing.status lists the mailings
hold/ambiguous      a state operation: name= matches more than one record  name it by id
hold/posted         account.cancel: the move is posted            oom-ops run account.draft first
refused/unknown-list  no list has that id or name                   oom-ops run mailing.lists lists them
refused/unknown-contact  no contact has that id or email            oom-ops run mailing.contacts lists them
refused/unknown-tag  no CRM tag has that name                       name one that exists; crm.tag makes one
refused/unknown-product  stock.net: no product has that default_code  name a product that exists
refused/unknown-lot  stock.net: no lot has that name                name a lot that exists
refused/unknown-record  core.configure or core.report: a named record, group or id does not exist  name one that exists on the instance
refused/needs-session  core.report render needs a web session, and the connection has none  credential = password with login and password_file, or source=attachment
refused/unknown-report  core.report: no report has that report_name or xml id  oom-ops run core.reports lists them
refused/no-stored-copy  core.report: the record holds no stored copy of the report (or the report stores none)  render once with source=render, or source=auto
transport/session-lost  core.report: the web session was lost, and opening it again did not help  the server needs a sticky session cookie or a shared session directory
hold/already        sale.confirm and the other state operations, core.archive, core.unarchive: the record is in the target state already  none: nothing to do
hold/unknown-record core.archive or core.unarchive: no record has that id or field value  core.read finds it (archived=1 for an inactive one)
hold/no-active-field  core.archive or core.unarchive: the model has no active field  none: the model cannot be archived
refused/exists      core.report, core.fetch, core.skeleton: the file exists and overwrite is not set  pass --set overwrite=1
hold/state          a state operation or a revert: the state does not allow it (Odoo deletes a purchase order only from cancel, a sale order or a move from draft or cancel; a line is deleted only while its order or move is)  the reason names the operation: sale.cancel, purchase.cancel, account.draft
hold/tag-not-allowed  prepare, mailing.subscribe: the contacts file names a tag that does not exist and this user may not create partner tags  make the tag first with an administrator's config, or leave the tags column empty
hold/state-field    core.import: a row sets state on a model whose state changes through an operation  the reason names the operation; do not write state
hold/unknown-sale.order   sale.confirm or sale.cancel: no such sale order  name one that exists
hold/unknown-purchase.order  purchase.confirm or purchase.cancel: no such purchase order  name one that exists
hold/unknown-account.move   account.post, account.cancel or account.draft: no such move  name one that exists
refused/conf-differs  take-reset: the config already holds another url, db, login, credential or password_file than the link and form give  correct that line, or give the config of the instance the link is for; nothing was used up
hold/invalid-token  take-reset or core.user reset-take: Odoo says the signup token is invalid (used, expired or unknown; its page does not say which)  ask for a new link (core.user action=reset)
hold/not-a-reset-form  reset-take: the URL is not the reset page (a signup link, a login URL)  give the /web/reset_password link
hold/needs-login    reset-take on 19: the form names no user  give --login
hold/login-mismatch  reset-take: --login is not the user the form names  give the login the form names
hold/db-mismatch    reset-take: the link names another database or instance (url-mismatch)  use the config of the instance the link is for
refused/archived    the mailing is archived                         oom-mailshot status ... --archived
refused/not-recipient  the address has no trace of the mailing     oom-mailshot status ... --traces
refused/no-mail     the address's trace is cancel, or the catcher holds no mail for it  oom-mailshot status ... --traces
refused/no-tracking-image  the caught mail has no tracking image (a test mail)  open-check is for a recipient of a send
refused/no-tracked-link  the mailing has no tracked link           links are tracked when the mailing is sent
transport/click-failed  the click GET failed (the status is named)  oom-ops doctor: the url and the CA in ssl_ca_file
```

Never retry the same call after `stale`, `expired`, `withdrawn`, `fingerprint`, `series` or `sent-before`: the answer does not change. `read-only` and `usage` need a change first; `unapproved` and `needs-approval` need the approval; `transport` may be retried once `doctor` is clean. A failed change inside an apply is journalled and the run stops. `apply` and `resume` print one line per failed change under the summary, `failed: <model> <id or key>: <Odoo's message>`, then a `fix:` line naming `oom-ops resume --journal <journal> --conf $C` once the cause is removed (`--json` carries `failed_changes`). Remove the cause and `resume`. A `hold/...` row in the table is a hold in a plan (the reason is printed under `held:`), not an error on stderr. Do not start a whole load again hoping for a different answer: creates keep a `unique_by`, so a repeated create is found and skipped, but read the new plan. The table has a row for every code the tools print: `t/47` collects each `code => '...'` of `lib/Odoo/Ops/`, `lib/Odoo/Tools/` and `bin/` and fails when a row is missing. Provoked on 16 (2026-10-15, the third try-out and `t/83`): `stale`, `unapproved`, `expired`, `withdrawn`, `fingerprint`, `read-only`, `usage`, `transport`, `state`, `needs-approval`, `untested`, `no-mail`, `sent-before`, `unknown-mailing`, `archived`, `not-recipient`; every other row is from the code, not from a live run. The oom-ops ones below were run before `oom-ops` changed its words for a missing or archived mailing: where the output says `usage: mailing.status: no mailing 999999`, the build that carries this guide says `refused/unknown-mailing`, as `oom-mailshot` does (7.1).

```console
oom-ops run mailing.nope --conf $C
oom-ops run mailing.lists --conf $C --set colour=red
oom-ops run mailing.status --conf $C --set mailing=999999
```

```text
oom-ops: usage: no operation 'mailing.nope' (known: comms.render, comms.send, core.access, ...)
fix: oom-ops list names the operations
oom-ops: usage: mailing.lists: unknown parameter 'colour' (known: archived, name)
fix: oom-ops describe mailing.lists lists the parameters
oom-ops: usage: mailing.status: no mailing 999999
fix: oom-ops run mailing.status --conf $C lists the mailings
oom-ops: refused/unapproved: run 20261015123133-mailing.subscribe is not approved (oom-ops approve --plan ..., or Odoo::Ops::Runs->approve_plan)
fix: oom-ops approve --conf $C --plan .../plan.json
oom-ops: refused/expired: run 20261015123229-mailing.archive expired at 2026-10-15T12:32:32Z; plan it again
fix: plan again with oom-ops run mailing.archive ...
oom-ops: refused/read-only: this config does not allow writes (allow_writes = 1 is required)
fix: add allow_writes = 1 to the config you apply with, if this instance may be written
oom-ops: refused/fingerprint: plan fingerprint does not match its content; it was edited after planning - re-plan
fix: plan again with oom-ops run (a plan is never edited by hand)
oom-ops: transport: jsonrpc common.version: Could not connect to '127.0.0.1:1': Connection refused
```

# 6. Undo

`oom-ops revert --conf $C --journal J` plans the undo (J is the run's `journal.jsonl`; `oom-ops show <run-id>` prints its path) of an applied run from its journal; it prints the same summary as `run`, and you approve and apply it the same way. An administrator's config may revert another user's run on the same instance (a member of `base.group_system`; the plan notes `this run was applied by <login>; you revert it as an administrator (<your login>)`); any other config is refused `refused/instance`, and a different url or db always is. What it can undo: a create (unlinked) and a write (the before-image written back). What it holds as `irreversible`: a send, a test, the removal of a subscription (`mailing.subscribe mode=remove`), and anything else with no inverse (a deleted draft is recreated, with a new id).

```bash
oom-ops revert --conf $C --journal $J --check
```

```text
plan (not recorded)  (revert on demo16)
  will write  0
  skip        0
  hold        1    irreversible: 1
notes:
  reverts .../20261015123411-mailing.send/journal.jsonl
held:
  irreversible: a mailing that was sent cannot be taken back (an unsent one is returned to draft by mailing.cancel)
nothing to apply
```

- `changed-since`: a create is undone only while the record is as it was made, a write only while the fields it set are as it left them. Otherwise the row is held with the fields named (`reply_to: "Administrator" <admin@example.com> -> a@g1015a.example.com`). The comparison leaves out `write_date`, `write_uid`, `__last_update`, `message_ids`, `activity_ids` and the counters Odoo keeps itself (a partner's `customer_rank` and `supplier_rank`, which posting an invoice or a bill bumps): they never make a record `changed-since`. The plan note says so. Do not re-plan hoping it changes: the record moved on; decide what you want.
- `referenced`: a record others point at with a `restrict` rule cannot be unlinked; the row is held. A product that an order was confirmed for is held this way for good (the stock moves a confirm leaves stay, cancelled, and a cancel does not remove them): archive it, see below.
- `state`: Odoo deletes some records only from a state (a purchase order only from `cancel`; a sale order or a move from `draft` or `cancel`). The revert reads the state at plan time and holds the row, the reason naming the state and the operation that gets there (`purchase.order 3 is in state purchase; Odoo deletes an order only from cancel: oom-ops run purchase.cancel --set order=3`). Run that operation, approve and apply it, then plan the revert again. A line is looked at through its parent: the lines of a posted invoice, a confirmed sale order or a confirmed purchase order are held `state`, the reason naming the parent and `account.draft`, `sale.cancel` or `purchase.cancel` (`account.move.line 150: its move INV/2026/00005 (54) is posted; Odoo deletes a line only from draft or cancel: oom-ops run account.draft --set move=54`). The states a line may be deleted from differ by model, so the hold names them and the operation to run; do not carry this example's list to another model. A sale order line goes from `draft`, `sent` or `cancel`, a purchase order line from `draft`, `sent`, `to approve` or `cancel`, an invoice line from `draft` or `cancel` (the hold of a sale line reads `Odoo deletes a line only from draft or sent or cancel: oom-ops run sale.cancel --set order=83`). Without the hold the apply would fail on Odoo's rule (`In order to delete a purchase order, you must cancel it first`) and the failed change would be printed; a state is never set by writing it.
- Records others point at (not restrict) are still planned and carry `effects`: `5 mailing.trace rows point here (res_id, with model = this model): Odoo does not clear this pointer: they keep this record's id after it is gone`; `mailing.delete` of a contact says it as `3 traces of mailing 103 keep its id and email; the contact is gone`. The plan note totals them (`inbound references: 11 row(s) point at 3 record(s) about to be deleted`). Read it before you approve.
- A revert's apply reads absence back: an unlink counts `verified` when the record is gone; an undo-write names a field that did not take.
- The state of the run you undid: `reverted` when at least one change applied and none was held; `partly-reverted` when some applied and some were held; unchanged when every change was held, and the revert run records `outcome: held` with the reasons.

```bash
oom-ops revert --conf $C --journal $J
```

```text
applied 20261015123322-revert  (revert)
  done          1    verified: 1  not verified: 0
written:
  mailing.mailing: 68
```

The earlier run then shows `reverted` in `oom-ops runs`, also when the revert stopped on a failed change and `resume` finished it: the revert run ends `applied` and the original `reverted` (`partly-reverted` when some changes were held). A revert whose apply fails reads `failed` or `partly-applied` like any run, not `applied`. A created record whose data moved on is never unlinked by force: archive it or leave it.

Imported data goes in the reverse of the order it was made: the lines, then the headers, then the product, then the partner. Each step is a plan you read, approve and apply:

1. The lines first. A line of a posted invoice, a confirmed sale order or a confirmed purchase order is held `state`; run the operation the hold names (`account.draft`, `sale.cancel`, `purchase.cancel`) on its header, apply it, then plan the revert of the line run again.
2. Then the headers, each revert of a header run (the header itself may be held `state` the same way).
3. Then the product and the partner: delete what plans clean, archive what stays held. A record is held `referenced` only while something points at it. A partner is held while a document points at it, so once the documents are reverted its import revert plans clean and deletes it (`revert --check` shows `hold 0`). A product that a confirmed order moved stock for stays held for good: the stock moves a confirm leaves are the pointer, and a cancel does not remove them. Archive that one with `core.archive` (`--set model=product.product --set ids=<id>`, through Odoo's own archive, never a write of `active`); `core.unarchive` brings one back and `core.read` with `archived=1` finds it. A once-posted invoice put back with `account.draft` is deleted by its revert like any draft, and its number stays consumed.

```bash
oom-ops run core.archive --conf $C --set model=product.product --set ids=99,100
oom-ops run core.archive --conf $C --set model=res.partner --set record=ref=t5-0510-cust
oom-ops run core.read --conf $C --set model=res.partner --set domain='[["ref","=","t5-0510-cust"]]' --set fields=name,active --set archived=1
oom-ops run core.unarchive --conf $C --set model=res.partner --set record=ref=t5-0510-cust
```

The expected end of a trial that confirmed anything is therefore: what plans clean is deleted, and what is left is the archived products, the cancelled stock moves and pickings, and the consumed sequence numbers (and an archived partner, if you archived it rather than reverting it). That is the end state, not a failure; say it in your report. A cancelled order goes back to draft with `sale.cancel` or `purchase.cancel` and `--set draft=1` (a row of `core.import` cannot: it is held `state-field`); confirming it again is a new `confirm`. A trial that never confirmed or posted anything reverts to nothing. `oom-ops runs --conf $C --since T` lists your runs (section 2 has the other filters) and each `core.import` run's `journal.jsonl` is what `revert` takes. No stamp cleanup for imported data exists yet: `oom-mailshot cleanup` finds mailing data only, so removing a trial's orders, invoices and partners is these reverts, one run at a time, in that order. The withdrawn or `nothing` plans a trial leaves behind are closed by `withdraw` (several runs at once) and by their own state.

# 7. The mailshot

Odoo's own mass mailing: contacts on lists, a draft mailing, a test, a send, and the counters afterwards. Series 16 only. Two ways: the tool `oom-mailshot`, which orders the steps and carries the rules, and the primitives `mailing.*` for an agent that composes its own flow. Whichever you use, a sent mailing cannot be taken back, so the order is: audience, draft, test, read the test mail, send.

## 7.1 With oom-mailshot

Eight commands and a cleanup. Each takes `--conf`, `--json` and (for writes) `--yes`, and ends with `then:` lines naming the next one. Without `--yes` or `approval = self` in the config `prepare`, `test` and `send` plan, stop and print the `oom-ops approve` and `oom-ops apply` lines for a person; `cleanup` applies several plans in one call, so it lists what it would do (the listing `--check` prints) and then refuses `needs-approval`. Errors are `oom-mailshot: kind/code: message` and `fix:`, and they name the command you ran (`test: no mailing 999999`), never the operation underneath. Exit 0 ok; 1 refused, held, failed or timed out; 2 usage or configuration; 3 a change failed part-way, and `prepare` and `send` then print the `failed:` line and the `fix:` line that `oom-ops apply` prints, naming `oom-ops resume`. The commands below run in the order of the run-book; `$ID` is the mailing id that `prepare` prints.

Two files first. The body is HTML with an anchor whose `href` is exactly `/unsubscribe_from_list` (Odoo swaps it for each recipient's own link at send time; a body without one is held `no-unsubscribe-link`). The contacts file has the header `name,email,company,tags`, tags separated by `;`. A contact is found by its address, so use addresses you may mail (`@example.com` for a trial).

```text
body.html:
<div>
  <h1>Guide try-out g1015c</h1>
  <p>Hello, this is a trial mailshot.</p>
  <p><a href="https://example.com/g1015c">Read more</a></p>
  <p><a href="/unsubscribe_from_list">Unsubscribe</a></p>
</div>

contacts.csv:
name,email,company,tags
Ann G1 Example,ann@g1015c.example.com,Example Garden Centre,g1015c;trade
Ben G1 Example,ben@g1015c.example.com,,g1015c
```

The tag `trade` in `contacts.csv` is an example name and is not stamped. A tag that exists already is shared: the plan reuses it and a cleanup leaves it, while a tag the run makes carries no stamp and is listed as `(made by this run)`. In a trial stamp the tags too (`g1015c;g1015c-trade`), so a cleanup and a later reader can tell yours from anyone's. A user who may not create partner tags (a mailing operator, 7.3) has the rows that need a new tag held `tag-not-allowed`; the other rows and the tags that exist are done.

`prepare` is `mailing.subscribe` then `mailing.create`, each planned, approved and applied in the call; it makes the list when it is absent. A row whose address is on Odoo's blacklist is held (`blacklisted`): `prepare` makes the list and the mailing without it and exits 0, because a held row is not a failure. From 0.21 a line before `ids:` says so, for example `held: 1 blacklisted (t7-1016-c@example.com): Odoo never mails it; mailing.blacklist mode=remove first if it should be on the list`, and `--json` carries `held`. To have a blacklisted address on the list, subscribe it first and blacklist it after (`mailing.subscribe`, then `mailing.blacklist`): a send skips it, its trace is `cancel` with `mail_bl`, and the audience note counts it as blacklisted. (`audience` reads a list that exists: for a list that does not, it fails with `oom-mailshot: usage: no list 'G1015c List'`, fix `oom-ops run mailing.lists ...`.)

```bash
oom-mailshot prepare  --conf $C --list "G1015c List" --subject "Guide try-out g1015c" --body body.html --contacts contacts.csv
oom-mailshot audience --conf $C --list "G1015c List"
```

```text
== contacts (mailing.subscribe)
plan 20261015124638-mailing.subscribe  (mailing.subscribe on demo16)
  will write  5    contact-create: 2  list-create: 1  tag-create: 2
  ...
applied 20261015124638-mailing.subscribe: done 5, verified 5, not verified 0
   created mailing.contact: 81 82
   created mailing.list: 21
   created res.partner.category: 29 30
== mailing (mailing.create)
plan 20261015124640-mailing.create  (mailing.create on demo16)
  will write  1    mailing-create: 1
notes:
  audience now: 2 reachable address(es) of 2 subscription(s); 0 opted out, 0 blacklisted, 0 without an address
  the unsubscribe anchor is rewritten to the recipient's own link in the HTML part only; ...
  a draft: nothing is sent until mailing.send; test it first with mailing.test
applied 20261015124640-mailing.create: done 1, verified 1, not verified 0
   created mailing.mailing: 71
ids: list 21, contacts 81 82, mailing 71
audience: 2 reachable address(es) of 2 subscription(s); 0 opted out, 0 blacklisted
then: oom-mailshot test --conf $C --mailing 71 --to <your address>

list 21: G1015c List
  subscriptions 2, subscribed 2, opted out 0, blacklisted 0, reachable 2 (the addresses a send would mail), used by 1 mailing(s)
  name            email                   state
  Ann G1 Example  ann@g1015c.example.com  subscribed
  Ben G1 Example  ben@g1015c.example.com  subscribed
```

The id (71) is what every later command takes. When the contacts were applied by an earlier call (a repeat `prepare`, or a plan you applied by hand) `ids:` still names them: `ids: list 21, contacts 81 82 (already subscribed), mailing 71`. Run `prepare` again with the same subject and list while the mailing is a draft and it finds the draft the `exists` hold names and updates it, saying so (`the draft already exists: mailing 71; updating it in place`; `mailing 71 already reads as asked` when nothing differs); a plan with nothing to write is not recorded. After a send, a `prepare` that is to apply (`--yes` or `approval = self`) stops and applies nothing: a script run twice would otherwise make a draft each time. The plan is printed with its note `sent before: mailing 71 (done, 2026-10-15 12:47) has this subject and these lists; this plan makes a new draft`, no run is recorded for it, and the refusal is exit 1:

```bash
oom-mailshot prepare --conf $C --list "G1015c List" --subject "Guide try-out g1015c" --body body.html --contacts contacts.csv
```

```text
oom-mailshot: refused/sent-before: prepare: sent before: mailing 198 (done, 2026-10-15 17:13) has this subject and these lists; this plan makes a new draft
fix: pass --new-draft to make another mailing under this subject, or oom-mailshot status --conf $C --mailing 198
```

`--new-draft` is the deliberate second mailing: it applies, and prints the note under `ids:` again. Without approval the plan is shown with the note, as before. The contacts and list steps are not affected. (The example is from a run on 16 on 2026-10-15, `t/83`'s `prepare` after a send and a hand run under the stamp `m4guide`; the names differ.) `audience` of a list a mailing already uses ends with `then: oom-mailshot status ... --mailing <id>` for the newest such mailing, and says a new `prepare` makes a new draft. Without approval `prepare` stops after the contacts plan, because the mailing needs the list to exist: apply that plan with `oom-ops`, then run `prepare` again.

Test it, and read the mail. `--to` is required: without it the command is refused (`oom-mailshot: usage: test: --to is required: name the address the test mail goes to`, exit 2, with a fix naming `--to <address>` and `--to me`) and nothing is sent. `--to me` mails the connected user's own address, on purpose, and the line printed says `to admin@example.com (the connected user)`: on a real instance that is a real, possibly shared, mailbox.

```bash
oom-mailshot test --conf $C --mailing $ID --to test@g1015c.example.com
```

```text
== test (mailing.test)
plan 20261015124702-mailing.test  (mailing.test on demo16)
  will write  1    test-send: 1
applied 20261015124702-mailing.test: done 1, verified 1, not verified 0
the mail, as the catcher at http://127.0.0.1:8025 holds it (a delivered test, read back):
   subject: Guide try-out g1015c
   from:    notifications@example.com
   text:
     **Guide try-out g1015c**
     Hello, this is a trial mailshot.
     Read more [1]
     Unsubscribe [2]
     [1] https://example.com/g1015c
     [2] https://ai-dev:8443/unsubscribe_from_list
   unsubscribe link: https://ai-dev:8443/mailing/71/confirm_unsubscribe?res_id=0&email=test%40g1015c.example.com&token=<signed>
then: oom-mailshot send --conf $C --mailing 71 --now
```

The test goes at once, under the mailing's own subject, and moves no counter. It shows the catcher's copy when the config has `mailcatcher`; without one it prints `mailing.preview`'s rendering and says so, in the words `doctor` uses ("no mailcatcher key: oom-mailshot test shows mailing.preview's rendering instead; on a development cluster add `mailcatcher = http://127.0.0.1:8025`"): what Odoo would send, not proof of delivery. Add the key to a copy of the config you were given and run `test` again to see the caught copy. Read it: your words are there and the unsubscribe link is a real `/mailing/<id>/confirm_unsubscribe` (in a test `res_id=0`: for reading, not using). The text part keeps the raw `/unsubscribe_from_list` URL, as above: Odoo rewrites the anchor in the HTML part only, so a text-only reader has no working link.

Send it:

Sending before the test is refused, and that is what a first `send` prints: `oom-mailshot: refused/untested: mailing 71 has no applied mailing.test run in this registry since it was last written (2026-10-15 12:46:40)`, with a fix naming `test`. After the test:

```bash
oom-mailshot send --conf $C --mailing $ID --now
```

```text
tested by run 20261015124702-mailing.test at 2026-10-15T12:47:02Z
== send (mailing.send)
plan 20261015124707-mailing.send  (mailing.send on demo16)
  will write  1    send: 1
notes:
  mailing 71 ('Guide try-out g1015c') to 2 address(es): 2 subscription(s), 0 opted out, 0 blacklisted, 0 without an address
  now: the mailing is sent and its mails handed to the mail server in this apply; a send cannot be taken back
applied 20261015124707-mailing.send: done 1, verified 1, not verified 0
mailing 71: done; recipients 2, expected 2, sent 2, delivered 2, opened 0, clicked 0, bounced 0, cancelled 0, failed 0
then: oom-mailshot status --conf $C --mailing 71 --traces
      oom-mailshot open-check --conf $C --mailing 71 --email <a recipient>
```

The rules `send` enforces, and how to override them on purpose:

- `untested`: refused unless the run registry holds an applied `mailing.test` run for this mailing since the mailing was last written. Editing the draft after a test voids the test; test again. `--force-untested` overrides it and the approval note records that it did. Use it only when told to.
- `over-max`: refused when more than `--max` addresses (default 500) would be mailed. Raise `--max N` deliberately, naming the number you mean.
- `not-draft`, `no-recipients`, `not-a-list-mailing`: refused by the operation; nothing overrides them. A sent mailing sent again is refused `untested` first, because the send wrote the mailing.
- Without `--now` the mailing goes into Odoo's queue and its cron worker sends it within seconds (the mailing was `done` within a second on 16). The plan's note may give the next call of the mass-mailing cron a day away "with no cron worker": that is the case with no running worker. Odoo also makes a one-off trigger when it queues the mailing, so with a worker it goes at once, and `mailing.status` shows the trigger in `queue_due.mass_mailing.triggers`; `prepare --schedule 'YYYY-MM-DD HH:MM:SS'` (UTC) holds it `in_queue` until then. Follow it with `watch`.
- `no-unsubscribe-link` is overridden only with the primitive (`mailing.create --set allow_no_unsubscribe=1`, 7.2); the tool has no switch for it.

Follow it and read the record:

```bash
oom-mailshot watch      --conf $C --mailing $ID --until done
oom-mailshot status     --conf $C --mailing $ID --traces --queue
oom-mailshot open-check --conf $C --mailing $ID --email ann@g1015c.example.com
```

```text
mailing 71: done; recipients 2, expected 2, sent 2, delivered 2, opened 0, clicked 0, bounced 0, cancelled 0, failed 0 (already)
reached: done
mailing 71: done; recipients 2, expected 2, sent 2, delivered 2, opened 0, clicked 0, bounced 0, cancelled 0, failed 0
  subject: Guide try-out g1015c
  lists: G1015c List
  sent on 2026-10-15 12:47:07
  trace  email                   status  sent                 opened  clicked
  239    ann@g1015c.example.com  sent    2026-10-15 12:47:07  -       -
  240    ben@g1015c.example.com  sent    2026-10-15 12:47:07  -       -
  mail queue: empty
fetched the tracking image of the mail to ann@g1015c.example.com through https://ai-dev:8443: HTTP 200
opened: 0 -> 1
that recipient's trace: open, opened 2026-10-15 12:47:16
```

`watch` reads once before it waits: a mailing that already holds the state (a `send --now` has finished it) prints its counters with `(already)` and `reached: done`, with no `[+Ns]` prefix that would suggest a wait. Otherwise it polls every `--interval` seconds (3) until `done` (`--until sent`: some mail has gone and none waits) or `--timeout` seconds (300): exit 0 reached, 1 on timeout. A mailing scheduled ahead never reaches `done` before its date: `watch` times out with `still in_queue: Odoo's queue has not taken it; oom-ops run mailing.process pushes it from here`. That hint fits a mailing whose time has passed; for one scheduled ahead, wait, or take it back with `mailing.cancel` (7.2), and do not push it. `status` without options prints the counters; `--traces` one line per recipient with the trace id; `--queue` the mail still waiting (a delivered mass mail deletes its row; a recipient who is opted out, blacklisted or a repeat address leaves a row in state `cancel`, so a delivered mailing with one opt-out shows `mail queue: cancel 1`, which is not a stuck mail). `open-check` needs `mailcatcher`: it fetches the tracking image of the recipient's caught mail through the instance and reads the counters back. Before it looks in the catcher it reads the traces, so the refusal is the right one: an address with no trace is `refused/not-recipient` (`nobody@... is not a recipient of mailing 71: no trace`), an address whose trace is `cancel` is `refused/no-mail` and says opted out, blacklisted or a repeat address, and only an address that was mailed and has no caught mail is `no-mail` naming the catcher. A recipient's click is `click-check`.

`click-check` does for a click what `open-check` does for an open, and needs no catcher: it finds the recipient's trace, reads the mailing's tracked links from `mailing.preview` (the first, or the one `--link URL` names, by its address or its short address), GETs `<short_url>/m/<trace id>` through the instance with the CA the config names, and reads the counters back. A click also marks the trace opened, and the output says so when `opened` moved. A mailing with no tracked link (Odoo shortens links when it sends, so a draft has none; the body needs a link besides the unsubscribe anchor) is `refused/no-tracked-link`; a GET that fails is `transport/click-failed` naming the HTTP status. Run on 16 on 2026-10-15 (`t/83` and a hand run under the stamp `m4guide`):

```bash
oom-mailshot click-check --conf $C --mailing $ID --email ann@m4guide.example.com
oom-mailshot click-check --conf $C --mailing $ID --email nobody@m4guide.example.com
```

```text
followed the tracked link https://example.com/m4guide for the trace of ann@m4guide.example.com (trace 588) through https://ai-dev:8443: HTTP 301
clicked: 0 -> 1
that recipient's trace: open, clicked 2026-10-15 17:13:24, opened 2026-10-15 17:13:24
a click also marks the trace opened: opened 0 -> 1
oom-mailshot: refused/not-recipient: nobody@m4guide.example.com is not a recipient of mailing 198: no trace
fix: oom-mailshot status --conf $C --mailing 198 --traces shows who was mailed
```

What moves counters: an open is a GET of the tracking image (what `open-check` does); a click is a GET of `<short_url>/m/<trace id>` (the `short_url` is in `mailing.preview`'s `tracked_links` after a send, the trace id in `status --traces`; `click-check` does it, below), and it moves `clicked` and also marks the trace opened; a bounce is a reply to Odoo's bounce address; an unsubscribe is the footer link, and the contact's subscription is flagged opted out (`mailing.contacts --set opted_out=1` shows it with `since`), so a later send skips the address.

Clean up what a trial made. Look first: `--check` lists what the stamp matches and what would be done, and changes and records nothing; without `--yes` the command prints the same listing and then refuses `needs-approval`, so what is at stake is always seen first. When there is nothing to do, `--check` and the plain form alike print `would do nothing`, no `then:` line, and exit 0 (the plain form is not refused `needs-approval`: there is nothing for an approval to cover).

```bash
oom-mailshot cleanup --conf $C --stamp m4guide --check
oom-mailshot cleanup --conf $C --stamp m4guide
```

```text
cleanup --check: what a cleanup of the stamp 'm4guide' would do; nothing is changed or recorded
  would archive mailing 198 (Guide try-out m4guide)
  would revert 20261015171243-mailing.subscribe (mailing.subscribe)
      list 81 "M4guide List"
      contacts 233 234
      tags 57 "m4guide" 58 "trade" (made by this run)
  would keep mailing 198 (Guide try-out m4guide): done: the record of what went out, archived and kept with its traces
  catcher at http://127.0.0.1:8025: would remove 4 mail(s) whose subject or recipient carries 'm4guide':
    4    Guide try-out m4guide
then: oom-mailshot cleanup --conf $C --stamp m4guide --yes

== archive mailing 198 (Guide try-out m4guide) (mailing.archive)
applied 20261015171345-mailing.archive: done 1, verified 1, not verified 0
== revert 20261015171243-mailing.subscribe (mailing.subscribe)
  inbound references: 9 row(s) point at 3 record(s) about to be deleted (see effects on each change)
applied 20261015171350-revert: ok, undone 5, verified 5, not verified 0 (undo-create 5)
removed:
  archive mailing 198 (Guide try-out m4guide)
  revert 20261015171243-mailing.subscribe
    list 81 "M4guide List"
    contacts 233 234
    tags 57 "m4guide" 58 "trade" (made by this run)
stayed:
  mailing 198 (Guide try-out m4guide): done: the record of what went out, archived and kept with its traces
catcher: removed 4
```

(Run on 16 on 2026-10-15 under the stamp `m4guide`, with the plan lines between the `==` lines shortened.) `cleanup` finds lists, contacts, blacklist rows and mailings whose names, emails or subjects carry the stamp. It deletes drafts (a queued one is cancelled first), removes blacklist rows, reverts the subscribe runs of the stamp (the lists, contacts and tags they made), and from 0.21 also a subscribe run that touched a stamped list or contact, found through the registry's `touched` records (`oom-ops runs --record`) and not only by the stamp in its parameters, so a run that named the list by id is found. From 0.22 it finds a run in any state that wrote something (`applied`, `partly-applied`, or `failed` with a change applied) and reverts what that run applied, so the empty list a `prepare` left when it failed part-way goes with its run. A list that a mailing still names is held `in-use`, and `--check` says so ahead (`would hold list 186: named by mailing 429, 430 (archived by this cleanup)`) instead of listing it as deleted; read the listing for `would hold` before you pass `--yes`. A contact no run touched is deleted outright and the reason reads `no mailing.subscribe run in this registry touched it`. It archives a sent mailing (`--keep-sent` leaves it live). `removed:` names the records by id and name, as the listing did; a record the run made that carries no stamp, here the tag `trade`, is listed too, marked `(made by this run)`: look at those before you pass `--yes`. It reports what stayed and why. A sent mailing stays: it is the record of what went out (the owner's ruling, 2026-10-15, open to change).

With a `mailcatcher` in the config, cleanup also removes the catcher's mails whose subject or recipient carries the stamp (by their ids, in one delete) and says `catcher: removed 4`; `--keep-mail` leaves them and says `catcher: kept 4`. Without a catcher in the config it says nothing of one. The catcher is a development aid and everything in it is disposable, but a stamp short enough to match someone else's mail would remove that too: `--check` shows the subjects first. A cleaned-up sent mailing is archived, so `status` refuses it, and `--archived` reads it, with `recipients: 0` and the record in `sent` and `expected`:

```bash
oom-mailshot status --conf $C --mailing 198
oom-mailshot status --conf $C --mailing 198 --archived
```

```text
oom-mailshot: refused/archived: status: mailing 198 is archived; pass --archived to read it
fix: oom-mailshot status --conf $C --mailing 198 --archived
mailing 198: done; recipients 0, expected 2, sent 2, delivered 2, opened 1, clicked 1, bounced 0, cancelled 0, failed 0
  subject: Guide try-out m4guide
  lists: 
  sent on 2026-10-15 17:13:13
then: oom-mailshot status --conf $C --mailing 198 --traces --archived
```

The tool names its own command in what it refuses, and a missing mailing is a refusal, not a mistake in the command line (exit 1; exit 2 is for the command line itself). A bad number is one line:

```bash
oom-mailshot test --conf $C --mailing 99999999 --to test@m4guide.example.com
oom-mailshot test --conf $C --mailing abc --to test@m4guide.example.com
```

```text
oom-mailshot: refused/unknown-mailing: test: no mailing 99999999
fix: oom-ops run mailing.status --conf $C lists the mailings
oom-mailshot: usage: test: mailing must be a number, got abc
fix: oom-mailshot test --help
```

Cleanup is for stamped trial data; never run it with a stamp that matches real records, and run `--check` first to see what it matches.

## 7.2 With the primitives

For a flow of your own. All are `oom-ops run mailing.<name> --conf $C --set k=v`; a write is then approved and applied as in section 2. `oom-ops describe mailing.<name>` gives the keys and the buckets. One `--set` takes one `key=value`: give several parameters as several options, `--set subject=... --set lists=... --set body_file=...`. A second pair after the first with no `--set` of its own is refused, `one --set takes one key=value; give --set lists=... as its own option`, and nothing is run. A value may hold an equals sign (`--set 'subject=a=b'` is one pair).

```text
mailing.lists       read   lists with contacts (subscriptions), subscribed, opted_out, blacklisted, reachable, mailings
mailing.contacts    read   contacts with tags, blacklisted, lists [{ name, opt_out, since }]; matching and shown
mailing.status      read   mailings with counters; traces=1 and queue=1 put those inside each row; queue_due on top
mailing.preview     read   the mail one recipient would get, sending nothing
mailing.subscribe   write  subscribe / unsubscribe / remove, from rows=file.csv or email=a@x,b@x
mailing.blacklist   write  add or remove addresses on Odoo's blacklist (mode=add|remove, reason=)
mailing.blacklisted read   the blacklist rows (email=, contains=, archived=1) with each row's reason and contacts
mailing.create      write  a draft, or changes a draft (mailing=ID)
mailing.test        write  a test send of a draft to to=addresses
mailing.send        write  send a draft now (now=1) or queue it; max=500
mailing.cancel      write  a queued mailing back to draft
mailing.process     write  push Odoo's two queues now (for an instance with no cron worker)
mailing.delete      write  delete a draft (mailing=), contacts (contact= or email=) or lists (list=; force=1 when a mailing names one)
mailing.archive     write  archive a mailing (active=0) or restore it (active=1)
```

The rule `mailing.send` does not carry: it sends what it is given and refuses only `not-draft`, `not-a-list-mailing`, `no-recipients` and `over-max`. Testing first is a workflow rule that `oom-mailshot send` enforces; if you compose your own flow, you enforce it: test, read the mail, then send. The primitives print two notes to help. `mailing.test` without `to` plans a send to the connected user's own mailbox and says so (`to <address>: the connected user's own mailbox, a real one on a real instance; pass to= for a test address`): pass `to=` a test address. `mailing.send` looks at this registry and, when no applied `mailing.test` of that mailing is newer than the mailing's last write, adds `no applied mailing.test of mailing N since it was last written is in this registry`. It is a note, not a hold: the rule stays in the tool, and the plan is yours to withdraw.

The examples below are from an earlier trial (stamp `g1015a`, mailing 68, list 19); `$ID` is your mailing's id. Subscribe a few people without a file; a contact made from an address alone is named from its local part and the plan says so; `names=` beside `email=` (a comma-separated list in the same order, one name per address, refused as usage when the counts differ) names them instead: `--set email=a@x,b@x --set names="Ann Example,Ben Example"`.

```bash
oom-ops run mailing.subscribe --conf $C --set list="G1015d List" --set email=new.person@g1015d.example.com,second@g1015d.example.com --check
oom-ops run mailing.subscribe --conf $C --set list="G1015d List" --set email=new.person@g1015d.example.com,second@g1015d.example.com --set names="New Person,Second Person" --check
oom-ops run mailing.subscribe --conf $C --set list="G1015a List" --set mode=unsubscribe --set email=ben@g1015a.example.com
oom-ops run mailing.contacts  --conf $C --set list="G1015a List" --set opted_out=1
```

```text
plan (not recorded)  (mailing.subscribe on demo16, series 16)
  will write  3    contact-create: 2  list-create: 1
notes:
  list 'G1015d List' will be created; mode subscribe; 2 rows
  named from the address (no name was given): new.person@g1015d.example.com as 'new.person', second@g1015d.example.com as 'second'
checked only: no run was recorded and nothing was written
plan 20261015124008-mailing.subscribe  (mailing.subscribe on demo16, series 16)
  will write  1    unsubscribe: 1
notes:
  list 'G1015a List' (id 19); mode unsubscribe; 1 rows
...
{ "rows": [ { "blacklisted": false, "email": "ben@g1015a.example.com", "id": 77,
              "lists": [ { "name": "G1015a List", "opt_out": true, "since": "2026-10-15 12:40:11" } ],
              "name": "Ben G1 Example", "tags": [ "g1015a" ] } ], "matching": 1, "shown": 1 }
```

`mailing.subscribe` takes one of `rows` (a CSV), `records`, `mapping` or `email`; two together are refused by name. Its buckets: `list-create`, `contact-create`, `subscribe`, `resubscribe`, `contact-update`, `already-subscribed`, `unsubscribe`, `already-unsubscribed`, `remove`, `not-subscribed`; its holds `blacklisted` (the reason names `mailing.blacklist mode=remove`), `invalid-email`, `duplicate-in-input`, `ambiguous`. A contact is found by its address, trimmed and lower-cased, never by its name.

Preview, without a catcher and without sending:

```bash
oom-ops run mailing.preview --conf $C --set mailing=$ID --set email=ann@g1015a.example.com
```

```text
{ "from": "\"Administrator\" <admin@example.com>", "reply_to": "...", "subject": "Guide try-out g1015a",
  "html": "<!DOCTYPE html>...", "text": "Guide try-out g1015a\n\nHello,\n...",
  "recipient": { "contact_id": 76, "email": "ann@g1015a.example.com", "name": "Ann G1 Example" },
  "rendered_by": "odoo", "text_derived_by": "oom", "state": "draft", "tracked_links": [],
  "unsubscribe_url": "https://ai-dev:8443/mailing/68/confirm_unsubscribe?res_id=76&email=ann%40g1015a.example.com&token=TOKEN-SIGNED-BY-ODOO-AT-SEND",
  "placeholders": [ "the unsubscribe link: its token is a placeholder", "links to other pages read as written: ...", ... ] }
```

Odoo renders the HTML for that recipient; three things differ from the mail that goes out and `placeholders` lists them: the unsubscribe token (signed by Odoo at send time), tracked links (shortened only at send), and the tracking image (appended at send). The text part is derived by OOM. After a send the same read adds `tracking` (the trace and, while Odoo still has it, the mail) and `tracked_links` (`url`, `short_url`, `clicks`): `"tracked_links": [ { "clicks": 0, "short_url": "https://ai-dev:8443/r/YGP", "url": "https://example.com/autumn" } ]`, `"tracking": { "mail_id": null, "note": "Odoo deleted the delivered mail; the tracking image went out in it", "status": "open", "trace_id": 234 }`.

Trace ids: `oom-ops run mailing.status --conf $C --set mailing=$ID --set traces=1` puts a `traces` list in the mailing's row, each `{ id, mail_id, contact_id, email, status, failure_type?, sent, opened, clicked, replied }`, with `traces_total`. A recipient who was opted out, blacklisted or a repeat is `cancel` with `failure_type` `mail_optout`, `mail_bl` or `mail_dup`, and no mail. A trace's `status` is `sent`, `open` or `bounce`.

The catcher. Where the config's `mailcatcher` names a Mailpit, `http://127.0.0.1:8025/api/v1/search?query=subject:...` lists caught mail as JSON, with `messages_count` the number of matches and `total` the whole box, and `/api/v1/message/<ID>` has one in full. Only a flow of primitives needs the API: `oom-mailshot test` already shows the caught copy. It is a development aid, never a target: on a real instance there is no catcher and you use `mailing.preview`.

The ruling on sent mailings. A sent mailing is the record of what went out and is kept. `mailing.delete --set mailing=$ID` deletes a draft (a revert recreates it with a new id) and holds anything else as `sent-kept`, naming the traces and the contacts they point at, because Odoo deletes a mailing's traces with it:

```bash
oom-ops run mailing.delete --conf $C --set mailing=$ID
```

```text
plan 20261015123437-mailing.delete  (mailing.delete on demo16, series 16)
  will write  0
  skip        0
  hold        1    sent-kept: 1
held:
  sent-kept [mailing:68]: mailing 68 ('Guide try-out g1015a') is done: a sent mailing is kept as the record of what went out; archive it with mailing.archive. Deleting it would also delete the record of who was mailed: its 2 trace(s) point at ann@g1015a.example.com (trace 234, contact 76, open); ben@g1015a.example.com (trace 235, contact 77, sent)
nothing to apply
```

`mailing.archive --set mailing=$ID` takes it out of the default lists and keeps its traces and counters; `--set active=1` restores it; the reads take `archived=1` to include archived mailings (a mailing named by id that is archived is refused with that advice).

A scheduled or queued mailing: `mailing.create --set schedule="2026-11-01 08:00:00"` (UTC) stays `in_queue` until then; `mailing.cancel` returns it to draft; `mailing.status` shows `queue_due`, each cron's interval and next call, so you can tell why `in_queue` is not moving; `mailing.process` pushes the queues and its plan names every queued mailing Odoo's job will take, not only yours.

## 7.3 A mailing operator

A user with the mass-mailing group and nothing else can run the mailshot. Making that user needs an administrator's config and the owner's word that a user may be made. Two rows, as JSON lines in `users.jsonl`; `groups` is a list of xml ids, and `password_file` names a file of mode 0600 that you made and that holds the password (nothing prints it):

```text
{"action":"create","login":"t8-1016-op@example.com","name":"Operator t8-1016","email":"t8-1016-op@example.com","groups":["mass_mailing.group_mass_mailing_user"]}
{"action":"password","login":"t8-1016-op@example.com","password_file":"/path/t8-1016-op.password"}
```

```bash
oom-ops run core.user --conf $C --set rows=users.jsonl
```

Both rows go in one file: the password row names a user the create row makes, and the change waits for the create and is resolved when the plan is applied. Any other action on a user the same file creates (`groups`, `deactivate`) is held `unknown-user`: plan it after the apply. Approve and apply as in section 2. The operator's config is a copy of the administrator's with these lines, each on its own line: `login` (the user's), `credential = password`, `password_file` (that file), `actor` (your stamp) and, on a development cluster, `mailcatcher`. Run `oom-ops doctor` with it first.

What that user meets:

- `doctor`: a check it cannot make because the user may not read the model (`probe.module:*`, `modules`, `write.base_url`, the `probe.rights:*` lines) is an `info` line naming the model and the group that would read it. A check that read something and found it wrong stays a `warn`. On a healthy instance the exit is 0, or 1 for a real warning such as `tls.chain`.
- A tags column that names a new tag is held `tag-not-allowed` (7.1), because creating partner tags needs a group the operator lacks. Make the tag first with an administrator's config (an administrator's `prepare` makes it), or leave the tags column empty.
- `send --now` works. The push of the mail queue and the read-back of the mails read `mail.mail`, which the operator may not (`Administration/Settings`). The send is applied and the read-back is `not verified`, with a note naming `mail.mail` and that group; the mails then go as in a send without `--now`, when Odoo's cron takes them. The `then:` line after a `test` offers `send --now` only when the user can read `mail.mail`, and `send` alone otherwise.

When the work is done, take the user away with an administrator's config and one row, `{"action":"deactivate","login":"t8-1016-op@example.com"}`, in `oom-ops run core.user --conf $C --set rows=off.jsonl`. It archives the user; the config copy and the password file are yours to delete.

# 8. The other tool: oom-accounts

`oom-accounts` brings the accounts an external application needs (a service login, a person with two-factor, an archived one) to one YAML file, through `core.user` and `core.access` plans, and proves each account from the consumer's side.

- `oom-accounts provision|upgrade --conf $C --accounts F [--yes]` plans and applies the file; each stage is shown, confirmed or `--yes`, and recorded as approved in the run registry.
- `probe --conf $C --accounts F` proves each account logs in and holds the rights its role grants; `list` prints them; `rotate --login L [--password] [--api-key] [--forget]` renews a secret; `handover [--for NAME] [--out FILE]` writes what a consumer needs, naming files and never printing a secret.
- The file names `secrets_dir` (0700, one 0600 file per secret: `<login>.password`, `<login>.key`), `roles` (role files: a group, its model access and its record rules), and `accounts`.
- An agent given an Odoo password-reset link (`https://host/web/reset_password?db=D&token=T`) runs `oom-accounts take-reset --link '<link>' --password-file F [--conf C] [--login L] --yes`: it makes the password, writes it to the 0600 file `F`, proves it by signing in, and writes `url`, `db`, `login`, `credential = password` and `password_file` into `C` (only the keys `C` lacks; a differing value is refused `conf-differs` before the link is used), then runs `oom-ops doctor --conf C`; `--check` reads the form without using the link up, a link works once, and Odoo 19's form names no user, so give `--login`.
- Nothing prints a secret value; plans and journals name files only. `oom-accounts <command> --help` needs no config. `perldoc oom-accounts` has the file's fields and the exit codes; `docs/use-cases/lazysite.md` is the worked example (a lazysite connection). The rules of section 1 hold: read the plan, never work around a refusal, ask for the file and the config you lack.

# 9. For an MCP consumer

A server that exposes this to an agent would map the calls of this guide one to one, as a pointer and not a design. One call per workflow step: `oom-mailshot`'s commands (`audience`, `prepare`, `test`, `send`, `watch`, `status`, `open-check`, `click-check`, `cleanup`) are already that, each planning, approving under the same gate and applying, and returning the ids and notes. Reads would return rows without the `fields` block (the descriptors from `oom-ops describe`). Errors would be the structured `{ kind, code, message, fix }` that `--json` prints now, where the `fix` is a next step. A run is looked up by the record it touched (`oom-ops runs --record model:id`), not by a path. The gate is unchanged: a plan, an approval recorded as an actor, a journal, a read-back.

# 10. Working on the OOM source

The installed package has no scripts. These live in the repository (`/srv/projects/odoo/oom` on the development host) and apply only when you are changing OOM itself, under `docs/specs/README.md`. Each runs as `./scripts/<name>` from the repository root with no environment prefix, pipe or `cd` around it: that is the form the permission rules allow without a prompt.

| Script | What it does |
|---|---|
| `run-tests.sh [--summary] [t/file]` | the offline suite; `--summary` keeps the log in `tmp/test-log.txt` and prints the closing lines |
| `live-proof.sh [16] [t/file...]` | `t/83` and `t/85` against the local series, every live gate set |
| `live-series.sh <S>` | the whole live suite on one series |
| `worktree-add.sh <name>` | a worktree on branch `build/<name>` for a spec-driven build |
| `worktree-merge.sh <name>` | merge with `--no-ff`; append-only conflicts keep both sides and stop for a look; `--finish <name>` commits them and removes the worktree |
| `commit.sh [path...]` | stage and commit with the message written to `tmp/commit-msg.txt` |
| `oca <verb> ...` | OCA on GitHub, read-only but for `clone`: `repos [filter]`, `branches <repo>`, `modules <repo> <branch>`, `count`, `matrix <repo>...`, `readme`, `manifest <repo> <branch> <module>`, `search <words>`, `clone <repo> <branch> <stack>` (into the cluster's `custom/<stack>/`), `cloned <stack>`; answers cached a day under `tmp/oca-cache/`; this one reaches the network |
| `cluster.sh <verb> ...` | the development cluster in one call each: `instances`, `hosts`, `modules <domain>`, `has <domain> <module>...`, `install <domain> <mod,...>`, `instance-add`, `admin-password <domain>` (rotates it, never printed), `restart`, `custom <stack>`, `container <series>`, `src <series> <path> [pattern]` (the Odoo source inside the container), `find <series> <pattern>` |
| `worktree-rm.sh <name>` | remove the worktree and the branch |
| `build-deb.sh` | both debs into `dist/`, lintian, older versions pruned |
| `check-deb.sh` | install the debs in a clean container and smoke test them |
| `release.sh` | close the changelog, set every `$VERSION`, build, check; the `Package N` commit is by hand |

A one-off diagnostic goes in `tmp/<name>.sh` and runs as `bash tmp/<name>.sh`; the command line itself carries no loop, no `$(...)` and no pipeline of three stages.

Read more: `perldoc oom-ops`, `perldoc oom-mailshot`, `perldoc oom-accounts`; `/usr/share/doc/libodoo-oom-perl/OPS.md` (the manual: every operation and parameter), `USAGE.md` (install and the mapper from Perl), `/usr/share/doc/odoo-oom-tools/mailshot.md` (the mailshot run-book and the try-out that shaped this guide). `oom-ops guide` prints where this file is and its first section.
