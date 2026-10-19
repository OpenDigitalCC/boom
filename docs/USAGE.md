# OOM — configuration and usage guide

How to install, configure and use the Odoo Object Mapper from a Perl
application. The API reference lives in the module POD
(`perldoc Odoo::Client`, `Odoo::Model`, `Odoo::Record`,
`Odoo::RecordSet`, `Odoo::Commands`, `Odoo::Error`); this guide is
the operational picture.

An AI agent starts with `docs/AGENT-GUIDE.md` (installed as
`/usr/share/doc/libodoo-oom-perl/AGENT-GUIDE.md`; `oom-ops guide` prints its
path): the loop, the errors, undo and the mailshot, written for an agent.

## Install

Preferred: the Debian package.

```bash
apt install ./libodoo-oom-perl_*.deb                       # the mapper, the operations layer, oom-ops
apt install ./libodoo-oom-perl_*.deb ./odoo-oom-tools_*.deb  # and the workflow tools: oom-accounts, oom-mailshot
```

The tools are a second package from the same source, `odoo-oom-tools`; it
needs the library package of the same version and nothing else. It declares
Breaks and Replaces on the library packages that held `oom-accounts`, so install
both together.

Everything else it needs is core Perl (HTTP::Tiny, JSON::PP,
Time::Piece) or a stock Debian package (libxml-libxml-perl,
libio-socket-ssl-perl) — the package declares them. `libcpanel-json-xs-perl`
is recommended, not required: OOM decodes with it when it is installed and
with JSON::PP when it is not. From a checkout
instead: `PERL5LIB=/path/to/oom/lib`.

## Odoo-side setup

The application should own a dedicated Odoo user (a service account,
e.g. `integration-user`), with the least group membership that
covers the models it touches, and an **API key** created under
Preferences → Account Security. Key handling rules:

- store the key in its own file, mode 0600, outside any docroot and
  outside version control (this project keeps live keys under `tmp/`,
  which is gitignored);
- point the client at the file (`api_key_file`) rather than pasting
  the key into config that gets copied around;
- the library never logs the key and never includes it in error
  messages.

A user's password also works on the wire for Odoo ≤ 18, but keys are
the right default: revocable, per-integration, and 2FA-proof. From
the 19 series Odoo expects keys for RPC.

## Signing in as a person: the session transport

Where a service account uses a key on every call, a person signs in
once and the application carries their session:

```perl
use Odoo::Transport::Session;
my $t  = Odoo::Transport::Session->new( url => $url );     # + ssl_ca_file etc.
my $id = $t->authenticate( $db, $login, $password );       # identity: uid, login, name, lang, tz, companies
my $sid = $t->session_id;                                  # opaque; keep it in the person's cookie

# on a later request: resume, no login or key needed
my $t2   = Odoo::Transport::Session->new( url => $url, session => $sid );
my $odoo = Odoo::Client->new( url => $url, db => $db, transport => $t2 );
$odoo->model('sale.order')->search_read(...);              # attributed to that person
$odoo->session_identity;                                   # who this is
$t2->destroy;                                              # sign out at Odoo
```

An expired or destroyed session dies as a fault with
`is_session_expired`; a refused login with `is_invalid_credential`.
Both are the application's cue to show a sign-in, not a generic
error. Under the operations layer, pass `credential => 'session'` and
`session => $sid` to `Odoo::Ops::Config->new` (in memory; a config
file may not carry a session).

A user with Odoo's two-factor authentication is signed in in two steps.
`authenticate` answers `{ second_factor => 'totp', pending => 1 }` and keeps
the half-open session; the application asks the person for their authenticator
code and calls `complete_totp`:

```perl
my $r = $t->authenticate( $db, $login, $password );
if ( $r->{pending} ) {
    my $sid = $t->session_id;                      # carry it, with the pending flag, to the next request
    my $t3  = $t->resume_pending( session => $sid );
    my $id  = $t3->complete_totp( $code, remember => 1 );   # the identity; $id->{trusted_device} if remembered
}
```

A wrong code dies as `is_wrong_code` (category `second-factor`) and the pending
sign-in stays open for another try. A later `authenticate( ..., trusted_device
=> $value )` skips the code while Odoo still trusts the device. OPS.md, "Two-factor
sign-in through the session transport", has the whole account.

## Worked use cases

