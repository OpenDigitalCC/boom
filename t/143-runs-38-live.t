use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use File::Basename qw(dirname);
use JSON::PP ();
use Time::HiRes ();

# runs-38 live, on a disposable Odoo (16 or 18): a change whose answer never came is unknown, not failed.
# A transport with a one-second read timeout applies a write that takes Odoo longer than that (a thousand
# partners made by one create call; then the unlink of two thousand five hundred by one call). Odoo
# finishes the work after the client has gone. Checked: the change is journalled unknown (not failed), the
# client does not send the write again while its ladder walks (the count in Odoo stays what one send
# makes, after the ladder's sleeps), resume finds the creates made by their unique_by and journals them
# done, `oom-ops resume` refuses the call that names no read-back and takes --assume-done (journalled with
# the actor; the command line runs on a half-second timeout: on demo18 the first request of a fresh process was answered
# after 2.9 s through a one-second timeout, a reused connection timed out at 1 s; so the slow call follows a quick write), a connection that never opens and a refusal Odoo answers stay failed. Everything the stamp
# made is removed. Gated twice, like t/85: an ops config with allow_writes = 1 in ODOO_OOM_OPS_CONF and
# ODOO_OOM_LIVE_RUNS=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_RUNS=1 to run the live unknown-outcome test' if ( $ENV{ODOO_OOM_LIVE_RUNS} // '' ) ne '1';

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Plan;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

my $base = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$base->allow_writes;
my $runs = $base->get('runs_dir') or plan skip_all => 'config has no runs_dir';

my $slow = Odoo::Ops::Config->new( %$base, timeout => 1, approval => 'self', actor => 'runs38-live' );
my $fast = Odoo::Ops::Config->new( %$base, approval => 'self', actor => 'runs38-live' );
sub ctx_for ($cfg) { Odoo::Ops::Context->new( config => $cfg, retries => [ 0, 2, 5 ] ) }

my $odoo   = Odoo::Client->new( map { $_ => $base->get($_) } grep { defined $base->get($_) } qw(url db login api_key_file transport ssl_ca_file) );
my $series = $odoo->server_series;
plan skip_all => "written for Odoo 16 and 18, this is $series" if $series != 16 && $series != 18;
ok( $odoo->uid, "signed in on Odoo $series" );

my $stamp = 'R38L' . substr( time, -6 );
my $partner = $odoo->model('res.partner');
sub stamped () { scalar @{ $partner->search( [ [ 'name', 'like', $stamp ] ] ) } }
END { eval { my $ids = $partner->search( [ [ 'name', 'like', $stamp ] ], context => { active_test => 0 } ) ; $partner->unlink($ids) if @$ids } if $partner }

# the work Odoo does after the client has gone: wait until the count stops moving
sub settle ($want = undef) {
    my ( $last, $same ) = ( -1, 0 );
    for ( 1 .. 120 ) {
        my $n = stamped();
        return $n if defined $want && $n == $want;
        $same = $n == $last ? $same + 1 : 0;
        return $n if $same >= 4 && !defined $want;
        $last = $n;
        Time::HiRes::sleep(1);
    }
    return stamped();
}

sub apply_in ($ctx, $plan, %o) {
    my $dir = tempdir( 'r38-XXXX', DIR => $runs );
    $plan->save( File::Spec->catfile( $dir, 'plan.json' ) );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'runs38-live' );
    return ( Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir, %o ), $dir );
}
sub journal_of ($r) { my ( undef, $ch ) = Odoo::Ops::Journal->read( $r->to_hash->{journal} ); return $ch }
my %SCOPE = ( 'res.partner' => [qw(create read write unlink search_read)] );

