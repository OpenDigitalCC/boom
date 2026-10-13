# Test results

One section per run (TEST-PLAN).

## 2026-10-13 — Odoo 19.0, local odoo-cluster (demo.localhost, writes allowed)

Target: the odoo-cluster dev instance on this host, Odoo 19.0 (OCB
19.0 at 2026-09-23, doodba image), behind Caddy with an internal CA
(`ssl_ca_file`), JSON-RPC, `admin` by password in the key file,
`allow_writes = 1`. Config: `tmp/live-local19.conf`. OOM 0.02 at the
commit that follows this entry.

- S1 read path (t/99): PASS after making the test schema-aware:
  `res.partner.date` does not exist on 19 (V-new).
- S2 write path (t/98): PASS after two findings: `copy` returns a
  list of ids on 19 (library now returns one id for one id on every
  series); writing plain text to the html field `comment` reads back
  as `<p>updated</p>` (the test now writes the char field `ref` and
  only checks the html text survives).
- `/jsonrpc` is still served on 19; `common.version` reports 19.0.
- Not covered here: the crm profile and packs (the CRM module is not
  installed on the demo database); series 16 remains the reference clone,
  read-only.
