# oom — Odoo Object Mapper (Perl)

**Applies:** rules/bash.md, rules/git.md, rules/perl.md, rules/tests.md, rules/packaging-debian.md

Perl library giving apps runtime, introspection-first access to Odoo
models over JSON-RPC or XML-RPC. See `README.md` for the API and
`ANALYSIS.md` for the design rationale and the assessment of the
inherited OpusVL source (archived under `inbox/archive/`).

- **Public repository** (github.com/OpenDigitalCC/boom, SHA-256). No
  client, customer or private host names, client data or client-specific
  documents in any tracked file or commit message; use generic examples
  (`example.com`, Contoso). Client material belongs in that client's
  project folder. The owner pushes; agents do not.
- Plain packages + signatures, no Moose/Moo (rules/perl.md).
- Transports die with `Odoo::Error`; only kind `transport` retries.
- Never log or echo API keys; live test config lives in `tmp/`
  (gitignored).
- Wrappers under `scripts/`, run as `./scripts/<name>` (one allow rule
  covers them; no env prefixes, pipes or `cd` around them):
  `run-tests.sh [--summary]` (offline suite), `live-proof.sh [16]`
  (t/83 + t/85 live), `live-series.sh <S>` (the whole live suite),
  `worktree-add.sh <name>` / `worktree-merge.sh <name>` /
  `worktree-rm.sh <name>` (spec-driven agent builds; merge resolves
  append-only conflicts with `keep-both.pl` and `changelog-fix.pl`,
  then `worktree-merge.sh --finish <name>` commits), `commit.sh
  [path...]` (message from `tmp/commit-msg.txt`), `build-deb.sh`,
  `check-deb.sh` (clean-container install), `release.sh` (close the
  changelog, bump every `$VERSION`, build, check; then commit by hand).
- Offline suite: `./scripts/run-tests.sh` (any cwd). Ops and CRM tests
  run against the in-memory `t/lib/Odoo/Test/FakeOdoo.pm`; keep it
  faithful to Odoo (booleans, domains) — it has caught real bugs.
- The operations layer (`Odoo::Ops`, `bin/oom-ops`, `docs/OPS.md`) is
  used by hand from `/srv/projects/crm-ops/` against a **live
  production CRM**; that folder's CLAUDE.md governs the data. Tool
  changes happen here, never there.
- `docs/MAPPER-SPEC.md` grows with each verified behaviour (tag each
  claim tested/source/live/design); it is SM747's mapper seam and is
  filed only when the owner says so.
- Live testing runs (when its key is present - the key file named in
  `tmp/live-test.conf` was absent on 2026-09-28) against the reference clone
  db with the `integration-user` user — read-only calls only unless the
  user says otherwise. The write-path integration test
  (`t/98-integration-write.t`) only runs when the live config sets
  `allow_writes = 1`; never add that line to a config pointing at a
  production or read-only instance.
