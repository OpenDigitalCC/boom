use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();

use Odoo::Ops;
use Odoo::Ops::Plan;
use Odoo::Ops::Runs;

# oom-ops approve / runs / show / apply's gate, none of which reaches a server.

my $tmp  = tempdir( CLEANUP => 1 );
my $runs = "$tmp/runs";
mkdir $runs;
my $key = "$tmp/key";
open my $kf, '>', $key or die $!;
print {$kf} "k\n";
close $kf;
chmod 0600, $key;
my $conf = "$tmp/ops.conf";
open my $cf, '>', $conf or die $!;
print {$cf} "url = https://odoo.example\ndb = d\nlogin = tester\napi_key_file = $key\nruns_dir = $runs\nallow_writes = 1\nactor = alice\n";
close $cf;

my $inst = { url => 'https://odoo.example', db => 'd', login => 'tester' };
my $p = Odoo::Ops::Plan->new( op => 'test.cli', instance => $inst, input_count => 2, created => Odoo::Ops::iso_time( time - 60 ), actor => 'planner' );
$p->add( bucket => 'create', action => 'create', model => 'x.item', vals => { name => 'one' } );
$p->add( bucket => 'held-rule', action => 'hold', model => 'x.item', key => 'row-7', reason => 'email is not an address' );
$p->note('one row waits for a person');
$p->set_scope( { 'x.item' => [qw(create read)] } );
$p->finalize;
my $dir = "$runs/20261013120000-test.cli";
mkdir $dir;
$p->save("$dir/plan.json");
Odoo::Ops::Runs->index_plan( $dir, $p, by => 'planner' );

sub oom { my $out = qx($^X -Ilib bin/oom-ops @_ 2>&1); return ( $out, $? >> 8 ) }

my ( $out, $rc ) = oom("runs --conf $conf");
is( $rc, 0, 'runs exits 0' );
like( $out, qr/20261013120000-test\.cli\s+test\.cli\s+planned\s+create=1 held-rule=1\s+planner /, 'runs prints the table row' );
like( $out, qr/\s-\s*$/m, 'unapproved shows a dash' );

( $out, $rc ) = oom("runs --conf $conf --state approved");
unlike( $out, qr/test\.cli/, '--state filters' );

