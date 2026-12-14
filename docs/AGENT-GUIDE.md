---
title: "Driving OOM and its tools: a guide for an AI agent"
subtitle: "The loop, what each word in the output means, what to do with each error, and the mailshot from end to end"
brand: plain
---

How to read this guide. The commands below were run on Odoo 16 (the disposable instance `demo16`, with a mail catcher) and, where a section says so, on 18 and 19. The output quoted is the real output, taken on 2026-10-16 and trimmed: long paths are cut to `...`, rows are cut where it says so. A command printed in a `bash` block names a real subcommand or operation (a command that is shown failing on purpose is in a `console` block); the output follows in a `text` block. `$C` is the path of the ops config (section 3 says what is in it), `$P` the path of a run's `plan.json` (a plan prints it), `$ID` a mailing's id; `contacts.csv` and `body.html` are the two small files shown in 7.1. The mailing operations are refused by name on a server without `mass_mailing` and on a series other than 16; `oom-ops matrix` says what is known where (section 3). The HR examples (the last paragraphs of section 4, 4.1 and the HR use case) were run on hr18 (Odoo 18 with the HR modules), stamp `g11-1016`, the same day.

# 1. What OOM is, and what you do and do not do

- OOM is a layer that exposes Odoo's workings outside Odoo, with some helpers to orchestrate. You, the calling program, are responsible for the workflow and for managing its execution: what to do, in what order, when to stop, when to retry and how to recover. OOM does what Odoo was asked, says exactly what is now true, refuses what is unsafe, and leaves the decisions to you. `/usr/share/doc/libodoo-oom-perl/PURPOSE.md` says where its work stops.
- OOM is a mapper for Odoo (`libodoo-oom-perl`) and a set of operations over it, run with `oom-ops`. An operation is one named primitive on a model (`mailing.create`, `crm.tag`, `core.user`); `oom-ops list` names them. Discuss (Odoo 16, 18 and 19): `discuss.channels` and `discuss.messages` read a login's channels and one channel's messages, `discuss.post` posts or replies, `discuss.seen` marks a channel read and `discuss.delete` empties a message or a note on a record's chatter (Odoo keeps the record; only its author or an administrator may, held `not-author`; 16 empties a logged note only; the revert of a `message_post` call is the same delete); those two run over a web session, so use a `credential = password` config; `discuss.channel_create`, `discuss.members`, `discuss.pin` (not on 16, which has no pinned messages) and `discuss.leave` make a channel, change its members, pin a message and leave it (a leave has no revert); a later change of one plan names a record an earlier change made with `ref` and `id_ref` (a write, a call or a custom change; `docs/OPS.md`, The cycle); `docs/OPS.md`, Discuss has the rest. `core.credential` changes your own password or turns two-factor on or off at once, with nothing planned, stored or echoed: the secrets go in memory or on standard input, never as `--set` values (`docs/OPS.md`, Credential changes).
- OOM's operations follow the modules the server has. What needs a module the server lacks (a pack, a model, an action) is refused `not-applicable` with `not applicable here: module X is not installed`, and everything else works. `oom-ops list --conf $C` marks each operation and each `core.action` method `applies` or `not applicable here (module X)`: read it to see what applies, and do not plan around what it marks absent.
- A read operation prints rows. A write operation plans: it prints what it would change and writes nothing. A person or a tool approves the plan; `apply` then writes it once, through a journal, reads each write back, compares it with what was asked, and reports `verified` or `not_verified` (a value Odoo dropped in the same write is `not_verified`, the field named; docs/OPS.md).
- A tool composes primitives into a workflow and carries the rules around it: `oom-mailshot` (a mailing from contacts to progress) and `oom-accounts` (accounts and roles for an external application) are in the package `odoo-oom-tools`. Every write a tool makes is still a plan in the run registry, with a journal; `oom-ops runs` shows it. A pack (the package `odoo-oom-packs`, named by `pack_dirs` in the config; `docs/OPS.md`, Packs) adds operations named `<pack>.<op>` for a kind of app, such as `crm-page`; `oom-ops list` marks them with their pack and a refused pack with its reason.
- A plan is a proposal and a result is a fact. Never report a write from a plan (it says `applied: 0`); report it from the apply result, and check it with a read when it matters.
- Never work around a refusal. A refusal names the thing and a `fix:` line; do what the fix says or stop and report. Do not edit `plan.json` (its fingerprint refuses an edited plan), do not look for another route to the same write, do not ask Odoo directly for what an operation refused.
- A hold is information, not a failure: it names a row that waits for a person and says why (`exists`, `sent-kept`, `blacklisted`). Read the reason and act on it or report it.
- A state is changed through its operation, never written. An order is confirmed with `sale.confirm`, cancelled with `sale.cancel`, an invoice posted with `account.post` (section 4 names all seven); `core.import` holds a row that sets `state` on such a model (`state-field`, naming the operation). The same holds for any model whose behaviour file says Odoo changes its state by methods (an HR leave, an expense report, a payslip): `core.action` calls the method (4.1).
- OOM reports what Odoo answered and leaves the next step to you. When Odoo refuses a change, the run reads `failed` with Odoo's words, and you choose: remove the cause and `resume`, plan again, or end the run with `oom-ops runs close` and a reason (section 2).
- Secrets stay in files. The config names the API key's file (`api_key_file`) and never holds the key; nothing OOM prints is a secret, and you do not print the key file or paste a config into a message.
- Touch only what the task names. For a trial, put a stamp (a token such as `g10-1016`) in every name, subject and address you make, so that `oom-mailshot cleanup --stamp` can find it.

# 2. The loop: run, approve, apply

```bash
oom-ops run mailing.subscribe --conf $C --set list="G10-1016 List" --set rows=contacts.csv
```

```text
plan 20261016202911-mailing.subscribe  (mailing.subscribe on demo16, series 16)
  will write  5    contact-create: 2  list-create: 1  tag-create: 2
  skip        0
  hold        0
  of which    3    support rows, made for the others and outside the 2 input row(s)
notes:
  list 'G10-1016 List' will be created; mode subscribe; 2 rows
  tags created: g10-1016, g10-1016-trade
  side effects: 4 standing, 0 suppressed by context (oom-ops show lists them)
  standing: email_normalized (stored) is computed, lower-cased, and is empty when ...
  standing: each list makes a mailing.contact.subscription row (opt_out false); ...
then: oom-ops approve --conf $C --plan .../runs/20261016202911-mailing.subscribe/plan.json
      oom-ops apply   --conf $C --plan .../runs/20261016202911-mailing.subscribe/plan.json
```

Read it before you approve it. The words:

- `will write N`: changes that would be made (create, write, unlink, call, custom), with the plan's buckets and their counts. Every bucket name is explained by `oom-ops describe <op>` (section 3).
- `skip N`: rows that need nothing (`already-subscribed`, `unchanged`). A second run of a load that is already done is all `skip`.
- `hold N`: rows that wait for a person, with the reason printed under `held:` (ten at most, then `and N more (oom-ops show <run-id>)`). A hold is never written.
- `of which`: support rows the plan adds beyond the rows of your input (a list or a tag made for a contact). `will write + skip + hold = input rows + support`.
- `notes:` the lines a reviewer needs (who would be mailed, what cannot be taken back). Read them every time. The `side effects:` line is followed by one `standing:` line for each effect that stays after the apply (`standing: the sequence is consumed for good`).
- `nothing to apply`: `will write` is 0. No `then:` lines are printed, the exit code is 0, and `nothing_to_apply: 1` is in the run's `run.json`. This is an answer: a plan of holds says the draft exists, or the mailing was sent.

