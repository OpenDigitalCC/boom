use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Path qw(remove_tree);
use File::Temp qw(tempdir);
use JSON::PP ();
use POSIX ();
use lib 't/lib';

use Odoo::Test::FakeOdoo;
use Odoo::Test::Oomd qw(oomd_world oomd_start oomd_stop oomd_ask slurp spew);
use Odoo::Ops::Client::Daemon;
use Odoo::Ops::Config;
use Odoo::Ops::Runs;
use Odoo::Ops::Service;

# docs/specs/runs-6.md, "O-10: an idempotency key": a caller that may send a request twice gives a key, and a repeat is
# answered with the first result. The key is kept per (instance, login), with the run it made.

my $JSON = JSON::PP->new->canonical;
sub caught ($code) { my $ok = eval { $code->(); 1 }; return $ok ? undef : $@ }

# --- the library: Odoo::Ops::Service over a counting fake ---------------------------------------------------
{
    package T::IdemFake;
    our ( $FAKE, $LOGIN ) = ( undef, 'tester' );
    sub context_args { return ( credential => { login => $LOGIN, api_key => 'k' }, transport => $FAKE, retries => [0] ) }
    $INC{'T/IdemFake.pm'} = 1;
}
$ENV{OOM_OPS_TEST_TRANSPORT} = 'T::IdemFake';

