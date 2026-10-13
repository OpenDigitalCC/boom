use strict;
use warnings;
use utf8;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use lib 't/lib';

use Odoo::Ops::Credential;
use Odoo::Ops::Source;

my $tmp = tempdir( CLEANUP => 1 );
sub spew ($path, $text, $mode = 0644) { open my $fh, '>:utf8', $path or die $!; print {$fh} $text; close $fh; chmod $mode, $path }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : "$@" }

# a CSV-backed mapping is the carrier for the transform tests
spew( "$tmp/in.csv", <<'CSV' );
ID,NAME,NOTE,AMT,VAT,TEL,POST,MAIL,DAY,PATH
1,"  jOHN   o'neil-SMITH ",<p>Tom &amp; Jerry</p><br>second&nbsp;line &lt;b&gt;,2.675,gb 123 4567 82,07700 900123 / 01632 960001,SW1A 1AA,A@X.EXAMPLE,2026-02-29,a:b:c
2,mary ann,<b>bold</b>text,-2.5,GB 000 0000 00,12,not a postcode,not-an-email,2026-02-28,x
3,x,,abc,,,,,,
CSV

sub mapping ($fields) {
    spew( "$tmp/m.yaml", "source: t\ntarget: res.partner\nreader: { kind: csv, path: in.csv, key: ID }\nfields:\n$fields" );
    return Odoo::Ops::Source->load("$tmp/m.yaml");
}
sub vals ($fields) { my $s = mapping($fields); return map { $_->{values} } @{ $s->rows } }

my @v = vals(<<'Y');
  name:  { from: NAME, transform: [title_case] }
  note:  { from: NOTE, transform: [strip_html] }
  amt:   { from: AMT, transform: ["round:2"] }
  int:   { from: AMT, transform: ["round:0"] }
Y
is( $v[0]{name}, "John O'neil-smith", 'title_case: collapsed, first letter upper, rest lower' );
is( $v[1]{name}, 'Mary Ann', 'title_case on two words' );
is( $v[0]{note}, 'Tom & Jerry second line <b>', 'strip_html: tags gone, entities decoded, whitespace collapsed' );
is( $v[1]{note}, 'boldtext', 'strip_html: inline tags leave no gap' );
is( $v[0]{amt}, '2.68', 'round:2 rounds half up on a decimal string (2.675)' );
is( $v[1]{amt}, '-2.50', 'round:2 pads and keeps the sign' );
is( $v[1]{int}, '-3', 'round:0 half away from zero' );
is( $v[2]{amt}, 'abc', 'round leaves a non-numeric value alone' );

@v = vals(<<'Y');
  path: { from: PATH, transform: ["regex:\\::-"] }
  dig:  { from: NAME, transform: [trim, "regex:([a-z]+) ([a-z]+):$2 $1"] }
  none: { from: NOTE, transform: ["regex:zzz:y"] }
Y
is( $v[0]{path}, 'a-b-c', 'regex: an escaped colon in the pattern is a literal colon' );
is( $v[1]{dig}, 'ann mary', 'regex: captures in the replacement' );
is( $v[0]{none}, '<p>Tom &amp; Jerry</p><br>second&nbsp;line &lt;b&gt;', 'regex with no match leaves the value as it is' );

like( caught { mapping("  x: { from: NAME, transform: [\"regex:(unclosed:x\"] }\n") },
    qr/mapping field 'x': transform 'regex:\(unclosed:x' has an invalid pattern/, 'an invalid regex refuses the mapping at load, by field' );
like( caught { mapping("  x: { from: NAME, transform: [\"round:abc\"] }\n") }, qr/mapping field 'x': transform 'round:abc'/, 'round needs places' );
like( caught { mapping("  x: { from: NAME, transform: [\"vat:GBR\"] }\n") }, qr/mapping field 'x': transform 'vat:GBR'/, 'vat needs a two-letter code' );
like( caught { mapping("  x: { from: NAME, transform: [\"phone:UK\"] }\n") }, qr/mapping field 'x': transform 'phone:UK'/, 'phone needs a calling code' );
like( caught { mapping("  x: { from: NAME, transform: [nonesuch] }\n") }, qr/unknown transform 'nonesuch'/, 'unknown transform still refused' );
like( caught { mapping("  x: { from: NAME, transform: [round] }\n") }, qr/transform 'round' needs an argument/, 'a parametrised transform without its argument is refused' );

