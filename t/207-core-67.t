use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use Time::HiRes ();
use lib 't/lib';

use Odoo::Test::FakeOdoo;
use Odoo::Test::Oomd qw(oomd_world oomd_start oomd_stop oomd_ask slurp spew);
use Odoo::Ops::Config;
use Odoo::Ops::Runs;
use Odoo::Ops::Service;

# docs/specs/core-67.md: phase run-apply plans, approves and applies one write in one request, bound by one key.

my $JSON = JSON::PP->new->canonical;
sub caught ($code) { my $ok = eval { $code->(); 1 }; return $ok ? undef : $@ }

{
    package T::RunApplyFake;
    our ( $FAKE, $LOGIN ) = ( undef, 'tester' );
    sub context_args { return ( credential => { login => $LOGIN, api_key => 'k' }, transport => $FAKE, retries => [0] ) }
    $INC{'T/RunApplyFake.pm'} = 1;
}
$ENV{OOM_OPS_TEST_TRANSPORT} = 'T::RunApplyFake';

my $tmp = tempdir( CLEANUP => 1 );
spew( "$tmp/key", "k\n" );
chmod 0600, "$tmp/key";
sub fresh ($name, %o) {
    my $dir = "$tmp/$name";
    mkdir $dir;
    mkdir "$dir/runs";
    $T::RunApplyFake::FAKE = Odoo::Test::FakeOdoo->new(
        series => 16,
        fields => { 'res.partner' => { name => { type => 'char', store => 1 }, ref => { type => 'char', store => 1 } } },
    );
    my %c = ( url => 'https://odoo.example', db => 'd', login => 'tester', api_key_file => "$tmp/key",
        runs_dir => "$dir/runs", allow_writes => 1, actor => 'alice', %{ $o{conf} // {} } );
    delete @c{ grep { !defined $c{$_} } keys %c };
    my $cfg = Odoo::Ops::Config->new(%c);
    return { dir => $dir, runs => "$dir/runs", cfg => $cfg, svc => Odoo::Ops::Service->new( config => $cfg ), fake => $T::RunApplyFake::FAKE };
}
sub run_dirs ($w) { opendir my $dh, $w->{runs} or die; my @d = sort grep { !/^\./ } readdir $dh; closedir $dh; return @d }
sub partners ($w) { scalar @{ $w->{fake}->all_ids('res.partner') } }
sub ra ($w, $key, %o) {
    return $w->{svc}->execute( { op => 'core.make', phase => 'run-apply', params => { model => 'res.partner', 'set.name' => $o{name} // 'RA One' },
        note => $o{note} // 'basket write', ( defined $key ? ( idem => $key ) : () ), %{ $o{req} // {} } } );
}
sub record ($w, $id) { Odoo::Ops::Runs->new( dir => $w->{runs} )->peek($id) }
sub plan_body ($path) {
    my $h = $JSON->decode( slurp($path) );
    delete @$h{qw(created fingerprint)};
    return $h;
}

# --- one request: the plan, the approval and result.json in one run folder ---------------------------------------
{
    my $w = fresh('one');
    my $calls0 = @{ $w->{fake}->calls };
    my $a = ra( $w, 'RA-1' );
    is( $a->{kind}, 'result', 'run-apply answers a result' );
    ok( $a->{result}->ok, '... that applied' );
    is( $a->{idem}, 'RA-1', 'the answer says the key' );
    ok( !$a->{repeat}, '... not a repeat' );
    is( partners($w), 1, 'one partner made' );
    my @d = run_dirs($w);
    is( scalar @d, 1, 'one run folder' );
    is( $a->{run_id}, $d[0], 'the answer names the run' );
    is( $a->{dir}, "$w->{runs}/$d[0]", 'and its folder' );
    ok( -e "$a->{dir}/$_", "the folder holds $_" ) for qw(plan.json run.json result.json journal.jsonl);
    is( $a->{path}, "$a->{dir}/result.json", 'path is result.json, as apply answers' );
    like( $a->{fingerprint}, qr/\S/, 'the answer carries the plan fingerprint' );
    is( $a->{fingerprint}, $a->{result}->{plan_fingerprint}, '... the one the result was applied from' );
    my $r = record( $w, $a->{run_id} );
    is( $r->{state}, 'applied', 'the run is applied' );
    is( $r->{approval}{by}, 'alice', 'approved by the actor, resolved as approve resolves it' );
    is( $r->{approval}{note}, 'basket write', 'with the note' );
    is( $r->{approval}{fingerprint}, $a->{fingerprint}, 'against the plan fingerprint' );
    is( $r->{idem}{key}, 'RA-1', 'the run records the key' );
    is_deeply( [ sort keys %{ $a->{approval} } ], [qw(approval expires id state)], 'approval: the record as approve answers it' );
    is( $a->{approval}{id}, $a->{run_id}, '... of this run' );
    is( $a->{approval}{state}, 'approved', '... approved' );
    is( $a->{approval}{approval}{by}, 'alice', '... by the actor' );

    # the same request as run, approve, apply makes the same folder
    my $v = fresh('three');
    my $p = $v->{svc}->execute( { op => 'core.make', phase => 'run', params => { model => 'res.partner', 'set.name' => 'RA One' } } );
    my $ap = $v->{svc}->execute( { phase => 'approve', plan => $p->{run_id}, note => 'basket write', idem => 'T-1' } );
    my $ok = $v->{svc}->execute( { phase => 'apply', plan => $p->{run_id}, idem => 'T-1' } );
    is_deeply( plan_body("$a->{dir}/plan.json"), plan_body( $p->{path} ), 'plan.json is the plan run writes' );
    my $r3 = record( $v, $p->{run_id} );
    is_deeply( [ @{ $r->{approval} }{qw(by note)} ], [ @{ $r3->{approval} }{qw(by note)} ], 'the approval is the one approve records' );
    is_deeply( [ @$r{qw(state op changes buckets)} ], [ @$r3{qw(state op changes buckets)} ], 'the run record is the same' );
    my $res1 = $JSON->decode( slurp("$a->{dir}/result.json") );
    my $res3 = $JSON->decode( slurp("$ok->{dir}/result.json") );
    is_deeply( [ @$res1{qw(applied op total counts by_bucket)} ], [ @$res3{qw(applied op total counts by_bucket)} ], 'result.json is the one apply writes' );
    is_deeply( [ sort keys %$a ], [ sort( keys %$ok, qw(run_id fingerprint approval) ) ], 'the answer is apply\'s with run_id, fingerprint and approval' );
    is( scalar @{ $w->{fake}->calls } - $calls0, scalar @{ $v->{fake}->calls }, 'run-apply sends Odoo the calls the three requests send' );
    $T::RunApplyFake::FAKE = $w->{fake};    # the first world's instance again

    # a repeat: the first answer, nothing written, nothing sent
    my $calls1 = @{ $w->{fake}->calls };
    cmp_ok( $calls1, '>', $calls0, 'the first request spoke to Odoo' );
    my $b = ra( $w, 'RA-1' );
    is( $b->{kind}, 'result', 'a repeat answers the result' );
    is( $b->{repeat}, 1, 'marked repeat: 1' );
    is( $b->{run_id}, $a->{run_id}, 'of the first run' );
    is( $b->{fingerprint}, $a->{fingerprint}, 'with its fingerprint' );
    is_deeply( $b->{approval}, $a->{approval}, 'and its approval' );
    is_deeply( $b->{result}->counts, $a->{result}->counts, 'the same counts' );
    is( @{ $w->{fake}->calls } + 0, $calls1, 'nothing was sent to Odoo' );
    is( partners($w), 1, 'still one partner' );
    is( scalar( run_dirs($w) ), 1, 'no new run folder' );

    my $e = caught( sub { ra( $w, 'RA-1', name => 'Another' ) } );
    is( $e && $e->code, 'idem-mismatch', 'the key with another request is refused/idem-mismatch' );
    like( $e && $e->message, qr/\Q$a->{run_id}\E/, '... naming the run' );

    # it reverts like any applied plan
    my $rv = $w->{svc}->execute( { phase => 'revert', journal => "$a->{dir}/journal.jsonl" } );
    is( $rv->{kind}, 'plan', 'revert plans the undo of a run-apply' );
    $w->{svc}->execute( { phase => 'approve', plan => $rv->{run_id} } );
    my $un = $w->{svc}->execute( { phase => 'apply', plan => $rv->{run_id} } );
    ok( $un->{result}->ok, '... and applies' );
    is( partners($w), 0, 'the partner is gone' );
    is( record( $w, $a->{run_id} )->{state}, 'reverted', 'the run-apply run is reverted' );
}

# --- the key: required, and never shared with the three-request path --------------------------------------------------
{
    my $w = fresh('keys');
    my $e = caught( sub { ra( $w, undef ) } );
    is( $e && $e->kind, 'usage', 'run-apply without a key is a usage error' );
    like( $e && $e->message, qr/run-apply needs idem/, '... saying so' );
    $e = caught( sub { ra( $w, 'x' x 129 ) } );
    is( $e && $e->kind, 'usage', 'a key over 128 characters is a usage error' );

    my $p = $w->{svc}->execute( { op => 'core.make', phase => 'run', idem => 'K-RUN', params => { model => 'res.partner', 'set.name' => 'RA One' } } );
    $e = caught( sub { ra( $w, 'K-RUN' ) } );
    is( $e && $e->kind, 'refused', 'a key bound by a run is refused for run-apply' );
    is( $e && $e->code, 'idem-phase', 'refused/idem-phase' );
    like( $e && $e->message, qr/bound by a run request/, '... naming the phase' );
    like( $e && $e->message, qr/\Q$p->{run_id}\E/, '... and the run' );

    my $q = $w->{svc}->execute( { op => 'core.make', phase => 'run', params => { model => 'res.partner', 'set.name' => 'Q' } } );
    $w->{svc}->execute( { phase => 'approve', plan => $q->{run_id}, idem => 'K-APP' } );
    $e = caught( sub { ra( $w, 'K-APP' ) } );
    is( $e && $e->code, 'idem-phase', 'a key bound by an approve is refused for run-apply' );
    like( $e && $e->message, qr/bound by a approve request/, '... naming approve' );

    $e = caught( sub { $w->{svc}->execute( { op => 'core.get', phase => 'run-apply', idem => 'K-READ', params => { model => 'res.partner', id => 1 } } ) } );
    is( $e && $e->kind, 'usage', 'a read is refused for run-apply' );
    is( scalar( run_dirs($w) ), 2, 'none of the refused requests left a run' );
    is( partners($w), 0, 'nor a record' );
}

# --- nothing to do: answered nothing, no approval -----------------------------------------------------------------------
{
    my $w = fresh('nothing');
    my $id = $w->{fake}->insert( 'res.partner', { name => 'Same' } );
    my $a = $w->{svc}->execute( { op => 'core.set', phase => 'run-apply', idem => 'N-1', params => { model => 'res.partner', id => $id, 'set.name' => 'Same' } } );
    is( $a->{kind}, 'nothing', 'a plan with nothing to do answers nothing' );
    is( $a->{idem}, 'N-1', '... with the key' );
    ok( $a->{run_id}, '... and the run' );
    my $r = record( $w, $a->{run_id} );
    is( $r->{state}, 'nothing', 'the run is closed at planning' );
    ok( !$r->{approval}, 'and has no approval' );
    ok( !-e "$a->{dir}/result.json", 'nor a result' );
    my $b = $w->{svc}->execute( { op => 'core.set', phase => 'run-apply', idem => 'N-1', params => { model => 'res.partner', id => $id, 'set.name' => 'Same' } } );
    is( $b->{kind}, 'nothing', 'a repeat answers nothing again' );
    is( $b->{repeat}, 1, '... as a repeat' );
}

# --- a caller that may not approve and apply is refused before anything is written ---------------------------------------
{
    my $w = fresh( 'ro', conf => { allow_writes => undef } );
    my $calls0 = @{ $w->{fake}->calls };
    my $e = caught( sub { ra( $w, 'RO-1' ) } );
    is( $e && $e->code, 'read-only', 'a config without allow_writes is refused/read-only' );
    is( scalar( run_dirs($w) ), 0, '... before a run folder is made' );
    ok( !-d "$w->{runs}/.idem", '... or the key taken' );
    is( @{ $w->{fake}->calls } + 0, $calls0, '... or Odoo asked' );

    my $n = fresh( 'noruns', conf => { runs_dir => undef } );
    $e = caught( sub { ra( $n, 'NR-1' ) } );
    is( $e && $e->kind, 'config', 'a config without runs_dir is refused (config)' );
}

# --- through oomd: the wire answer, the trail, the health answer, and the time it takes -----------------------------------
{
    my $w = oomd_world( audit => 1 );
    oomd_start( $w, name => 'ra', extra => "workers = 1\n" );
    my $h = oomd_ask( $w, 'ra', { verb => 'health' } )->{result};
    ok( ( grep { $_ eq 'run-apply' } @{ $h->{phases} // [] } ), 'the health answer lists run-apply among the phases' ) or diag explain $h->{phases};
    my $req = { op => 'core.make', phase => 'run-apply', actor => 'binding:7', note => 'immediate', idem => 'W-1', id => 'r1',
        params => { model => 'res.partner', 'set.name' => 'Wire' }, options => { batch => 1 } };
    my $res = oomd_ask( $w, 'ra', $req );
    ok( $res->{ok}, 'run-apply over the socket is answered' ) or diag explain $res;
    my $r = $res->{result} // {};
    is( $r->{kind}, 'result', 'kind: result' );
    ok( $r->{result}{ok} // ( !@{ $r->{result}{failed_changes} // [] } ), '... applied' );
    ok( $r->{run_id} && $r->{dir} && $r->{path} && $r->{fingerprint}, 'run_id, dir, path and fingerprint' );
    is( $r->{approval}{approval}{by}, 'binding:7', 'approved by the request\'s actor' );
    is( $r->{approval}{approval}{note}, 'immediate', 'with its note' );
    is( $r->{idem}, 'W-1', 'idem' );
    my $again = oomd_ask( $w, 'ra', { %$req, id => 'r2' } );
    is( $again->{result}{repeat}, 1, 'a repeat over the socket' );
    is( $again->{result}{run_id}, $r->{run_id}, '... of the same run' );
    my $state = slurp("$w->{dir}/state.json") // '';
    my $count = () = $state =~ /"name":"Wire"/g;
    is( $count, 1, 'one record in the instance' );
    my $none = oomd_ask( $w, 'ra', { %$req, id => 'r3', idem => undef } );
    is( $none->{error}{kind}, 'usage', 'no key on the wire is a usage error' );

    my @lines = map { $JSON->decode($_) } grep { length } split /\n/, slurp("$w->{dir}/audit.jsonl") // '';
    my @cmd = grep { $_->{event} eq 'command' && ( $_->{idem} // '' ) eq 'W-1' } @lines;
    is( scalar @cmd, 2, 'the trail has one command line per request' ) or diag explain \@cmd;
    is( $cmd[0]{command}, 'run-apply', 'command: run-apply' );
    is( $cmd[0]{run}, $r->{run_id}, '... with the run id' );
    is( $cmd[0]{actor}, 'binding:7', '... the actor' );
    is( $cmd[0]{outcome}, 'ok', '... ok' );
    is( $cmd[1]{repeat}, 1, 'the repeat\'s line says repeat' );
    ok( !( grep { $_->{event} eq 'command' && ( $_->{command} // '' ) =~ /\A(?:run|approve|apply)\z/ } @lines ), 'and no run, approve or apply command line' );
    ok( ( grep { $_->{event} eq 'approve' && ( $_->{idem} // '' ) eq 'W-1' } @lines ), 'the approve event carries the key' );

    # the timing of docs/specs/core-67.md: one run-apply against run, approve and apply on the same write
    if ( $ENV{OOM_RUN_APPLY_TIMING} ) {
        my $n = 20;
        my ( @one, @three );
        for my $i ( 1 .. $n ) {
            my $t0 = Time::HiRes::time();
            my $x = oomd_ask( $w, 'ra', { %$req, id => "t1-$i", idem => "T1-$i", params => { model => 'res.partner', 'set.name' => "T1 $i" } } );
            push @one, Time::HiRes::time() - $t0;
            $x->{ok} or diag explain $x;
            $t0 = Time::HiRes::time();
            my $p = oomd_ask( $w, 'ra', { op => 'core.make', phase => 'run', id => "t3-$i", params => { model => 'res.partner', 'set.name' => "T3 $i" } } );
            oomd_ask( $w, 'ra', { phase => 'approve', id => "t3a-$i", plan => $p->{result}{run_id}, actor => 'binding:7', note => 'immediate', idem => "T3-$i" } );
            my $y = oomd_ask( $w, 'ra', { phase => 'apply', id => "t3b-$i", plan => $p->{result}{run_id}, idem => "T3-$i" } );
            push @three, Time::HiRes::time() - $t0;
            $y->{ok} or diag explain $y;
        }
        my $median = sub (@v) { @v = sort { $a <=> $b } @v; return ( $v[ $#v / 2 ] + $v[ @v / 2 ] ) / 2 };
        diag sprintf( 'core-67 timing over the fake, median of %d: run-apply %.1f ms; run + approve + apply %.1f ms', $n, 1000 * $median->(@one), 1000 * $median->(@three) );
    }
    oomd_stop( $w, 'ra' );
}

done_testing;
