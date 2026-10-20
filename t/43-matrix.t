use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use YAML::PP;
use lib 't/lib';

use Odoo::Test::FakeOdoo;
use Odoo::Error;
use Odoo::Ops::Matrix;
use Odoo::Ops::Profile;
use Odoo::Ops::Registry;

# matrix.yaml is a claim about live systems, so these tests hold it to its
# own rules: nothing is graded live without a test file or a dated run, a
# new operation cannot ship without a row, and the command renders what
# the file says.

my $FILE = 'matrix.yaml';
my $raw  = YAML::PP->new( schema => ['Core'] )->load_file($FILE);
my $m    = Odoo::Ops::Matrix->load( dirs => ['.'] );
isa_ok( $m, 'Odoo::Ops::Matrix' );
is( $m->path, "./$FILE", 'the file passed in is the one read' );
like( Odoo::Ops::Matrix->load->path, qr{matrix\.yaml\z}, 'with no directory given, the source tree file is found' );
is_deeply( [ $m->series ], [ 16, 17, 18, 19, 20 ], 'series 16 to 20' );

# --- every registered operation has a row, and every operation row is real
my $reg = Odoo::Ops::Registry->new;
my %op  = map { $_ => 1 } $reg->names;
my %row = map { $_->{name} => $_ } $m->rows;
my @missing = grep { !$row{$_} } sort keys %op;
is_deeply( \@missing, [], 'every registered operation has a row (a new operation must add one)' )
    or diag "rows missing for: @missing";
my @ghost = grep { !$op{$_} } map { $_->{name} } grep { $_->{kind} eq 'operation' } $m->rows;
is_deeply( \@ghost, [], 'every operation row names a registered operation' );

# the fixed rows the spec names
for my $n (qw(transport.jsonrpc transport.xmlrpc transport.session transport.json2
    accounts.provision accounts.probe accounts.rotate accounts.handover accounts.list accounts.upgrade
    behaviours approval-gate revert totp api-key-as-user portal-user)) {
    ok( $row{$n}, "row $n" );
}
is_deeply( [ map { $row{$_}{kind} } qw(transport.json2 accounts.list behaviours core.user) ], [qw(transport tool feature operation)], 'kinds' );

# --- oom-mailshot runs on the mailing pack: where the pack's operations are refused by name, so are the tool's (primitives-8 item 5); 16 and 18 are probed
{
    my @tool = grep { $_->{name} =~ /^mailshot\./ } $m->rows;
    cmp_ok( scalar @tool, '>', 5, 'the mailshot rows are there' );
    for my $r (@tool) {
        for my $s ( 17, 19, 20 ) {
            my $pack = $m->cell( 'mailing.lists', $s );
            my $c    = $m->cell( $r->{name}, $s );
            is( $c->{grade}, $pack->{grade}, "$r->{name} on $s is graded as the pack is ($pack->{grade})" );
            like( $c->{evidence}, qr/refuses by name: profiles for 16 and 18 only/, '... with the pack\'s reason' ) if $pack->{grade} eq 'refused';
        }
    }
}