# vat: GB 123456782 is valid (7-digit weighted sum 1*8+2*7+3*6+4*5+5*4+6*3+7*2 = 112; 112 % 97 = 15; 97-15 = 82)
my $src = mapping(<<'Y');
  vat:  { from: VAT, transform: ["vat:GB"] }
Y
my @rows = @{ $src->rows };
is( $rows[0]{values}{vat}, 'GB123456782', 'vat:GB removes spaces, upper-cases, and passes a number whose checksum holds' ) or diag explain $rows[0];
is( $rows[0]{held}, undef, 'a valid number does not hold the row' );
is( $rows[1]{values}{vat}, undef, 'an invalid GB number becomes undef' );
is_deeply( $rows[1]{invalid}, ['invalid:vat'], 'and the row records invalid:vat' );
is( $rows[1]{held}, 'rule:vat invalid:vat', 'and is held by name' );
is( $rows[2]{values}{vat}, undef, 'an empty VAT is undef without a mark' );
is( $rows[2]{held}, undef, 'and without a hold' );

spew( "$tmp/vat.csv", "ID,V\n1,FR12 345678901\n2,123456782\n3,X\n" );
spew( "$tmp/vm.yaml", "source: t\ntarget: res.partner\nreader: { kind: csv, path: vat.csv, key: ID }\nfields:\n  vat: { from: V, transform: [\"vat:FR\"] }\n" );
@rows = @{ Odoo::Ops::Source->load("$tmp/vm.yaml")->rows };
is( $rows[0]{values}{vat}, 'FR12345678901', 'vat: another country gets prefix and shape only' );
is( $rows[1]{values}{vat}, 'FR123456782', 'the prefix is added when absent' );
is( $rows[2]{values}{vat}, undef, 'a value too short to be a number is invalid' );

@v = vals(<<'Y');
  tel: { from: TEL, transform: ["phone:44"] }
Y
is( $v[0]{tel}, '+447700900123', 'phone:44 keeps the first number, +CC form' );
is( $v[1]{tel}, undef, 'a number too short to be a phone is undef' );

# require
$src = mapping(<<'Y');
  mail: { from: MAIL, transform: [trim, lower], require: email }
  zip:  { from: POST, require: "regex:^[A-Z]{1,2}[0-9][A-Z0-9]? ?[0-9][A-Z]{2}$" }
  amt:  { from: AMT, require: number }
  day:  { from: DAY, require: date }
  name: { from: NAME, require: present }
Y
@rows = @{ $src->rows };
is( $rows[0]{held}, 'rule:day date failed', 'first row: only the impossible date (29 Feb 2026) fails' );
is( $rows[1]{held}, 'rule:mail email failed; zip regex:^[A-Z]{1,2}[0-9][A-Z0-9]? ?[0-9][A-Z]{2}$ failed',
    'second row: every failure listed, in field order' );
like( $rows[2]{held}, qr/^rule:amt number failed\z/, 'an empty value passes every check but present (only the non-number fails)' );
is( $rows[2]{values}{name}, 'x', 'values are still mapped on a held row' );

$src = mapping(<<'Y');
  vat:  { from: VAT, transform: ["vat:GB"], require: present }
Y
is( $src->rows->[1]{held}, 'rule:vat invalid:vat; vat present failed', 'vat invalid and require present both listed' );

spew( "$tmp/hf.csv", "ID,N,E\n1,a,bad\n2,b,bad\n" );
spew( "$tmp/hm.yaml", "source: t\ntarget: res.partner\nreader: { kind: csv, path: hf.csv, key: ID }\nhold_when:\n  - if: \"N == 'a'\"\n    reason: row a is parked\nfields:\n  e: { from: E, require: email }\n" );
@rows = @{ Odoo::Ops::Source->load("$tmp/hm.yaml")->rows };
is( $rows[0]{held}, 'rule:row a is parked', 'a hold_when hold is kept' );
is( $rows[1]{held}, 'rule:e email failed', 'and a row nothing else held gets the require hold' );