`t/95-usecases.t` is a runnable, live walk through the headless-ERP
shapes on a disposable Odoo (`usecases = 1` in the live config): a
CRM lead with a scanned business card and a chatter note; a basket
as a draft sale order through confirmation, invoice and payment; an
expense from a receipt photo to submission; a portal customer signing
in over the session transport and maintaining their own address
(verified identity, change applied through the service connection,
as Odoo's own portal does). Each creates what it needs through the
mapper; read it as the pattern book for an application.

## First thing to run: `oom-ops doctor`

Before the first operation against a new config, and whenever one
starts refusing, run `oom-ops doctor --conf site.conf`. It reports the
config, the key file's mode, the TLS chain, whether the server answers
and which series it is, whether the login authenticates, the profiles
and behaviours, the installed modules and the newest run, one line per
check (`ok`, `warn`, `fail`, `skipped`), and exits 0, 1 for warnings or
2 for a failure. It writes nothing and fixes nothing; `--json` gives the
same report for a script. See `docs/OPS.md` for the checks.

## What `oom-ops` prints

`oom-ops --help` lists the commands; `oom-ops <command> --help` needs no
config. `oom-ops list` names the operations and `oom-ops describe <op>`
gives an operation's parameters (the `--set` keys of `run`), the buckets
a plan of it sorts rows into and the holds that wait for a person.
`oom-ops run <op> --conf site.conf --set k=v` of a write prints the plan
as `will write`, `skip` and `hold` with counts, the plan's notes, the
held rows with their reasons, and the commands to approve and apply it;
with nothing to write it says `nothing to apply` and prints neither.
`--check` plans without recording a run; `--json` prints the summary as
one object for a script. `apply` prints what was made (`created`,
`written`, `unlinked`: model and ids) and `--json` the whole result. A
read prints its rows first and its `fields` block only with `--schema`.
`oom-ops withdraw --run ID` ends a run you will not apply;
`oom-ops runs close --run ID --reason T` ends a failed run you will not
finish, and nothing goes to Odoo; `oom-ops runs` filters by `--actor` and `--record model:id`. An error
prints as `oom-ops: kind/code: message` then `fix: ...`; with `--json` as
`{ "error": { kind, code, message, fix } }`. Exit: 0 ok, 1 refused or
failed, 2 usage, 3 apply stopped before the end. The full account is in
`docs/OPS.md`, section "What the command line prints".

## What runs on this instance: `oom-ops matrix`

`oom-ops matrix --conf site.conf --json` lists every operation, transport,
tool and feature with its grade on the series the instance runs (`live`,
`source`, `refused`, `n/a`, `not-probed`) and the evidence; an agent reads
it before choosing what to call. Without `--json` it prints the table.

## Configuring the client

```perl
use Odoo::Client;

my $odoo = Odoo::Client->new(
    # required
    url          => 'https://erp.example.net',
    db           => 'example-db',
    login        => 'my-service-user',
    api_key_file => '/etc/myapp/odoo.key',   # or api_key => '...'

    # optional (defaults shown)
    transport => 'jsonrpc',        # or 'xmlrpc', 'json2' (19+), or a transport object
    timeout   => 120,              # seconds per HTTP request
    ssl_ca_file => undef,          # a private CA to trust (peer verification stays on)
    ssl_verify  => 1,              # 0 only in a lab
    retries   => [0, 2, 5, 15],    # sleep before each attempt
    context   => {},               # merged into every call
    overlay   => undef,            # behaviour-class namespace
);
```

Guidance per option:

- **transport** — both speak the same `execute_kw` surface; pick per
  deployment. `jsonrpc` runs on core modules and matches Odoo's
  direction of travel. Some proxied hosts gate
  `/jsonrpc` while leaving `/xmlrpc/2/` open — if every call fails
  with an HTML page in the transport error, switch to `xmlrpc`.
  `json2` speaks Odoo 19's `/json/2`: the credential is an API key
  (a password is refused), the database goes in a header, and the
  transport turns `execute_kw`'s positional arguments into the
  keyword names the route wants for the methods this library uses.
  Any other method may pass its ids positionally and the rest as
  keywords (`$model->call($method, [$ids], key => value)`); an
  argument it cannot name is refused by method name, never guessed.
  It refuses a server older than 19 before a credential is sent.
- **context** — set `{ lang => 'en_GB' }` (or the site language; on
  Odoo 18 the code must be an installed language or every call is
  refused with "Invalid language code") so
  translated fields come back consistently; add `tz` if you read
  datetimes for display. A call-site `context` merges over this,
  call-site keys winning.
- **retries** — each entry is a sleep before one attempt. Only
  *transport* errors (connection refused, proxy page, 5xx) walk the
  ladder; server faults surface immediately. `[0]` disables retries
  for interactive use.
- **overlay** — see "Behaviour overlay" below.

Authentication is lazy: the first real call authenticates and caches
the uid. `$odoo->version` works unauthenticated;
`$odoo->server_series` gives the major series (16, 17, …) for the
rare version-conditional.

## Reading

```perl
my $partner = $odoo->model('res.partner');   # handle; no RPC yet

# discovery - the schema comes from the server, live
my @names = $partner->field_names;
my $meta  = $partner->describe('type');      # type/string/help/required/...
my $sel   = $partner->selections('type');    # [[value, label], ...]
my $rels  = $partner->relations;             # field => {type, relation}

# sets and rows
my $ids  = $partner->search([['is_company', '=', 1]], limit => 10);
my $n    = $partner->count([['customer_rank', '>', 0]]);   # search_count is the same call
my $rows = $partner->search_read([['is_company', '=', 1]],
                                 ['name', 'city'], limit => 10);
my $all  = $partner->all([['active', '=', 1]], ['name']);  # id-paged walk

# records
my $rec = $partner->browse($id);             # free; loads on first touch
say $rec->name;
say $rec->parent_id->name if $rec->parent_id;         # many2one
say $_->name for $rec->child_ids->records;            # x2many, one read
my $order = $odoo->model('sale.order')->find([['name', '=', 'S01603']]);
say $order->dt('date_order')->ymd if $order;          # Time::Piece, UTC
```

An id that was a Perl hash key is a string, and Odoo answers a string id for a
many2one with no rows and no error (`parent_id = "12"`: observed on 16, 18 and
19; for `id in ["12"]` Odoo reads the strings as numbers), so a domain is sent
with its ids as numbers: in a leaf on `id` (or a path ending
`.id`) or on a many2one, one2many or many2many field, a value that is a string
of digits, alone or in a list, goes as an integer, and a string that is not
digits in a list for such a field, or for `id`, is refused `usage`, naming the
field and the value. The field's type is read from `fields_get`. A many2one
compared with `=` or `!=` to text that is not digits is left for Odoo to match
by name. The same holds for the `ids` of a plan's `write`, `unlink` and `call`
changes.

What loads when: a record's first touch reads the model's
`default_fields` — stored scalar and many2one fields. Binary,
x2many and non-stored computed fields load individually the moment
something asks for them. This keeps reads cheap and, just as
important, keeps restricted users working: computing a gated field or
resolving an x2many into a forbidden comodel raises an access error
in Odoo, so those only ever happen for fields your code actually
touched. Narrow further with `fields => [...]` on
`browse`/`find`/`search_rs` when you know what you need.

## Writing

```perl
use Odoo::Commands qw(:all);

my $id = $partner->create({
    name      => 'ACME Ltd',
    child_ids => [ x2m_create({ name => 'Billing', type => 'invoice' }) ],
});
$partner->write($id, { comment => 'via OOM' });
$partner->unlink($id);

# or record-style, dirty-tracked
my $rec = $partner->create_record({ name => 'ACME Ltd' });
$rec->comment('via OOM');
$rec->parent_id($other_record);          # Record or id
$rec->child_ids([42, 43]);               # collapses to one x2m_set
$rec->save;                              # writes only what changed
```

Rules of the road:

- x2many values are command triplets; build them with
  `Odoo::Commands` (`x2m_create`, `x2m_update`, `x2m_delete`,
  `x2m_unlink`, `x2m_link`, `x2m_clear`, `x2m_set`). A record
  accessor also takes a plain list of ids/Records and turns it into
  one `x2m_set`; mixing ids with triplets is refused as ambiguous.
- to empty a field, write `undef` — it reaches the server as
  false/null, which is Odoo's empty value. An empty char, text, html, date,
  datetime, selection, binary or many2one reads as `undef` in return (a
  string `"0"` is a value); a boolean reads `1` or `0`.
- server actions (button methods, wizards) go through the escape
  hatch: `$model->execute('action_confirm', [[$id]])`.

## Authenticating end users

```perl
my $uid = $odoo->verify_credentials($login, $secret);  # uid or undef
```

For apps that let people log in with their Odoo credentials. Password
or API key both verify on Odoo ≤ 18; users with 2FA enabled, and all
users from the 19 series, need an API key. A transport failure still
dies, so an unreachable server is never reported as a wrong password.

## Behaviour overlay

Keep business methods in hand-written classes, discovered by
convention:

```perl
my $odoo = Odoo::Client->new(..., overlay => 'MyApp::Odoo');

package MyApp::Odoo::SaleOrder;      # <- sale.order records find this
sub outstanding_lines ($self) {
    grep { $_->qty_delivered < $_->product_uom_qty }
        $self->order_line->records;
}
```

Model names camelize by dot and underscore (`sale.order.line` →
`SaleOrderLine`). Overlay methods win over field accessors; a
shadowed field stays reachable via `get`/`set`. Models without an
overlay class give plain records.

## Error handling

Every failure dies with an `Odoo::Error` that stringifies to its
message:

```perl
my $ok = eval { $partner->write($id, \%vals); 1 };
if (!$ok) {
    my $err = $@;
    if ($err->is_fault)     { ... }   # the server said no - do not retry
    if ($err->is_transport) { ... }   # never got an answer - already retried
}
```

`fault` covers access errors, validation errors, bad domains;
`transport` covers everything where no usable answer arrived (these
walked the retry ladder first); `usage`/`config` are raised before
any network traffic for caller mistakes.

## Operational notes

- **Permissions**: per-model introspection (`fields_get`) needs no
  special rights; whole-tree discovery (`$odoo->models`) reads
  `ir.model`, which many deployments restrict to admin groups — treat
  it as best-effort.
- **Bulk work**: `all()` pages on `id >` so walks stay stable under
  concurrent writes; `RecordSet` loads its rows in one read.
- **Versions**: 16 is the proven baseline; the cross-series test
  plan for 16 → 20 is `docs/TEST-PLAN.md`. Known handled delta:
  `name_get` removal in 17 (transparent `display_name` fallback).
