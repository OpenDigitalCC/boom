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
is( $rc, 2, 'show of an unknown run is a usage error' );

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
    ( $out, $rc ) = oom("withdraw --conf $conf --planned-by bob --since 2000-01-01");
    like( $out, qr/^withdrawn \Q$ib\E /m, '--planned-by withdraws the actor\'s planned runs' );
    unlike( $out, qr/\Q$ic\E/, '... not another actor\'s' );
    unlike( $out, qr/\Q$in\E/, '... nor a closed one' );
    ( $out, $rc ) = oom("runs --conf $conf --state planned --planned-by bob");
    unlike( $out, qr/test\.many/, 'none of bob\'s is still planned' );
    ( $out, $rc ) = oom("withdraw --conf $conf");
    is( $rc, 2, 'withdraw with neither --run nor --planned-by is a usage error' );
}


done_testing;