# --- 1. a thousand creates in one call; the answer does not come in a second -----------------------------
my $N = 1000;
my ( $r1, $dir1 );
{
    my $ctx  = ctx_for($slow);
    my $plan = Odoo::Ops::Plan->new( op => 't.runs38live', instance => $ctx->instance, input_count => $N, scope => {%SCOPE} );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => "p$_", vals => { name => "$stamp p$_" }, unique_by => 'name' ) for 1 .. $N;
    $plan->finalize;
    my $t0 = time;
    ( $r1, $dir1 ) = apply_in( $ctx, $plan, batch => $N );
    my $took = time - $t0;
    is( $r1->counts->{unknown}, $N, "series $series: $N creates in one call, no answer inside a second: all unknown" ) or diag explain $r1->counts;
    is( $r1->counts->{failed}, 0, 'none is failed' );
    is( scalar @{ $r1->unknown_changes }, $N, 'unknown_changes lists them' );
    like( $r1->unknown_changes->[0]{message}, qr/Timed out while waiting for socket to become ready for reading/, 'with the transport\'s words' );
    cmp_ok( $took, '<', 8, "and the apply returned in ${took}s: the ladder (0, 2, 5 s of sleeps) did not walk for a write that was sent" );
    my ($e) = @{ journal_of($r1) };
    is( $e->{outcome}, 'unknown', 'the journal says unknown' );
    is( $e->{error}{kind}, 'transport', 'with error.kind transport' );
    like( $e->{reason}, qr/the request was sent and no answer came; Odoo may have made this change/, 'and the reason' );
}
{
    # Odoo finishes; the ladder's sleeps (0+2+5 s) have passed several times over
    my $n = settle($N);
    is( $n, $N, "Odoo made the $N partners after the client had gone" );
    sleep 9;
    is( stamped(), $N, "and still $N after the ladder would have sent again: the write was sent once" );
}
{
    my $before = stamped();
    my $res = Odoo::Ops::Runner->resume_plan( ctx_for($fast), $r1->to_hash->{journal} );
    is( scalar @{ $res->changes }, 0, 'resume reads Odoo by unique_by: every create is found made, none is carried' );
    my @done = grep { ( $_->{reason} // '' ) eq 'found made on resume' } @{ journal_of($r1) };
    is( scalar @done, $N, 'the journal records each done: found made on resume' );
    ok( defined $done[0]{id}, 'with the id it found' );
    is( stamped(), $before, 'resume made nothing' );
}
{
    my $ids = $partner->search( [ [ 'name', 'like', $stamp ] ] );
    $partner->unlink($ids);
    is( stamped(), 0, 'the first series is removed' );
}

# --- 2. a call with no read-back: resume refuses, then takes the operator's word (the command line) -------------
my $M = 2500;
my $ids = $partner->create( [ map { { name => "$stamp u$_" } } 1 .. $M ] );
my $warm_id = $partner->create( { name => "$stamp warm" } );
is( scalar @$ids, $M, "$M partners made for the call" );
# written to twice, as a record is that people have worked on: its unlink takes Odoo over two seconds here
$partner->write( $ids, { name => "$stamp u renamed" } );
$partner->write( $ids, { comment => 'worked on' } );
my ( $dir2, $journal2 );
my $cli_conf = File::Spec->catfile( dirname($conf_path), "r38-live-$$.conf" );
END { unlink $cli_conf if defined $cli_conf }
{
    open my $in, '<', $conf_path or die "cannot read the config: $!";
    my @lines = map { /\n\z/ ? $_ : "$_\n" } grep { !/^\s*timeout\s*=/ } <$in>;
    close $in;
    open my $out, '>', $cli_conf or die "cannot write $cli_conf: $!";
    print {$out} @lines, "timeout = 0.5\n";
    close $out;
    chmod 0600, $cli_conf;
}
sub oom (@args) { my $out = qx(perl -Ilib bin/oom-ops @args 2>&1); return ( $? >> 8, $out ) }
{
    my $ctx  = ctx_for($slow);
    my $plan = Odoo::Ops::Plan->new( op => 't.runs38live', instance => $ctx->instance, input_count => 2, scope => {%SCOPE} );
    # a quick write first, so the slow call goes over a connection already in use (see the note at the top)
    $plan->add( bucket => 'write', action => 'write', model => 'res.partner', id => $warm_id, key => 'warm', vals => { comment => 'warmed' }, before => { comment => 0 } );
    $plan->add( bucket => 'call', action => 'call', model => 'res.partner', ids => $ids, method => 'unlink', key => 'drop-all' );
    $plan->finalize;
    $dir2 = tempdir( 'r38-XXXX', DIR => $runs );
    $plan->save("$dir2/plan.json");
    my ( $x, $o ) = oom( "approve --conf $cli_conf --plan $dir2/plan.json --json" );
    is( $x, 0, 'oom-ops approve' ) or diag $o;
    ( $x, $o ) = oom( "apply --conf $cli_conf --plan $dir2/plan.json" );
    is( $x, 3, 'oom-ops apply stops (exit 3)' ) or diag $o;
    like( $o, qr/^  done\s+1\b/m, 'the quick write before it is done' );
    like( $o, qr/^  unknown\s+1\b/m, 'the counts say unknown 1' );
    like( $o, qr/^unknown: res\.partner drop-all: .*Timed out.*the request was sent and no answer came; Odoo may have made this change/m, 'and an unknown: line with the words and the reason' );
    like( $o, qr/^fix: do not send it again; resume reads Odoo before it repeats a change: oom-ops resume --journal \S+ --conf /m, 'and the fix line' );
    unlike( $o, qr/^failed:/m, 'and no failed: line' );
    $journal2 = "$dir2/journal.jsonl";
    ok( -e $journal2, 'journal written' );
}
{
    my $left = settle(1);
    is( $left, 1, 'Odoo unlinked the 2500 after the client had gone (the warm-up partner remains)' );
    my ( $x, $o ) = oom( "resume --conf $cli_conf --journal $journal2" );
    is( $x, 1, 'oom-ops resume refuses a call with no read-back (exit 1)' ) or diag $o;
    like( $o, qr{refused/unknown-outcome}, 'refused/unknown-outcome' );
    like( $o, qr/\[drop-all\].*unlink.*res\.partner/, 'naming the change' );
    like( $o, qr/a person must look in Odoo/, 'and saying a person must look' );
    like( $o, qr/--assume-done drop-all.*--assume-not-done drop-all/, 'with the fix line' );
    my ( undef, $ch ) = Odoo::Ops::Journal->read($journal2);
    is( scalar @$ch, 2, 'the refusal journalled nothing' );
    ( $x, $o ) = oom( "resume --conf $cli_conf --journal $journal2 --assume-done drop-all --check" );
    is( $x, 0, 'oom-ops resume --assume-done drop-all' ) or diag $o;
    ( undef, $ch ) = Odoo::Ops::Journal->read($journal2);
    is( $ch->[-1]{outcome}, 'done', 'journalled done' );
    like( $ch->[-1]{reason}, qr/^assumed done by \S+ \(--assume-done\)/, 'with the actor' );
    is( $ch->[1]{outcome}, 'unknown', 'the unknown line is kept' );
}

$partner->unlink($warm_id);

# --- 3. what stays failed ----------------------------------------------------------------------------------------
{
    my $ctx  = ctx_for($fast);
    my $plan = Odoo::Ops::Plan->new( op => 't.runs38live', instance => $ctx->instance, input_count => 1, scope => {%SCOPE} );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'bad', vals => { name => "$stamp bad", no_such_field_r38 => 1 } );
    $plan->finalize;
    my ($r) = apply_in( $ctx, $plan );
    is_deeply( [ $r->counts->{failed}, $r->counts->{unknown} // 'absent' ], [ 1, 'absent' ], 'an answer Odoo gave (a fault) is failed' ) or diag explain $r->counts;
}
{
    my $dead = Odoo::Ops::Config->new( %$base, url => 'https://127.0.0.1:1', timeout => 2, approval => 'self', actor => 'runs38-live' );
    my $ctx  = ctx_for($dead);
    my $plan = Odoo::Ops::Plan->new( op => 't.runs38live', instance => $ctx->instance, input_count => 1, scope => {%SCOPE} );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'nowhere', vals => { name => "$stamp nowhere" } );
    $plan->finalize;
    my $r = eval { ( apply_in( $ctx, $plan ) )[0] };
    my $err = $@;
    if ($r) {
        is_deeply( [ $r->counts->{failed}, $r->counts->{unknown} // 'absent' ], [ 1, 'absent' ], 'a connection that never opens is failed' ) or diag explain $r->counts;
    }
    else {
        ok( ref $err && $err->is_transport && defined $err->sent && !$err->sent, 'a connection that never opens is a transport error that was not sent' ) or diag "$err";
    }
}
is( stamped(), 0, 'nothing of the stamp is left' );

done_testing;
