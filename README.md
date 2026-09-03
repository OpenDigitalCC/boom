# oom — Odoo Object Mapper (Perl)

Perl access to the whole Odoo object tree with as little
pre-knowledge of the schema as possible. Successor to OpusVL's
OpenERP-OOM (assessment: `ANALYSIS.md`; the inherited source is under
`inbox/archive/`). No code generation: the schema comes from the
server at runtime via `fields_get`.

## Status

Milestone 2 — client, model read path, write path
(create/write/unlink/copy with the x2many command grammar), and
credential verification for consumer apps. Record/RecordSet objects
and the behaviour overlay are later milestones.

## Layout

- `lib/Odoo/Client.pm` — session, auth (API key), execute_kw,
  default context, transport-error retry ladder
- `lib/Odoo/Model.pm` — lazy per-model handle: discovery (`fields`,
  `describe`, `selections`, `relations`) and reads (`search`,
  `search_read`, `read`, `all` stable paging, `count`, …)
- `lib/Odoo/Transport/JSONRPC.pm` — default backend, core modules only
- `lib/Odoo/Transport/XMLRPC.pm` — alternative backend
  (XML::LibXML codec); use where a proxy gates `/jsonrpc`
- `lib/Odoo/Commands.pm` — the x2many write-command grammar with
  names and validation (`x2m_create`, `x2m_set`, …) instead of bare
  `[0,0,{…}]` triplets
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

# writes; x2many values through the named command grammar
use Odoo::Commands qw(:all);
my $partner = $odoo->model('res.partner');
my $id = $partner->create({
    name      => 'ACME',
    child_ids => [ x2m_create({ name => 'Billing', type => 'invoice' }) ],
});
$partner->write($id, { child_ids => [ x2m_set([42, 43]) ] });
$partner->unlink($id);
```

## Authenticating end users

An application can use its own service connection to check a person's
Odoo credentials:

```perl
my $uid = $odoo->verify_credentials($login, $secret);   # uid or undef
```

`$secret` is the user's password or any of their Odoo API keys — the
RPC surface accepts either, so no API key is *required*. The
exception is a user with two-factor authentication enabled: Odoo
refuses RPC password logins for them, and they must use an API key.
Transport failures still die, so an unreachable server is never
reported as a wrong password.

## Tests

```bash
prove -l t/          # unit tests, offline
```

The integration tests auto-skip unless `tmp/live-test.conf` exists
(or `ODOO_OOM_TEST_CONF` points elsewhere) — key=value lines: `url`,
`db`, `login`, `api_key_file` or `api_key`, `transport`, `lang`.
`tmp/` is gitignored; keep credentials there or outside the tree.

`t/98-integration-write.t` additionally requires `allow_writes = 1`
in the config, so a read-only target can never be written to by
accident. It cleans up everything it creates, even on failure.

## Licence

Intended licence: the same terms as Perl itself (Artistic /
GPL-1+). The library is an independent client of Odoo's published
external RPC API: it contains no Odoo code, links against nothing
from Odoo, and everything it knows about a schema it asks the server
for at runtime. Communicating with an LGPL-3 program over a network
protocol does not make a client a derivative work, so Odoo's licence
places no constraint here. (The predecessor OpenERP-OOM shipped under
the Perl terms on the same basis.) The archived Cygnus/Aquarius trees
are under an OpusVL IP-assignment schedule and remain
reference-for-intent only — no code from them is, or may be, copied
into this tree.

## Dependencies

Perl ≥ 5.36. Debian packages only: everything used is core
(HTTP::Tiny, JSON::PP) or already installed (XML::LibXML,
IO::Socket::SSL for https).
