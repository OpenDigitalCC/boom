---
title: "oom-ops doctor"
subtitle: "One call that says whether this config can do what it claims, and what is wrong when it cannot"
brand: plain
---

# Where this comes from

Setting up a site against OOM today means reading a refusal at a time: a missing key file, a CA not trusted, a wrong database name, a profile that does not validate, a behaviour file inherited with a warning, an administrator without an email address. `core.check` answers part of this when asked for a pack. `doctor` answers all of it, for a config, in one report, without writing anything. Read `bin/oom-ops`, `Odoo::Ops::Config`, `Odoo::Ops::Credential`, `Odoo::Ops::Context`, `Odoo::Ops::Core::Check`, `Odoo::Ops::Profile`, `Odoo::Ops::Behaviour`, `Odoo::Transport` (http_client), `docs/USAGE.md`.

# What it checks, in order, stopping at a failure only when nothing after it can run

Each check reports `ok`, `warn` or `fail` with one line a person acts on, and the report ends with a summary line and an exit code (0 all ok, 1 warnings, 2 a failure).

1. Config: the file parses, every key is known (the config refuses unknown keys already - report it as a check), `url` well-formed, `db`, `login` present, `runs_dir` exists and is writable, `allow_writes` stated (warn when absent: reads only).
2. Credential: the key or password file exists, is a regular file, mode 0600 or stricter, not empty, not group/world readable; a `session` in a file is refused; `json2_key_file` the same when present.
3. TLS: `ssl_ca_file` exists and parses as a certificate (`openssl x509 -noout` through a pipe is acceptable only if `openssl` is present - otherwise read the PEM header); the server's certificate chain verifies against it (one HTTPS request); report the certificate's subject and expiry (warn under 14 days).
4. Reachability: `common.version` answers; series parsed; `/web/login` answers 200 (the proxy routes this host); clock skew between the server and here (from the HTTP `Date` header, warn over 60 seconds).
5. Authentication: the login and key authenticate (`verify_credentials`); the uid; the user's name and email (warn when the email is empty - the behaviour files say what that breaks); the user's groups of interest (`base.group_system`, `base.group_user`, `base.group_portal`); whether the transport named in the config is served on this series (`json2` on 19 only, from MAPPER-SPEC).
6. Database: the configured `db` is the one served (the session transport's `db` in its identity, or `res.company` readable); `LIST_DB` closed or open (a `db/list` call refused is the good case - say so).
7. Profiles and behaviours: for every pack under `profiles/` (crm, stock), `validate` against the server: fields missing by name, "using N" warnings; for every behaviour file of the pack's models, its warnings; the behaviour probes (`acting_user_email`, `module:*`) as `core.check` runs them.
8. Modules of interest: installed state of `crm sale_management account stock hr_expense portal product_expiry base_vat mail` - informational.
9. Write readiness (only when `allow_writes = 1`): a `res.partner` create inside a transaction is not available over RPC, so instead: `ir.config_parameter` read of `web.base.url` and `mail.catchall.domain` (warn when `web.base.url` differs from the config's host - mails will carry the wrong links), outgoing mail server present (`ir.mail_server` count, warn when none), the acting user's `notification_type`.
10. Runs: the newest run under `runs_dir`, its state, and whether its instance matches this config.

# Shape

`oom-ops doctor --conf C [--json]`: the human form is one line per check, prefixed `ok`, `warn`, `fail`; `--json` is `{ checks: [ { name, status, detail } ], summary, series, uid }`. Implement as `Odoo::Ops::Core::Doctor` (a read operation `core.doctor`, so it also runs through `oom-ops run core.doctor`, whose scope names what it reads) plus the CLI subcommand that formats it and sets the exit code. A check that cannot run because of an earlier failure is reported `skipped` with the reason.

# Tests and documentation

`t/37-doctor.t` offline: a temp config with each fault in turn (missing key file, 0644 mode, bad CA path, unknown key, read-only), the fake answering the live checks, the summary and exit code; the JSON shape. Live: run it against 16 and 19 and paste the human output into TEST-RESULTS (no secrets appear in it - assert that in the offline test by grepping the output for the key's value). `docs/USAGE.md` (a "first thing to run" paragraph), `docs/OPS.md`, the 0.09 changelog bullet (open `0.09 UNRELEASED` at the top if absent).

# Out of scope

Fixing anything, writing anything, probing instances other than the config's.