my $tmp = tempdir( CLEANUP => 1 );
spew( "$tmp/key", "k\n" );
chmod 0600, "$tmp/key";
sub fresh ($name) {
    my $dir = "$tmp/$name";
    mkdir $dir;
    mkdir "$dir/runs";
    spew( "$dir/audit.jsonl", '' );
    chmod 0600, "$dir/audit.jsonl";
    $T::IdemFake::FAKE = Odoo::Test::FakeOdoo->new(
        series => 16,
        fields => { 'res.partner' => { name => { type => 'char', store => 1 }, ref => { type => 'char', store => 1 } } },
    );
    my $cfg = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', api_key_file => "$tmp/key",
        runs_dir => "$dir/runs", allow_writes => 1, actor => 'alice', audit_log => "$dir/audit.jsonl" );
    return { dir => $dir, runs => "$dir/runs", cfg => $cfg, svc => Odoo::Ops::Service->new( config => $cfg ), fake => $T::IdemFake::FAKE };
}
sub run_dirs ($w) { opendir my $dh, $w->{runs} or die; my @d = sort grep { !/^\./ } readdir $dh; closedir $dh; return @d }
sub make ($w, $key, %o) {
    return $w->{svc}->execute( { op => 'core.make', phase => 'run', params => { model => 'res.partner', 'set.name' => $o{name} // 'Idem One' },
        ( defined $key ? ( idem => $key ) : () ), %{ $o{req} // {} } } );
}
sub partners ($w) { scalar @{ $w->{fake}->all_ids('res.partner') } }

{
    my $w = fresh('lib');
    my $a = make( $w, 'K-1' );
    is( $a->{kind}, 'plan', 'run with a key plans' );
    is( $a->{idem}, 'K-1', 'the answer says the key' );
    ok( !$a->{repeat}, 'and is not a repeat' );
    my $b = make( $w, 'K-1' );
    is( $b->{kind}, 'plan', 'the same request again: a plan' );
    is( $b->{run_id}, $a->{run_id}, 'the first run, no new one' );
    is( $b->{repeat}, 1, 'marked repeat: 1' );
    is( $b->{idem}, 'K-1', 'with the key' );
    is( $b->{plan}->fingerprint, $a->{plan}->fingerprint, 'the same plan' );
    is_deeply( [ run_dirs($w) ], [ $a->{run_id} ], 'one run folder' );
    my $run = ( Odoo::Ops::Runs->new( dir => $w->{runs} )->list )[0];
    is_deeply( [ @{ $run->{idem} }{qw(key owner)} ], [ 'K-1', 'tester' ], 'the run records the key and its owner' );
    like( $run->{idem}{request}, qr/\A[0-9a-f]{64}\z/, '... and a digest of the request' );
    my $none = make( $w, undef );
    isnt( $none->{run_id}, $a->{run_id}, 'a request with no key makes its own run' );
    ok( !exists $none->{idem}, '... and says no key' );

    # approve and apply, each with the key
    my $ap = $w->{svc}->execute( { phase => 'approve', plan => $a->{path}, idem => 'K-1' } );
    is( $ap->{kind}, 'approved', 'approve with the key' );
    ok( !$ap->{repeat}, '... first time' );
    $ap = $w->{svc}->execute( { phase => 'approve', plan => $a->{path}, idem => 'K-1' } );
    is( $ap->{repeat}, 1, 'an approve again is a repeat' );
    is( $ap->{record}{state}, 'approved', '... of the same approval' );
    my $calls0 = @{ $w->{fake}->calls };
    my $ok = $w->{svc}->execute( { phase => 'apply', plan => $a->{path}, idem => 'K-1' } );
    is( $ok->{kind}, 'result', 'apply with the key' );
    ok( !$ok->{repeat}, '... first time' );
    is( partners($w), 1, 'one partner made' );
    my $calls1 = @{ $w->{fake}->calls };
    cmp_ok( $calls1, '>', $calls0, 'the apply spoke to Odoo' );

    my $again = $w->{svc}->execute( { phase => 'apply', plan => $a->{path}, idem => 'K-1' } );
    is( $again->{kind}, 'result', 'apply again with the key: the result' );
    is( $again->{repeat}, 1, 'marked repeat: 1' );
    is( $again->{idem}, 'K-1', 'with the key' );
    is_deeply( $again->{result}->counts, $ok->{result}->counts, 'the same counts' );
    is( $again->{result}->{journal}, $ok->{result}->{journal}, 'the same journal' );
    my $rep = make( $w, 'K-1' );
    is( $rep->{kind}, 'result', 'the request again after it was applied: the applied result' );
    is( $rep->{repeat}, 1, 'marked repeat: 1' );
    is( $rep->{run_id}, $a->{run_id}, 'of the first run' );
    is( @{ $w->{fake}->calls } + 0, $calls1, 'nothing was sent to Odoo for either repeat' );
    is( partners($w), 1, 'still one partner' );
    my $no = caught( sub { $w->{svc}->execute( { phase => 'apply', plan => $a->{path} } ) } );
    is( $no && $no->code, 'applied', 'without the key the same apply is refused/applied, as ever' );

    # a key means one request
    my $e = caught( sub { make( $w, 'K-1', name => 'Another' ) } );
    is( $e && $e->kind, 'refused', 'the key with other parameters is refused' );
    is( $e && $e->code, 'idem-mismatch', 'refused/idem-mismatch' );
    like( $e && $e->message, qr/\Q$a->{run_id}\E/, '... naming the run the key belongs to' );
    $e = caught( sub { $w->{svc}->execute( { op => 'core.set', phase => 'run', idem => 'K-1', params => { model => 'res.partner', id => 1, 'set.name' => 'x' } } ) } );
    is( $e && $e->code, 'idem-mismatch', 'the key with another operation is refused/idem-mismatch' );
    my $other = make( $w, undef );
    $e = caught( sub { $w->{svc}->execute( { phase => 'apply', plan => $other->{path}, idem => 'K-1' } ) } );
    is( $e && $e->code, 'idem-mismatch', 'an apply of another run with the key is refused/idem-mismatch' );
    like( $e && $e->message, qr/\Q$a->{run_id}\E/, '... naming the run' );
    is( partners($w), 1, 'none of those made a record' );

    # the audit names the key and says repeat
    my $audit = slurp("$w->{dir}/audit.jsonl");
    my @lines = map { $JSON->decode($_) } grep { length } split /\n/, $audit;
    ok( ( grep { $_->{event} eq 'plan' && ( $_->{idem} // '' ) eq 'K-1' } @lines ), 'the plan line carries the key' );
    ok( ( grep { $_->{event} eq 'apply' && ( $_->{idem} // '' ) eq 'K-1' } @lines ), 'the apply line carries the key' );
    ok( ( grep { $_->{event} eq 'approve' && ( $_->{idem} // '' ) eq 'K-1' } @lines ), 'the approve line carries the key' );
}

# --- per login --------------------------------------------------------------------------------------------------
{
    my $w = fresh('login');
    my $a = make( $w, 'K-L' );
    local $T::IdemFake::LOGIN = 'other@example.com';
    my $b = make( $w, 'K-L' );
    isnt( $b->{run_id}, $a->{run_id}, 'a key from one login never answers another' );
    ok( !$b->{repeat}, '... it makes its own run' );
    my $b2 = make( $w, 'K-L' );
    is( $b2->{run_id}, $b->{run_id}, 'and that login repeats to its own' );
    $T::IdemFake::LOGIN = 'tester';
    is( make( $w, 'K-L' )->{run_id}, $a->{run_id}, 'the first login still has its own' );
}

# --- the key is kept as long as its run is kept -------------------------------------------------------------------
{
    my $w = fresh('expiry');
    my $a = make( $w, 'K-W' );
    my $runs = Odoo::Ops::Runs->new( dir => $w->{runs} );
    $runs->withdraw( $a->{run_id}, by => 'alice' );
    my $b = make( $w, 'K-W' );
    isnt( $b->{run_id}, $a->{run_id}, 'a withdrawn run frees its key' );

    # a failed run, closed
    my $c = make( $w, 'K-C', name => 'C' );
    $w->{svc}->execute( { phase => 'approve', plan => $c->{path} } );
    $w->{fake}->refuse_model( 'res.partner', 'Contact', 'base.group_system' );
    my $res = eval { $w->{svc}->execute( { phase => 'apply', plan => $c->{path}, idem => 'K-C' } ) };
    ok( $res && !$res->{result}->ok, 'a run that failed' ) or diag $@;
    my $same = make( $w, 'K-C', name => 'C' );
    is( $same->{kind}, 'result', 'a failed run answers its key with its result' );
    is( $same->{repeat}, 1, '... as a repeat' );
    $runs->close_run( $c->{run_id}, by => 'alice', reason => 'the caller ended it' );
    $w->{fake}->allow_model('res.partner');
    my $d = make( $w, 'K-C', name => 'C' );
    is( $d->{kind}, 'plan', 'a closed run frees its key: the request plans again' );
    isnt( $d->{run_id}, $c->{run_id}, '... as a new run' );
    ok( !$d->{repeat}, 'not a repeat' );

    # the run folder removed
    my $f = make( $w, 'K-R', name => 'R' );
    remove_tree( "$w->{runs}/$f->{run_id}" );
    my $g = make( $w, 'K-R', name => 'R' );
    ok( !$g->{repeat}, 'a removed run frees its key' );
    ok( -d "$w->{runs}/$g->{run_id}", '... and the new run is there' );
}

# --- what a key may be sent with ----------------------------------------------------------------------------------
{
    my $w = fresh('use');
    for my $bad ( 'x' x 129, "tab\there", '', "caf\x{e9}" ) {
        my $e = caught( sub { make( $w, $bad ) } );
        is( $e && $e->kind, 'usage', 'a key that is empty, over 128, or not printable ASCII is a usage error (' . length($bad) . ' chars)' );
    }
    my $e = caught( sub { make( $w, [ 1 ] ) } );
    is( $e && $e->kind, 'usage', 'a key that is not a string is a usage error' );
    ok( !make( $w, 'x' x 128 )->{repeat}, 'a key of 128 characters is allowed' );
    ok( !make( $w, 'a b/c:d.e-f_g' )->{repeat}, 'and any printable characters' );
    $e = caught( sub { $w->{svc}->execute( { op => 'core.get', phase => 'run', idem => 'K-G', params => { model => 'res.partner', id => 1 } } ) } );
    is( $e && $e->kind, 'usage', 'a key on a read is a usage error' );
    like( $e && $e->message, qr/core\.get is a read/, '... saying why' );
    $e = caught( sub { make( $w, 'K-X', req => { phase => 'check' } ) } );
    is( $e && $e->kind, 'usage', 'a key on --check is a usage error' );
    $e = caught( sub { $w->{svc}->execute( { phase => 'revert', journal => "$w->{runs}/x/journal.jsonl", idem => 'K-Y' } ) } );
    is( $e && $e->kind, 'usage', 'a key on a revert is a usage error' );
    like( $e && $e->message, qr/run, apply and approve/, '... saying where it goes' );
    is( scalar( run_dirs($w) ), 2, 'none of the refused requests left a run (only the two allowed keys did)' );
}

# --- two requests with one key at once ------------------------------------------------------------------------------
{
    my $w = fresh('race');
    pipe( my $go_r, my $go_w ) or die $!;
    my @kids;
    for my $n ( 1 .. 3 ) {
        pipe( my $r, my $wr ) or die $!;
        my $pid = fork // die $!;
        if ( !$pid ) {
            close $go_w;
            close $r;
            my $x = <$go_r>;    # the start gun is the close of the write end
            my $res = eval { make( $w, 'K-RACE' ) };
            print {$wr} ( $res ? "$res->{run_id} " . ( $res->{repeat} ? 1 : 0 ) : 'error' ), "\n";
            close $wr;
            POSIX::_exit(0);
        }
        close $wr;
        push @kids, [ $pid, $r ];
    }
    close $go_r;
    close $go_w;
    my @out;
    for my $k (@kids) {
        my $line = readline $k->[1];
        chomp $line if defined $line;
        push @out, $line // 'none';
        waitpid $k->[0], 0;
    }
    my %ids = map { ( split ' ', $_ )[0] => 1 } @out;
    is( scalar( keys %ids ), 1, 'three requests with one key at once all get one run' ) or diag explain \@out;
    is( scalar( run_dirs($w) ), 1, '... and one folder is made' );
    is( scalar( grep { / 1\z/ } @out ), 2, '... two of them are repeats' ) or diag explain \@out;
}

# --- the command line, in-process and through oomd, say the same -------------------------------------------------
{
    my $w = oomd_world( audit => 1 );
    my $conf = $w->{ops_conf};
    my $oom = sub (@args) {
        local %ENV = ( %ENV, %{ $w->{env} } );
        my $err = "$w->{dir}/stderr";
        my $out = qx($^X bin/oom-ops @args 2>$err);
        return ( $out, $? >> 8, slurp($err) // '' );
    };
    my @make = ( 'run', 'core.make', '--conf', $conf, '--set', 'model=res.partner', '--set', 'set.name=Idem' );
    my ( $o1, $r1 ) = $oom->( @make, '--idem', 'CLI-1' );
    is( $r1, 0, 'oom-ops run --idem plans' );
    like( $o1, qr/^idem: CLI-1$/m, 'and prints the key' );
    unlike( $o1, qr/^repeat:/m, 'not as a repeat' );
    my ($plan) = $o1 =~ m{--plan (\S+/plan\.json)};
    my ( $o2, $r2 ) = $oom->( @make, '--idem', 'CLI-1' );
    is( $r2, 0, 'again' );
    like( $o2, qr/^idem: CLI-1$/m, 'it prints the key' );
    like( $o2, qr/^repeat: 1$/m, 'and repeat: 1' );
    ( my $q = $o2 ) =~ s/\nidem:.*//s;
    ( my $p = $o1 ) =~ s/\nidem:.*//s;
    is( $q, $p, 'the plan printed is the same' );
    my ( $j ) = $oom->( @make, '--idem', 'CLI-1', '--json' );
    my $jd = eval { JSON::PP->new->decode($j) } // {};
    is( $jd->{idem}, 'CLI-1', '--json carries idem' );
    is( $jd->{repeat}, 1, 'and repeat' );
    my ( $ap ) = $oom->( 'approve', '--conf', $conf, '--plan', $plan, '--idem', 'CLI-1', '--json' );
    my $apd = eval { JSON::PP->new->decode($ap) } // {};
    is( $apd->{idem}, 'CLI-1', 'approve --idem says the key' );
    my ( $a1, $ar1 ) = $oom->( 'apply', '--conf', $conf, '--plan', $plan, '--idem', 'CLI-1' );
    is( $ar1, 0, 'apply --idem applies' );
    like( $a1, qr/^idem: CLI-1$/m, '... and says the key' );
    my ( $a2, $ar2 ) = $oom->( 'apply', '--conf', $conf, '--plan', $plan, '--idem', 'CLI-1' );
    is( $ar2, 0, 'apply --idem again exits 0' );
    like( $a2, qr/^repeat: 1$/m, '... as a repeat' );
    like( $a2, qr/made: res\.partner \d+/, '... with the first result' );
    my ( $a3 ) = $oom->( @make, '--idem', 'CLI-1' );
    like( $a3, qr/^made: res\.partner \d+$/m, 'run --idem after the apply prints the applied result' );
    like( $a3, qr/^repeat: 1$/m, '... as a repeat' );
    my ( $mm, $mr, $me ) = $oom->( 'run', 'core.make', '--conf', $conf, '--set', 'model=res.partner', '--set', 'set.name=Else', '--idem', 'CLI-1' );
    is( $mr, 1, 'a different request with the key exits 1' );
    like( $me, qr/oom-ops: refused\/idem-mismatch: .*20\d{12}-core\.make/, '... printing refused/idem-mismatch and the run' );
    my $state = slurp("$w->{dir}/state.json");
    my $count = () = $state =~ /"name":"Idem"/g;
    is( $count, 1, 'one record in the instance' );

    # through a daemon: the same registry, the same answers
    oomd_start( $w, name => 'idem', extra => "workers = 2\n" );
    my $viad = sub (@args) {
        local %ENV = ( %ENV, %{ $w->{env} } );
        my $out = qx($^X bin/oom-ops --daemon idem @args 2>$w->{dir}/stderr);
        return ( $out, $? >> 8, slurp("$w->{dir}/stderr") // '' );
    };
    my ( $d1, $dr1 ) = $viad->( 'run', 'core.make', '--conf', $conf, '--set', 'model=res.partner', '--set', 'set.name=Daemon', '--idem', 'D-1' );
    is( $dr1, 0, 'through oomd: run --idem plans' );
    my ($dplan) = $d1 =~ m{--plan (\S+/plan\.json)};
    my ( $d2 ) = $viad->( 'run', 'core.make', '--conf', $conf, '--set', 'model=res.partner', '--set', 'set.name=Daemon', '--idem', 'D-1' );
    like( $d2, qr/^repeat: 1$/m, 'and repeats' );
    my ($dplan2) = $d2 =~ m{--plan (\S+/plan\.json)};
    is( $dplan2, $dplan, '... to the same run' );
    my $res = oomd_ask( $w, 'idem', { op => 'core.make', phase => 'run', id => 'x1', idem => 'D-1', params => { model => 'res.partner', 'set.name' => 'Daemon' } } );
    ok( $res->{ok}, 'a request with idem is answered' );
    is( $res->{result}{repeat}, 1, 'result.repeat' );
    is( $res->{result}{idem}, 'D-1', 'result.idem' );
    $res = oomd_ask( $w, 'idem', { op => 'core.make', phase => 'run', id => 'x2', idem => 'D-1', params => { model => 'res.partner', 'set.name' => 'Other' } } );
    ok( !$res->{ok}, 'another request with the key is refused' );
    is( $res->{error}{code}, 'idem-mismatch', 'refused/idem-mismatch on the wire' );
    $res = oomd_ask( $w, 'idem', { op => 'core.make', phase => 'run', id => 'x3', idem => 'x' x 200, params => { model => 'res.partner', 'set.name' => 'Daemon' } } );
    is( $res->{error}{kind}, 'usage', 'a key over 128 characters is a usage error on the wire' );
    $viad->( 'approve', '--conf', $conf, '--plan', $dplan, '--idem', 'D-1' );
    my ( $da1 ) = $viad->( 'apply', '--conf', $conf, '--plan', $dplan, '--idem', 'D-1' );
    unlike( $da1, qr/^repeat:/m, 'through oomd: the first apply' );
    my ( $da2, $dar2 ) = $viad->( 'apply', '--conf', $conf, '--plan', $dplan, '--idem', 'D-1' );
    is( $dar2, 0, 'the second apply exits 0' );
    like( $da2, qr/^repeat: 1$/m, 'and is a repeat' );

    # the library client over the socket
    my $client = Odoo::Ops::Client::Daemon->new( socket => $w->{socket}{idem}, fallback => 0 );
    my $ca = $client->run( 'core.make', { model => 'res.partner', 'set.name' => 'Client' }, idem => 'C-1' );
    is( $ca->{via}, 'daemon', 'the library client over the socket' );
    is( $ca->{idem}, 'C-1', 'gives the key' );
    my $cb = $client->run( 'core.make', { model => 'res.partner', 'set.name' => 'Client' }, idem => 'C-1' );
    is( $cb->{repeat}, 1, 'a repeat' );
    is( $cb->{run_id}, $ca->{run_id}, 'of the same run' );
    my $ce = caught( sub { $client->run( 'core.make', { model => 'res.partner', 'set.name' => 'Else' }, idem => 'C-1' ) } );
    is( $ce && $ce->code, 'idem-mismatch', 'a mismatch is the same Odoo::Error' );
    oomd_stop( $w, 'idem' );

    # the audit file holds the key and no value
    my $audit = slurp("$w->{dir}/audit.jsonl") // '';
    like( $audit, qr/"idem":"CLI-1"/, 'the audit holds the key' );
    unlike( $audit, qr/Daemon|Client/, 'and no parameter value' );
    ok( !-d "$w->{runs}/.idem" || ( stat "$w->{runs}/.idem" )[2] & 0077 ? 0 : 1, 'the registry folder is owner-only' );
}

done_testing;
