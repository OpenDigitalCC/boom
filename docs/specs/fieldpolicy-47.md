---
title: "fieldpolicy-47: fields a config may never read, enforced in the client"
subtitle: "A per-config deny list of fields, checked in Odoo::Client so no operation can get round it, fail-closed; and a doctor line that sums up what the config can do"
brand: plain
---

Read first: `docs/specs/README.md`; `lib/Odoo/Client.pm` (`execute_kw`, `_object_call`, `fields_cached`); `lib/Odoo/Ops/Client/Daemon.pm` (the oomd client: the policy must hold there too); `lib/Odoo/Ops/Config.pm`; `lib/Odoo/Ops/Core/Doctor.pm` (`_static_checks` and the check list in its POD); `lib/Odoo/Transport.pm` (`is_read_method`); `docs/OPS.md` on configs and on `core.read`, `core.get` and `core.group`.

For the idea only: `/srv/projects/odoo/research/mcp-odoo/src/src/odoo_mcp/field_policy.py`, an external server reviewed on 18 November. It is fail-closed and refuses grouping on denied fields. Its flaw, which this spec must not repeat: the check sat in the tools, so a generic method call and an attachment read went round it.

Owner decision (18 November): the rule "client data is never printed" gets a mechanism. A config can name fields that OOM never reads, and the check sits where every call passes.

# F-1: the policy file

A config key, `field_policy = <path>`: a YAML file, mode 0600 or 0640 (any other mode is a `config` error naming the file and its mode, as for the key file).

```yaml
deny:
  hr.employee: [identification_id, ssnid, passport_id, private_street, private_email, bank_account_id]
  hr.payslip.line: [amount, total]
  "*": [password, api_key]       # every model
```

The rules:

- A model name is exact. `*` applies to every model.
- Field names are exact. A trailing `*` is a prefix: `private_*` matches `private_street`.
- A malformed file is a `config` error naming the file and the line, and nothing connects. Malformed means:
  - not a map with only `deny`;
  - a model that is not a string;
  - a field list that is not a list of strings;
  - a key other than `deny`.
- A config without the key has no policy and behaves exactly as today.
- `Odoo::Ops::Config` loads and checks the file when the config loads, so `oom-ops doctor` reports it under `config.field_policy` (`ok` with the number of models and fields, `fail` with the reason).

# F-2: enforcement in `Odoo::Client`

Every `execute_kw` goes through one check before the transport is called. The check must also hold in the daemon client, through a shared function, and nothing an operation does may get round it. Let D be the policy's denied fields for the model, read with the `*` list added.

The check applies to these methods:

- **`read`, `search_read`, `web_read`, `web_search_read`:**
  - An explicit field list that names a field in D is refused.
  - A missing or empty field list is replaced by the model's stored and non-stored field names (from `fields_cached`) minus D. Odoo is never asked for "all fields".
  - A `specification` (`web_read`) is checked key by key, nested ones included.
- **Domains:** a domain anywhere in the call is checked leaf by leaf. Domains appear in `search`, `search_count`, `search_read`, `read_group` and `formatted_read_group`, and the `domain` keyword of any call. A leaf on a field in D is refused.
  - A dotted path is checked hop by hop through the relations in `fields_get`, against the deny list of each hop's model.
  - A leaf on `id` is never denied.
- **`read_group` and `formatted_read_group`:** a `groupby` or aggregate on a field in D is refused. Grouping or summing would let a denied value be inferred.
- **`export_data` and `name_search`:** `export_data` is refused on a model with a non-empty D. `name_search` is allowed; it returns display names, which the policy does not cover, and the POD says so.
- **Writes:** `create` and `write` with a field in D in `vals` are refused. OOM cannot make the before-image of a field it may not read. The plan layer gets this refusal at plan time, because it reads the before-image through the same client.
- **Other methods** pass. OOM cannot know what an arbitrary method returns. The POD and `docs/OPS.md` say so plainly, and that the behaviour files are the list of methods OOM calls.

A refusal is `Odoo::Error` kind `refused`, code `field-denied`. It names:

- the model;
- the field;
- the method;
- the policy file by path.

It never names a value, and it is raised before anything is sent.

`Odoo::Client` also offers `denied_fields($model)`, the list D, so an operation that chooses fields for itself can skip the denied ones instead of being refused. `core.quality` (quality-47, built in parallel) will use it after the merge; don't touch that operation in this piece.

The fields cache is not affected. `fields_get` metadata (names and types) is not a value.

# F-3: attachments and reports

- **Attachments:** `core.fetch` and `core.attach` read `ir.attachment`. A policy may deny `ir.attachment` fields like any model's. With `datas` or `raw` denied, `core.fetch` is refused by the check above, with no special case.
- **Reports:** `core.report` fetches a rendered report, which is not a field read. The policy file may name reports to refuse, as `reports: [hr_payroll.report_payslip, ...]`. `core.report` checks that list itself, and the doctor names it.

# F-4: a summary line in `oom-ops doctor`

A new `info` check, `posture`, in one detail line. It says:

- whether writes are allowed (`allow_writes`);
- how many write operations the config's registry offers, by namespace (`core 18, helpdesk 12, ...`);
- whether an actor is set (`--actor` or `ODOO_OOM_ACTOR`);
- the field policy (`none`, or the file with the number of models and fields denied);
- the transport and whether TLS is verified.

It is the one line to read before pointing an agent at a config. It needs no connection, so add it to the static checks.

# Tests and documentation

- Offline `t/182-fieldpolicy47.t`, on the fake and on a fake daemon client. Cover:
  - every file-format error, and the mode check;
  - each method above, refused and allowed;
  - the no-field-list substitution, with Odoo never asked for all fields (assert on the fake's call log);
  - a domain with `|`, `!` and a dotted path through a many2one to a denied field;
  - grouping and aggregating on a denied field;
  - `export_data`;
  - `create` and `write` refusals at plan time from `core.set` and `core.make`;
  - an arbitrary method passing;
  - `core.fetch` with `datas` denied;
  - `core.report` with a denied report;
  - the same results through the daemon client;
  - the doctor's `config.field_policy` and `posture` lines;
  - a config without a policy behaving exactly as before. This last one must not need any existing test changed.
- Live `t/183-fieldpolicy47-live.t`, gated, on 18 (the ops config) with a policy file written by the test (mode 0600) that denies `res.partner.email` and `ref`:
  - `core.read` of stamped partners without `fields` returns no `email` or `ref` key;
  - with `fields=email`, the read is refused `field-denied`;
  - `core.group` by `email` is refused;
  - `core.set` of `ref` on a stamped partner is refused at plan time;
  - `core.read` of `name` works.

  Record it in `docs/TEST-RESULTS.md`.
- **Docs:**
  - `docs/OPS.md`: a section on the field policy (file, rules, what it covers and what it does not), and the `posture` line under doctor;
  - the doctor POD check list;
  - `docs/AGENT-GUIDE.md`: one paragraph, where it talks about configs, saying an agent should be given a config with a policy on a client's instance;
  - `debian/changelog`: bullets under the open 0.47 entry.

Out of scope: masking values (the policy refuses, it never blanks); per-record rules; display names; a policy shipped by default.
