---
title: "A required audit trail: one log per config, to a file and to syslog, at two levels"
subtitle: "The owner's ruling of 2026-10-17: every action and every user can be audited; per config; core events by default, every call as an option; syslog"
brand: plain
---

# Where this comes from

The owner asked for an audit in which every action and every user can be traced, and ruled on 2026-10-17:

- it is set **per config**;
- by default it logs the **core** events, with a **transaction** level as an option;
- it can be sent to **syslog**, so the trail lies outside the reach of the user running OOM.

OOM already writes one audit line per RPC call through `Odoo::Ops::Guard` into `Odoo::Ops::Audit`. Today those lines go only to `audit.jsonl` inside a run folder. Commands that make no run folder (a read with `record_reads = 0`, `--check`, `whoami`, `doctor`, `rights`) hold their lines in memory, and the lines are lost when the command ends. `approve`, `withdraw` and `runs close` make no RPC call, so they leave no audit line, only the run registry's record. Nothing makes the trail compulsory. The actor comes from the config's `actor` key or `$USER`.

`docs/PURPOSE.md` holds. The audit states what happened and who said they did it. OOM cannot verify a person: the calling program knows its person and names them, and OOM records the name with the facts it can read (the Unix user, the Odoo login and uid).

Read first:
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- `lib/Odoo/Ops/Audit.pm`, `lib/Odoo/Ops/Guard.pm` (`_audit`, `audit_web`, the held records);
- `lib/Odoo/Ops/Context.pm` (`new`, `run_dir`, `use_run_dir`);
- `lib/Odoo/Ops/Config.pm`;
- `bin/oom-ops` (every `cmd_*`);
- `lib/Odoo/Ops/Runs.pm` (approve, withdraw, close);
- `bin/oom-mailshot`, `bin/oom-accounts` and `lib/Odoo/Tools/*.pm`, which build their own contexts.

# Config keys

```datatable
columns: Key | Values | Meaning
widths: 4cm | 3.5cm | X
bold: 1
---
`audit_log` | a path | One JSON-lines file for every command run with this config, appended to. The file is created owner-only (0600) when absent. A file other users can write is refused at load, as a key file is.
`audit_syslog` | 0 (default), 1 | Send each line to syslog as well, through `Sys::Syslog` (in Perl's core library, no new dependency).
`audit_syslog_facility` | default `user` | The facility: `user`, `auth`, `authpriv`, `daemon` or `local0` to `local7`. Anything else is refused at load.
`audit_level` | `core` (default), `transaction` | `core`: one line per event (below). `transaction`: the core lines and one line per RPC call, in the shape `Odoo::Ops::Audit` writes now.
`audit_required` | 0 (default), 1 | With 1, a command does not start unless every destination named can be written, and stops before the next call to Odoo if a line cannot be written.
```

A config with neither `audit_log` nor `audit_syslog = 1` keeps what happens today: `audit.jsonl` in each run folder, with every call. `audit.jsonl` in run folders is still written whatever these keys say, so a run folder stays complete in itself.

`audit_required = 1` with no destination is refused at load: `config: audit_required needs audit_log or audit_syslog = 1`.

# Refusals

- `refused/audit-unavailable`: the audit could not be opened or written. The message names the destination and the system's words (`cannot open /var/log/oom/hr.jsonl: Permission denied`; `syslog: no connection to /dev/log`). The `fix:` line says to make the destination writable, or to take `audit_required` out of the config. It is raised before any call to Odoo when it happens at start. Mid-command, the change being applied has already been journalled; the next call is not made, the run stops as for any failed change, and `resume` works once the audit is writable.
- Without `audit_required`, a line that cannot be written is reported once on stderr (`audit: cannot write to <destination>: <reason>`) and the command goes on.

# Who

Every line carries:
- `actor`: the name the caller gives. Precedence: `--actor NAME` on the command line, then `ODOO_OOM_ACTOR` in the environment, then the config's `actor`, then `$USER`. The new `--actor` is a global option of `oom-ops`, `oom-mailshot` and `oom-accounts`. `actor_from` names which of the four it came from (`option`, `env`, `config`, `user`), so a reader can tell a named person from a default.
- `os_user`: the Unix user name of the process, read from the system (`getpwuid($<)`), never from the environment.
- `login`: the Odoo login, and `uid`, the Odoo user id once the session has one. `for_login` stays as now for an admin's revert of another login's run.
- `host`: the machine's name, and `pid`.
- `instance`: the config's `name` when it has one, else the URL's host, and `db`.

# The core events