like( caught { mapping("  x: { from: NAME, require: nonesuch }\n") }, qr/mapping field 'x': unknown require 'nonesuch'/, 'an unknown require refuses the mapping' );
like( caught { mapping("  x: { from: NAME, require: \"regex:(\" }\n") }, qr/require 'regex:\(' has an invalid pattern/, 'an invalid require pattern refuses the mapping' );

# require as a list; an empty value passes every check but present
spew( "$tmp/r.csv", "ID,MAIL\n1,a\@x.example\n2,\n3,not-an-email\n" );
sub req_rows ($req) {
    spew( "$tmp/r.yaml", "source: t\ntarget: res.partner\nreader: { kind: csv, path: r.csv, key: ID }\nfields:\n  mail: { from: MAIL, require: $req }\n" );
    return Odoo::Ops::Source->load("$tmp/r.yaml")->rows;
}
is_deeply( [ map { $_->{held} } @{ req_rows('email') } ], [ undef, undef, 'rule:mail email failed' ],
    'require: email alone passes an empty value (optional but valid when present)' );
is_deeply( [ map { $_->{held} } @{ req_rows('[present, email]') } ], [ undef, 'rule:mail present failed', 'rule:mail email failed' ],
    'require: [present, email] is mandatory and valid; an empty value fails only present' );
is_deeply( [ map { $_->{held} } @{ req_rows('present') } ], [ undef, 'rule:mail present failed', undef ],
    'the single-string form still works' );
is( req_rows('[number, email]')->[2]{held}, 'rule:mail number failed; mail email failed', 'every failing check in a list is named' );
like( caught { req_rows('[present, nonesuch]') }, qr/mapping field 'mail': unknown require 'nonesuch'/, 'an unknown name in a list refuses the mapping' );
like( caught { req_rows('[]') }, qr/require is empty/, 'an empty list refuses the mapping' );

