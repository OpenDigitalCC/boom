# oom — Odoo Object Mapper (Perl)

**Applies:** rules/bash.md, rules/git.md, rules/perl.md, rules/tests.md, rules/packaging-debian.md

Perl library giving apps runtime, introspection-first access to Odoo
models over JSON-RPC or XML-RPC. See `README.md` for the API and
`ANALYSIS.md` for the design rationale and the assessment of the
inherited OpusVL source (archived under `inbox/archive/`).

- Plain packages + signatures, no Moose/Moo (rules/perl.md).
- Transports die with `Odoo::Error`; only kind `transport` retries.
- Never log or echo API keys; live test config lives in `tmp/`
  (gitignored).
- Live testing runs against the reference clone db with the
  `integration-user` user — read-only calls only unless the
  user says otherwise. The write-path integration test
  (`t/98-integration-write.t`) only runs when the live config sets
  `allow_writes = 1`; never add that line to a config pointing at a
  production or read-only instance.
