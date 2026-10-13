use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use MIME::Base64 ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Ops::Credential;
use Odoo::Ops::Source;
use Odoo::Ops::Source::Lazysite;

my $tmp  = tempdir( CLEANUP => 1 );
my $json = JSON::PP->new->utf8->canonical;
sub spew ($path, $text, $mode = 0644) { open my $fh, '>:utf8', $path or die $!; print {$fh} $text; close $fh; chmod $mode, $path }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

# --- a fake manager API: data-export per table from fixtures -----------------------
# Like t/15's FakeHTTP: records every post, answers from a script. No network.
package FakeSite {
    sub new ($class, %tables) { bless { tables => \%tables, posts => [], flaky => 0, down => {} }, $class }
    sub posts ($self) { $self->{posts} }
    sub post ($self, $url, $opts) {
        push @{ $self->{posts} }, { url => $url, headers => $opts->{headers} };
        my ( $action, $table ) = $url =~ /action=([^&]+)&table=([^&]+)\z/ or return { success => 0, status => 400, reason => 'Bad', headers => {}, content => '' };
        return { success => 0, status => 599, reason => 'Internal Exception', headers => {}, content => 'Could not connect' }
            if $self->{down}{$table} || ( $self->{flaky}-- > 0 );
        return { success => 1, status => 200, reason => 'OK', headers => {}, content => '{"ok":false,"error":"table \'' . $table . '\' is not readable by this partner"}' }
            if $table eq 'forbidden';
        return { success => 0, status => 401, reason => 'Unauthorized', headers => {}, content => '{"ok":false,"error":"bad token"}' }
            if $self->{reject};
        return { success => 1, status => 302, reason => 'Found', headers => { location => 'https://elsewhere.example/' }, content => '' }
            if $table eq 'moved';
        return { success => 1, status => 200, reason => 'OK', headers => {}, content => '{"ok":true,"rows":' . JSON::PP->new->utf8->encode( $self->{tables}{$table} // [] ) . '}' }
            if $action eq 'data-export';
        return { success => 0, status => 404, reason => 'Not Found', headers => {}, content => '' };
    }
}

# --- the credential kind --------------------------------------------------------------
spew( "$tmp/tok.json", '{"partner":"claude-code","token":"s3cr3t","expires":"2099-01-01T00:00:00Z"}', 0600 );
my $c = Odoo::Ops::Credential->lazysite_token("$tmp/tok.json");
is_deeply( [ @{$c}{qw(partner token)} ], [ 'claude-code', 's3cr3t' ], 'lazysite_token reads partner and token' );
spew( "$tmp/open.json", '{"partner":"p","token":"t"}', 0644 );
like( caught { Odoo::Ops::Credential->lazysite_token("$tmp/open.json") }, qr/mode 0644.*deny group and other/, 'a readable token file is refused' );
spew( "$tmp/old.json", '{"partner":"p","token":"hush","expires":"2020-01-01T00:00:00Z"}', 0600 );
my $e = caught { Odoo::Ops::Credential->lazysite_token("$tmp/old.json") };
like( $e, qr/old\.json has expired \(2020-01-01T00:00:00Z\).*rotation is not done here/, 'an expired token is a refusal naming the file' );
unlike( "$e->{message}", qr/hush/, 'the token is not in the message' );
spew( "$tmp/epoch.json", '{"partner":"p","token":"t","expires":1000}', 0600 );
like( caught { Odoo::Ops::Credential->lazysite_token( "$tmp/epoch.json", now => 2000 ) }, qr/has expired/, 'expires may be epoch seconds' );
is( ref Odoo::Ops::Credential->lazysite_token( "$tmp/epoch.json", now => 500 ), 'HASH', 'and an epoch in the future passes' );
spew( "$tmp/notoken.json", '{"partner":"p"}', 0600 );
like( caught { Odoo::Ops::Credential->lazysite_token("$tmp/notoken.json") }, qr/has no token/, 'a missing token is named' );
spew( "$tmp/offset.json", '{"partner":"p","token":"t","expires":"2026-10-14T10:00:00+01:00"}', 0600 );
is( ref Odoo::Ops::Credential->lazysite_token( "$tmp/offset.json", now => 1_791_966_000 ), 'HASH', 'a zone offset is honoured (09:00Z not yet reached at 08:20Z)' );
like( caught { Odoo::Ops::Credential->lazysite_token( "$tmp/offset.json", now => 1_791_972_000 ) }, qr/has expired/, 'and reached after it' );

# --- the HTTP in one place -------------------------------------------------------------
{
    my $site = FakeSite->new( things => [ { id => 1, v => 'a' }, { id => 2, v => 'b' } ] );
    my $api  = Odoo::Ops::Source::Lazysite->new( api => 'https://site.example/cgi-bin/manager-api.pl', credential => $c, http => $site, retries => [ 0, 0, 0 ] );
    is( scalar @{ $api->rows('things') }, 2, 'rows returns the table' );
    $api->rows('things');
    is( scalar @{ $site->posts }, 1, 'a table is fetched once' );
    my $p = $site->posts->[0];
    is( $p->{url}, 'https://site.example/cgi-bin/manager-api.pl?action=data-export&table=things', 'POST api?action=data-export&table=NAME' );
    is( $p->{headers}{Authorization}, 'Basic ' . MIME::Base64::encode_base64( 'claude-code:s3cr3t', '' ), 'Basic partner:token' );

    $e = caught { $api->rows('forbidden') };
    ok( $e && $e->isa('Odoo::Error') && $e->is_fault && $e->fault_category eq 'lazysite', 'ok:false is a fault of category lazysite' );
    like( $e->{message}, qr/data-export 'forbidden' refused: table 'forbidden' is not readable/, 'carrying the site\'s own words' );
    my $n = @{ $site->posts };
    caught { $api->rows('forbidden') };
    is( @{ $site->posts } - $n, 1, 'a refusal is not retried' );

    $site->{flaky} = 2;
    is( scalar @{ $api->rows('other') }, 0, 'a transient failure is retried and then succeeds' );
    $site->{down}{dead} = 1;
    $n = @{ $site->posts };
    $e = caught { $api->rows('dead') };
    ok( $e && $e->is_transport, 'a transport failure that outlasts the ladder is kind transport' );
    is( @{ $site->posts } - $n, 3, 'after one attempt per step of the ladder' );
    $e = caught { $api->rows('moved') };
    ok( $e && $e->is_refused, 'a redirect is refused' );
    $site->{reject} = 1;
    $e = caught { $api->rows('fresh') };
    like( $e, qr/HTTP 401: bad token.*may have expired/, 'a 401 names the status and the site\'s reason' );
    unlike( "$e->{message}", qr/s3cr3t/, 'the token is not in the message' );
    like( caught { $api->rows('bad name') }, qr/table name is required/, 'a table name is restricted' );
    like( caught { Odoo::Ops::Source::Lazysite->new( api => 'ftp://x', credential => $c ) }, qr/must be an https/, 'api must be an http(s) URL' );
}

# --- the reader in a mapping ------------------------------------------------------------
spew( "$tmp/portal.json", '{"partner":"claude-code","token":"s3cr3t","expires":"2099-01-01T00:00:00Z"}', 0600 );
sub mapping_text ($reader_extra, $fields) {
    return "source: recon-portal\ntarget: stock.dispatch-rows\nreader:\n  kind: lazysite-table\n  api: https://site.example/manager-api\n  credential: portal\n$reader_extra\nfields:\n$fields";
}
sub load_mapping ($text, $site) { spew( "$tmp/m.yaml", $text ); return Odoo::Ops::Source->load( "$tmp/m.yaml", http => $site, retries => [0] ) }

my $so = [
    { so => 'S00123', status => 'ready', customer => 'Acme' },
    { so => 'S00124', status => 'ready', customer => 'Beta' },
    { so => 'S00125', status => 'draft', customer => 'Gamma' },
    { so => 'S00126', status => 'ready', customer => 'Delta' },
];
{
    my $site = FakeSite->new( recon_so => $so );
    my $src  = load_mapping( mapping_text( "  table: recon_so\n  key: so", "  customer: { from: customer }\n  status: { from: status }\n" ), $site );
    my $rows = $src->rows;
    is_deeply( [ map { $_->{key} } @$rows ], [qw(S00123 S00124 S00125 S00126)], 'the reader returns every row, keyed by the key column' );
    is( $rows->[0]{values}{customer}, 'Acme', 'mapped like any other reader' );

    $src  = load_mapping( mapping_text( "  table: recon_so\n  key: so\n  where: { status: ready }", "  customer: { from: customer }\n" ), $site );
    is_deeply( [ map { $_->{key} } @{ $src->rows } ], [qw(S00123 S00124 S00126)], 'where keeps the rows that equal' );
    $src  = load_mapping( mapping_text( "  table: recon_so\n  key: so\n  where: { status: [draft, ready], customer: Beta }", "  customer: { from: customer }\n" ), $site );
    is_deeply( [ map { $_->{key} } @{ $src->rows } ], ['S00124'], 'where takes a list as any-of, and several columns together' );

    $src = load_mapping( mapping_text( "  table: forbidden\n  key: so", "  x: { from: so }\n" ), $site );
    $e = caught { $src->rows };
    ok( $e && $e->is_fault && $e->fault_category eq 'lazysite', 'ok:false through the reader raises the lazysite fault' );
    $src = load_mapping( mapping_text( "  table: recon_so\n  key: nokey", "  x: { from: so }\n" ), $site );
    like( caught { $src->rows }, qr/key column 'nokey' is not in table 'recon_so' \(columns: customer, so, status\)/, 'a key column that is not there is named' );
}

# refusals at load
for my $inline (qw(token partner password)) {
    like( caught { load_mapping( mapping_text( "  table: t\n  $inline: x", "  x: { const: 1 }\n" ), FakeSite->new ) },
        qr/reader\.$inline inline is refused/, "an inline $inline refuses at load" );
}
like( caught { load_mapping( mapping_text( "  table: t", "  x: { const: 1 }\n" ) =~ s/  credential: portal\n//r, FakeSite->new ) }, qr/needs credential/, 'a missing credential refuses at load' );
like( caught { load_mapping( mapping_text( "  table: t\n  also: { 1x: a }", "  x: { const: 1 }\n" ), FakeSite->new ) }, qr/also name '1x'/, 'an also name must be a plain word' );
{
    spew( "$tmp/loose.json", '{"partner":"p","token":"t"}', 0666 );
    my $text = mapping_text( "  table: t", "  x: { const: 1 }\n" ) =~ s/credential: portal/credential: loose/r;
    my $src = load_mapping( $text, FakeSite->new );
    like( caught { $src->rows }, qr/loose\.json is mode 0666/, 'a loose credential file refuses when the reader runs' );
    spew( "$tmp/m.yaml", mapping_text( "  table: t", "  x: { const: 1 }\n" ) =~ s/credential: portal/credential: nonesuch/r );
    like( caught { Odoo::Ops::Source->load( "$tmp/m.yaml", http => FakeSite->new )->rows }, qr/cannot stat lazysite_token credential .*nonesuch\.json/, 'a credential that is not there is named' );
}

# --- the joined read: the stock.dispatch input from four tables ---------------------------
my %tables = (
    recon_so => $so,
    recon_question => [
        { qid => 'Q1', sale_order => 'S00123', delivery => 'WH/OUT/00001', product_code => 'C40', qty => '120', kind => 'undispatched' },
        { qid => 'Q2', sale_order => 'S00123', delivery => 'WH/OUT/00001', product_code => 'P30', qty => '10',  kind => 'undispatched' },
        { qid => 'Q3', sale_order => 'S00123', delivery => 'WH/OUT/00001', product_code => 'X99', qty => '4',   kind => 'dispatched' },
        { qid => 'Q4', sale_order => 'S00124', delivery => 'WH/OUT/00002', product_code => 'C40', qty => '5',   kind => 'undispatched' },
        { qid => 'Q5', sale_order => 'S00125', delivery => 'WH/OUT/00003', product_code => 'C40', qty => '9',   kind => 'undispatched' },
        { qid => 'Q6', sale_order => 'S00126', delivery => 'WH/OUT/00004', product_code => 'C40', qty => '3',   kind => 'undispatched' },
    ],
    recon_answer => [
        { qid => 'Q1', answer => 'L1=70;L2=50', answered_by => 'J.S.' },
        { qid => 'Q2', answer => 'L3',          answered_by => 'J.S.' },
        { qid => 'Q6', answer => 'UNKNOWN',     answered_by => 'J.S.' },
    ],
    recon_pick => [
        { delivery => 'WH/OUT/00001', dispatch_date => '2026-09-07' },
        { delivery => 'WH/OUT/00002' },
    ],
);

my $dispatch_mapping = <<'YAML';
source: recon-portal
target: stock.dispatch
reader:
  kind: lazysite-table
  api: https://site.example/manager-api
  credential: portal
  table: recon_so
  key: so
  where: { status: ready }
  also: { questions: recon_question, answers: recon_answer, picks: recon_pick }
fields:
  order: { from: so }
  date:
    template: |
      [% done = 0 %]
      [% FOREACH q IN tables.questions.sort('qid') %][% NEXT UNLESS q.sale_order == so %]
      [% FOREACH p IN tables.picks %][% IF NOT done AND p.delivery == q.delivery AND p.dispatch_date %][% p.dispatch_date %][% done = 1 %][% END %][% END %]
      [% END %]
    require: [present, date]
  lines:
    template: |
      [% n = 0 %][
      [% FOREACH q IN tables.questions.sort('qid') %][% NEXT UNLESS q.sale_order == so AND q.kind == 'undispatched' %]
      [% FOREACH a IN tables.answers %][% NEXT UNLESS a.qid == q.qid %][% IF n %],[% END %][% n = n + 1 %]
      {"product":"[% q.product_code %]","qty":[% q.qty %],"lots":{[% m = 0 %][% FOREACH pair IN a.answer.split(';') %][% kv = pair.split('=') %][% IF m %],[% END %][% m = m + 1 %]"[% kv.0.trim %]":[% kv.1.defined ? kv.1.trim : q.qty %][% END %]}}
      [% END %][% END %]
      ]
    transform: [json]
    require: present
  note: { template: "Loading sheet [% so %], answered on the dispatch portal" }
  # a question with no answer, or answered UNKNOWN, holds the whole order
  check:
    template: |
      [% bad = [] %][% FOREACH q IN tables.questions.sort('qid') %][% NEXT UNLESS q.sale_order == so AND q.kind == 'undispatched' %]
      [% got = '' %][% FOREACH a IN tables.answers %][% IF a.qid == q.qid %][% got = a.answer %][% END %][% END %]
      [% bad.push(q.qid) IF got == '' OR got.upper == 'UNKNOWN' %]
      [% END %][% bad.size ? 'unanswered ' _ bad.join(',') : 'ok' %]
    require: "regex:^ok$"
YAML

{
    my $site = FakeSite->new(%tables);
    my $src  = load_mapping( $dispatch_mapping, $site );
    my $rows = $src->rows;
    is_deeply( [ map { $_->{key} } @$rows ], [qw(S00123 S00124 S00126)], 'the joined read: ready orders only' );
    is_deeply( [ sort map { ( $_->{url} =~ /table=(\w+)/ )[0] } @{ $site->posts } ], [qw(recon_answer recon_pick recon_question recon_so)], 'one data-export per table' );

    my ( $one, $two, $three ) = @$rows;
    ok( !$one->{held} && !$one->{error}, 'S00123 is not held' ) or diag explain $one;
    is_deeply( $one->{values}{lines},
        [ { product => 'C40', qty => 120, lots => { L1 => 70, L2 => 50 } }, { product => 'P30', qty => 10, lots => { L3 => 10 } } ],
        'lines: lots from the answers, a bare lot takes the question\'s quantity, a dispatched question is left out' );
    is( $one->{values}{date}, '2026-09-07', 'date: from the pick of the order\'s delivery' );
    is( $one->{values}{order}, 'S00123', 'order' );
    is_deeply(
        { key => $one->{key}, values => { map { $_ => $one->{values}{$_} } qw(order date lines note) } },
        {
            key    => 'S00123',
            values => {
                order => 'S00123',
                date  => '2026-09-07',
                lines => [ { product => 'C40', qty => 120, lots => { L1 => 70, L2 => 50 } }, { product => 'P30', qty => 10, lots => { L3 => 10 } } ],
                note  => 'Loading sheet S00123, answered on the dispatch portal',
            },
        },
        'the stock.dispatch input shape: key plus order, date, lines, note',
    );
    like( $two->{held}, qr/^rule:check regex:\^ok\$ failed; date present failed; lines present failed\z/, 'S00124: no pick date, no answers - held, every reason listed' );
    like( $three->{held}, qr/check regex:\^ok\$ failed/, 'S00126: an UNKNOWN answer holds the order' );
    is( $three->{values}{check}, 'unanswered Q6', 'and names the question' );
    note $json->encode( { key => $one->{key}, values => { map { $_ => $one->{values}{$_} } qw(order date lines note) } } );
}

# hold_when sees tables too
{
    my $site = FakeSite->new(%tables);
    my $text = $dispatch_mapping =~ s/^fields:/hold_when:\n  - if: "tables.picks.size > 1 AND customer == 'Acme'"\n    reason: Acme parked\nfields:/mr;
    my $rows = load_mapping( $text, $site )->rows;
    is( $rows->[0]{held}, 'rule:Acme parked', 'hold_when can read tables.NAME' );
}


done_testing;