One line per event. Each line has `ts`, `event`, the "who" fields, `op` (the operation's name, when there is one), `run` (the run id, when there is one) and `outcome`.

```datatable
columns: event | When | Also carries
widths: 3cm | X | X
bold: 1
---
`command` | Every command, when it ends (also when it dies) | `command` (`run`, `apply`, `revert`, `doctor`, `whoami`, `list`, a tool's command, and so on), `outcome` (`ok`, `refused`, `fault`, `transport`, `usage`, `config`), `code` for a refusal, `exit` (the exit status), `ms`, `calls` (the number of RPC calls made). `list`, `describe`, `guide` and `matrix` without `--conf` make no line, as they touch no instance.
`plan` | A plan is written | `buckets`, `input_count`, `models` (the models the plan would touch)
`read` | A read operation or `--check` reports | `models` read and `rows` (counts only)
`approve` / `withdraw` / `close` | The run registry records it | `reason` for `close`
`apply` / `revert` / `resume` | The runner finishes a pass | `outcome` (the run's state: `applied`, `partly-applied`, `failed`, `nothing`, ...), `changes` (done, failed, held), `touched` (each record written as `model:id`; when there are more than 200, the first 200 and a count)
`action` | Every `core.action` or `core.wizard` change applied | `model`, `ids`, `method`, `state_before`, `state_after`, `answer` (OOM's one-line summary of what Odoo returned)
`refused` | OOM refuses before calling Odoo | `code`
```

No value is ever logged: no field value, parameter value, row content, password or key. Parameters are logged by name only (`params: ["model","record","method"]`). This keeps the rule `Odoo::Ops::Audit` has now (a fixed set of keys, refused otherwise), with one key set per event.

# The transaction level

`audit_level = transaction` adds one line per RPC call, with `event: "call"` and the fields `Odoo::Ops::Audit` writes now (`service`, `model`, `method`, `op`, `outcome`, `fault_category`, `ms`, `fields`, `refused_fields`), plus the "who" fields. Report renders stay `web` calls as now.

# Syslog

- Ident `oom-ops`, `oom-mailshot` or `oom-accounts`, following the program; option `pid`; priority `info` for outcomes `ok`, `answered` and `applied`, `warning` for `refused`, `err` for `fault` and `transport`.
- The message is the line's JSON, which stays under 4,000 bytes: a `fields` list or a `touched` list that would pass that is replaced in the syslog copy by its count (`fields_count`, `touched_count`). The file copy keeps the full list.
- `openlog` once per process. A syslog that refuses a line is a write failure, as above.

# The library route

A Perl program that builds `Odoo::Ops::Context->new( config => ... )` and uses `$ctx->client` goes through the Guard. It gets the same audit, the same levels and the same `audit_required`. Write that in the POD of `Odoo::Ops::Context` and in `docs/OPS.md`. `Odoo::Client->new` used directly has no Guard, and its POD says so in one sentence, naming the Context as the audited route. Do not add an audit to `Odoo::Client` itself.

# Implementation notes

- `Odoo::Ops::Audit` gains destinations (file, syslog, the run folder's file) and an `event` method. `record` (the call line) writes to the run folder always, and to the shared destinations only at the transaction level.
- The held records in `Context` (before a run folder exists) still go to `audit.jsonl` when one is made. With a shared destination they are also written there as they happen, not held.
- The `command` line is written from an `END` block (or the equivalent) in each program, so a command that dies still leaves its line. Its exit status is the one the program returns.
- The file is opened with `O_APPEND` and each line is written in one `syswrite`, so two processes appending at once do not interleave.

# Tests

- Offline: a new `t/` file covering:
  - each config key, and its refusal on a bad value;
  - both levels, each event's key set, and no value ever logged (a parameter value with a distinct marker is absent from every line);
  - the actor precedence and `actor_from`, and `os_user` read from the system;
  - `audit_required` with an unwritable file, before any call (the fake records no call) and mid-apply (the run stops and resumes);
  - the 4,000-byte syslog cap;
  - the `command` line from a command that dies.

  Mock `Sys::Syslog` for the syslog tests (a local package that records `syslog` calls).
- Live, on 18 with `tmp/ops-hr18.conf` copied to a test config with `audit_log` under `tmp/`:
  - a read, a plan, an approve, an apply, a revert, and a `core.action` round trip;
  - assert the lines and the counts;
  - assert nothing from the rows appears in the file.

  Syslog is not tested live: the host's syslog is not a target.
- `./scripts/live-proof.sh hr18` with the new file, and the usual 16, 18 and 19 files to show nothing else moved.

# Documentation

- `docs/OPS.md`: a section "Audit", with the keys, the events, the levels and the refusal.
- `docs/AGENT-GUIDE.md`: in the configuration section, one paragraph. The audit is the config owner's to set. A calling program that serves a person passes `--actor`. A refusal of `audit-unavailable` is for the person who owns the config, not for the agent to work around. Keep the guide under its 990-line cap.
- `docs/MAPPER-SPEC.md`: none.
- `debian/changelog`: bullets under the open entry.
- State the behaviour as it stands, with no history.