# --- the dbi reader ---------------------------------------------------------------
my $have_sqlite = eval { require DBI; require DBD::SQLite; 1 };
SKIP: {
    skip 'DBD::SQLite is not installed', 17 if !$have_sqlite;
    my $db = "$tmp/legacy.sqlite";
    my $dbh = DBI->connect( "dbi:SQLite:dbname=$db", '', '', { RaiseError => 1, AutoCommit => 1, sqlite_unicode => 1 } );
    $dbh->do('CREATE TABLE CUS_TBL (CUS_CODE INTEGER, CUS_NAME TEXT, CUS_EMAIL TEXT, VAT_NO TEXT)');
    $dbh->do( 'INSERT INTO CUS_TBL VALUES (?,?,?,?)', undef, @$_ ) for
        [ 101, '  acme   LTD ', 'Sales@Acme.Example', 'GB 123 4567 82' ],
        [ 102, 'zed co', 'broken', 'GB 000 0000 00' ],
        [ 0,   'ignored', undef, undef ],
        [ 103, 'Ünïcode GmbH', undef, undef ];
    $dbh->disconnect;

    spew( "$tmp/legacy-ledger.dsn", "# the legacy ledger\ndsn = dbi:SQLite:dbname=$db;sqlite_unicode=1\nuser =\npassword = s3cret\n", 0600 );
    my $m = <<'Y';
source: legacy-ledger
target: res.partner
reader:
  kind: dbi
  credential: legacy-ledger
  sql: "SELECT * FROM CUS_TBL WHERE CUS_CODE > 0 ORDER BY CUS_CODE"
  key: CUS_CODE
fields:
  ref:   { from: CUS_CODE }
  name:  { from: CUS_NAME, transform: [trim, title_case] }
  email: { from: CUS_EMAIL, transform: [trim, lower, blank_undef], require: email }
  vat:   { from: VAT_NO, transform: ["vat:GB"] }
Y
    spew( "$tmp/db.yaml", $m );
    my $rs = Odoo::Ops::Source->load("$tmp/db.yaml")->rows;
    is( scalar @$rs, 3, 'dbi reader: the result set of the SELECT, three rows' );
    is_deeply( [ map { $_->{key} } @$rs ], [ 101, 102, 103 ], 'keyed by the named column' );
    is( $rs->[0]{values}{name}, 'Acme Ltd', 'dbi: transforms apply' );
    is( $rs->[0]{values}{email}, 'sales@acme.example', 'dbi: lower-cased' );
    is( $rs->[0]{values}{vat}, 'GB123456782', 'dbi: vat checked' );
    is( $rs->[0]{held}, undef, 'dbi: a clean row is not held' );
    is( $rs->[1]{held}, 'rule:email email failed; vat invalid:vat', 'dbi: a bad email and a bad VAT hold the row, both listed' );
    is( $rs->[2]{values}{name}, 'Ünïcode Gmbh', 'dbi: text as the driver gives it' );

    # no key column: row<n>
    spew( "$tmp/nokey.yaml", $m =~ s/^  key: CUS_CODE\n//mr );
    is_deeply( [ map { $_->{key} } @{ Odoo::Ops::Source->load("$tmp/nokey.yaml")->rows } ], [qw(row1 row2 row3)], 'without key the rows are row<n>' );

    # injected handle: no credential read at all
    my $h = DBI->connect( "dbi:SQLite:dbname=$db", '', '', { RaiseError => 1, sqlite_unicode => 1 } );
    spew( "$tmp/inj.yaml", $m =~ s/^  credential: .*\n//mr );
    is( scalar @{ Odoo::Ops::Source->load( "$tmp/inj.yaml", dbh => $h )->rows }, 3, 'an injected dbh is used and needs no credential' );
    ok( $h->ping, 'an injected handle is left open' );
    $h->disconnect;

    # refusals
    like( caught { Odoo::Ops::Source->load("$tmp/inj.yaml")->rows }, qr/dbi reader needs credential/, 'no credential and no handle is refused' );
    chmod 0644, "$tmp/legacy-ledger.dsn";
    like( caught { Odoo::Ops::Source->load("$tmp/db.yaml")->rows }, qr/dsn credential .*legacy-ledger\.dsn is mode 0644; it must deny group and other/, 'a credential readable by others is refused' );
    unlike( ( caught { Odoo::Ops::Source->load("$tmp/db.yaml")->rows } ) // '', qr/s3cret/, 'the password is not in the message' );
    chmod 0600, "$tmp/legacy-ledger.dsn";
    spew( "$tmp/inline.yaml", $m =~ s/credential: legacy-ledger/password: s3cret/r );
    like( caught { Odoo::Ops::Source->load("$tmp/inline.yaml")->rows }, qr/reader\.password inline is refused/, 'a password written in the mapping is refused' );
    spew( "$tmp/write.yaml", $m =~ s/sql: .*/sql: "DELETE FROM CUS_TBL"/r );
    like( caught { Odoo::Ops::Source->load("$tmp/write.yaml")->rows }, qr/must be one SELECT/, 'only a SELECT is accepted' );
    spew( "$tmp/badkey.yaml", $m =~ s/key: CUS_CODE/key: NOPE/r );
    like( caught { Odoo::Ops::Source->load("$tmp/badkey.yaml")->rows }, qr/key column 'NOPE' is not in the result set \(columns: CUS_CODE, CUS_EMAIL/, 'a missing key column is named with the columns' );
}

# a fake handle: the reader needs only prepare/execute/fetchrow_hashref/finish
{
    package Fake::STH;
    sub new { my ( $c, @r ) = @_; bless { rows => [@r] }, $c }
    sub execute { 1 }
    sub fetchrow_hashref { shift @{ $_[0]{rows} } }
    sub finish { 1 }
    package Fake::DBH;
    sub new { my ( $c, @r ) = @_; bless { rows => [@r], sql => [] }, $c }
    sub prepare { my ( $s, $sql ) = @_; push @{ $s->{sql} }, $sql; Fake::STH->new( map { {%$_} } @{ $s->{rows} } ) }
}
spew( "$tmp/fk.yaml", "source: t\ntarget: res.partner\nreader: { kind: dbi, sql: 'select * from t', key: K }\nfields:\n  n: { from: V, transform: [trim] }\n" );
my $fdbh = Fake::DBH->new( { K => 'a', V => ' x ' }, { K => 'b', V => undef } );
my $fr = Odoo::Ops::Source->load( "$tmp/fk.yaml", dbh => $fdbh )->rows;
is_deeply( [ map { $_->{key} } @$fr ], [ 'a', 'b' ], 'a fake handle: rows keyed' );
is( $fr->[0]{values}{n}, 'x', 'a fake handle: values mapped' );
is( $fdbh->{sql}[0], 'select * from t', 'the SQL reached the handle as written' );

done_testing;