( $out, $rc ) = oom("show 20261013120000-test.cli --conf $conf");
is( $rc, 0, 'show exits 0' );
like( $out, qr/"state"\s*:\s*"planned"/, 'show prints the record' );
like( $out, qr/plan\.json/, 'with its paths' );
like( $out, qr/one row waits for a person/, 'the plan notes' );
like( $out, qr/#2 held-rule \[row-7\]: email is not an address/, 'and the held rows with reasons' );

( $out, $rc ) = oom("apply --conf $conf --plan $dir/plan.json");
is( $rc, 1, 'apply of an unapproved plan exits 1' );
like( $out, qr{refused/unapproved: run 20261013120000-test\.cli}, 'refused/unapproved naming the run' );
ok( !-e "$dir/journal.jsonl", 'nothing journalled' );

( $out, $rc ) = oom("approve --conf $conf --plan $dir/plan.json --note checked");
is( $rc, 0, 'approve exits 0' );
my $j = eval { JSON::PP->new->decode( ( $out =~ /(\{.*\})/s )[0] ) };
is( $j->{state}, 'approved', 'approved' ) or diag $out;
is( $j->{approval}{by}, 'alice', 'by the config actor' );
is( $j->{approval}{note}, 'checked', 'with the note' );

( $out, $rc ) = oom("runs --conf $conf --json --state approved");
my $list = eval { JSON::PP->new->decode($out) };
is( scalar @{ $list // [] }, 1, 'runs --json lists the approved run' ) or diag $out;
is( $list->[0]{approval}{fingerprint}, $p->fingerprint, 'with the approved fingerprint' );

# an approval for another instance is refused
my $conf2 = "$tmp/other.conf";
open my $c2, '>', $conf2 or die $!;
print {$c2} "url = https://elsewhere.example\ndb = d\nlogin = tester\nruns_dir = $runs\n";
close $c2;
( $out, $rc ) = oom("approve --conf $conf2 --plan $dir/plan.json");
is( $rc, 1, 'approve against another instance exits 1' );
like( $out, qr{refused/instance}, 'refused/instance' );

# an edited plan cannot be approved
my $text = do { local ( @ARGV, $/ ) = "$dir/plan.json"; <> };
$text =~ s/"one"/"two"/;
open my $ef, '>', "$dir/plan.json" or die $!;
print {$ef} $text;
close $ef;
( $out, $rc ) = oom("approve --conf $conf --plan $dir/plan.json");
like( $out, qr{refused/fingerprint}, 'an edited plan is refused at approve' );

( $out, $rc ) = oom("show nonesuch --conf $conf");
is( $rc, 1, 'show of an unknown run is refused unknown-run' );

# --- several withdrawals, and a run with nothing to apply (runner-3 item 8) ---------------------------
{
    my $mk = sub {
        my ( $stamp, $by, $name, %o ) = @_;
        my $pl = Odoo::Ops::Plan->new( op => 'test.many', instance => $inst, input_count => 1, created => Odoo::Ops::iso_time( time - 30 ), actor => $by, params => { n => $name } );
        if ( $o{nothing} ) { $pl->add( bucket => 'held-rule', action => 'hold', key => 'k', reason => 'a person decides' ) }
        else               { $pl->add( bucket => 'create', action => 'create', model => 'x.item', vals => { name => $name } ) }
        $pl->set_scope( { 'x.item' => [qw(create read)] } );
        $pl->finalize;
        my $d = "$runs/$stamp-test.many";
        mkdir $d;
        $pl->save("$d/plan.json");
        Odoo::Ops::Runs->index_plan( $d, $pl, by => $by );
        return ( "$stamp-test.many", $d );
    };
    my ($ia) = $mk->( '20261016100001', 'bob',   'a' );
    my ($ib) = $mk->( '20261016100002', 'bob',   'b' );
    my ($ic) = $mk->( '20261016100003', 'carol', 'c' );
    my ($ie) = $mk->( '20261016100004', 'dave',  'e' );
    my ( $in, $dn ) = $mk->( '20261016100005', 'bob', 'n', nothing => 1 );

    ( $out, $rc ) = oom("runs --conf $conf");
    unlike( $out, qr/\Q$in\E/, 'runs leaves a nothing run out by default' );
    ( $out, $rc ) = oom("runs --conf $conf --all");
    like( $out, qr/\Q$in\E\s+test\.many\s+nothing\s/, 'runs --all lists it' );
    ( $out, $rc ) = oom("runs --conf $conf --state nothing");
    like( $out, qr/\Q$in\E/, 'runs --state nothing lists it' );

    ( $out, $rc ) = oom("approve --conf $conf --plan $dn/plan.json");
    is( $rc, 0, 'approve of a nothing run exits 0' );
    like( $out, qr/has nothing to apply/, '... and says so' );
    ( $out, $rc ) = oom("apply --conf $conf --plan $dn/plan.json");
    is( $rc, 0, 'apply of a nothing run exits 0' );
    like( $out, qr/has nothing to apply/, '... and says so' );
    ok( !-e "$dn/journal.jsonl", '... and writes nothing' );

    ( $out, $rc ) = oom("withdraw --conf $conf --run $ia --run $ie");
    is( $rc, 0, 'withdraw takes several --run' ) or diag $out;
    like( $out, qr/^withdrawn \Q$ia\E /m, 'one line for the first' );
    like( $out, qr/^withdrawn \Q$ie\E /m, 'one line for the second' );
    ( $out, $rc ) = oom("withdraw --conf $conf --run $ib");
    like( $out, qr/^withdrawn \Q$ib\E /m, 'withdraw of a third' );
    ( $out, $rc ) = oom("withdraw --conf $conf --planned-by bob");
    is( $rc, 2, '--planned-by is not an option' );
    ( $out, $rc ) = oom("withdraw --conf $conf");
    is( $rc, 2, 'withdraw with no --run is a usage error' );
}

# --- runs close ---------------------------------------------------------------------------------------
{
    my $set = sub {
        my ( $stamp, $state, $name ) = @_;
        my $pl = Odoo::Ops::Plan->new( op => 'test.close', instance => $inst, input_count => 1, created => Odoo::Ops::iso_time( time - 60 ), actor => 'planner' );
        $pl->add( bucket => 'create', action => 'create', model => 'x.item', vals => { name => $name } );
        $pl->set_scope( { 'x.item' => [qw(create read)] } );
        $pl->finalize;
        my $d = "$runs/$stamp-test.close";
        mkdir $d;
        $pl->save("$d/plan.json");
        my $idx = Odoo::Ops::Runs->index_plan( $d, $pl, by => 'planner' );
        if ( $state ne 'planned' ) {
            $idx->{state} = $state;
            open my $fh, '>', "$d/run.json" or die $!;
            print {$fh} Odoo::Ops::json()->encode($idx);
            close $fh;
        }
        return ( "$stamp-test.close", $d );
    };
    my ( $if, $df ) = $set->( '20261016200001', 'failed',          'f' );
    my ( $ip, $dp ) = $set->( '20261016200002', 'partly-applied',  'p' );
    my ( $ir )      = $set->( '20261016200003', 'partly-reverted', 'r' );
    my ( $ia )      = $set->( '20261016200004', 'applied',         'a' );
    my ( $il )      = $set->( '20261016200005', 'planned',         'l' );

    ( $out, $rc ) = oom("runs close --conf $conf --run $if");
    is( $rc, 2, 'close without --reason is a usage error' );
    ( $out, $rc ) = oom(qq(runs close --conf $conf --run $if --reason " "));
    is( $rc, 2, 'an empty reason is a usage error' );
    like( $out, qr/usage: close: --reason/, '... naming it' );
    ( $out, $rc ) = oom(qq(runs close --conf $conf --run no-such-run --reason "x"));
    is( $rc, 1, 'an unknown run is refused unknown-run' );
    ( $out, $rc ) = oom(qq(runs close --conf $conf --run $il --reason "x"));
    is( $rc, 1, 'a planned run is refused' );
    like( $out, qr{refused/state: run \Q$il\E is planned.*\n.*fix: .*oom-ops withdraw --conf \S+ --run \Q$il\E}s, '... with a fix naming withdraw' ) or diag $out;
    ( $out, $rc ) = oom(qq(runs close --conf $conf --run $ia --reason "x"));
    is( $rc, 1, 'an applied run is refused' );
    like( $out, qr/fix: .*oom-ops revert/, '... with a fix naming revert' );

    ( $out, $rc ) = oom(qq(runs close --conf $conf --run $if --run $ip --run $ir --reason "list 186 was deleted by cleanup"));
    is( $rc, 0, 'failed, partly-applied and partly-reverted runs close' ) or diag $out;
    like( $out, qr/^closed \Q$if\E  \(was failed; by alice at /m, 'one line each, with the state it left' );
    my $rec = Odoo::Ops::json()->decode( do { open my $fh, '<', "$df/run.json" or die $!; local $/; <$fh> } );
    is( $rec->{state}, 'closed', 'the record reads closed' );
    is_deeply( [ @{ $rec->{closed} }{qw(by reason was)} ], [ 'alice', 'list 186 was deleted by cleanup', 'failed' ], '... with who, why and what it was' );
    ok( $rec->{closed}{at}, '... and when' );

    ( $out, $rc ) = oom("runs --conf $conf");
    unlike( $out, qr/test\.close\s+closed/, 'runs leaves a closed run out by default' );
    ( $out, $rc ) = oom("runs --conf $conf --state closed");
    like( $out, qr/\Q$if\E\s+test\.close\s+closed\s/, '--state closed lists it' );
    ( $out, $rc ) = oom("runs --conf $conf --all");
    like( $out, qr/\Q$ip\E\s+test\.close\s+closed\s/, '--all lists it' );

    ( $out, $rc ) = oom(qq(runs close --conf $conf --run $if --reason "again"));
    is( $rc, 1, 'a closed run is refused again' );
    like( $out, qr{refused/state: run \Q$if\E is closed}, '... by state' );

    ( $out, $rc ) = oom("apply --conf $conf --plan $df/plan.json");
    is( $rc, 1, 'apply of a closed run is refused' );
    like( $out, qr{refused/closed: run \Q$if\E was closed by alice}, '... as closed' ) or diag $out;
}


done_testing;
