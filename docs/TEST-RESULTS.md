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

## 2026-10-13 — Odoo 19.0, session transport (0.03)

Same target and config. t/97-integration-session.t: 17/17 - wrong
password is a credential fault; authenticate returns identity and a
session id; a resumed session answers the same uid and identity;
version_info, res.users.read of self, search_read and fields_get over
call_kw; a create is attributed to the session user (create_uid);
destroy, after which the carried id is refused as a session fault.
- Probe, API key as the session password on 19: refused (credential).
  The minted key (scope rpc, no expiry) was refused at common.authenticate
  too, so what 19 expects of an API key over RPC is still open; the
  password path works on both routes. Recorded in MAPPER-SPEC section 9.

## 2026-10-13 — crm.activity actions (0.04), offline only

Verified against the fake Odoo (t/14): brief appended once to the lead
body as a supporting change; edit by summary with before-image and
read-back; done through action_feedback (reported not_verified because
the activity is gone); cancel by summary; holds for no or several
matches; unknown edit fields refused by name. Live on 16 pending: the
CRM module is not on the local 19 demo and the live CRM is the
crm-ops's production instance.