# --- the listing is ordered as a person meets the operations: matrix.yaml's own order, by family
# (the registry's packs), the core family by name, the features last
{
    my @fam = qw(core comms crm stock mailing sale purchase account transport accounts mailshot);
    my %rank;
    @rank{@fam} = 0 .. $#fam;
    my ( @seq, $feature_seen, $feature_before_end );
    for my $r ( $m->rows ) {
        if ( $r->{kind} eq 'feature' ) { $feature_seen = 1; next }
        $feature_before_end = 1 if $feature_seen;
        my ($f) = $r->{name} =~ /^([a-z]+)[.]/;
        push @seq, $rank{ $f // '' } // 99;
    }
    is_deeply( \@seq, [ sort { $a <=> $b } @seq ], 'rows run in family order (core, comms, crm, stock, mailing, sale, purchase, account, transport, accounts, mailshot)' );
    ok( !$feature_before_end, 'the features come last' );
    my @core = map { $_->{name} } grep { $_->{name} =~ /^core[.]/ } $m->rows;
    is_deeply( \@core, [ sort @core ], 'the core family is by name, the two report reads among the core reads' );
    my @names = map { $_->{name} } $m->rows;
    my %at;
    @at{@names} = 0 .. $#names;
    ok( $at{'sale.confirm'} < $at{'account.post'} && $at{'account.draft'} < $at{'transport.jsonrpc'}, 'the state operations sit with their packs, before the transports' );
    for my $n (qw(core.archive core.unarchive core.read)) { ok( $row{$n} && $row{$n}{cells}{16}{grade} eq 'live', "$n is live on 16" ) }
}

# --- every row states every series, with a known grade, in the file itself
my %grade = map { $_ => 1 } qw(live source not-probed refused n/a);
my $bad   = 0;
for my $r ( @{ $raw->{rows} } ) {
    for my $s ( @{ $raw->{series} } ) {
        my $c = $r->{$s};
        next if ref $c eq 'HASH' && $grade{ $c->{grade} // '' };
        $bad++;
        diag "row $r->{name} series $s: no cell or unknown grade";
    }
}
is( $bad, 0, 'the file itself gives every row a known grade for every series' );

# --- live needs a test file that exists or a dated run
my %dated;
open my $tr, '<', 'docs/TEST-RESULTS.md' or die "docs/TEST-RESULTS.md: $!";
while (<$tr>) { $dated{$1} = 1 if /^##\s+(\d{4}-\d\d-\d\d)\b/ }
close $tr;
ok( scalar keys %dated, 'TEST-RESULTS has dated headings' );

my ( @nolive, @nofile, @nopack, @noev, $live, $src );
for my $r ( $m->rows ) {
    for my $s ( $m->series ) {
        my $c = $r->{cells}{$s};
        push @noev, "$r->{name}/$s" if $c->{grade} eq 'refused' && !length( $c->{evidence} // '' );
        push @noev, "$r->{name}/$s" if $c->{grade} =~ /\A(?:live|source|n\/a)\z/ && !length( $c->{evidence} // '' );
        next if $c->{grade} ne 'live';
        $live++;
        my $ev    = $c->{evidence} // '';
        my @files = $ev =~ m{\b(t/\d+[\w.-]*\.t)\b}g;
        my @dates = grep { $dated{$_} } $ev =~ /\b(\d{4}-\d\d-\d\d)\b/g;
        push @nolive, "$r->{name}/$s" if !@files && !@dates;
        push @nofile, "$r->{name}/$s: $_" for grep { !-f $_ } @files;
    }
}
is_deeply( \@nolive, [], 'a live cell names a test file or a dated TEST-RESULTS run' );
is_deeply( \@nofile, [], 'every test file a live cell names exists' );
is_deeply( \@noev,   [], 'live, source, refused and n/a cells all carry evidence' );
cmp_ok( $live, '>', 50, 'the first fill holds live cells' );

# --- a pack operation is not live or source where no profile could serve
# the series. The loader falls back to the nearest lower file (a 17 server
# with a 16 profile loads 16 and says so), so "serve" means a file at or
# below the series, not one of that exact number.
my %packof = map { $_ => ( $reg->class_for($_)->pack // '' ) } $reg->names;
for my $r ( grep { $op{ $_->{name} } && $packof{ $_->{name} } } $m->rows ) {
    my $pack = $packof{ $r->{name} };
    my @have = map { /(\d+)\.yaml\z/ ? $1 : () } glob("profiles/$pack/*.yaml");
    for my $s ( $m->series ) {
        my $g = $r->{cells}{$s}{grade};
        next if $g ne 'live' && $g ne 'source';
        push @nopack, "$r->{name}/$s" if !grep { $_ <= $s } @have;
    }
}
is_deeply( \@nopack, [], 'no live or source cell on a series below every profile of its pack' );

# --- no cell claims more than the facts the first fill rests on
is( $m->cell( 'comms.send', 20 )->{grade}, 'refused', 'comms.send refuses 20 by name' );
is( $m->cell( 'comms.send', 17 )->{grade}, 'source',  'comms.send on 17 is source' );
is( $m->cell( 'transport.json2', 16 )->{grade}, 'n/a', 'json2 does not exist on 16' );
is( $m->cell( 'transport.json2', 19 )->{grade}, 'live', 'json2 is live on 19' );
my @twenty = grep { $_->{cells}{20}{grade} !~ /\A(?:not-probed|refused)\z/ } $m->rows;
is( scalar @twenty, 0, 'series 20 holds nothing but not-probed and a named refusal' );
is( $m->cell( 'crm.assign', 16 )->{grade}, 'not-probed', 'an operation with no recorded run is not-probed' );

# --- the loader refuses a wrong file, by name
sub loads_to ( $data, $re, $label ) {
    my $e = eval { Odoo::Ops::Matrix->new(%$data); 1 } ? '' : $@;
    like( "$e", $re, $label );
}
my $ok_row = { name => 'x.y', kind => 'operation', 16 => { grade => 'live', evidence => 't/99-integration.t' } };
loads_to( { series => [16], rows => [ { %$ok_row, 16 => { grade => 'sure' } } ] }, qr/x\.y.*series 16.*grade 'sure'/, 'an unknown grade is refused by name' );
loads_to( { series => [16], rows => [ { %$ok_row, kind => 'thing' } ] }, qr/kind 'thing'/, 'an unknown kind is refused' );
loads_to( { series => [16], rows => [ $ok_row, $ok_row ] }, qr/'x\.y' appears twice/, 'a duplicate row is refused' );
loads_to( { series => [], rows => [] }, qr/series/, 'no series is refused' );
my $short = Odoo::Ops::Matrix->new( series => [ 16, 17 ], rows => [$ok_row] );
is( $short->cell( 'x.y', 17 )->{grade}, 'not-probed', 'a series a row leaves out is not-probed' );
is( $short->cell( 'x.y', 21 )->{grade}, 'not-probed', 'a series the file does not list is not-probed' );
like( $short->cell( 'x.y', 21 )->{evidence}, qr/not in matrix\.yaml/, '... and says why' );
eval { $short->row('nope') };
like( "$@", qr/no matrix row 'nope'/, 'an unknown row is a usage error' );
eval { $short->select( kind => 'gadget' ) };
like( "$@", qr/unknown kind 'gadget'/, 'an unknown kind filter is a usage error' );

# --- select and render
my @ops = $m->select( kind => 'operation' );
is( scalar @ops, scalar keys %op, 'select by kind' );
my @stock = $m->select( pack => 'stock' );
is_deeply( [ sort map { $_->{name} } @stock ], [ sort grep { $packof{$_} eq 'stock' } keys %packof ], 'select by pack gives the pack operations' );
my @one = $m->select( name => 'core.user' );
is( scalar @one, 1, 'select by name' );

my $text = $m->format_text( rows => [ $m->select( name => 'comms.send' ) ] );
like( $text, qr/^operation\s+16\s+17\s+18\s+19\s+20\s*$/m, 'the table header' );
like( $text, qr/^comms\.send\s+live\s+src\s+live\s+live\s+ref\s*$/m, 'a row in short forms' );
like( $text, qr/src = written from source/, 'the legend' );
my $col = $m->format_text( series => 16, rows => [ $m->select( name => 'transport.json2' ) ] );
unlike( $col, qr/\b17\b/, 'one series, one column' );
my $verb = $m->format_text( verbose => 1, rows => [ $m->select( name => 'comms.send' ) ] );
like( $verb, qr/20  refused: comms\.send is not implemented for Odoo 20/, 'verbose adds the evidence' );
like( $m->format_row( $row{'transport.json2'} ), qr/17\s+refused\s+Odoo::Transport::JSON2 min_series is 19/, 'a named row prints every cell with its evidence' );

# --- the command
sub oom { my $out = qx($^X -Ilib bin/oom-ops @_ 2>&1); return ( $out, $? >> 8 ) }
my ( $out, $rc ) = oom('matrix');
is( $rc, 0, 'oom-ops matrix needs no config' );
like( $out, qr/^core\.user\s+live\s+-\s+live\s+live\s+-\s*$/m, 'the table says what core.user has on each series' );
unlike( $out, qr/\bevidence\b/, 'no evidence without --verbose' );

( $out, $rc ) = oom('matrix --series 19 --kind transport');
like( $out, qr/^transport\.json2\s+live\s+transport\s*$/m, '--series and --kind' );
unlike( $out, qr/accounts\./, '... and only that kind' );

( $out, $rc ) = oom('matrix --pack stock');
like( $out, qr/^stock\.net\s/m, '--pack lists the pack' );
unlike( $out, qr/^crm\./m, '... and only the pack' );

( $out, $rc ) = oom('matrix --name transport.json2');
like( $out, qr/^  18\s+n\/a\s+\/json\/2 does not exist before 19/m, '--name prints the evidence' );

( $out, $rc ) = oom('matrix --kind tool --verbose');
like( $out, qr/16  live: t\/87-accounts-live\.t/, '--verbose adds evidence to every cell' );

( $out, $rc ) = oom('matrix --series 3');
is( $rc, 2, 'a series not in the file is a usage error' );
like( $out, qr/series 3 is not in the matrix/, '... naming it' );
( $out, $rc ) = oom('matrix --kind gadget');
is( $rc, 2, 'an unknown kind is a usage error' );
( $out, $rc ) = oom('matrix --name no.such');
is( $rc, 2, 'an unknown name is a usage error' );

# --json round-trips: the rows an agent reads are the rows in the file
( $out, $rc ) = oom('matrix --json');
is( $rc, 0, '--json' );
my $json = eval { JSON::PP->new->decode($out) };
ok( $json && ref $json eq 'ARRAY', 'a JSON list' ) or diag $out;
is( scalar @$json, scalar $m->rows, 'one entry per row' );
is_deeply( $json, JSON::PP->new->decode( JSON::PP->new->canonical->encode( $m->to_data ) ), 'the JSON is the file, cell for cell' );
my %jr = map { $_->{name} => $_ } @$json;
is( $jr{'comms.send'}{cells}{20}{grade}, 'refused', 'a cell as an agent reads it' );
ok( length $jr{'comms.send'}{cells}{20}{evidence}, '... with its evidence' );

( $out, $rc ) = oom('matrix --json --series 16 --kind tool');
$json = JSON::PP->new->decode($out);
is_deeply( [ map { join ',', sort keys %{ $_->{cells} } } @$json ], [ ('16') x scalar( grep { $_->{kind} eq 'tool' } $m->rows ) ], '--json --series keeps that series only' );

# --- --conf: the instance's own series, asked as doctor asks
my $tmp = tempdir( CLEANUP => 1 );
open my $kf, '>', "$tmp/key" or die $!;
print {$kf} "k\n";
close $kf;
chmod 0600, "$tmp/key";
open my $cf, '>', "$tmp/ops.conf" or die $!;
print {$cf} "url = https://odoo.example\ndb = demo19\nlogin = tester\napi_key_file = $tmp/key\nruns_dir = $tmp\n";
close $cf;
my $i = Odoo::Ops::Matrix->instance_series( "$tmp/ops.conf", transport => Odoo::Test::FakeOdoo->new( series => 19 ) );
isa_ok( delete $i->{ctx}, 'Odoo::Ops::Context', 'and hands back the connection it asked through' );
is_deeply( $i, { series => 19, db => 'demo19' }, 'instance_series reads the series and the database through the config' );
( $out, $rc ) = oom("matrix --conf $tmp/nonexistent.conf");
isnt( $rc, 0, 'a config that is not there is refused' );
{
    local $ENV{OOM_OPS_TEST_TRANSPORT} = 'Odoo::Test::CliFake';
    local $ENV{PERL5LIB} = join ':', 'lib', 't/lib', grep { defined } $ENV{PERL5LIB};
    ( $out, $rc ) = oom("matrix --conf $tmp/ops.conf --series 16");
    is( $rc, 0, '--conf with --series is accepted when the instance is on that series' ) or diag $out;
    like( $out, qr/^series 16 \(demo19\)/m, '... under the instance heading' );
    ( $out, $rc ) = oom("matrix --conf $tmp/ops.conf --series 19");
    is( $rc, 2, '--conf with a different --series is a usage error' );
    like( $out, qr/--series 19 and --conf's series 16 differ/, '... naming both' );
}

done_testing;
