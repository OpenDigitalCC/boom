use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Path qw(make_path);
use JSON::PP ();
use POSIX ();
use Time::HiRes ();
use lib 't/lib';

use Odoo::Ops::Daemon;
use Odoo::Ops::Client::Daemon;
use Odoo::Test::Oomd qw(oomd_world oomd_start oomd_stop oomd_ask slurp spew);

# oomd-39 (docs/specs/oomd-39.md): a running oomd takes a changed pack list without a restart. The config's
# `namespaces`, a reload that has no gap (the `reload` verb and SIGHUP), the generation, a reload that fails, and
# requests sent without pause across reloads.

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
my @worlds;
sub world (%o) {
    my $w = oomd_world(%o);
    # the namespaces of the tests come from the config; the generation of the worker that answered is stamped on each answer
    $w->{env}{ODOO_OPS_NAMESPACES}         = 'Odoo::Test::OomdOps';
    $w->{env}{OOMD_TEST_STAMP_GENERATION} = 1;
    $w->{env}{PERL5LIB} = "$w->{dir}/lib:" . $w->{env}{PERL5LIB};
    make_path("$w->{dir}/lib");
    push @worlds, $w;
    return $w;
}
END { for my $w (@worlds) { oomd_stop( $w, $_ ) for keys %{ $w->{pids} // {} } } }

# a namespace of one operation, as a function pack installed after the daemon started would be
sub put_ns ($w, $ns, $op) {
    ( my $rel = $ns ) =~ s{::}{/}g;
    make_path("$w->{dir}/lib/$rel");
    spew( "$w->{dir}/lib/$rel/Say.pm", <<"PM" );
package ${ns}::Say;
use strict; use warnings;
use parent 'Odoo::Ops::Operation';
sub op_name { '$op' }
sub summary { 'says the namespace' }
sub params { {} }
sub report { { ns => '$ns', pid => \$\$ } }
1;
PM
}

sub write_conf ($w, $name, $extra) { spew( "$w->{dir}/$name.conf", $w->{conf_text} . $extra ) }
sub health ($w, $name) { oomd_ask( $w, $name, { verb => 'health' } )->{result} }
sub say_op ($w, $name, $op) { oomd_ask( $w, $name, { op => $op, id => "say-$op" } ) }

# ---- D-1: the namespaces in the config --------------------------------------------------------------------------
{
    my $w = world();
    put_ns( $w, 'Odoo::Test::RlOne', 'rlone.say' );
    oomd_start( $w, name => 'ns', extra => "workers = 1\nnamespaces = Odoo::Test::RlOne\n" );
    my $r = say_op( $w, 'ns', 'rlone.say' );
    ok( $r->{ok}, 'an operation of a namespace the config names is served (the environment names none of it)' );
    is( $r->{result}{report}{ns}, 'Odoo::Test::RlOne', '... from that namespace' );
    ok( oomd_ask( $w, 'ns', { op => 'oomd.pid' } )->{ok}, 'the environment\'s namespaces are served too' );
    my $h = health( $w, 'ns' );
    is_deeply( $h->{namespaces}, [ 'Odoo::Test::RlOne', 'Odoo::Test::OomdOps' ], 'health: the namespaces, the config\'s then the environment\'s' );
    is( $h->{generation}, 1, 'health: generation 1 at start' );
    oomd_stop( $w, 'ns' );

    # a namespace that holds no module, or whose module does not compile, is a refusal to start
    for my $case ( [ 'Odoo::Test::RlNowhere', qr/namespace Odoo::Test::RlNowhere holds no module/ ], [ 'Odoo::Test::RlBroken', qr/operations do not load/ ] ) {
        make_path("$w->{dir}/lib/Odoo/Test/RlBroken");
        spew( "$w->{dir}/lib/Odoo/Test/RlBroken/Bad.pm", "package Odoo::Test::RlBroken::Bad;\nuse strict;\nthis is not perl;\n1;\n" );
        write_conf( $w, 'bad', "workers = 1\nnamespaces = $case->[0]\n" );
        local %ENV = ( %ENV, %{ $w->{env} } );
        my $out = qx($^X bin/oomd --name bad --config $w->{dir}/bad.conf --foreground 2>&1);
        is( $? >> 8, 2, "$case->[0]: oomd does not start" );
        like( $out, $case->[1], '... and says why' );
        ok( !-e "$w->{dir}/xdg/oomd/bad.sock", '... and leaves no socket' );
    }
    write_conf( $w, 'bad', "workers = 1\nnamespaces = not a name\n" );
    {
        local %ENV = ( %ENV, %{ $w->{env} } );
        my $out = qx($^X bin/oomd --name bad --config $w->{dir}/bad.conf --foreground 2>&1);
        like( $out, qr/namespaces must be a comma list of Perl package names/, 'a namespace that is not a package name is a config error' );
    }
}

# ---- D-2, D-3: the verb adds a namespace; the answer; SIGHUP; the client and the command --------------------------------
{
    my $w = world();
    put_ns( $w, 'Odoo::Test::RlTwo', 'rltwo.say' );
    my $pid = oomd_start( $w, name => 'rl', extra => "workers = 2\n" );
    my $before = health( $w, 'rl' );
    ok( !say_op( $w, 'rl', 'rltwo.say' )->{ok}, 'before: the operation of the new namespace is not served' );
    like( say_op( $w, 'rl', 'rltwo.say' )->{error}{message}, qr/no operation 'rltwo\.say'/, '... "no operation"' );

    write_conf( $w, 'rl', "workers = 2\nnamespaces = Odoo::Test::RlTwo\n" );
    my $ans = oomd_ask( $w, 'rl', { verb => 'reload', id => 'rl-1' } );
    ok( $ans->{ok}, 'reload: answered' );
    is( $ans->{id}, 'rl-1', '... with the request id' );
    is( $ans->{result}{generation}, 2, '... generation 2' );
    is_deeply( $ans->{result}{namespaces}, [ 'Odoo::Test::RlTwo', 'Odoo::Test::OomdOps' ], '... the namespaces' );
    is( ref $ans->{result}{packs}, 'HASH', '... the packs' );
    ok( say_op( $w, 'rl', 'rltwo.say' )->{ok}, 'the moment the verb answers, the new operation is served' );
    my $h = health( $w, 'rl' );
    is( $h->{generation}, 2, 'health: generation 2' );
    is_deeply( $h->{namespaces}, $ans->{result}{namespaces}, 'health: the same namespaces' );
    my %was = map { $_ => 1 } @{ $before->{workers}{pids} };
    is_deeply( [ grep { $was{$_} } @{ $h->{workers}{pids} } ], [], 'the workers are new' );
    is( $h->{pid}, $pid, 'the daemon is the same process' );

    # a namespace taken away is gone at the next reload
    write_conf( $w, 'rl', "workers = 2\n" );
    is( oomd_ask( $w, 'rl', { verb => 'reload' } )->{result}{generation}, 3, 'a second reload: generation 3' );
    ok( !say_op( $w, 'rl', 'rltwo.say' )->{ok}, '... and the namespace left the config, so its operation is gone' );

    # SIGHUP does the same, with no answer to wait for
    write_conf( $w, 'rl', "workers = 2\nnamespaces = Odoo::Test::RlTwo\n" );
    kill 'HUP', $pid;
    my $g;
    for ( 1 .. 100 ) { Time::HiRes::sleep(0.1); $g = health( $w, 'rl' )->{generation}; last if $g == 4 }
    is( $g, 4, 'SIGHUP: generation 4' );
    ok( say_op( $w, 'rl', 'rltwo.say' )->{ok}, '... and the namespace is served' );

    # the client and the command
    local %ENV = ( %ENV, %{ $w->{env} } );
    my $c = Odoo::Ops::Client::Daemon->new( name => 'rl' );
    my $cr = $c->reload;
    is( $cr->{generation}, 5, 'Client::Daemon->reload returns the answer' );
    is_deeply( $cr->{namespaces}, [ 'Odoo::Test::RlTwo', 'Odoo::Test::OomdOps' ], '... with the namespaces' );
    my $out = qx($^X bin/oom-ops --daemon rl reload 2>&1);
    is( $? >> 8, 0, 'oom-ops --daemon rl reload exits 0' );
    like( $out, qr/^reloaded: generation 6, 2 workers$/m, '... and prints the generation' );
    like( $out, qr/^namespaces: Odoo::Test::RlTwo, Odoo::Test::OomdOps$/m, '... the namespaces' );
    $out = qx($^X bin/oom-ops --daemon rl reload --json 2>&1);
    is( JSON::PP::decode_json($out)->{generation}, 7, '--json prints the answer' );
    $out = qx($^X bin/oom-ops reload 2>&1);
    is( $? >> 8, 2, 'without --daemon it is a usage error' );
    like( $out, qr/reload needs --daemon NAME/, '... saying so' );
    my $e = caught { Odoo::Ops::Client::Daemon->new( name => 'nobody' )->reload };
    is( ref $e && $e->code, 'daemon-down', 'a daemon that is not there: daemon-down' );

    # the peer rule holds for the verb as for every request (the same accept path): the log shows the verb served
    like( slurp("$w->{dir}/xdg/oomd/rl.log"), qr/op=reload outcome=ok/, 'the log records the verb and its outcome' );
    oomd_stop( $w, 'rl' );
}

# ---- D-2: a reload that fails leaves the old workers serving ----------------------------------------------------------
{
    my $w = world();
    put_ns( $w, 'Odoo::Test::RlThree', 'rlthree.say' );
    my $pid = oomd_start( $w, name => 'fl', extra => "workers = 2\nnamespaces = Odoo::Test::RlThree\n" );
    my $h0 = health( $w, 'fl' );
    make_path("$w->{dir}/lib/Odoo/Test/RlBroken");
    spew( "$w->{dir}/lib/Odoo/Test/RlBroken/Bad.pm", "package Odoo::Test::RlBroken::Bad;\nuse strict;\nthis is not perl;\n1;\n" );
    my %cases = (
        'a config that does not load'      => [ "workers = 2\nbogus = 1\n",                                       qr/unknown key 'bogus'/ ],
        'a namespace that does not load'   => [ "workers = 2\nnamespaces = Odoo::Test::RlBroken\n",              qr/operations do not load/ ],
        'a namespace that is not there'    => [ "workers = 2\nnamespaces = Odoo::Test::RlGhost\n",               qr/namespace Odoo::Test::RlGhost holds no module/ ],
        'a pack that is named and absent'  => [ "workers = 2\nnamespaces = Odoo::Test::RlThree\npack = ghost\n", qr/pack ghost/ ],
        'another instance'                 => [ ( $w->{conf_text} =~ s/db = local16/db = other/r ),               qr/a daemon serves one instance/, 1 ],
    );
    for my $why ( sort keys %cases ) {
        my ( $text, $re, $whole ) = @{ $cases{$why} };
        spew( "$w->{dir}/fl.conf", $whole ? $text . "workers = 2\n" : $w->{conf_text} . $text );
        my $ans = oomd_ask( $w, 'fl', { verb => 'reload', id => 'f-1' } );
        ok( !$ans->{ok}, "$why: the reload is refused" );
        is( $ans->{id}, 'f-1', '... with the request id' );
        is( $ans->{error}{kind}, 'config', '... a config error' );
        like( $ans->{error}{message}, $re, '... naming why' );
        like( $ans->{error}{message}, qr/generation 1 keeps serving/, '... and that the old workers serve' );
        my $h = health( $w, 'fl' );
        is( $h->{generation}, 1, '... the generation is unchanged' );
        is_deeply( $h->{workers}{pids}, $h0->{workers}{pids}, '... and so are the workers' );
        my $r = say_op( $w, 'fl', 'rlthree.say' );
        ok( $r->{ok}, '... which still answer' );
        is( $r->{oomd_generation}, 1, '... as generation 1' );
    }
    like( slurp("$w->{dir}/xdg/oomd/fl.log"), qr/reload refused: .*namespace Odoo::Test::RlGhost holds no module/, 'the log says why' );
    # and a good config after the bad ones is taken
    spew( "$w->{dir}/fl.conf", $w->{conf_text} . "workers = 2\nnamespaces = Odoo::Test::RlThree\n" );
    is( oomd_ask( $w, 'fl', { verb => 'reload' } )->{result}{generation}, 2, 'a good config afterwards: generation 2 (a refusal does not count)' );
    # no worker of a refused reload was left behind: the daemon has its two workers and no more children
    Time::HiRes::sleep(0.6);
    my @kids = grep { /^\s*[^Z\s]/ } split /\n/, qx(ps -o stat=,pid= --ppid $pid 2>/dev/null);
    is( scalar @kids, 2, 'the daemon has exactly its two workers' );
    is( oomd_stop( $w, 'fl' ), 0, 'and stops cleanly' );
}

# ---- a request in hand finishes on the worker that holds it ------------------------------------------------------------
{
    my $w = world();
    oomd_start( $w, name => 'slow', extra => "workers = 2\n" );
    my $pid = fork // die;
    if ( !$pid ) {
        my $r = oomd_ask( $w, 'slow', { op => 'oomd.pid', params => { seconds => '1.5' } }, timeout => 30 );
        my $t = Time::HiRes::time();
        spew( "$w->{dir}/slow.out", join( ' ', $t, $r->{ok} ? 1 : 0, $r->{oomd_generation} // '-' ) . "\n" );
        POSIX::_exit(0);
    }
    Time::HiRes::sleep(0.4);
    write_conf( $w, 'slow', "workers = 3\n" );
    my $ans = oomd_ask( $w, 'slow', { verb => 'reload' } );
    my $t_ans = Time::HiRes::time();
    is( $ans->{result}{generation}, 2, 'a reload with a request in hand: answered' );
    waitpid $pid, 0;
    my ( $t_done, $ok, $gen ) = split ' ', slurp("$w->{dir}/slow.out");
    ok( $t_done > $t_ans, '... before the request in hand finished (the reload did not wait for it)' );
    ok( $ok, '... which was answered, not dropped' );
    is( $gen, 1, '... by the worker that held it, of the generation before' );
    oomd_stop( $w, 'slow' );
}

# ---- a request that arrives while the new workers are starting waits for them ---------------------------------------------
{
    my $w = world();
    put_ns( $w, 'Odoo::Test::RlSlow', 'rlslow.say' );
    # a namespace whose module takes a second to load: the new workers are not ready for about that long
    my $pm = "$w->{dir}/lib/Odoo/Test/RlSlow/Say.pm";
    spew( $pm, "BEGIN { select( undef, undef, undef, 1.0 ) }\n" . slurp($pm) );
    oomd_start( $w, name => 'wait', extra => "workers = 2\n" );
    write_conf( $w, 'wait', "workers = 2\nnamespaces = Odoo::Test::RlSlow\n" );
    my $kid = fork // die;
    if ( !$kid ) { my $a = oomd_ask( $w, 'wait', { verb => 'reload' }, timeout => 60 ); POSIX::_exit( $a->{ok} ? 0 : 1 ) }
    Time::HiRes::sleep(0.3);
    my $t0 = Time::HiRes::time();
    my $old = oomd_ask( $w, 'wait', { op => 'oomd.pid' }, timeout => 30 );
    my $new = oomd_ask( $w, 'wait', { op => 'rlslow.say' }, timeout => 30 );
    my $took = Time::HiRes::time() - $t0;
    waitpid $kid, 0;
    is( $? >> 8, 0, 'the reload of slow workers is answered ok' );
    ok( $old->{ok}, 'a request that arrived mid-reload is answered' );
    is( $old->{oomd_generation}, 2, '... by a worker of the new generation, never the old' );
    ok( $new->{ok}, 'a request for the new operation, sent mid-reload, is served (not "no operation")' );
    cmp_ok( $took, '>', 0.4, sprintf( '... after waiting for the new workers (%.2f s)', $took ) );
    oomd_stop( $w, 'wait' );
}

# ---- no gap: requests sent without pause across reloads ---------------------------------------------------------------
{
    my $w = world();
    put_ns( $w, 'Odoo::Test::RlGap', 'rlgap.say' );
    oomd_start( $w, name => 'gap', extra => "workers = 3\n" );
    my $RELOADS = 12;
    my $CLIENTS = 4;
    my @kids;
    for my $k ( 1 .. $CLIENTS ) {
        my $pid = fork // die;
        if ( !$pid ) {
            open my $out, '>', "$w->{dir}/gap.$k.out" or POSIX::_exit(1);
            $out->autoflush(1);
            while ( !-e "$w->{dir}/gap.stop" ) {
                my $t0 = Time::HiRes::time();
                my $r = eval { oomd_ask( $w, 'gap', { op => 'oomd.pid', params => { seconds => '0.02' } }, timeout => 30 ) };
                my $t1 = Time::HiRes::time();
                my $msg = $r ? ( $r->{ok} ? 'ok' : ( $r->{error}{message} // 'error' ) ) : "died: $@";
                $msg =~ s/\s+/ /g;
                print {$out} join( "\t", $t0, $t1, $msg, $r ? ( $r->{oomd_generation} // '-' ) : '-' ), "\n";
            }
            POSIX::_exit(0);
        }
        push @kids, $pid;
    }
    Time::HiRes::sleep(0.5);
    my ( @answers, @swap_errors );
    my $gen = 1;
    for my $i ( 1 .. $RELOADS ) {
        my $with = $i % 2;    # odd: the namespace is in the config, even: it is not
        write_conf( $w, 'gap', 'workers = ' . ( 2 + $i % 3 ) . "\n" . ( $with ? "namespaces = Odoo::Test::RlGap\n" : '' ) );
        my $t0  = Time::HiRes::time();
        my $ans = oomd_ask( $w, 'gap', { verb => 'reload' }, timeout => 60 );
        my $t1  = Time::HiRes::time();
        push @answers, { t0 => $t0, t1 => $t1, ok => $ans->{ok}, gen => $ans->{result}{generation} };
        # the moment the verb answers, the operation is there or is not, as the config says
        my $r = say_op( $w, 'gap', 'rlgap.say' );
        push @swap_errors, "reload $i: " . ( $with ? 'the new operation was not served' : 'the removed operation was still served' )
            if ( $r->{ok} ? 1 : 0 ) != $with;
        Time::HiRes::sleep(0.15);
    }
    spew( "$w->{dir}/gap.stop", "1\n" );
    waitpid $_, 0 for @kids;

    my @req;
    for my $k ( 1 .. $CLIENTS ) {
        open my $in, '<', "$w->{dir}/gap.$k.out" or die;
        while (<$in>) { chomp; my ( $t0, $t1, $msg, $g ) = split /\t/; push @req, { t0 => $t0, t1 => $t1, msg => $msg, gen => $g } }
    }
    my @failed = grep { $_->{msg} ne 'ok' } @req;
    my @stale;
    for my $a (@answers) {
        push @stale, grep { $_->{t0} > $a->{t1} && $_->{msg} eq 'ok' && $_->{gen} < $a->{gen} } @req;
    }
    my %stale = map { $_ => 1 } @stale;
    my $slowest = ( sort { $b <=> $a } map { $_->{t1} - $_->{t0} } @req )[0];
    my %by_gen;
    $by_gen{ $_->{gen} }++ for @req;
    diag( sprintf 'FACT no gap: %d requests from %d clients across %d reloads; %d failed; %d sent after a reload answered were served by an older generation; slowest request %.2f s; reloads took %s s; served per generation: %s',
        scalar @req, $CLIENTS, $RELOADS, scalar @failed, scalar keys %stale, $slowest,
        join( '/', map { sprintf '%.2f', $_->{t1} - $_->{t0} } @answers[ 0 .. 2 ] ) . '...',
        join( ' ', map { "$_:$by_gen{$_}" } sort { $a <=> $b } keys %by_gen ) );
    cmp_ok( scalar @req, '>', 200, 'requests were sent without pause across the reloads (' . scalar(@req) . ')' );
    is( scalar(grep { $_->{ok} } @answers), $RELOADS, "all $RELOADS reloads were answered ok" );
    is_deeply( [ map { $_->{gen} } @answers ], [ 2 .. $RELOADS + 1 ], '... with the generation rising by one each time' );
    is( scalar @failed, 0, 'no request failed' ) or diag( 'first failures: ' . join( ' | ', map { $_->{msg} } @failed[ 0 .. ( $#failed < 4 ? $#failed : 4 ) ] ) );
    is( scalar keys %stale, 0, 'no request sent after a reload answered was served by an older generation' );
    is_deeply( \@swap_errors, [], 'the operations a reload added or removed were there, or gone, the moment it answered' );
    ok( ( grep { $by_gen{$_} } 1 .. $RELOADS + 1 ) >= $RELOADS, 'requests were served by every generation (' . join( ',', sort { $a <=> $b } keys %by_gen ) . ')' );
    is( health( $w, 'gap' )->{generation}, $RELOADS + 1, 'health: the generation' );
    is( oomd_stop( $w, 'gap' ), 0, 'the daemon stops cleanly' );
}

done_testing;
