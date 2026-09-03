# oom — Odoo Object Mapper (Perl)

Perl access to the whole Odoo object tree with as little
pre-knowledge of the schema as possible. Successor to OpusVL's
OpenERP-OOM (assessment: `ANALYSIS.md`; the inherited source is under
`inbox/archive/`). No code generation: the schema comes from the
server at runtime via `fields_get`.

## Status

Milestone 1 — client + model read path. Write path, RecordSet
mutation grammar and record objects are later milestones.

## Layout

- `lib/Odoo/Client.pm` — session, auth (API key), execute_kw,
  default context, transport-error retry ladder
- `lib/Odoo/Model.pm` — lazy per-model handle: discovery (`fields`,
  `describe`, `selections`, `relations`) and reads (`search`,
  `search_read`, `read`, `all` stable paging, `count`, …)
- `lib/Odoo/Transport/JSONRPC.pm` — default backend, core modules only
- `lib/Odoo/Transport/XMLRPC.pm` — alternative backend
  (XML::LibXML codec); use where a proxy gates `/jsonrpc`
- `lib/Odoo/Error.pm` — typed exceptions; only `transport` errors
  are retried

## Quick start

```perl
use Odoo::Client;

my $odoo = Odoo::Client->new(
    url          => 'https://example.odoohost.net',
    db           => 'example-db',
    login        => 'integration-user',
    api_key_file => '/path/to/key',
    transport    => 'xmlrpc',
    context      => { lang => 'en_GB' },
);

my $so = $odoo->model('sale.order');          # nothing pre-declared
say for $so->field_names;                     # live schema
my $rows = $so->search_read([['state','=','sale']],
                            ['name','partner_id'], limit => 10);
```

## Tests

```bash
prove -l t/          # unit tests, offline
```

The integration test auto-skips unless `tmp/live-test.conf` exists
(or `ODOO_OOM_TEST_CONF` points elsewhere) — key=value lines: `url`,
`db`, `login`, `api_key_file` or `api_key`, `transport`, `lang`.
`tmp/` is gitignored; keep credentials there or outside the tree.

## Dependencies

Perl ≥ 5.36. Debian packages only: everything used is core
(HTTP::Tiny, JSON::PP) or already installed (XML::LibXML,
IO::Socket::SSL for https).