Approve and apply. `approve` records who approved the plan (the name `--actor` gives, else the config's `actor`, else the user); `apply` refuses a plan nobody approved.

```bash
oom-ops approve --conf $C --plan $P --note "contacts for the trial list"
oom-ops apply   --conf $C --plan $P
```

```text
approved. Apply with: oom-ops apply --conf $C --plan .../20261016202911-mailing.subscribe/plan.json
{ "approval": { "at": "2026-10-16T20:29:17Z", "by": "g10-1016", "note": "contacts for the trial list", ... },
  "id": "20261016202911-mailing.subscribe", "state": "approved", ... }
applied. Verify against Odoo itself; journal: .../20261016202911-mailing.subscribe/journal.jsonl
apply 20261016202911-mailing.subscribe  (mailing.subscribe)
  done          5    verified: 5  not verified: 0
  skipped       0
  held          0
  failed        0
  not attempted 0
created:
  mailing.contact: 645 646
  mailing.list: 238
  res.partner.category: 115 116
result: .../20261016202911-mailing.subscribe/result.json
journal: .../20261016202911-mailing.subscribe/journal.jsonl
```

The `fingerprint` that `run --json` prints is a hash of the plan's content (instance, operation, parameters and changes), so two plans with the same content share it: it is not a run id.

When to approve: when the summary is what you meant, the notes say nothing you did not expect, and every hold is understood. When not: any count you cannot explain. Withdraw a plan you will not apply (`oom-ops withdraw`, below) so the registry does not keep it as live.

Where ids appear. The ids Odoo gave to what you made are in the `created` block of the apply result, per model, in journal order (`written` and `unlinked` likewise; `custom` holds what a custom change returned). `mailing.blacklist` reports its `mail.blacklist` row there (`created` when Odoo made it, `written` when an archived row was made active again; `remove` names the row it archived). The same is in `result.json` of the run. Reads give `id` on every row. `oom-ops runs --record mailing.mailing:545` finds the runs that touched a record.

`apply` stops at the first failed change; the rest are `not_attempted` and the exit code is 3. `oom-ops resume --journal J` plans the rest. A failed change is not retried by running `apply` again: a run applies once. A caller that may send a request twice (an offline queue flushing on reconnect, a retried job) gives its own key, `--idem KEY` on `run`, `apply` and `approve` (`idem => KEY` in the library and the daemon): the same key with the same operation and parameters is answered with the first run, its plan while it is open and its result once applied (`repeat: 1`, nothing sent to Odoo again), and with another operation or other parameters it is `refused/idem-mismatch`; the key guards the request and says nothing about Odoo's data, so a record made outside OOM is not found by it and `unique_by` is still the guard on a field. Keep a key at least as long as you may retry: `runs close`, `withdraw` and removing the run free it.

## Machine-readable output
`--json` prints one JSON object on stdout, strict JSON in UTF-8 (control characters escaped, the `html` strings included, so a program's own parser reads it without a relaxed mode); the hints and the `report:` lines go to stderr, so stdout parses. `run` of a write:

```bash
oom-ops run mailing.create --conf $C --set subject="Guide try-out g10-1016" --set lists="G10-1016 List" --set body_file=body.html --json
```

```text
{ "applied": 0, "buckets": { "mailing-create": 1 },
  "by_group": { ... }, "changes": 1, "fingerprint": "9b88...b7e9", "held": [], "hold": 0, "input_count": 1,
  "notes": [ "audience now: 2 reachable address(es) of 2 subscription(s); 0 opted out, 0 blacklisted, 0 without an address", ... ],
  "nothing_to_apply": 0, "op": "mailing.create",
  "plan": ".../runs/20261016202923-mailing.create/plan.json",
  "run_id": "20261016202923-mailing.create", "skip": 0, "support": 0, "will_write": 1 }
```

`apply --json` prints the result object:

```bash
oom-ops apply --conf $C --plan $P --json
```

```text
{ "applied": 1, "by_bucket": { "mailing-create": { "done": 1 } },
  "counts": { "done": 1, "failed": 0, "held": 0, "not_attempted": 0, "skipped": 0 },
  "created": { "mailing.mailing": [ 545 ] }, "verified": 1, "not_verified": 0, "stopped_by": null, ... }
```

A read prints `{ "rows": [...], "count": N }` (the mailing reads add `matching` and `shown`, `queue_due` and `unreadable_fields`); its `fields` block, which says what each key means, is printed only with `--schema` or `--set fields=1`; the hint on stderr that names it is dropped with `--quiet` on `oom-ops run` and is never printed with `--json`. A read is recorded too: its `report.json` is in a run folder (`--check` records nothing, and neither does a config with `record_reads = 0`; the default is 1).

## Which stream carries what
Parse stdout; read stderr for hints and errors. Every command:

```text
command                       stdout                                          stderr
run, revert, resume (write)   the plan summary; --json: one object            nothing
run (read)                    the rows; the fields block with --schema        the fields hint and the report: line, once each
apply                         the result (counts, created); --json: object    'applied. Verify ...', INVARIANT lines
approve                       'approved. Apply with: ...', then the record; --json: the record alone   nothing
withdraw, runs, runs close, show, doctor, list, describe, matrix, guide   what they print; --json: the records   nothing
oom-mailshot, every command   what it prints; --json: one object              nothing
any command that fails        nothing; --json: { "error": ... }               'oom-ops: kind/code: message', then 'fix:'
```

## The run registry
Every `run`, `apply`, `revert` is a folder under the config's `runs_dir`, with `run.json`, `plan.json`, the approval, `journal.jsonl` and `result.json`. It is the memory you can rely on between calls: a plan path or a run id found there is still good until it expires (24 hours after planning, or `plan_ttl` seconds). Two plans of one operation made in the same second get ids that differ by a suffix: the second is `20261016113855-core.import-2`. A value over 64 KiB (`blob_min`) and every `datas` or `raw` of an `ir.attachment` is kept once in the run's `blobs/<sha256>` (0600), and the plan and journal hold `{ "blob": "sha256:...", "bytes": N, "type": "base64" }` in its place: `apply` reads it back and refuses a missing or changed one (`refused/blob`), `oom-ops show` lists the digests and sizes, and `runs close --purge` or removing the run folder removes them. The copy at rest is what lets an approved plan be applied later; a caller that wants none uses `approval = none` and removes the run after the apply.

```bash
oom-ops runs --conf $C --record mailing.mailing:545
```

```text
ID                              OP              STATE      BUCKETS           PLANNED                       APPROVED                      TOUCHED
20261016203503-mailing.delete   mailing.delete  applied    delete=1          g10-1016 2026-10-16T20:35:03Z g10-1016 2026-10-16T20:35:03Z mailing.mailing:545
20261016203400-revert           revert          applied    undo-write=1      g10-1016 2026-10-16T20:34:00Z g10-1016 2026-10-16T20:34:05Z mailing.mailing:545
20261016203356-mailing.create   mailing.create  reverted   mailing-update=1  g10-1016 2026-10-16T20:33:56Z g10-1016 2026-10-16T20:33:57Z mailing.mailing:545
20261016203354-mailing.create   mailing.create  withdrawn  mailing-update=1  g10-1016 2026-10-16T20:33:54Z g10-1016 2026-10-16T20:33:55Z mailing.mailing:545
20261016202923-mailing.create   mailing.create  applied    mailing-create=1  g10-1016 2026-10-16T20:29:24Z g10-1016 2026-10-16T20:29:28Z mailing.mailing:545
```

- `runs` filters: `--state` (`planned approved applied failed partly-applied nothing reverted partly-reverted withdrawn closed expired superseded`), `--op`, `--since`, `--actor`, `--planned-by`, `--approved-by`, `--applied-by`, `--record model:id`; `--json` gives full records. Newest first. A run in state `nothing` (every hold and refused-by-state probe) or `closed` is listed only with `--state nothing`, `--state closed` or `--all`.
- `--actor X` matches the runs X planned or approved. The applier is the OS user the tool ran as, the same name for everyone on a host, so it does not count under `--actor` (`--applied-by` finds it); `--planned-by` and `--approved-by` match one role each. `--actor` separates nobody when every config on the host says `actor = claude`: `runs` lists everyone's runs, and other agents' ids have other shapes. Three ways to narrow it. `--record model:id` is the surest filter: it finds the runs that touched that record whoever made them. `--since` (a timestamp) narrows a shared registry to your own session. And `actor` in a copy of your config may carry the stamp (`actor = g10-1016`), the same kind of one-line addition as `mailcatcher`: copy the file, append the line on its own line, use the copy; then `--actor g10-1016` finds your runs and no one else's, and the approvals record the stamp.
- `show <run-id>` prints the record, the plan's notes, the effects (what Odoo does beside the values, once per model) and the held rows. `show` is the way to read a plan before approving it. `withdraw --run <id> [--note T]` ends a planned or approved run you will not apply: state `withdrawn`, and `apply` refuses it by name. It takes several runs, `--run A --run B` or a comma list, one line each. `run --check` and `revert --check` plan and print without recording a run at all.
- A run that stopped says so: `failed` when its apply ended with a failed change and no applied one, `partly-applied` when some changes applied and one failed (`applied` only when every change applied or was skipped); TOUCHED lists what was applied, and `resume` is the way forward. A plan with nothing to apply (every row held or skipped) is `nothing`: not live; `approve` and `apply` of it say so and exit 0 without a write, so it needs no `withdraw`.
- `runs close --run <id> [--run <id>] --reason T` ends a `failed`, `partly-applied` or `partly-reverted` run that OOM cannot finish or undo, and records why: state `closed`, with `closed: { by, at, reason, was }`. Use it when you have decided the run stays as it is. The folder, the journal and TOUCHED stay, nothing goes to Odoo, and `apply`, `resume` and `revert` of the run are refused `closed`. When to close is your decision; OOM never closes a run itself. A run in another state is refused `state`: a `planned` or `approved` one with a fix naming `withdraw`, an `applied` one with a fix naming `revert`. An unknown id or an empty `--reason` is `usage`.
- `superseded` means a later plan of the same operation and parameters exists; `expired` means past its time. Both can still be applied if they are not stale, but a newer plan is the one to use.

```bash
oom-ops withdraw --conf $C --run 20261016203122-mailing.subscribe --note "stale, replanning"
oom-ops apply --conf $C --plan $P
oom-ops runs close --conf $C --run 20261016203821-revert --reason "move 150 goes back to draft and is reverted by a new plan"
oom-ops apply --conf $C --plan $P
```

```text
withdrawn 20261016203122-mailing.subscribe  (by g10-1016 at 2026-10-16T20:31:44Z); apply will refuse it
oom-ops: refused/withdrawn: run 20261016203122-mailing.subscribe was withdrawn by g10-1016 at 2026-10-16T20:31:44Z; it is not applied
closed 20261016203821-revert  (was failed; by g10-1016 at 2026-10-16T20:38:42Z); apply, resume and revert will refuse it
oom-ops: refused/closed: run 20261016203821-revert was closed by g10-1016 at 2026-10-16T20:38:42Z: move 150 goes back to draft and is reverted by a new plan
fix: a closed run is not applied, resumed or reverted; plan again with oom-ops run revert ... if the change is still wanted
```

# 3. Finding out before acting

Start with `doctor`. It checks the config (including the `mailcatcher` key and whether that catcher answers), the key file, TLS, the server, the login, the profiles and the modules, one line each.

```bash
oom-ops doctor --conf $C
```

```text
ok      config.writes              allow_writes = 1: apply is permitted on this instance
ok      config.mailcatcher         http://127.0.0.1:8025 answers /api/v1/info
warn    tls.chain                  verifies; expires 2026-10-17T08:01:48Z (0 days)
ok      reach.version              server_version 16.0, series 16
ok      profile.mailing            series 16, 14 model(s), 95 field(s); every mapped field exists
ok      probe.rights:ir.cron       ir.cron is readable by this user
summary: 57 ok, 1 warn, 0 fail, 0 skipped, series 16, uid 2, exit 1
```

- `doctor` exits 0 when everything is ok, 1 when there is a warning, 2 when something failed. Run it first, and again whenever something does not work.
- An `info` line is a fact: a missing `mailcatcher` key on an instance that has none (the line says how to add it), or a read the user may not make. It never changes the exit code. `config.mailcatcher` is `ok` with the URL when the catcher answers, `warn` when the key is set and nothing answers.
- A warning (an expiring certificate, a `runs_dir` not yet made) exits 1 on a healthy instance: read the lines, do not treat 1 as a stop. 2 is a stop.
- A `tls.chain` warning names the expiry of the proxy certificate. On a development cluster whose proxy uses an internal CA the leaf certificates are short-lived (a day or less) and the proxy renews them itself, so a short expiry there is expected: `doctor` exits 1 on the warning and you carry on. On a real instance a short expiry is the operator's to look at: name it in your report.
- `probe.rights:<model>` is one line for each model `doctor` reads beyond the login (`ir.model.data` and `ir.cron`, which `mailing.status` reads for `queue_due`; `ir.mail_server` and `ir.config_parameter`, which `mailing.preview` reads for `sent_from`). It is `ok` when the user can read the model and `info` with Odoo's own refusal text, naming the model and the groups Odoo lists, when not. The module lines (`modules`, one line, when the table is refused) and `write.base_url` say the same way what a user may not read. The operations that use these reads answer with a null and a note, never a fault, so an `info` here is a fact about the user, not something to fix (7.3 has what a mailing operator meets).
- A pack covers a server when the server has the pack's module and the series is one the pack has a profile for. Without the module `doctor` says `info    profile.mailing  not applicable here: module mass_mailing is not installed` and the pack's operations are refused `not-applicable`, naming the module (the plain 18 and hr18 both say so). Mailing has profiles for 16 and 18 (account, crm, purchase and sale have profiles for 16, 18 and 19, stock for 16, 17 and 19): a server that has `mass_mailing` on another series gets `info    profile.mailing  not covered on 19: the mailing pack has no profile for this series (the nearest below is 18's); its operations are refused by name` (from the code, not from a live run). Its `behaviour.mailing.*` lines are left out, so a healthy 19 exits 0 or 1. `doctor` has one `module.<name>` line for each module the behaviour files and profiles name, `ok` when installed and `info` with the models that need it when not (`module.fleet  module fleet: not installed; not applicable here: fleet.vehicle`).
- `warn    profile.stock  ... no stock profile for series 20; using 19 - validate before trusting it` is a warning on a series with no stock file of its own (16, 17, 18 and 19 have one): the map is the nearest below's, so a field the series moved shows only when a stock operation or a stock read meets it. A walk that confirms orders makes stock moves and deliveries through Odoo itself (`sale.confirm` reads the sale profile, not the stock one), so it runs; read the moves back with `core.read` before you rely on them, and name the warning in your report. `stock.move` has no `name` on 19: ask for `reference` (the picking's name) and `picking_id`, and `core.read` refuses `name` there as an unknown field. 16 and 18 have `name` (the product's name and code) beside `reference`.
- `doctor` names the credential files (the key file, the password file) by path and mode: a path and a mode are not secrets, and the content of the file is never printed, so you can quote a `doctor` line in a report.

The config is a `key = value` file; unknown keys are refused. Keys: `url`, `db`, `login`, `api_key_file` (a file of mode 0600; never the key itself), `ssl_ca_file`, `transport` (`jsonrpc`), `allow_writes = 1` (without it `apply` refuses), `runs_dir`, `actor` (who approves), `plan_ttl` (seconds), `approval` (`required` by default; `self` lets a tool approve the plan it has just made; `none` turns the gate off), `mailcatcher` (URL of a Mailpit, development only), `record_reads` (`1` by default; `0` leaves no run folder for a read). A key written twice takes its later line, so a copy of a config with lines appended to it overrides the lines above them; a key the credential does not read (an `api_key_file` in a copy that says `credential = password`) is left alone. Ask for a config you do not have; do not build one from another. The one addition that is allowed is the `mailcatcher` key, on a development cluster, to the config you were given: copy that file, append `mailcatcher = http://127.0.0.1:8025` on its own line (a file that ends without a newline would merge the key into its last line: add the newline first), use the copy, and run `oom-mailshot test` again after it. Name the copy with your stamp (`op-g10-1016.conf`), and any script you write the same way (`g10-1016-print.sh`): the scratch directory may be shared with other runs, and a plain name may be a file an earlier run left, which your write would replace. The audit is the config owner's to set (`audit_log`, `audit_syslog`, `audit_level` = `core` or `transaction`, `audit_required`; docs/OPS.md, "Audit"): every command run with that config leaves lines naming who, what and the outcome, and never a value. A calling program that serves a person passes `--actor NAME` (a global option of `oom-ops`, `oom-mailshot` and `oom-accounts`; `ODOO_OOM_ACTOR` does the same), and the audit records the name as the caller's, beside the Unix user and the Odoo login it reads for itself. A `refused/audit-unavailable` is for the person who owns the config to answer: you do not point the audit elsewhere, drop `audit_required` or build another config to get past it. A scheduled job is the config owner's to set up (docs/OPS.md, "Scheduled runs"): a login of its own, a key file made with a duration, `approval = none`, `audit_log` with `audit_required = 1`, `cache = 0` (each command signs in, so a deleted key is refused at once), and `--actor scheduled:<job>` on each command; the job's caller reads the exit status, `oom-ops runs --state` and the audit lines afterwards, and rotates the key with `oom-accounts rotate --api-key` before it expires. A program that holds a person's key passes `credential => { login, api_key }` to `Odoo::Ops::Context->new`, and `core.whoami` reports the credential in use and that login's key names, scopes and expiry, never a value. A caller that makes many calls keeps one client (one `Odoo::Ops::Context`) for them, which keeps the connection alive and signs in once; a new process for each call remembers the uid, the server version and the field definitions in `~/.cache/oom` (`cache = 0` turns that off; docs/OPS.md, "Speed"); a read that names `max_age` (seconds) may be answered from the data cache when the config says `data_cache = 1`, and says `cached`, `age` and `checked`, while stock, reservations, pickings and order state are always live (docs/OPS.md, "Data cache"); a program that starts a process for each call and wants it faster uses `oomd`, a resident daemon of its own name that serves one instance (`oom-ops --daemon NAME run|apply|approve|revert ...` sends a command to it and prints what it prints in-process; docs/OPS.md, "oomd"). Odoo refuses an archived login, a deleted key and an expired key with one answer; `oom-accounts probe` with an administrator config reads which. On a client's instance an agent should be given a config with a field policy (`field_policy = <file>`, docs/OPS.md, "Field policy"): a file that names the fields OOM never reads, enforced in the client for every operation and every generic call, so a read that names one, a domain, a grouping or a write that touches one is refused `refused/field-denied` before anything is sent, and a read with no field list gets the allowed fields only. `oom-ops doctor` prints a `posture` line (writes, write operations by namespace, actor, policy, transport and TLS): read it before starting. A refusal is not something to get round: do not build another config, or edit the policy file, to read what it denies.

What is known on this instance:

```bash
oom-ops matrix --conf $C --kind tool
oom-ops matrix --name mailing.preview
```

```text
series 16 (demo16)
operation            16    kind
mailshot.audience    live  tool
mailshot.prepare     live  tool
...
mailing.preview (operation)
  16  live       t/85-mailing-live.t 2026-10-15: 142/142 on 16 (demo16, mail catcher), second pass
  17  refused    Odoo::Ops::Mailing::Common refuses by name: profiles for 16 and 18 only (no profiles/mailing/17.yaml)
  18  live       ...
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

`describe` is JSON and needs no config. `params` are the `--set` keys of `run` (`--set now=1`); `buckets` and `holds` are the names a plan of a write can show, each with its meaning (a hold is a bucket whose rows wait); for a read, `fields` takes their place. A refusal inside the operation (`not-draft`, `over-max`) is an error, not a hold, and is not in `holds`. `oom-ops <command> --help` and `oom-ops --help` need no config; the top help lists the commands and the exit codes. `--check` plans and prints without recording a run: use it to ask "what would this do" without leaving a folder.

# 4. Reading

A read prints its rows first and keeps its `fields` block back. Start with the rows.

```bash
oom-ops run mailing.lists --conf $C --set name=G10-1016
oom-ops run mailing.lists --conf $C --set name=G10-1016 --schema
```

```text
{ "rows": [ { "active": true, "blacklisted": 0, "contacts": 2, "id": 238, "mailings": 1,
              "name": "G10-1016 List", "opted_out": 0, "reachable": 2, "subscribed": 2 } ],
  "count": 1, "unreadable_fields": [] }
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
- On a shared instance an unfiltered `mailing.status` lists other people's mailings too. Filter it by `subject=` (a substring) or `mailing=` (an id).
- The pack works for a user with the mass-mailing group and none of an administrator's, an accountant's or an access-rights administrator's rights, with one limit: that user may not create partner tags, so a new tag in a contacts file is held (7.3). The reads, preview, test, send (with and without `--now`), watch and cleanup are proved on 16 by `t/85-mailing-live.t` and `t/83-mailshot-tool-live.t`. Every read names its fields, so a module installed beside `mass_mailing` (`mass_mailing_sale` adds a figure computed over `account.move`) cannot add one this user may not compute. What such a user cannot read comes back as null with a note: `queue_due` and `queue_due_note` when `ir.model.data` or `ir.cron` is refused, `queue` and `queue_note` for `mail.mail`, `sent_from` with its `from_note`. The counters are Odoo's own and are all there. A field this user may not compute is null, with `unreadable` saying why in Odoo's words (`mailing.status` on a mailing to partners filtered by invoices: `recipients` is null, `unreadable.recipients` says its compute reads `account.move`, and `unreadable_fields` at the top lists it); the other fields and the other mailings are read. An administrator's config shows none of this (`unreadable_fields: []`, no `unreadable` key). The user and its config are made as 7.3 says, with the owner's word that a user may be made.

To bring a document to the caller, `oom-ops run core.reports --conf $C --set model=sale.order` lists the reports an instance has for a model (its `report_name` is what you pass on), and `core.report` writes one file per record under `dir` (mode 0600, never printed, never overwritten unless `overwrite=1`), with its size, SHA-1 and, for a pdf, a page count. `source=render` (the default) asks Odoo to render the document, and Odoo answers that to a web session only, so the config needs `credential = password` with `login` and a `password_file`: an API key cannot open a web session, and over `jsonrpc` the call is `refused/needs-session`. `source=attachment` reads the copy a report with an `attachment` expression stored on the record, whatever the credential, and `auto` takes that copy when there is one and renders otherwise. Where Odoo runs several workers or hosts, a session one of them opened is unknown to the next unless the server gives a sticky session cookie or a shared session directory: the tool sends back every cookie it was given, reopens the session once when it is lost, and then refuses `transport/session-lost` naming that server-side fix. What happens to the file afterwards (printing, a command) is for a later tool. The three documents asked for most are an invoice, a sale order and a purchase order. A print of a draft is a quotation, a draft invoice or a request for quotation, so the walk below goes from nothing to three PDFs: make the data, bring each document to the state its print needs, print. Stamp every name (section 1); the files (`partner.csv`, `order.csv` and so on) are yours, with the model's own field names as the header: `oom-ops run core.skeleton --conf $C --set model=sale.order` prints a mapping that lists them as plain text, and with `out=<path>` (a `--set`) writes it to that file instead (mode 0600; an existing file is `refused/exists` unless `overwrite=1`); `--json` prints it as JSON. Each `core.import` and each state operation is a plan that you read, approve and apply (section 2). `oom-ops matrix --name sale.confirm` names the test and the date each state operation was proved on, for 16, 18 and 19.

To read records back there is `core.read`: `model`, a JSON `domain` (default `[]`), `fields` (default `id,display_name` and the model's `state` when it has one), `ids`, `limit`, `order` and `archived` for inactive ones; a many2one comes back as its id and `<field>_name`, and `--schema` adds the `fields` block. `oom-ops describe core.read` has the rest. An import's `--check` is not a read: it plans, and answers `unresolved` for what it cannot match. Use `core.read` to see an order, an invoice or a line. One record by id, with plain parameters, is `core.get` (`model`, `id`, `fields`), `core.set` (`model`, `id`, one `set.<field>=value` per field) and `core.make` (`model` and the `set.<field>` pairs), each value typed from `fields_get`; a state field is held `state-field`, and `oom-ops describe core.set` has the rest. An internal note on records of a model with a chatter is `core.note` (`model`, `id` or `ids`, `body`): a plan of one `message_post` per record with the subtype Note, so no follower is notified and no mail is sent; `core.set` and `core.import` take `note` (a text) and plan it after each record they write, in the same plan, and the apply posts it only when that write was done (a skipped, held or failed write gets no note); a model without a chatter is refused `no-chatter` unless `note_optional=1`.

```bash
oom-ops run core.skeleton --conf $C --set model=sale.order.line --set out=lines.mapping.yaml
oom-ops run core.read --conf $C --set model=sale.order --set domain='[["client_order_ref","ilike","g10-1016"]]' --set fields=name,state,partner_id,amount_total
oom-ops run core.read --conf $C --set model=sale.order.line --set domain='[["order_id.client_order_ref","=","g10-1016-so"]]' --set fields=product_id,product_uom_qty,price_unit --schema
```

A partner and a product, keyed by a char field you control, then the sale order, the purchase order and the draft invoice, each keyed by a char field of its own (a many2one such as `partner_id` is named by the field `lookup` says, here the partner's `ref`):

```bash
oom-ops run core.import --conf $C --set model=res.partner --set key=ref --set rows=partner.csv
oom-ops run core.import --conf $C --set model=product.product --set key=default_code --set rows=product.csv
oom-ops run core.import --conf $C --set model=sale.order --set key=client_order_ref --set rows=order.csv --set 'lookup={"partner_id":"ref"}'
oom-ops run core.import --conf $C --set model=purchase.order --set key=partner_ref --set rows=purchase.csv --set 'lookup={"partner_id":"ref"}'
oom-ops run core.import --conf $C --set model=account.move --set key=ref --set rows=invoice.csv --set 'lookup={"partner_id":"ref"}'
```

An invoice file carries `move_type` (`out_invoice`) beside `ref` and `partner_id`. The lines are records of their own models (`sale.order.line`, `purchase.order.line`, `account.move.line`), and a header that carries an `order_line` column is refused `usage` with that very fix: `core.import` loads each model with its own import. A line is identified by its order and its product together, so the second import takes both as the key, the purchase line finding its order through `partner_ref` and the invoice line its move through `ref`:

```bash
oom-ops run core.import --conf $C --set model=sale.order.line --set key=order_id,product_id --set rows=lines.csv --set 'lookup={"order_id":"client_order_ref","product_id":"default_code"}'
oom-ops run core.import --conf $C --set model=purchase.order.line --set key=order_id,product_id --set rows=purchase-lines.csv --set 'lookup={"order_id":"partner_ref","product_id":"default_code"}'
oom-ops run core.import --conf $C --set model=account.move.line --set key=move_id,product_id --set rows=invoice-lines.csv --set 'lookup={"move_id":"ref","product_id":"default_code"}'
oom-ops run core.import --conf $C --set model=account.move.line --set key=move_id,name --set rows=invoice-lines.csv --set 'lookup={"move_id":"ref","product_id":"default_code"}'
```

A re-run recognises each line and skips it, and the plan's `existing records considered` counts the lines Odoo added to your documents too (an invoice of two lines also holds a receivable line and a tax line, so it counts four). A many2one key alone (`key=order_id`) suits one line per order: a second line of the same order would match the first. Lines that repeat a product on one document are keyed by `move_id,name` (or `order_id,name`): under `key=move_id,product_id` the second line of a product is held `duplicate-in-source`, and under `key=move_id,name` (the last command above) each line is told apart by its name. Check the plan's `skip`, `hold` and `existing records considered` before you approve; a line whose order or product is not found is a hold that names it.

Then the states. Three packs, seven operations (`oom-ops list` names them, `oom-ops describe <op>` the parameters): `sale.confirm` and `sale.cancel`, `purchase.confirm` and `purchase.cancel`, `account.post`, `account.cancel` and `account.draft`. Each names its record as `order=` or `move=` (an id, or `name=<number>` for an exact match) and is one change in the bucket `transition`; the plan prints it as a line, `sale.order 135 (S00134): draft -> sale`, the record, its number and the state before and after (`oom-ops show` prints it too). A draft invoice has no number until it is posted: `account.post` of one prints `account.move 74: draft -> posted`, and the number is in the apply read-back. Apply reads the state back and verifies it. They hold on `already` (the record is in the target state), `state` (Odoo does not allow that transition from the record's state: the hold names the states and the operation that gets there; `account.cancel` of a posted move holds `posted` and names `account.draft`), `ambiguous` (`name=` matches more than one record) and `unknown-sale.order`, `unknown-purchase.order`, `unknown-account.move` (no such record). The plan's notes and `oom-ops show` carry the effects: confirming a sale order creates its deliveries where `stock` is installed, confirming a purchase order creates its receipts, posting consumes a sequence number, and `account.post` reads back the number Odoo gave. Those effects are not all undone by the undo: a consumed number stays consumed and a cancelled delivery stays cancelled. The plan prints each standing effect under its `side effects:` line (`  standing: the sequence is consumed for good`), and `oom-ops show` prints them too. Series other than 16, 18 and 19 are refused by name. The three you need, each approved and applied as in section 2: Never write `state` through `core.import`: that row is held `state-field` and names the operation.

```bash
oom-ops run sale.confirm --conf $C --set order=name=S00042
oom-ops run purchase.confirm --conf $C --set order=name=P00007
oom-ops run account.post --conf $C --set move=name=INV/2026/00005
```

Print them. `core.reports` names the reports of a model. Each row has `report_name` (what `core.report` takes), `binding` (the report is bound to the model's Print menu), `attachment` (the attachment name expression as Odoo holds it, or null, as in `"attachment": "'original_vendor_bill.pdf'"`) and `attachment_use`. A model with more than one kind of document has more than one report, so choose by the document you print, with the names below. `core.report` writes the file; `source=render` (the default) needs the web session of the password credential, `source=attachment` reads a stored copy with any credential, `auto` takes the stored copy when there is one and renders otherwise:

```bash
oom-ops run core.reports --conf $C --set model=account.move
oom-ops run core.report --conf $C --set report=account.report_invoice_with_payments --set model=account.move --set record=name=INV/2026/00005 --set dir=out/
oom-ops run core.report --conf $C --set report=sale.report_saleorder --set model=sale.order --set record=name=S00042 --set dir=out/
oom-ops run core.report --conf $C --set report=purchase.report_purchaseorder --set model=purchase.order --set record=name=P00007 --set dir=out/
```

The names the walks print differ by series (read with `core.reports` on 16, 18 and 19):

```text
document        16                                     18                             19
invoice         account.report_invoice_with_payments   account.report_invoice         account.report_invoice_with_payments
sale order      sale.report_saleorder                  sale.report_saleorder          sale.report_saleorder
purchase order  purchase.report_purchaseorder          purchase.report_purchaseorder  purchase.report_purchaseorder
```

- The three commands above name the 16 invoice report. On 18 `account.report_invoice_with_payments` exists but is not bound ; the bound invoice reports there are `account.report_invoice` and `account.report_original_vendor_bill`. 16 and 19 bind all three invoice reports. `account.report_invoice` ("without payment") prints a customer invoice on all three series, and it is the one to name when the same command must run on 16, 18 and 19. The sale order also binds `sale.report_saleorder_pro_forma`, and a draft purchase order prints as `purchase.report_purchasequotation`, both on all three series.
- Each row of `core.report` has `id`, `display_name` (the invoice's number), `size`, `sha1`, `pages` and the file under `dir`. Whether a report stores a copy is seen by printing once and reading `stored` on the row, or by `source=attachment`; the `attachment` expression that `core.reports` shows is what Odoo holds, and the print shows what it did. When a print leaves a copy, the row carries `stored` (the id of the copy), `stored_name` (its file name, `INV_2026_00005.pdf`) and `stored_at` (its creation date, to compare with the record's `write_date`); an attachment row adds `checksum_ok`. Odoo keeps the first copy and makes no second one. `source=attachment` is `refused/no-stored-copy`, and the message says which case it found: the report has no `attachment` expression, or the record holds no attachment of that report. The fix is `source=render`.
- On 16 the two invoice reports carry an `attachment` expression and the first print leaves a copy; on 18 and 19 the invoice reports carry none, the sale and purchase reports carry none on any series, so comparing a stored copy with the print applies to the invoice on 16 only.
- The attachment row also carries a `note`: the report names its stored file with an expression OOM does not evaluate (it is Python in the report's definition), so OOM takes the newest PDF on the record. The stored copy of a draft is the draft's: Odoo does not refresh it after posting, so print an invoice after `account.post`, never before; for a draft record the row carries a note saying so. Printed after posting, the stored copy is your print, so comparing the two proves the stored copy is the posted document and can show nothing else.
- A re-render is not byte-stable: wkhtmltopdf writes the creation time into the PDF, so a second render of the same record has a new `sha1` at the same size. A `sha1` holds for a stored copy read back, not across renders, and `overwrite=1` replaces the earlier file, so keep the earlier sha1 if you need it.
- Confirming an order or a purchase makes its products undeletable: the stock moves it leaves (cancelled ones stay) point at the product, so a trial's product ends archived, not deleted (section 6). The shipped copy of the use case, `/usr/share/doc/libodoo-oom-perl/use-cases/documents.md`, has the whole story.

The original vendor bill report, `account.report_original_vendor_bill`, prints the PDF attached to the bill as its main attachment, and Odoo returns its own rewrite of that file. A bill with no main attachment, and a record that is not a vendor bill, get Odoo's answer, which `core.report` prints as a `fault` with Odoo's words: `oom-ops: fault: core.report: report account.report_original_vendor_bill for account.move 112: HTTP 400 Bad Request: No original purchase document could be found for any of the selected purchase documents.`

`core.attach` attaches a file and does not make it the main attachment. Set the main attachment with `core.import` on `account.move`, keyed by `ref`, with a column `message_main_attachment_id` that holds the attachment's name and a `lookup` of `name` for it (a bare id is held `unresolved`). The attachment goes with the bill when the bill is deleted:

```bash
oom-ops run core.attach --conf $C --set rows=attach.jsonl
oom-ops run core.import --conf $C --set model=account.move --set key=ref --set rows=main.csv --set 'lookup={"message_main_attachment_id":"name"}'
oom-ops run core.report --conf $C --set report=account.report_original_vendor_bill --set model=account.move --set record=ref=g10-1016-bill --set dir=out/
```

Here `attach.jsonl` holds `{"model":"account.move","record":"ref=g10-1016-bill","file":"source.pdf","mimetype":"application/pdf"}` and `main.csv` holds the header `ref,message_main_attachment_id` and the row `g10-1016-bill,source.pdf`. On 18 the print of the bill then returns its PDF and leaves no copy on the record, so `source=attachment` answers `refused/no-stored-copy`.

Four facts hold for every model (run on hr18; `leave.jsonl` holds two leaves of `g11-1016 Employee` of type `Sick Time Off`, on 2027-03-09 and 2027-03-16, and `skill.jsonl` one skill row: employee `g11-1016 Employee`, skill `Accounting`, level `Expert`, type `Technical`). An empty value reads as `null`: Odoo answers `false` for an empty char, text, html, date, datetime, selection, binary or many2one, OOM decides by the field's type from `fields_get` and never by the value, so a `"0"` in a char is a value (quoted) and an empty field is `null`; a many2one is its id and `<field>_name`, both `null` when empty; a boolean reads `1` or `0` and is never `null`. A date or datetime field can be a key, alone or with others, compared as Odoo stores it (a date `YYYY-MM-DD`, a datetime in UTC `YYYY-MM-DD HH:MM:SS`, a `T` read as a space, no time zone applied): a leave is keyed `employee_id,request_date_from`, an attendance `employee_id,check_in`. A name that matches more than one record is held `ambiguous`, naming the field, the value and the ids; OOM never takes the first (two levels are called `Expert`). A boolean field takes `true`, `false`, `1`, `0`, `yes` and `no`, and a value of the wrong type is held `invalid` naming the field's type.

```bash
oom-ops run core.read --conf $C --set model=hr.employee --set domain='[["name","=","g11-1016 Employee"]]' --set fields=name,job_title,job_id,mobile_phone,birthday
oom-ops run core.import --conf $C --set model=hr.leave --set key=employee_id,request_date_from --set rows=leave.jsonl --set 'lookup={"employee_id":"name","holiday_status_id":"name"}'
oom-ops run core.import --conf $C --set model=hr.employee.skill --set key=employee_id,skill_id --set rows=skill.jsonl --set 'lookup={"employee_id":"name","skill_id":"name","skill_level_id":"name","skill_type_id":"name"}' --check
```

```text
{ "rows" : [ { "birthday" : null, "id" : 46, "job_id" : 1, "job_id_name" : "Operations Analyst", "job_title" : "Tester",
               "mobile_phone" : null, "name" : "g11-1016 Employee" } ], "count" : 1, "model" : "hr.employee" }
  ...
  skip        2    unchanged: 2
nothing to apply
  ...
  hold        1    ambiguous: 1
held:
  ambiguous [src:row1]: skill_level_id 'Expert' matches hr.skill.level 11, 15 by name; give the id of the one meant (lookup {"skill_level_id":"id"})
```

## 4.1 Odoo's actions

Odoo changes a state by the method behind a button, not by a write. `core.action` calls one such method on records and `core.wizard` does what a button's wizard does: two general operations, none for each action. A model's behaviour file (`behaviours/<model>/<series>.yaml`; 21 for the HR models of Odoo 18) lists the methods and wizards they may call, the module of each and how the state changes. What it does not list is refused, and a method that starts with `_` is never called. Which method to call and when is the caller's: whether a leave waits for a manager's word is its rule. `oom-ops describe core.action --set model=hr.leave --conf $C` prints each method with `from` and `to` (for the reader: OOM refuses on neither), `undo`, the wizard a window answer means, a `note` (who may call it, what it mails or consumes) and `here` (`applies`, or `not applicable here (module X)`); `describe core.wizard --set for=hr.leave` lists the wizards; `oom-ops list --conf $C` ends with every method.

```bash
oom-ops run core.action --conf $C --set model=hr.leave --set record=113 --set method=action_approve
```

```text
changes:
  hr.leave 113 (g11-1016 Employee on Sick Time Off: 1 days (03/09/2027)): action_approve; state confirm; creates: account.analytic.line, resource.calendar.leaves, calendar.event
custom:
  hr.leave:113 (action): returned {"method":"action_approve","says":"hr.leave 113 (...): action_approve; state confirm -> validate; Odoo answered with true","state_after":{"state":"validate"},"state_before":{"state":"confirm"}}
```

The plan names the record (`record` is an id or a `field=value` that matches one; `records` a list of ids), the method and the state as read now, and does not say what Odoo will do. The apply calls the method, reads the record back and reports the state before and after and what Odoo answered: `nothing`, `true`, `false`, an action, or a window. A window means Odoo wants a wizard or shows a record, and OOM does not follow it: `action_cancel` answers `Odoo answered with a window: hr.holidays.cancel.leave (form); it is a wizard: use core.wizard ...` and the state stays. OOM does not predict: the plan of a second approve of leave 113 is the same as the first, Odoo refuses at apply in its words (`failed: hr.leave 113: Odoo Server Error: Time off request must be confirmed ("To Approve") in order to approve it.`), the run reads `failed`, and what next (`resume`, `runs close`) is yours. A wizard is a transient model: `core.wizard` makes the record from `values` (raw field values: a many2one is an id) and the context the button gives (`active_model`, `active_id`, `active_ids` from `for` and `records`, the keys the file names, then `context`), calls the method and reads the targets before and after. Odoo cancels only the acting user's own leave (`can_cancel`); leave 115 is Margaret Ellison's, the acting user's:

```bash
oom-ops run core.wizard --conf $C --set model=hr.holidays.cancel.leave --set for=hr.leave --set records=115 --set 'values={"reason":"g11-1016 booked in error"}' --set method=action_cancel_leave
```

```text
  hr.holidays.cancel.leave action_cancel_leave for hr.leave 115 (Margaret Ellison on ...); values {"reason":"g11-1016 booked in error"}; context {"active_id":115,"active_ids":[115],"active_model":"hr.leave","default_leave_id":115}; 115: state validate
  hr.holidays.cancel.leave:115 (wizard): returned {"method":"action_cancel_leave","says":"hr.holidays.cancel.leave 8: action_cancel_leave; hr.leave 115 (...): state validate -> cancel; Odoo answered with an action: ir.actions.client (display_notification)","state_after":{"115":{"state":"cancel"}},"state_before":{"115":{"state":"validate"}},"wizard_id":8}
```

Some methods make records as a side effect, and a revert cannot take those back, so the records an action made are named. A behaviour entry lists the models it is known to make records in (`creates:`, with a `link` field where the record acted on points at what was made); the plan line ends `creates: hr.expense.sheet`, or `creates: not listed` for an entry that names none, so "nothing listed" differs from "nothing made". At apply OOM reads the highest id of each listed model before the call and, after it, names the records above it that this login made (`create_uid` is the session's uid), one line each, `made: hr.expense.sheet 20 (EX0020, draft)`, and in `--json` as `created: [ { model, id, name, state } ]` on the change. The words are exact: made by this login in that model while the action ran. A record another login made, as Odoo makes a leave's calendar event as the employee, is not in it; the `link` read back says `meeting_id names calendar.event 12 (...): linked, not made in this call`. The revert plan of such a change names them on its line, whether it plans the `undo` or holds `irreversible` (`Odoo made hr.expense.sheet 20 (EX0020, draft) when it ran; the revert does not remove it`), ends its notes with the ids per model, and plans no change to them; `oom-ops show` lists them. Whether to keep them, cancel them through their own action (`core.action`) or archive them (`core.archive`) is yours; Odoo refuses to delete some, such as a posted entry. A method Odoo defines on the model rather than on records (`@api.model`) is listed `on: model` with its `params`, and `core.action` calls it with no record and the arguments as a JSON list (`--set 'args=["C-1007"]'`): the badge check-in `register_attendance` is one, and the `made:` lines are its read-back. `record` and `records` are refused for it, a wrong argument count or type is refused `usage` naming the parameter, and `oom-ops describe core.action --set model=hr.employee` prints the `params`. A wizard a menu opens, with no record (the payroll send wizard), is listed `on: model` too, and `core.wizard` is then given no `records`. The refusals come before any record is read, with a `fix:` line: `refused/unlisted-action` (a private method, or one the file does not list: the fix names the file to add it to and the `describe` that lists what is there), `refused/unlisted-wizard`, and `refused/not-applicable` (the module is not installed). A record that is not there is the hold `unknown-record` (`unknown-record [hr.leave:999999]: core.action: no hr.leave has id 999999`). An import never writes a state field: `core.import` of `state` on `hr.leave` is held `state-field`, naming `core.action`. `/usr/share/doc/libodoo-oom-perl/use-cases/hr.md` takes the HR areas one by one.

# 5. Errors

An error prints on stderr as `oom-ops: kind/code: message`, then `fix: what to do` on the next line. With `--json` it is `{ "error": { "kind", "code", "message", "fix" } }` on stdout, and `code` is never null: a refusal carries its own (`stale`), and an error with none repeats its kind (`usage`). The exit code is 1 for a refusal or a failure, 2 for a usage mistake, 3 for an apply that stopped before the end. A hold exits 0, like `already` and `nothing to apply`. A state operation given an id or `name=` that matches nothing is a hold (`unknown-sale.order`), exit 0; a reference that is neither an id nor `name=<text>` is a usage error, exit 2. A script reads `hold` and `nothing_to_apply` in the `--json` output of the plan, not only the exit code. A config error (`oom-ops: config: ...`) exits 2 in both tools; a transport error (`oom-ops: transport: ...`) exits 1; both carry a fix line pointing at `doctor`.

```bash
oom-ops apply --conf $C --plan $P
```
```text
kind/code           meaning                                         what to do
refused/stale       the record changed after the plan; the message names the fields (old -> new)  plan again, read the new plan, approve that one (a re-plan, never a retry of the same plan)
refused/unknown-outcome  `resume` found a change whose request was sent and no answer came, and the change names no read that tells whether Odoo made it  look in Odoo, then `resume --assume-done KEY` or `--assume-not-done KEY`; the choice is journalled with your login
refused/unapproved  no approval is recorded                         read the plan, oom-ops approve, then apply
refused/approval-stale  not the plan that was approved              approve the plan you mean to apply
refused/expired     past its time (24 hours, or plan_ttl)          plan again
refused/withdrawn   ended with withdraw                              plan again if the change is still wanted
refused/closed      ended with runs close                           plan again if the change is still wanted
refused/template-groups-propagate  a revert would put groups back on the default user template, and Odoo gives them to every internal user  add the groups wanted to the users who need them (core.user groups row); leave the template
refused/field-denied  the config's field policy denies a field the call reads, filters or sorts on, groups or sums, or writes (the message names model, field, method and the policy file; never a value)  ask for another field, or for a config whose policy allows it; do not edit the policy or build another config
refused/report-denied  the config's field policy names this report  use a config whose policy does not; do not work round it
refused/policy-mismatch  the client's config names a field policy the oomd it would call does not hold (nothing was sent)  start oomd with the same config, or reload it after the config changed
refused/audit-unavailable  the config's audit cannot be written     tell the config's owner; do not work round it
refused/fingerprint the plan file was edited after planning         plan again; never edit a plan
refused/read-only   the config lacks allow_writes = 1               ask for a config that permits writes
refused/no-service-credential  an operation that acts for a person has no service credential to write with  name act_as_conf in the config (act_as in the oomd config); the config's owner decides
refused/not-permitted  an operation that runs as the service credential for no person (service_only) and that this instance does not allow (pay.settle is allowed unless pay_settle = off; any other must be named in service_only_allow)  ask the config's owner; never work around it with another credential
refused/no-person   the request's credential is no person Odoo knows (a session Odoo refuses, no user, the service login itself)  run it as the person; a person is never a parameter
refused/token-invalid  a password-reset token that is expired, used or not one (shop.password; the message says only that the link is not valid or has expired)  ask for a new link
refused/password-refused  Odoo's own reset form refused the password (shop.password; Odoo's words, never the password)  choose another password
refused/not-yours   a record or a plan that belongs to another person (the message names the model and ids, never the other person)  name only the signed-in person's own records; plan again as that person
hold/no-key, hold/not-applicable, hold/admin-password-needed  core.user key-only (and api-key with key_only): the login holds no unexpired key; the instance has no auth_totp (named); the connection's secret is a key, not an administrator's password (off, and a key-only rotation, need one)  mint a key first; install auth_totp or leave it; use a config whose credential is password
refused/series      the profile is for another series              none: not probed there (mailing is 16 and 18 only)
usage               the call or the data is wrong: an unknown operation or parameter (the message names the known set), no such record, a one2many field in a row, a text key, an output file that exists, a count that differs, an empty --reason, a set.<field> naming no field or holding a value of another type, a required field core.make left out  oom-ops list; oom-ops describe <op>; the fix line names the one change (overwrite=1, another key, the model's own import)
config              the config file, the credential files or the transport setup is wrong: an unknown key, an unreadable file, a key file of the wrong mode  correct the config file; oom-ops doctor
refused/missing     core.get: no record of the model has that id         core.read finds records by a domain
refused/access      core.get, core.set: the record exists and Odoo refuses to show it to this login (the message has Odoo's text)  ask for a login that may read it; it is not missing
transport           the server did not answer                       oom-ops doctor; try again when it answers
transport/daemon-down  a call to oomd with the socket absent or nothing answering on it, and the client set not to fall back (the message names the daemon and its socket)  start the daemon (oomd status lists them), or give the client a config to fall back to in-process
fault               Odoo refused the call, in Odoo's words: a write or a delete it would not do, an HTTP error from the report route that carries Odoo's message  read the message; do not retry blindly
fault (access)      the user may not read or write a model; the fix names the model, its groups and the read  ask the administrator for the group it names, or name one record (--set mailing=<id>) so the call does not reach it
error               a failure that is none of the others            read the message; report it
refused/state       the run's state does not allow it (withdraw of a withdrawn one; runs close of a planned, approved or applied one)  oom-ops show <run>; the fix line says what to do
refused/applied     this plan was applied already from its folder   plan again for a new run
refused/instance    the plan or journal is of another instance, or a request names an instance other than the oomd daemon's  use the config of the instance it was made for, or the daemon that serves that instance
refused/path        oomd: a plan or journal outside the daemon's runs_dir  name a run of its runs_dir
refused/plan        resume: the journal is not of this plan.json    resume from the journal beside its own plan.json
refused/exists      a journal for this run is already there, or an oomd of this name is running (the message names its pid)  plan again; stop that daemon or name another
refused/not-a-plan  the file is a result, not a plan                give the plan.json
refused/changed-since-plan  an attached file changed after planning  plan again
refused/blob        a large value the plan holds by reference (blobs/ in its run folder) is missing or changed  plan again
refused/idem-mismatch  the idem key belongs to a run made by another request (other operation, parameters or run)  give this request a key of its own
refused/idem-phase     the idem key of a run-apply was bound by a run, approve or apply (the three-request way)  give run-apply a key of its own
refused/scope       an operation reached outside its declared scope a defect: report it, do not work around it
refused/backorder-choice  stock: a validation opened the backorder wizard and no backorder was chosen; apply holds the change and names the moves short  validate again with backorder=create or backorder=cancel
refused/expiry-choice  stock.validate: a validation opened the expiry wizard and allow_expired was not given; apply holds the change and the staged quantities are put back  validate again with allow_expired=1 if the expired lot may go
refused/done        stock.cancel (and the revert of a reserved transfer): the picking is done and Odoo cannot cancel it  a done transfer is undone by a return, a separate operation
refused/not-found   stock.cancel, stock.validate: the picking is gone since the plan  plan again with the ids that exist
refused/not-reserved  stock.validate: the picking is not assigned any more  plan again; reserve it first (stock.transfer stop=reserved)
hold/no-match, hold/short-stock, hold/reserved-quant, hold/needs-17  stock.transfer stop=reserved: a row that names a package or lot finds no stock, too little unreserved, or a reserved quant in the source location, or the series is 16, which reserves only through Odoo's action_assign and cannot reserve a named quant; the reason names the row and nothing else is reserved in its place  give the package, lot and quantity the source holds free; on 16 validate the transfer directly (stop=validated)
refused/profile     the profile does not match this server          oom-ops doctor; the series is not probed
refused/max         comms.send: more messages than max              raise max deliberately, naming the number
refused/over-max    mailing.send: more addresses than --max         raise --max N deliberately, naming the number
refused/not-draft   the mailing is not a draft (send, create)       oom-mailshot status; a sent mailing stays sent
refused/not-queued  mailing.cancel: the mailing is not in_queue     oom-mailshot status
refused/not-testable  test: only a draft or queued mailing is tested  oom-mailshot status
refused/not-a-list-mailing  the mailing is not to mailing lists     none: the pack handles list mailings only
refused/queued      chunk or drip: the mailing is in_queue or sending, so Odoo's queue job would race the chunk  mailing.cancel, then chunk again
refused/nothing-remaining  chunk: every recipient of the mailing has a trace  none: it is sent; status shows remaining 0
refused/ab-testing  chunk: the mailing is an A/B test, so who remains is Odoo's random pick  send it whole with mailing.send
refused/unreadable-domain  chunk: the mailing's domain is one OOM cannot read, so who remains is not worked out  mailing.send without chunk, or the lists' default domain
refused/drip-busy   drip: another drip of the mailing holds its lock  wait; a timer's call may try again at its next time
refused/not-a-partition  mailing.partition check=1: a contact is in no part or in two  the message names them; correct the parts' countries or the contacts'
refused/unlisted-action  core.action: the method is private or not in the model's behaviour file  the fix names the file to add it to; oom-ops describe core.action --set model=M lists the methods
refused/unlisted-wizard  core.wizard: the wizard model and method are not in the target model's behaviour file  the fix names the file; oom-ops describe core.wizard --set for=M lists the wizards
refused/not-applicable  an operation, a model, a core.action method or a core.wizard entry whose module is not installed on this server (the message names the module)  install the module on this server, or leave the call to a server that has it
refused/protected-user  core.user delete: the login is the config's own or the admin user  archive it with a deactivate row
refused/no-recipients  nobody on the lists can be mailed           oom-mailshot audience --list L
refused/redirect    the server answered a redirect, which OOM follows none of, or the response is over the size cap (refused/oversize)  correct the url in the config; for the size, narrow the read
refused/http-<status>  a lazysite manager answered that HTTP status  read the message (401: the token expired)
refused/needs-approval  the tool may not approve (cleanup)          --yes, or approval = self; --check lists first
refused/untested    send: no applied test since the mailing was last written  oom-mailshot test, then send; --force-untested only when told
refused/sent-before prepare: a mailing of this subject and lists was sent  --new-draft, or oom-mailshot status
refused/unknown-mailing  no mailing has that id                     oom-ops run mailing.status lists the mailings
refused/unknown-run  no run folder has that id (show, approve, withdraw, runs close, record)  oom-ops runs --conf <conf> lists the runs
hold/ambiguous      a state operation (name=), or core.import (the key, or a value naming a related record), matches more than one record; the reason names the ids  name it by id (core.import: lookup {"field":"id"})
hold/posted         account.cancel: the move is posted            oom-ops run account.draft first
refused/unknown-list  no list has that id or name                   oom-ops run mailing.lists lists them
refused/unknown-contact  no contact has that id or email            oom-ops run mailing.contacts lists them
refused/unknown-tag  no CRM or helpdesk tag has that name                       name one that exists; crm.tag makes one
refused/unknown-product  stock.net: no product has that default_code  name a product that exists
refused/unknown-lot  stock.net: no lot has that name  name a lot that exists
refused/unknown-record  core.configure, core.report or helpdesk.*: a named record, group, id, ticket, team, stage, user or partner does not exist  name one that exists on the instance
refused/company-ambiguous  core.configure: several companies and the company block names none, or settings would write a company the file did not name  add company: <name or id> (settings act on the signed-in user's company only)
refused/needs-session  core.report render, and core.credential's two-factor actions, need a web session, and the connection has none  credential = password with login and password_file, or source=attachment for a report
refused/unknown-report  core.report: no report has that report_name or xml id  oom-ops run core.reports lists them
refused/no-stored-copy  core.report: source=attachment, and the report has no attachment expression or the record holds no attachment (the message says which)  source=render, or source=auto
refused/too-large  core.report inline=1: the document is larger than max_inline_bytes (default 10 MiB)  write it to a file with dir=..., or raise max_inline_bytes in the config
refused/input-too-large  a rows, mapping or plan file, or a JSON/CSV value, is over max_input_bytes (default 64 MiB); the message names the size and the bound  give a smaller file or split it; the config's owner raises max_input_bytes
transport/session-lost  core.report: the web session was lost, and opening it again did not help  the server needs a sticky session cookie or a shared session directory
fault/second-factor-required  a session sign-in: the password was right and the user has two-factor on  ask the person for their Odoo authenticator code, then Odoo::Transport::Session complete_totp (OPS.md, two-factor sign-in)
hold/already        sale.confirm and the other state operations, core.archive, core.unarchive: the record is in the target state already  none: nothing to do
hold/unknown-record core.archive, core.unarchive, core.action, core.wizard or core.delete: no record has that id or field value  core.read finds it (archived=1 for an inactive one)
hold/no-active-field  core.archive or core.unarchive: the model has no active field  none: the model cannot be archived
refused/no-chatter  core.note, or note= on core.set or core.import: the model has no chatter (it does not inherit mail.thread), so no note can be posted on its records  name a model with a chatter; for a write, leave note out or pass note_optional=1 to write without it (the plan says so)
refused/not-deletable  core.delete: the model has no delete rule in its behaviour file on this series (the message names the models that have one)  a model is deletable only when its file says so; core.archive keeps the record
refused/too-many   core.delete: more than 20 records named and no marker; its holds are not-deletable-state, no-marker, cascade-state, cascade-deep  deleting has no revert: name a marker (--set marker=TEXT) or split the call
refused/exists      core.report, core.fetch, core.skeleton: the file exists and overwrite is not set  pass --set overwrite=1
hold/state          a state operation: Odoo does not allow that transition from the record's state (the reason names the states and the operation that gets there)  run the operation the reason names, then plan again
hold/tag-not-allowed  prepare, mailing.subscribe: the contacts file names a tag that does not exist and Odoo's access check says this user may not create partner tags  make the tag first with a config that may (7.3), or leave the tags column empty
hold/state-field    core.import: a row sets a state field on a model whose state changes through an operation or core.action  the reason names it; do not write state
hold/unknown-sale.order   sale.confirm or sale.cancel: no such sale order  name one that exists
hold/unknown-purchase.order  purchase.confirm or purchase.cancel: no such purchase order  name one that exists
hold/unknown-account.move   account.post, account.cancel or account.draft: no such move  name one that exists
refused/conf-differs  take-reset: the config already holds another url, db, login, credential or password_file than the link and form give  correct that line, or give the config of the instance the link is for; nothing was used up
hold/invalid-token  take-reset or core.user reset-take: Odoo says the signup token is invalid (used, expired or unknown; its page does not say which)  ask for a new link (core.user action=reset)
hold/not-a-reset-form, hold/db-mismatch  reset-take: the URL is not the reset page (a signup link, a login URL), or the link names another database or instance (url-mismatch)  give the /web/reset_password link of this instance, or use the config of the instance the link is for
hold/login-mismatch  reset-take: --login is not the user the form names, or (hold/needs-login, on 19) the form names no user  give the login the form names; on 19 give --login
refused/archived    the mailing is archived                         oom-mailshot status ... --archived
refused/not-recipient  the address has no trace of the mailing     oom-mailshot status ... --traces
refused/no-mail     the address's trace is cancel, or the catcher holds no mail for it  oom-mailshot status ... --traces
refused/no-tracking-image  the caught mail has no tracking image (a test mail)  open-check is for a recipient of a send
refused/no-tracked-link  the mailing has no tracked link           links are tracked when the mailing is sent
transport/click-failed  the click GET failed (the status is named)  oom-ops doctor: the url and the CA in ssl_ca_file
```

Never retry the same call after `stale`, `expired`, `withdrawn`, `closed`, `fingerprint`, `series` or `sent-before`: the answer does not change. `read-only` and `usage` need a change first; `unapproved` and `needs-approval` need the approval; `transport` may be retried once `doctor` is clean. A failed change inside an apply is journalled and the run stops. A write whose request was sent and whose answer never came (a read timeout, a connection closed after sending) is not failed but `unknown`: Odoo may have made it, and the apply says `unknown: <model> <id or key>: <the transport's words> (the request was sent and no answer came; Odoo may have made this change)`; `--json` carries `unknown_changes` beside `failed_changes` and `counts.unknown` (absent when none). Never send it again by hand: `resume` reads Odoo first (a create by its `unique_by`, a write by the fields it wrote, an unlink by absence, a call by its `verify`), journals a change it finds made as `done`, carries one it finds not made, and refuses `unknown-outcome` for one with no read-back. `apply` and `resume` print one line per failed change under the summary, `failed: <model> <id or key>: <Odoo's message>`, then a `fix:` line naming `oom-ops resume --journal <journal> --conf $C` once the cause is removed (`--json` carries `failed_changes`). Remove the cause and `resume`, or end the run with `runs close`. A `hold/...` row in the table is a hold in a plan (the reason is printed under `held:`), not an error on stderr. Do not start a whole load again hoping for a different answer: creates keep a `unique_by`, so a repeated create is found and skipped, but read the new plan. The table has a row for every code the tools print: `t/47` collects each `code => '...'` of `lib/Odoo/Ops/`, `lib/Odoo/Tools/` and `bin/` and fails when a row is missing. The errors below are shown as the tools printed them; the rows of the table that are not shown are from the code, not from a live run.

```console
oom-ops run mailing.nope --conf $C
oom-ops run mailing.lists --conf $C --set colour=red
oom-ops run mailing.status --conf $C --set mailing=999999
```

```text
oom-ops: usage: no operation 'mailing.nope' (known: account.cancel, account.draft, account.post, ...)
fix: oom-ops list names the operations
oom-ops: usage: mailing.lists: unknown parameter 'colour' (known: archived, name)
fix: oom-ops describe mailing.lists lists the parameters
oom-ops: refused/unknown-mailing: mailing.status: no mailing 999999
fix: oom-ops run mailing.status --conf $C lists the mailings
oom-ops: refused/unapproved: run 20261016204119-mailing.subscribe is not approved (oom-ops approve --plan ..., or Odoo::Ops::Runs->approve_plan)
fix: oom-ops approve --conf $C --plan .../plan.json
oom-ops: refused/expired: run 20261016204122-mailing.subscribe expired at 2026-10-16T20:41:24Z; plan it again
fix: plan again with oom-ops run mailing.subscribe ...
oom-ops: refused/read-only: this config does not allow writes (allow_writes = 1 is required)
fix: add allow_writes = 1 to the config you apply with, if this instance may be written
oom-ops: refused/fingerprint: plan fingerprint does not match its content; it was edited after planning - re-plan
fix: plan again with oom-ops run (a plan is never edited by hand)
oom-ops: transport: session.authenticate: Could not connect to '127.0.0.1:1': Connection refused
fix: check the url, the CA file and that the instance answers: oom-ops doctor --conf $C
```

# 6. Undo

`oom-ops revert --conf $C --journal J` plans the undo (J is the run's `journal.jsonl`; `oom-ops show <run-id>` prints its path) of an applied run from its journal; it prints the same summary as `run`, and you approve and apply it the same way. An administrator's config may revert another user's run on the same instance (a member of `base.group_system`; the plan notes `this run was applied by <login>; you revert it as an administrator (<your login>)`); any other config is refused `refused/instance`, and a different url or db always is. What it can undo: a create (unlinked), a write (the before-image written back) and a `core.action` or `core.wizard` change that its behaviour file gives an `undo`: the revert plans that action on the record (bucket `undo-action`; the revert of the approve of leave 114 planned `action_refuse` and the leave read `refuse`), and the plan holds the state the run left, so a record that moved on is refused at apply as `refused/stale` (`hr.leave 113: state: validate -> confirm`) and nothing is written. What it holds as `irreversible`: a send, a test, the removal of a subscription (`mailing.subscribe mode=remove`), a `core.attach` attachment, a `core.action` change whose entry names no `undo` (`irreversible: hr.leave 113: action_reset_confirm has no undo named in the behaviour file of hr.leave, so OOM does not guess one`), and anything else with no inverse (a deleted draft is recreated, with a new id). A record Odoo made as a result of an action (the expense report `action_submit_expenses` opens, the calendar event of an approved leave) is in no journal, so a revert does not reach it. `oom-ops revert --conf $C --journal $J --check` of a send prints `hold 1    irreversible: 1` and `irreversible: a mailing that was sent cannot be taken back (an unsent one is returned to draft by mailing.cancel)`, then `checked only: no run was recorded and nothing was written`.

- `changed-since`: a create is undone only while the record is as it was made, a write only while the fields it set are as it left them. Otherwise the row is held with the fields named (`reply_to: "Administrator" <admin@example.com> -> a@g10-1016.example.com`). The comparison leaves out `write_date`, `write_uid`, `__last_update`, `message_ids`, `activity_ids` and the counters Odoo keeps itself (a partner's `customer_rank` and `supplier_rank`, which posting an invoice or a bill bumps): they never make a record `changed-since`. The plan note says so. Do not re-plan hoping it changes: the record moved on; decide what you want.
- `referenced`: a record others point at with a `restrict` rule cannot be unlinked; the row is held. A product that an order was confirmed for is held this way for good (the stock moves a confirm leaves stay, cancelled, and a cancel does not remove them): archive it, see below.
- `irreversible` for a `core.attach` attachment: OOM defines no inverse for an attachment, and Odoo deletes an attachment with the record it is on, so it goes when that record is deleted. The hold says so.
- State. Odoo deletes some records only from a state (a purchase order only from `cancel`; a sale order or a move from `draft` or `cancel`), and a line by the state of its order or move. The revert reads the state at plan time. When the record (or the parent of a line) is in another state, the plan carries a note that states it and names the state operations the pack has for it (`hr.leave 114 is in state refuse; Odoo deletes a time off only from confirm or cancel; state operations for hr.leave: core.action`). The delete is still planned, and Odoo refuses it at apply if it must: the run reads `failed` with Odoo's words, and `resume` finishes it once you have run the state operation. The states a line may be deleted from differ by model: a sale order line goes from `draft`, `sent` or `cancel`, a purchase order line from `draft`, `sent`, `to approve` or `cancel`, an invoice line from `draft` or `cancel`. Read them in the note and do not carry one model's list to another.

```bash
oom-ops revert --conf $C --journal $J
oom-ops resume --conf $C --journal $J
```

```text
plan 20261016203818-revert  (revert on demo16)
  will write  1    undo-create: 1
notes:
  account.move.line 450: its move INV/2026/00005 (150) is posted; Odoo deletes a line only from draft or cancel; state operations for account.move: account.post, account.cancel, account.draft
  ...
apply 20261016203818-revert  (revert)
  done          0    verified: 0  not verified: 0
  failed        1
failed: account.move.line 450: Odoo Server Error: You cannot delete an item linked to a posted entry.
fix: remove the cause, then plan the rest: oom-ops resume --journal .../20261016203818-revert/journal.jsonl --conf $C
stopped at change #1
```

After `oom-ops run account.draft --set move=150` is applied, `resume` plans the line again, and the original run then reads `reverted`. A run you will not finish is ended with `runs close` (section 2).

- Records others point at (not restrict) are still planned and carry `effects`: `5 mailing.trace rows point here (res_id, with model = this model): Odoo does not clear this pointer: they keep this record's id after it is gone`; `mailing.delete` of a contact says it as `3 traces of mailing 103 keep its id and email; the contact is gone`. A record that holds a many2many link to a record about to be deleted is named: `mailing.mailing 521 names this record through contact_list_ids (many2many): the links are removed with it` (five at most, then `and N more`). The plan note totals them (`inbound references: 11 row(s) point at 3 record(s) about to be deleted`). Read it before you approve.
- A revert's apply reads absence back: an unlink counts `verified` when the record is gone; an undo-write names a field that did not take.
- The state of the run you undid: `reverted` when at least one change applied and none was held; `partly-reverted` when some applied and some were held; unchanged when every change was held, and the revert run records `outcome: held` with the reasons.

```bash
oom-ops revert --conf $C --journal $J
```

```text
apply 20261016203400-revert  (revert)
  done          1    verified: 1  not verified: 0
  skipped       0
  held          0
  failed        0
  not attempted 0
written:
  mailing.mailing: 545
```

The earlier run then shows `reverted` in `oom-ops runs`, also when the revert stopped on a failed change and `resume` finished it: the revert run ends `applied` and the original `reverted` (`partly-reverted` when some changes were held). A revert whose apply fails reads `failed` or `partly-applied` like any run, not `applied`. A created record whose data moved on is never unlinked by force: archive it or leave it.

Imported data goes in the reverse of the order it was made: the lines, then the headers, then the product, then the partner. Each step is a plan you read, approve and apply:

1. The lines first. A line of a posted invoice, a confirmed sale order or a confirmed purchase order is deleted only after its header is back in a state Odoo deletes from. Run the operation the revert note names on the header (`account.draft`, `sale.cancel`, `purchase.cancel`), apply it, then plan the revert of the line run. If you applied the revert first, the same operation and `resume` finish it.
2. Then the headers, each revert of a header run (the same note appears while a header is confirmed or posted).
3. Then the product and the partner: delete what plans clean, archive what stays held. A record is held `referenced` only while something points at it. A partner is held while a document points at it, so once the documents are reverted its import revert plans clean and deletes it (`revert --check` shows `hold 0`). A product that a confirmed order moved stock for stays held for good: the stock moves a confirm leaves are the pointer, and a cancel does not remove them. Archive that one with `core.archive` (`--set model=product.product --set ids=<id>`, through Odoo's own archive, never a write of `active`); `core.unarchive` brings one back and `core.read` with `archived=1` finds it. A once-posted invoice put back with `account.draft` is deleted by its revert like any draft, and its number stays consumed.

```bash
oom-ops run core.archive --conf $C --set model=product.product --set ids=99,100
oom-ops run core.archive --conf $C --set model=res.partner --set record=ref=g10-1016-cust
oom-ops run core.read --conf $C --set model=res.partner --set domain='[["ref","=","g10-1016-cust"]]' --set fields=name,active --set archived=1
oom-ops run core.unarchive --conf $C --set model=res.partner --set record=ref=g10-1016-cust
```

The expected end of a trial that confirmed anything is therefore: what plans clean is deleted, and what is left is the archived products, the cancelled stock moves and pickings, and the consumed sequence numbers (and an archived partner, if you archived it rather than reverting it). That is the end state, not a failure; say it in your report. A cancelled order goes back to draft with `sale.cancel` or `purchase.cancel` and `--set draft=1` (a row of `core.import` cannot: it is held `state-field`); confirming it again is a new `confirm`. A trial that never confirmed or posted anything reverts to nothing. `oom-ops runs --conf $C --since T` lists your runs (section 2 has the other filters) and each `core.import` run's `journal.jsonl` is what `revert` takes. `oom-mailshot cleanup` finds mailing data only, so removing a trial's orders, invoices and partners is these reverts, one run at a time, in that order. A plan a trial leaves behind and will not apply is ended by `withdraw` (several runs at once); a `nothing` plan needs no ending.

# 7. The mailshot

Odoo's own mass mailing: contacts on lists, a draft mailing, a test, a send, and the counters afterwards. Series 16 and 18 (Odoo 18 has no public renderer, so `mailing.preview` renders nothing there; `mailing.test` sends the real mail). Two ways: the tool `oom-mailshot`, which orders the steps and carries the rules, and the primitives `mailing.*` for an agent that composes its own flow. Whichever you use, a sent mailing cannot be taken back, so the order is: audience, draft, test, read the test mail, send.

## 7.1 With oom-mailshot

Eight commands and a cleanup. Each takes `--conf`, `--json` and (for writes) `--yes`, and ends with `then:` lines naming the next one. Without `--yes` or `approval = self` in the config `prepare`, `test` and `send` plan, stop and print the `oom-ops approve` and `oom-ops apply` lines for a person; `cleanup` applies several plans in one call, so it lists what it would do (the listing `--check` prints) and then refuses `needs-approval`. Errors are `oom-mailshot: kind/code: message` and `fix:`, and they name the command you ran (`test: no mailing 999999`), never the operation underneath. Exit 0 ok; 1 refused, held, failed or timed out; 2 usage or configuration; 3 a change failed part-way, and `prepare` and `send` then print the `failed:` line and the `fix:` line that `oom-ops apply` prints, naming `oom-ops resume`. The commands below run in the order of the run-book; `$ID` is the mailing id that `prepare` prints.

Two files first. The body is HTML with an anchor whose `href` is exactly `/unsubscribe_from_list` (Odoo swaps it for each recipient's own link at send time; a body without one is held `no-unsubscribe-link`). The contacts file has the header `name,email,company,tags`, tags separated by `;`. A contact is found by its address, so use addresses you may mail (`@example.com` for a trial).

```text
body.html: a heading, a line of text, a link to https://example.com/g10-1016c, and
  <p><a href="/unsubscribe_from_list">Unsubscribe</a></p>

contacts.csv:
name,email,company,tags
Ann G10 Example,ann@g10-1016c.example.com,Example Garden Centre,g10-1016c;g10-1016c-trade
Ben G10 Example,ben@g10-1016c.example.com,,g10-1016c
```

A tag that exists already is shared: the plan reuses it and a cleanup leaves it, while a tag the run makes carries no stamp unless you give it one and is listed as `(made by this run)`. In a trial stamp the tags too (`g10-1016c;g10-1016c-trade`), so a cleanup and a later reader can tell yours from anyone's. A user whom Odoo's access check says may not create partner tags (a mailing operator, 7.3) has the rows that need a new tag held `tag-not-allowed`. The other rows and the tags that exist are done. A held row makes no contact: the contact is not made and is not on the list.

`prepare` is `mailing.subscribe` then `mailing.create`, each planned, approved and applied in the call; it makes the list when it is absent. A held row is not a failure: `prepare` makes the list and the mailing without it and exits 0. A line before `ids:` names each kind of hold with its count and addresses, then each reason as the hold wrote it, for example `held: 1 blacklisted (bl@g10-1016g.example.com)` and under it `bl@g10-1016g.example.com is on the blacklist: Odoo never mails it, so subscribing it would only look done; run mailing.blacklist mode=remove first if that is wanted`; `--json` carries the same as `held` (`kind`, `count`, `addresses`, `text`, and the plan's `rows`). To have a blacklisted address on the list, subscribe it first and blacklist it after (`mailing.subscribe`, then `mailing.blacklist`): a send skips it, its trace is `cancel` with `mail_bl`, and the audience note counts it as blacklisted. (`audience` reads a list that exists: for a list that does not, it fails with `oom-mailshot: usage: no list 'G10-1016c List'`, fix `oom-ops run mailing.lists ...`.)

```bash
oom-mailshot prepare  --conf $C --list "G10-1016c List" --subject "Guide try-out g10-1016c" --body body.html --contacts contacts.csv --yes
oom-mailshot audience --conf $C --list "G10-1016c List"
```

```text
== contacts (mailing.subscribe)
plan 20261016203000-mailing.subscribe  (mailing.subscribe on demo16)
  will write  5    contact-create: 2  list-create: 1  tag-create: 2
  ...
applied 20261016203000-mailing.subscribe: done 5, verified 5, not verified 0
   created mailing.contact: 647 648
   created mailing.list: 239
   created res.partner.category: 117 118
== mailing (mailing.create)
plan 20261016203003-mailing.create  (mailing.create on demo16)
  will write  1    mailing-create: 1
notes: ...
applied 20261016203003-mailing.create: done 1, verified 1, not verified 0
   created mailing.mailing: 548
ids: list 239, contacts 647 648, mailing 548
audience: 2 reachable address(es) of 2 subscription(s); 0 opted out, 0 blacklisted
then: oom-mailshot test --conf $C --mailing 548 --to <your address>

list 239: G10-1016c List
  subscriptions 2, subscribed 2, opted out 0, blacklisted 0, reachable 2 (the addresses a send would mail), used by 1 mailing(s)
  name             email                      state
  Ann G10 Example  ann@g10-1016c.example.com  subscribed
  ...
```

The id (548) is what every later command takes. When the contacts were applied by an earlier call (a repeat `prepare`, or a plan you applied by hand) `ids:` still names them: `ids: list 239, contacts 647 648 (already subscribed), mailing 548`. Run `prepare` again with the same subject and list while the mailing is a draft and it finds the draft the `exists` hold names and updates it, saying so (`the draft already exists: mailing 548; updating it in place`; `mailing 548 already reads as asked` when nothing differs); a plan with nothing to write is not recorded. After a send, a `prepare` that is to apply (`--yes` or `approval = self`) stops and applies nothing: a script run twice would otherwise make a draft each time. The plan is printed with its note `sent before: mailing 548 (done, 2026-10-16 20:30) has this subject and these lists; this plan makes a new draft`, no run is recorded for it, and the refusal is exit 1:

```bash
oom-mailshot prepare --conf $C --list "G10-1016c List" --subject "Guide try-out g10-1016c" --body body.html --contacts contacts.csv --yes
```

```text
oom-mailshot: refused/sent-before: prepare: sent before: mailing 548 (done, 2026-10-16 20:30) has this subject and these lists; this plan makes a new draft
fix: pass --new-draft to make another mailing under this subject, or oom-mailshot status --conf $C --mailing 548
```

`--new-draft` is the deliberate second mailing: it applies, and prints the note under `ids:` again. Without approval the plan is shown with the note. The contacts and list steps are not affected. `audience` of a list a mailing already uses ends with `then: oom-mailshot status ... --mailing <id>` for the newest such mailing, and says a new `prepare` makes a new draft. Without approval `prepare` stops after the contacts plan, because the mailing needs the list to exist: apply that plan with `oom-ops`, then run `prepare` again.

Test it, and read the mail. `--to` is required: without it the command is refused (`oom-mailshot: usage: test: --to is required: name the address the test mail goes to`, exit 2, with a fix naming `--to <address>` and `--to me`) and nothing is sent. `--to me` mails the connected user's own address, on purpose, and the line printed says `to admin@example.com (the connected user)`: on a real instance that is a real, possibly shared, mailbox.

```bash
oom-mailshot test --conf $C --mailing $ID --to test@g10-1016c.example.com --yes
```

```text
== test (mailing.test)
plan 20261016203024-mailing.test  (mailing.test on demo16)
  will write  1    test-send: 1
applied 20261016203024-mailing.test: done 1, verified 1, not verified 0
the mail, as the catcher at http://127.0.0.1:8025 holds it (a delivered test, read back):
   subject: Guide try-out g10-1016c
   from:    notifications@example.com
   text:
     **Guide try-out g10-1016c**
     Hello, this is a trial mailshot.
     ...
     [2] https://ai-dev:8443/unsubscribe_from_list
   unsubscribe link: https://ai-dev:8443/mailing/548/confirm_unsubscribe?res_id=0&email=test%40g10-1016c.example.com&token=<signed>
send --now pushes the mails left in Odoo's queue, which reads mail.mail; without --now Odoo's cron worker sends the mailing
then: oom-mailshot send --conf $C --mailing 548
```

The test goes at once, under the mailing's own subject, and moves no counter. It shows the catcher's copy when the config has `mailcatcher`; without one it prints `mailing.preview`'s rendering and says so, in the words `doctor` uses ("no mailcatcher key: oom-mailshot test shows mailing.preview's rendering instead; on a development cluster add `mailcatcher = http://127.0.0.1:8025`"): what Odoo would send, not proof of delivery. Add the key to a copy of the config you were given and run `test` again to see the caught copy. Read it: your words are there and the unsubscribe link is a real `/mailing/<id>/confirm_unsubscribe` (in a test `res_id=0`: for reading, not using). With the key, the test also reads both parts and the `List-Unsubscribe` headers and gives a verdict per link of the text part (`text_links`): the text part keeps Odoo's `/unsubscribe_from_list` placeholder (Odoo rewrites the anchor in the HTML part only), which answers 404 on 16 and leads to a login page on 18, so a text-only reader has no working link; the recipient's own link is in the HTML part and the header. The `then:` line after `test` names `send`. `send --now` pushes the mails left in Odoo's queue and reads `mail.mail`; without `--now` Odoo's cron worker sends the mailing within seconds. Which of the two to use is your call.

Send it. Sending before the test is refused: `oom-mailshot: refused/untested: mailing 548 has no applied mailing.test run in this registry since it was last written (2026-10-16 20:30:03)`, with a fix naming `test`. After the test:

```bash
oom-mailshot send --conf $C --mailing $ID --now --yes
```

```text
tested by run 20261016203024-mailing.test at 2026-10-16T20:30:25Z
== send (mailing.send)
plan 20261016203033-mailing.send  (mailing.send on demo16)
  will write  1    send: 1
notes:
  mailing 548 ('Guide try-out g10-1016c') to 2 address(es): 2 subscription(s), 0 opted out, 0 blacklisted, 0 without an address
  now: the mailing is sent and its mails handed to the mail server in this apply; a send cannot be taken back
applied 20261016203033-mailing.send: done 1, verified 1, not verified 0
mailing 548: done; recipients 2, expected 2, sent 2, delivered 2, opened 0, clicked 0, bounced 0, cancelled 0, failed 0
then: oom-mailshot status --conf $C --mailing 548 --traces
      oom-mailshot open-check --conf $C --mailing 548 --email <a recipient>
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
oom-mailshot open-check --conf $C --mailing $ID --email ann@g10-1016c.example.com
```

```text
mailing 548: done; recipients 2, expected 2, sent 2, delivered 2, opened 0, clicked 0, bounced 0, cancelled 0, failed 0 (already)
reached: done
mailing 548: done; recipients 2, expected 2, sent 2, delivered 2, opened 0, clicked 0, bounced 0, cancelled 0, failed 0
  ...
  trace  email                      status  sent                 opened  clicked
  1540   ann@g10-1016c.example.com  sent    2026-10-16 20:30:33  -       -
  1541   ben@g10-1016c.example.com  sent    2026-10-16 20:30:33  -       -
  mail queue: empty
fetched the tracking image of the mail to ann@g10-1016c.example.com through https://ai-dev:8443: HTTP 200
opened: 0 -> 1
that recipient's trace: open, opened 2026-10-16 20:30:49
```

`watch` reads once before it waits: a mailing that already holds the state (a `send --now` has finished it) prints its counters with `(already)` and `reached: done`, with no `[+Ns]` prefix that would suggest a wait. Otherwise it polls every `--interval` seconds (3) until `done` (`--until sent`: some mail has gone and none waits) or `--timeout` seconds (300): exit 0 reached, 1 on timeout. A mailing scheduled ahead never reaches `done` before its date: `watch` times out with `still in_queue: Odoo's queue has not taken it; oom-ops run mailing.process pushes it from here`. That hint fits a mailing whose time has passed; for one scheduled ahead, wait, or take it back with `mailing.cancel` (7.2), and do not push it. `status` without options prints the counters; `--traces` one line per recipient with the trace id; `--queue` the mail still waiting (a delivered mass mail deletes its row; a recipient who is opted out, blacklisted or a repeat address leaves a row in state `cancel`, so a delivered mailing with one opt-out shows `mail queue: cancel 1`, which is a cancelled mail and not a stuck one). `open-check` needs `mailcatcher`: it fetches the tracking image of the recipient's caught mail through the instance and reads the counters back. Before it looks in the catcher it reads the traces, so the refusal is the right one: an address with no trace is `refused/not-recipient` (`nobody@... is not a recipient of mailing 548: no trace`), an address whose trace is `cancel` is `refused/no-mail` and says opted out, blacklisted or a repeat address, and only an address that was mailed and has no caught mail is `no-mail` naming the catcher. A recipient's click is `click-check`.

`click-check` does for a click what `open-check` does for an open, and needs no catcher: it finds the recipient's trace, reads the mailing's tracked links from `mailing.preview` (the first, or the one `--link URL` names, by its address or its short address), GETs `<short_url>/m/<trace id>` through the instance with the CA the config names, and reads the counters back. A click also marks the trace opened, and the output says so when `opened` moved. A mailing with no tracked link (Odoo shortens links when it sends, so a draft has none; the body needs a link besides the unsubscribe anchor) is `refused/no-tracked-link`; a GET that fails is `transport/click-failed` naming the HTTP status.

```bash
oom-mailshot click-check --conf $C --mailing $ID --email ben@g10-1016c.example.com
oom-mailshot click-check --conf $C --mailing $ID --email nobody@g10-1016c.example.com
```

```text
followed the tracked link https://example.com/g10-1016c for the trace of ben@g10-1016c.example.com (trace 1541) through https://ai-dev:8443: HTTP 301
clicked: 0 -> 1
that recipient's trace: open, clicked 2026-10-16 20:30:56, opened 2026-10-16 20:30:56
a click also marks the trace opened: opened 1 -> 2
oom-mailshot: refused/not-recipient: nobody@g10-1016c.example.com is not a recipient of mailing 548: no trace
fix: oom-mailshot status --conf $C --mailing 548 --traces shows who was mailed
```

What moves counters: an open is a GET of the tracking image (what `open-check` does); a click is a GET of `<short_url>/m/<trace id>` (the `short_url` is in `mailing.preview`'s `tracked_links` after a send, the trace id in `status --traces`; `click-check` does it), and it moves `clicked` and also marks the trace opened; a bounce is a reply to Odoo's bounce address; an unsubscribe is the footer link, and the contact's subscription is flagged opted out (`mailing.contacts --set opted_out=1` shows it with `since`), so a later send skips the address.

Clean up what a trial made. Look first: `--check` lists what the stamp matches and what the cleanup will plan, and changes and records nothing; without `--yes` the command prints the same listing and then refuses `needs-approval`, so what is at stake is always seen first. When there is nothing to do, `--check` and the plain form alike print `would do nothing`, no `then:` line, and exit 0 (the plain form is not refused `needs-approval`: there is nothing for an approval to cover).

```bash
oom-mailshot cleanup --conf $C --stamp g10-1016 --check
oom-mailshot cleanup --conf $C --stamp g10-1016 --yes
```

```text
cleanup --check: what a cleanup of the stamp 'g10-1016' would do; nothing is changed or recorded
  would archive mailing 548 (Guide try-out g10-1016c)
  would delete mailing 545 (Guide try-out g10-1016)
  would revert 20261016203232-mailing.subscribe (mailing.subscribe)
      list 245 "G10-1016-op List"
      contact 659
  would revert 20261016203000-mailing.subscribe (mailing.subscribe)
      list 239 "G10-1016c List"
      contacts 647 648
      tags 117 "g10-1016c" 118 "g10-1016c-trade"
  ...
  would keep mailing 548 (Guide try-out g10-1016c): done: the record of what went out, archived and kept with its traces
  catcher at http://127.0.0.1:8025: would remove 5 mail(s) whose subject or recipient carries 'g10-1016':
    2    Guide try-out g10-1016-op
    3    Guide try-out g10-1016c
then: oom-mailshot cleanup --conf $C --stamp g10-1016 --yes

== revert 20261016203232-mailing.subscribe (mailing.subscribe)
  this run was applied by g10-1016-op@example.com; you revert it as an administrator (admin)
  inbound references: 4 row(s) point at 2 record(s) about to be deleted (see effects on each change)
applied 20261016203509-revert: ok, undone 2, verified 2, not verified 0 (undo-create 2)
...
removed:
  archive mailing 548 (Guide try-out g10-1016c)
  delete mailing 545 (Guide try-out g10-1016)
  revert 20261016203232-mailing.subscribe
    list 245 "G10-1016-op List"
    contact 659
  ...
stayed:
  mailing 548 (Guide try-out g10-1016c): done: the record of what went out, archived and kept with its traces
catcher: removed 5
```

(Run on the stamp's three subscribe runs and two sent mailings; the lines marked `...` are cut. The first revert is the operator's run from 7.3, which an administrator's config reverts.)

`cleanup` reverts the subscribe runs of the stamp (the lists, contacts and tags they made) and deletes the stamp's other records: drafts (a queued one is cancelled first), blacklist rows, and any stamped contact or list no revert covered, outright with `mailing.delete`, each named in the report; a contact no run touched is deleted by its address, and a list by its id. A subscribe run is found by the run registry's record index (a run whose journal holds a stamped list or contact, whatever name it gave the list, in any state but `reverted`) and by the stamp in its parameters. It archives a sent mailing (`--keep-sent` leaves it live). `removed:` names the records by id and name, as the listing did; a record the run made that carries no stamp (a tag named `trade`, say) is listed too, marked `(made by this run)`: look at those before you pass `--yes`. It reports what stayed and why. A sent mailing stays: it is the record of what went out.

Where the runner or `mailing.delete` refuses a step, `cleanup` prints the refusal with its `fix:` line under `stayed:`, carries on with the rest, and exits 1. Two refusals to expect: a run another login made is reverted when the config is an administrator's and refused `refused/instance` otherwise, and a list a mailing still names is held `in-use` by `mailing.delete` (`oom-ops run mailing.delete --set list=N --set force=1` deletes it and the mailing loses the list). `--check` lists the steps it will plan. Odoo and the runner answer when the steps run.

With a `mailcatcher` in the config, cleanup also removes the catcher's mails whose subject or recipient carries the stamp (by their ids, in one delete) and says `catcher: removed 5`; `--keep-mail` leaves them and says `catcher: kept 5`. Without a catcher in the config it says nothing of one. The catcher is a development aid and everything in it is disposable, but a stamp short enough to match someone else's mail would remove that too: `--check` shows the subjects first.

A cleaned-up sent mailing is archived, so `oom-mailshot status --conf $C --mailing 548` refuses it (`oom-mailshot: refused/archived: status: mailing 548 is archived; pass --archived to read it`), and `status --mailing 548 --archived` reads it, with `recipients: 0` and the record in `sent` and `expected` (`mailing 548: done; recipients 0, expected 2, sent 2, delivered 2, opened 2, clicked 1, ...`). The tool names its own command in what it refuses, and a missing mailing is a refusal, not a mistake in the command line (exit 1; exit 2 is for the command line itself): `oom-mailshot: refused/unknown-mailing: test: no mailing 99999999`; a bad number is `oom-mailshot: usage: test: mailing must be a number, got abc`, exit 2.

Cleanup is for stamped trial data; never run it with a stamp that matches real records, and run `--check` first to see what it matches.

## 7.2 With the primitives

For a flow of your own. All are `oom-ops run mailing.<name> --conf $C --set k=v`; a write is then approved and applied as in section 2. `oom-ops describe mailing.<name>` gives the keys and the buckets. One `--set` takes one `key=value`: give several parameters as several options, `--set subject=... --set lists=... --set body_file=...`. A second pair after the first with no `--set` of its own is refused, `one --set takes one key=value; give --set lists=... as its own option`, and nothing is run. A value may hold an equals sign (`--set 'subject=a=b'` is one pair).

```text
mailing.lists       read   lists with contacts (subscriptions), subscribed, opted_out, blacklisted, reachable, mailings
mailing.contacts    read   contacts with tags, blacklisted, lists [{ name, opt_out, since }]; matching and shown
mailing.status      read   mailings with counters; traces=1 and queue=1 put those inside each row; queue_due on top
mailing.preview     read   the mail one recipient would get, sending nothing (Odoo 18: rendered_by none, tracking and links only)
mailing.subscribe   write  subscribe / unsubscribe / remove, from rows=file.csv or email=a@x,b@x
mailing.blacklist   write  add or remove addresses on Odoo's blacklist (mode=add|remove, reason=)
mailing.blacklisted read   the blacklist rows (email=, contains=, archived=1) with each row's reason and contacts
mailing.create      write  a draft, or changes a draft (mailing=ID); country_in= / country_not_in= send it to one region of its lists (mailing.partition checks that the parts cover the lists once, mailing.contact_country sets contacts' countries)
mailing.test        write  a test send of a draft to to=addresses
mailing.send        write  send a draft now (now=1) or queue it; max=500; chunk=N sends the next N recipients and leaves the rest (done between chunks; oom-mailshot drip)
mailing.cancel      write  a queued mailing back to draft
mailing.process     write  push Odoo's two queues now (for an instance with no cron worker)
mailing.delete      write  delete a draft (mailing=), contacts (contact= or email=) or lists (list=; force=1 when a mailing names one)
mailing.archive     write  archive a mailing (active=0) or restore it (active=1)
```

The rule `mailing.send` does not carry: it sends what it is given and refuses only `not-draft`, `not-a-list-mailing`, `no-recipients` and `over-max`. Testing first is a workflow rule that `oom-mailshot send` enforces; if you compose your own flow, you enforce it: test, read the mail, then send. The primitives print two notes to help. `mailing.test` without `to` plans a send to the connected user's own mailbox and says so (`to <address>: the connected user's own mailbox, a real one on a real instance; pass to= for a test address`): pass `to=` a test address. `mailing.send` looks at this registry and, when no applied `mailing.test` of that mailing is newer than the mailing's last write, adds `no applied mailing.test of mailing N since it was last written is in this registry`. It is a note, not a hold: the rule stays in the tool, and the plan is yours to withdraw.

The examples below use the stamp `g10-1016`; `$ID` is your mailing's id. Subscribe a few people without a file; a contact made from an address alone is named from its local part and the plan says so; `names=` beside `email=` (a comma-separated list in the same order, one name per address, refused as usage when the counts differ) names them instead: `--set email=a@x,b@x --set names="Ann Example,Ben Example"`.

```bash
oom-ops run mailing.subscribe --conf $C --set list="G10-1016d List" --set email=new.person@g10-1016d.example.com,second@g10-1016d.example.com --check
oom-ops run mailing.subscribe --conf $C --set list="G10-1016h List" --set mode=unsubscribe --set email=ben@g10-1016h.example.com
oom-ops run mailing.contacts  --conf $C --set list="G10-1016h List" --set opted_out=1
```

```text
plan (not recorded)  (mailing.subscribe on demo16, series 16)
  will write  3    contact-create: 2  list-create: 1
  skip        0
  hold        0
  of which    1    support rows, made for the others and outside the 2 input row(s)
notes:
  list 'G10-1016d List' will be created; mode subscribe; 2 rows
  named from the address (no name was given): new.person@g10-1016d.example.com as 'new.person', second@g10-1016d.example.com as 'second'
checked only: no run was recorded and nothing was written
plan 20261016204822-mailing.subscribe  (mailing.subscribe on demo16, series 16)
  will write  1    unsubscribe: 1
notes:
  list 'G10-1016h List' (id 251); mode unsubscribe; 1 rows
...
{ "rows": [ { "blacklisted": false, "company": "", "email": "ben@g10-1016h.example.com", "id": 667,
              "lists": [ { "name": "G10-1016h List", "opt_out": true, "since": "2026-10-16 20:48:26" } ],
              "name": "Ben Example", "tags": [] } ], "matching": 1, "shown": 1, "unreadable_fields": [] }
```

`mailing.subscribe` takes one of `rows` (a CSV), `records`, `mapping` or `email`; two together are refused by name. Its buckets: `list-create`, `contact-create`, `subscribe`, `resubscribe`, `contact-update`, `already-subscribed`, `unsubscribe`, `already-unsubscribed`, `remove`, `not-subscribed`; its holds `blacklisted` (the reason names `mailing.blacklist mode=remove`), `invalid-email`, `duplicate-in-input`, `ambiguous`, `tag-not-allowed`. The list made and the tags made are support rows, outside the rows of your input. A contact is found by its address, trimmed and lower-cased, never by its name.

Preview, without a catcher and without sending:

```bash
oom-ops run mailing.preview --conf $C --set mailing=$ID --set email=ann@g10-1016.example.com
```

```text
{ "from": "\"Administrator\" <admin@example.com>", "from_note": "no server's from_filter covers admin@example.com and ...",
  "reply_to": "\"Administrator\" <admin@example.com>", "sent_from": "\"Administrator\" <notifications@example.com>",
  "subject": "Guide try-out g10-1016",
  "html": "\n  <!DOCTYPE html>...", "text": "Guide try-out g10-1016\n\nHello, this is a trial mailshot.\n...",
  "recipient": { "contact_id": 645, "email": "ann@g10-1016.example.com", "name": "Ann G10 Example" },
  "rendered_by": "odoo", "text_derived_by": "oom", "state": "draft", "tracked_links": [],
  "unsubscribe_url": "https://ai-dev:8443/mailing/545/confirm_unsubscribe?res_id=645&email=ann%40g10-1016.example.com&token=TOKEN-SIGNED-BY-ODOO-AT-SEND",
  "placeholders": [ "the unsubscribe link: its token is a placeholder", "links to other pages read as written: ...", ... ] }
```

Odoo renders the HTML for that recipient; three things differ from the mail that goes out and `placeholders` lists them: the unsubscribe token (signed by Odoo at send time), tracked links (shortened only at send), and the tracking image (appended at send). The text part is derived by OOM with a port of Odoo's `html2plaintext`, and `text_links` says which of its links are Odoo's placeholders (they do not work). After a send the same read adds `tracking` (the trace and, while Odoo still has it, the mail) and `tracked_links` (`url`, `short_url`, `clicks`): `"tracked_links": [ { "clicks": 1, "short_url": "https://ai-dev:8443/r/w6z", "url": "https://example.com/g10-1016c" } ]`, `"tracking": { "mail_id": null, "note": "Odoo deleted the delivered mail; the tracking image went out in it", "status": "open", "trace_id": 1540 }`.

Trace ids: `oom-ops run mailing.status --conf $C --set mailing=$ID --set traces=1` puts a `traces` list in the mailing's row, each `{ id, contact_id, email, status, sent, opened, clicked, replied }` with `mail_id` and `failure_type` where the trace has them, and `traces_total`. A recipient who was opted out, blacklisted or a repeat is `cancel` with `failure_type` `mail_optout`, `mail_bl` or `mail_dup`, and no mail went out; its trace may still carry a `mail_id`, the cancelled `mail.mail`. A trace's `status` is `sent`, `open` or `bounce`. The `mail_id` of a delivered mail is absent once Odoo has deleted the mail.

The catcher. Where the config's `mailcatcher` names a Mailpit, `http://127.0.0.1:8025/api/v1/search?query=subject:...` lists caught mail as JSON, with `messages_count` the number of matches and `total` the whole box, and `/api/v1/message/<ID>` has one in full. Only a flow of primitives needs the API: `oom-mailshot test` already shows the caught copy. It is a development aid, never a target: on a real instance there is no catcher and you use `mailing.preview`. On the live cluster of the project (aidev-ctr-1) the catcher is `https://mail.aidev-ctr-1.aidev-lan.lab.hps`, with the same API; a config names it as `mailcatcher = https://mail.aidev-ctr-1.aidev-lan.lab.hps`, and the certificate is checked against the cluster CA (`ssl_ca_file` of the config; `SSL_CERT_FILE` for the live tests, which `scripts/live-proof.sh` sets).

A sent mailing is the record of what went out and is kept. `mailing.delete --set mailing=$ID` deletes a draft (a revert recreates it with a new id) and holds anything else as `sent-kept`, naming the traces and the contacts they point at, because Odoo deletes a mailing's traces with it:

```bash
oom-ops run mailing.delete --conf $C --set mailing=$ID
```

```text
plan 20261016203132-mailing.delete  (mailing.delete on demo16, series 16)
  will write  0
  skip        0
  hold        1    sent-kept: 1
held:
  sent-kept [mailing:548]: mailing 548 ('Guide try-out g10-1016c') is done: a sent mailing is kept as the record of what went out; archive it with mailing.archive. Deleting it would also delete the record of who was mailed: its 2 trace(s) point at ann@g10-1016c.example.com (trace 1540, contact 647, open); ben@g10-1016c.example.com (trace 1541, contact 648, open)
nothing to apply
```

`mailing.archive --set mailing=$ID` takes it out of the default lists and keeps its traces and counters; `--set active=1` restores it; the reads take `archived=1` to include archived mailings (a mailing named by id that is archived is refused with that advice).

A scheduled or queued mailing: `mailing.create --set schedule="2026-11-01 08:00:00"` (UTC) stays `in_queue` until then; `mailing.cancel` returns it to draft; `mailing.status` shows `queue_due`, each cron's interval and next call, so you can tell why `in_queue` is not moving; `mailing.process` pushes the queues and its plan names every queued mailing Odoo's job will take, not only yours.

## 7.3 A mailing operator

A user with the mass-mailing group and nothing else can run the mailshot. Making that user needs an administrator's config and the owner's word that a user may be made. Two rows, as JSON lines in `users.jsonl`; `groups` is a list of xml ids, and `password_file` names a file of mode 0600 that you made and that holds the password (nothing prints it):

```text
{"action":"create","login":"g10-1016-op@example.com","name":"Operator g10-1016","email":"g10-1016-op@example.com","groups":["mass_mailing.group_mass_mailing_user"]}
{"action":"password","login":"g10-1016-op@example.com","password_file":"/path/g10-1016-op.password"}
```

```bash
oom-ops run core.user --conf $C --set rows=users.jsonl
```

Both rows go in one file: the password row names a user the create row makes, and the change waits for the create and is resolved when the plan is applied. Any other action on a user the same file creates (`groups`, `deactivate`) is held `unknown-user`: plan it after the apply. Approve and apply as in section 2. The operator's config is a copy of the administrator's with these lines appended, each on its own line: `login` (the user's), `credential = password`, `password_file` (that file), `actor` (your stamp) and, on a development cluster, `mailcatcher`. A later line wins over an earlier one, so the appended lines replace the copy's own `login` and `password_file`. Run `oom-ops doctor` with it first.

What that user meets:

- `doctor`: a check it cannot make because the user may not read the model (`modules`, `write.base_url`, the `probe.rights:*` lines) is an `info` line carrying Odoo's refusal text, which names the model and the groups Odoo lists. A check that read something and found it wrong stays a `warn`. On a healthy instance the exit is 0, or 1 for a real warning such as `tls.chain`.
- A tags column that names a new tag is held `tag-not-allowed` (7.1), because creating partner tags needs a group the operator lacks, and the row makes no contact. An administrator makes the tag with `core.import` on `res.partner.category`, keyed by `name`, and the operator's next `prepare` uses it:

```bash
oom-ops run core.import --conf $C --set model=res.partner.category --set key=name --set rows=tags.csv
```

  Here `tags.csv` has the header `name` and one row per tag. A tag made this way is undone with `revert` of that run.
- `send --now` works. The push of the mail queue and the read-back of the mails read `mail.mail`, which the operator may not read. The send is applied, the exit is 0, the run reads `applied`, and the read-back is `not verified`, with a note carrying Odoo's refusal; the mails then go as in a send without `--now`, when Odoo's cron takes them. A script reads the run's state and the mailing's counters, not the `not verified` count:

```text
applied 20261016203252-mailing.send: done 1, verified 0, not verified 1
   note: the push of the mails left outgoing not readable by this user (mail.mail needs Administration/Settings); the mailing was sent; queued mails are sent by Odoo's cron
mailing 553: done; recipients 1, expected 1, sent 1, delivered 1, opened 0, clicked 0, bounced 0, cancelled 0, failed 0
```

When the work is done, take the user away with an administrator's config and one row, `{"action":"deactivate","login":"g10-1016-op@example.com"}`, in `oom-ops run core.user --conf $C --set rows=off.jsonl`. It archives the user (a login that never did anything can be removed with `{"action":"delete",...}` instead, Odoo's own unlink, with no revert; its partner stays). The user's partner stays active; `oom-ops run core.archive --conf $C --set model=res.partner --set record=email=g10-1016-op@example.com` archives it. The config copy and the password file are yours to delete.

# 8. The other tool: oom-accounts

`oom-accounts` brings the accounts an external application needs (a service login, a person with two-factor, an archived one) to one YAML file, through `core.user` and `core.access` plans, and proves each account from the consumer's side.

- `oom-accounts provision|upgrade --conf $C --accounts F [--yes]` plans and applies the file; each stage is shown, confirmed or `--yes`, and recorded as approved in the run registry. `probe --conf $C --accounts F` proves each account logs in and holds the rights its role grants; `list` prints them; `rotate --login L [--password] [--api-key] [--forget]` renews a secret; `handover [--for NAME] [--out FILE]` writes what a consumer needs, naming files and never printing a secret.
- The file names `secrets_dir` (0700, one 0600 file per secret: `<login>.password`, `<login>.key`), `roles` (role files: a group, its model access and its record rules), and `accounts`. A file's `use: connection` or `use: service` account ends **key-only** (`key_only: off` opts out): Odoo accepts only its API key over RPC, it pays no password hash (a cold check about a second less) and it cannot sign in on the web. `core.user` row `{"action":"key-only","login":L,"key_only":"on","password_file":F}` does it for one login (`off` releases it, as an administrator whose secret is a password); `api-key` with `key_only: yes` rotates its key in one run.
- An agent given an Odoo password-reset link (`https://host/web/reset_password?db=D&token=T`) runs `oom-accounts take-reset --link '<link>' --password-file F [--conf C] [--login L] --yes`: it makes the password, writes it to the 0600 file `F`, proves it by signing in, and writes `url`, `db`, `login`, `credential = password` and `password_file` into `C` (only the keys `C` lacks; a differing value is refused `conf-differs` before the link is used), then runs `oom-ops doctor --conf C`; `--check` reads the form without using the link up, a link works once, and Odoo 19's form names no user, so give `--login`.
- Nothing prints a secret value; plans and journals name files only. `oom-accounts <command> --help` needs no config. `perldoc oom-accounts` has the file's fields and the exit codes; `docs/use-cases/lazysite.md` is the worked example (a lazysite connection). The rules of section 1 hold: read the plan, never work around a refusal, ask for the file and the config you lack.

# 9. For an MCP consumer

A server that exposes this to an agent would map the calls of this guide one to one, as a pointer and not a design. One call per workflow step: `oom-mailshot`'s commands (`audience`, `prepare`, `test`, `send`, `watch`, `status`, `open-check`, `click-check`, `cleanup`) are already that, each planning, approving under the same gate and applying, and returning the ids and notes. Reads would return rows without the `fields` block (the descriptors from `oom-ops describe`). Errors would be the structured `{ kind, code, message, fix }` that `--json` prints, where the `fix` is a next step. A run is looked up by the record it touched (`oom-ops runs --record model:id`), not by a path. The gate is unchanged: a plan, an approval recorded as an actor, a journal, a read-back.

# 10. Working on the OOM source

The installed package has no scripts. These live in the repository (`/srv/projects/odoo/boom` on the development host) and apply only when you are changing OOM itself, under `docs/specs/README.md`. Each runs as `./scripts/<name>` from the repository root with no environment prefix, pipe or `cd` around it: that is the form the permission rules allow without a prompt. A one-off diagnostic goes in `tmp/<name>.sh` and runs as `bash tmp/<name>.sh`; the command line itself carries no loop, no `$(...)` and no pipeline of three stages.

| Script | What it does |
|---|---|
| `run-tests.sh [--summary] [--pack name] [t/file]` | the offline suite (core and every pack's `t/`); `--pack` runs one pack's tests; `--summary` keeps the log in `tmp/test-log.txt` and prints the closing lines |
| `live-proof.sh [16] [t/file...]` | `t/83` and `t/85` against the local series, every live gate set |
| `live-series.sh <S>` | the whole live suite on one series |
| `release-proof.sh` | the release proof: the offline suite, then every live proof on 16, 18, oomhr18, shop16, shop18 and the pay pack on shop18, logged to `tmp/proof-<version>-*.log`; ends `release-proof: PASS` or `FAIL` with the failing files |
| `worktree-add.sh <name>` | a worktree on branch `build/<name>` for a spec-driven build |
| `worktree-merge.sh <name>` | merge with `--no-ff`; append-only conflicts keep both sides and stop for a look; `--finish <name>` commits them and removes the worktree |
| `commit.sh [path...]` | stage and commit with the message written to `tmp/commit-msg.txt` |
| `oca <verb> ...` | OCA on GitHub, read-only but for `clone`: `repos [filter]`, `branches <repo>`, `modules <repo> <branch>`, `count`, `matrix <repo>...`, `readme`, `manifest <repo> <branch> <module>`, `search <words>`, `clone <repo> <branch> <stack>` (into the cluster's `custom/<stack>/`), `cloned <stack>`; answers cached a day under `tmp/oca-cache/`; this one reaches the network |
| `cluster.sh <verb> ...` | the development cluster in one call each: `instances`, `hosts`, `modules <domain>`, `has <domain> <module>...`, `install <domain> <mod,...>`, `instance-add`, `admin-password <domain>` (rotates it, never printed), `restart`, `custom <stack>`, `container <series>`, `src <series> <path> [pattern]` (the Odoo source inside the container), `find <series> <pattern>` |
| `worktree-rm.sh <name>` | remove the worktree and the branch |
| `build-deb.sh` | the three debs into `dist/`, lintian, older versions pruned |
| `check-deb.sh` | install the debs in a clean container and smoke test them |
| `release.sh` | close the changelog, set every `$VERSION`, build, check; the `Package N` commit is by hand |

Read more: `perldoc oom-ops`, `perldoc oom-mailshot`, `perldoc oom-accounts`; `/usr/share/doc/libodoo-oom-perl/OPS.md` (the manual: every operation and parameter), `USAGE.md` (install and the mapper from Perl), `/usr/share/doc/odoo-oom-tools/mailshot.md` (the mailshot run-book). `oom-ops guide` prints where this file is and its first section.
