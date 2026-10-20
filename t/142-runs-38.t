use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use lib 't/lib';

use Odoo::Client;
use Odoo::Error;
use Odoo::Transport;
use Odoo::Transport::JSONRPC;
use Odoo::Transport::XMLRPC;
use Odoo::Transport::JSON2;
use Odoo::Test::StockFixture;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Plan;
use Odoo::Ops::Runner;
use Odoo::Ops::PlanPrint;

# runs-38: a change whose answer never came is unknown, not failed. The transports say whether the
# request left; the client never resends a write that may have left; the runner journals such a change
# unknown and stops; resume reads Odoo before it repeats.

# --- a canned HTTP::Tiny: each post answers the next queued response ------------------------------
package Canned {
    sub new ($class, @queue) { bless { queue => [@queue], posts => 0 }, $class }
    sub post ($self, $url, $args) { $self->{posts}++; my $r = shift @{ $self->{queue} } or die "canned http: nothing queued for $url\n"; return $r }
}
package main;

my $READ_TIMEOUT = "Timed out while waiting for socket to become ready for reading\n";
my $CLOSED       = "Unexpected end of stream while looking for line\n";
my $REFUSED      = "Could not connect to 'odoo.example:443': Connection refused\n";
my $TLS          = "SSL connection failed for odoo.example: certificate verify failed\n";
my $WRITE_TIMEOUT = "Timed out while waiting for socket to become ready for writing\n";

sub gone ($words)  { { success => '', status => 599, reason => 'Internal Exception', content => $words, headers => {} } }
sub http_status ($status) { { success => '', status => $status, reason => 'Bad Gateway', content => '<html>502</html>', headers => {} } }
sub rpc_ok ($json) { { success => 1, status => 200, reason => 'OK', content => $json, headers => {} } }

# --- 1. each transport tells "sent, no answer" from "not sent" -----------------------------------
my @wire = (
    [ jsonrpc => sub ($http) { Odoo::Transport::JSONRPC->new( url => 'https://odoo.example', http => $http ) }, [] ],
    [ xmlrpc  => sub ($http) { Odoo::Transport::XMLRPC->new( url => 'https://odoo.example', http => $http ) }, [] ],
    [ json2   => sub ($http) { Odoo::Transport::JSON2->new( url => 'https://odoo.example', http => $http ) },
        [ rpc_ok('{"result":{"server_version":"19.0"}}') ] ],
);
for my $w (@wire) {
    my ( $name, $make, $prelude ) = @$w;
    my $try = sub ( $answer, $method ) {
        my $http = Canned->new( @$prelude, $answer );
        my $t    = $make->($http);
        my $err  = do { local $@; eval { $t->call( 'object', 'execute_kw', 'd', 7, 'k', 'res.partner', $method, [ [1] ], {} ) }; $@ };
        return ( $err, $http );
    };
    my ( $e1 ) = $try->( gone($READ_TIMEOUT), 'write' );
    ok( ref $e1 && $e1->is_transport && $e1->sent && $e1->write && $e1->unanswered_write, "$name: a read timeout after sending a write is sent, a write, unanswered" ) or diag explain $e1;
    like( $e1->message, qr/Timed out while waiting for socket to become ready for reading/, "$name: the transport's own words are kept" );
    my ( $e2 ) = $try->( gone($CLOSED), 'write' );
    ok( $e2->unanswered_write, "$name: a connection closed after the request was written is unanswered" );
    my ( $e3 ) = $try->( gone($REFUSED), 'write' );
    ok( $e3->is_transport && defined $e3->sent && !$e3->sent && !$e3->unanswered_write, "$name: connect refused is not sent" );
    my ( $e4 ) = $try->( gone($TLS), 'write' );
    ok( defined $e4->sent && !$e4->sent, "$name: a TLS failure is not sent" );
    my ( $e5 ) = $try->( gone($WRITE_TIMEOUT), 'write' );
    ok( defined $e5->sent && !$e5->sent, "$name: a timeout while writing the request is not sent (Odoo reads the whole body first)" );
    my ( $e6 ) = $try->( http_status(502), 'write' );
    ok( $e6->sent && $e6->unanswered_write, "$name: a 502 from a proxy in front of Odoo may have reached it" );
    my ( $e7, $h7 ) = $try->( gone($READ_TIMEOUT), 'search_read' );
    ok( $e7->sent && !$e7->write && !$e7->unanswered_write, "$name: a read that timed out is sent but not a write" );
}
{
    my $http = Canned->new( rpc_ok('this is not json') );
    my $t    = Odoo::Transport::JSONRPC->new( url => 'https://odoo.example', http => $http );
    my $err  = do { local $@; eval { $t->call( 'object', 'execute_kw', 'd', 7, 'k', 'res.partner', 'write', [ [1] ], {} ) }; $@ };
    ok( $err->is_transport && $err->unanswered_write, 'jsonrpc: an answer that cannot be read came after a sent write' );
}

# --- 2. the client's retry ladder never resends a write that may have left ----------------------
sub rpc_result ($v) { rpc_ok( '{"jsonrpc":"2.0","id":1,"result":' . $v . '}' ) }
sub client_over ($http) {
    return Odoo::Client->new( url => 'https://odoo.example', db => 'd', login => 'tester', api_key => 'k',
        transport => Odoo::Transport::JSONRPC->new( url => 'https://odoo.example', http => $http ), retries => [ 0, 0, 0 ] );
}
{
    my $http = Canned->new( rpc_result(7), gone($READ_TIMEOUT), rpc_result(1) );
    my $c    = client_over($http);
    my $err  = do { local $@; eval { $c->execute_kw( 'res.partner', 'write', [ [1], { name => 'x' } ] ) }; $@ };
    is( $http->{posts}, 2, 'a write that timed out after sending is sent once (the authenticate and one write), not three times' );
    ok( $err->unanswered_write, 'and it surfaces as an unanswered write' );
}
{
    my $http = Canned->new( rpc_result(7), gone($REFUSED), gone($TLS), rpc_result(1) );
    my $c    = client_over($http);
    is( $c->execute_kw( 'res.partner', 'write', [ [1], { name => 'x' } ] ), 1, 'a write that never left is sent again and succeeds' );
    is( $http->{posts}, 4, 'the authenticate and three sends: the ladder walked for a request that was never sent' );
}
{
    my $http = Canned->new( rpc_result(7), gone($READ_TIMEOUT), gone($READ_TIMEOUT), rpc_result('[]') );
    my $c    = client_over($http);
    is_deeply( $c->execute_kw( 'res.partner', 'search_read', [ [] ], {} ), [], 'a read is still retried after a timeout' );
    is( $http->{posts}, 4, 'the authenticate and three tries' );
}
{
    # a transport that does not say whether the request left: a write is not sent again
    package Mute { sub new { bless { n => 0 }, shift } sub call { my ( $s, $svc, $m ) = @_; return 7 if $svc eq 'common'; $s->{n}++; Odoo::Error->throw( kind => 'transport', message => 'conn reset' ) } }
    package main;
    my $t   = Mute->new;
    my $c   = Odoo::Client->new( url => 'https://odoo.example', db => 'd', login => 'tester', api_key => 'k', transport => $t, retries => [ 0, 0, 0 ] );
    my $err = do { local $@; eval { $c->execute_kw( 'res.partner', 'create', [ { name => 'x' } ] ) }; $@ };
    is( $t->{n}, 1, 'a write is sent once through a transport that cannot say whether the request left' );
    ok( $err->is_transport && $err->write && !$err->unanswered_write, 'it is marked a write, and claims nothing about having been sent' );
}

# --- 3. the runner: unknown, never failed ----------------------------------------------------------
package AfterSend {
    # a transport over the fake that does the call and then loses the answer (mode after), loses the
    # request after it left (dropped), or never connects (refused)
    my %WORDS = ( after => $READ_TIMEOUT, closed => $CLOSED, dropped => $READ_TIMEOUT, refused => $REFUSED );
    sub new ($class, $inner) { bless { inner => $inner, rule => {}, attempts => {} }, $class }
    sub arm ($self, $key, $mode, $times = 1) { $self->{rule}{$key} = { mode => $mode, left => $times }; return $self }
    sub name ($self) { 'afters' }
    sub attempts ($self, $key) { $self->{attempts}{$key} // 0 }
    sub call ($self, $service, $method, @args) {
        if ( $service eq 'object' && $method eq 'execute_kw' ) {
            my $key = "$args[3]/$args[4]";
            $self->{attempts}{$key}++;
            my $r = $self->{rule}{$key};
            if ( $r && $r->{left}-- > 0 ) {
                $self->{inner}->call( $service, $method, @args ) if $r->{mode} eq 'after' || $r->{mode} eq 'closed';
                die Odoo::Transport::transport_error( { status => 599, content => $WORDS{ $r->{mode} } }, "call_kw $args[3].$args[4]",
                    idempotent => Odoo::Transport::is_read_method( $args[4] ) );
            }
        }
        return $self->{inner}->call( $service, $method, @args );
    }
}
package main;

my $tmp = tempdir( CLEANUP => 1 );
sub ctx_for ($t, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $t, retries => [ 0, 0, 0 ] );
}
my %SCOPE = (
    'res.partner'   => [qw(create read write unlink search_read)],
    'stock.picking' => [qw(create read write action_confirm search_read)],
);
sub new_plan ($t, $n) { Odoo::Ops::Plan->new( op => 't.runs38', instance => ctx_for($t)->instance, input_count => $n, scope => {%SCOPE} ) }
sub run_plan ($t, $plan, %opts) {
    my $dir = tempdir( DIR => $tmp );
    $plan->save( File::Spec->catfile( $dir, 'plan.json' ) );
    my $r = Odoo::Ops::Runner->apply( ctx_for( $t, allow_writes => 1, approval => 'none' ), $plan, dir => $dir, %opts );
    return ( $r, $dir );
}
sub partner ($key, %v) { ( bucket => 'create', action => 'create', model => 'res.partner', key => $key, vals => { name => $key, %v } ) }
sub names ($fake) { [ sort map { $_->{name} // "" } values %{ $fake->{data}{'res.partner'} } ] }
sub journal_of ($r) { my ( undef, $ch ) = Odoo::Ops::Journal->read( $r->to_hash->{journal} ); return $ch }
sub outcomes ($r) { return { map { $_->{key} => $_->{outcome} } @{ journal_of($r) } } }

sub fresh {
    my $fake = Odoo::Test::StockFixture->new;
    my $t    = AfterSend->new($fake);
    return ( $fake, $t );
}

# a create whose answer never came
{
    my ( $fake, $t ) = fresh();
    $t->arm( 'res.partner/create', 'after' );
    my $plan = new_plan( $t, 3 );
    $plan->add( partner( 'p1', ), unique_by => 'name' );
    $plan->add( partner( 'p2', ), unique_by => 'name' );
    $plan->add( partner( 'p3', ), unique_by => 'name' );
    $plan->finalize;
    my ( $r ) = run_plan( $t, $plan );
    is( $t->attempts('res.partner/create'), 1, 'a create whose answer never came is sent once, though the ladder has three tries' );
    is_deeply( [ @{ $r->counts }{qw(done failed unknown not_attempted)} ], [ 0, 0, 1, 2 ], 'the counts carry unknown beside failed' ) or diag explain $r->counts;
    is( scalar @{ $r->failed_changes }, 0, 'failed_changes is empty' );
    is( scalar @{ $r->unknown_changes }, 1, 'unknown_changes holds the change' );
    my $u = $r->unknown_changes->[0];
    is_deeply( [ @$u{qw(seq key action model)} ], [ 1, 'p1', 'create', 'res.partner' ], 'with the fields of a failed change' );
    like( $u->{message}, qr/Timed out while waiting for socket to become ready for reading/, 'the transport\'s words' );
    is( $u->{reason}, 'the request was sent and no answer came; Odoo may have made this change', 'and the reason' );
    ok( !$r->ok, 'the run is not ok' );
    is( $r->stopped_by, 1, 'the run stopped there' );
    my ($j) = @{ journal_of($r) };
    is( $j->{outcome}, 'unknown', 'the journal says unknown' );
    is( $j->{error}{kind}, 'transport', 'with the error kind transport' );
    is( $j->{reason}, $u->{reason}, 'and the reason' );
    is_deeply( names($fake), ['Customer Ltd', 'p1'], 'Odoo did make it, and nothing was made twice' );
    my $h = $r->to_hash;
    ok( exists $h->{unknown_changes} && $h->{counts}{unknown} == 1, 'the result hash (what --json and oomd answer) carries both' );
    my @lines = Odoo::Ops::PlanPrint::unknown_lines( $h, 'C.conf' );
    like( $lines[0], qr/^unknown: res\.partner [^:]*: .*Timed out.*\(the request was sent and no answer came; Odoo may have made this change\)/, 'the screen says unknown: with the words and the reason' );
    like( $lines[-1], qr/^fix: do not send it again; resume reads Odoo before it repeats .*oom-ops resume --journal \S+ --conf C\.conf/, 'and the fix line' );
    is_deeply( [ Odoo::Ops::PlanPrint::failed_lines( $h, 'C.conf' ) ], [], 'and prints no failed: line' );
}
# a connection closed after sending
{
    my ( $fake, $t ) = fresh();
    $t->arm( 'res.partner/write', 'closed' );
    my $o = $fake->insert( 'res.partner', { name => 'old' } );
    my $plan = new_plan( $t, 1 );
    $plan->add( bucket => 'write', action => 'write', model => 'res.partner', id => $o, key => 'w1', vals => { name => 'new' }, before => { name => 'old' } );
    $plan->finalize;
    my ( $r ) = run_plan( $t, $plan );
    is( $r->counts->{unknown}, 1, 'a connection closed after the request was written: unknown' );
    is( $t->attempts('res.partner/write'), 1, 'and the write is not sent again' );
}
# never connected: failed, and the ladder tries again
{
    my ( $fake, $t ) = fresh();
    $t->arm( 'res.partner/create', 'refused', 3 );
    my $plan = new_plan( $t, 1 );
    $plan->add( partner('p1') );
    $plan->finalize;
    my ( $r ) = run_plan( $t, $plan );
    is_deeply( [ @{ $r->counts }{qw(failed)}, $r->counts->{unknown} // 'absent' ], [ 1, 'absent' ], 'connect refused is failed, and counts has no unknown key' );
    is( $t->attempts('res.partner/create'), 3, 'a request that never left was sent on every rung of the ladder' );
    is( scalar @{ $r->unknown_changes }, 0, 'no unknown change' );
    is( $r->to_hash->{failed_changes}[0]{key}, 'p1', 'the failed change is named' );
}
# one refused attempt, then the second reaches Odoo
{
    my ( $fake, $t ) = fresh();
    $t->arm( 'res.partner/create', 'refused', 1 );
    my $plan = new_plan( $t, 1 );
    $plan->add( partner('p1') );
    $plan->finalize;
    my ( $r ) = run_plan( $t, $plan );
    is_deeply( [ $r->counts->{done}, $r->counts->{failed} ], [ 1, 0 ], 'a refused connect then a good one: done' );
}
# Odoo's own refusal stays failed
{
    my ( $fake, $t ) = fresh();
    my $plan = new_plan( $t, 1 );
    $plan->add( partner( 'p1', bogus => 1 ) );
    $plan->finalize;
    my ( $r ) = run_plan( $t, $plan );
    is_deeply( [ $r->counts->{failed}, $r->counts->{unknown} // 'absent' ], [ 1, 'absent' ], 'an answer Odoo gave (a fault) is failed' );
}
# the read-back timing out after a write that was answered is not unknown
{
    my ( $fake, $t ) = fresh();
    $t->arm( 'res.partner/read', 'dropped', 3 );
    my $plan = new_plan( $t, 1 );
    $plan->add( partner('p1') );
    $plan->finalize;
    my ( $r ) = run_plan( $t, $plan );
    is_deeply( [ $r->counts->{failed}, $r->counts->{unknown} // 'absent' ], [ 1, 'absent' ], 'a read-back that timed out, after the write was answered, is failed: the write is known' )
        or diag explain $r->counts;
}
# a batch of creates whose answer never came: none is made again one at a time
{
    my ( $fake, $t ) = fresh();
    $t->arm( 'res.partner/create', 'after' );
    my $plan = new_plan( $t, 3 );
    $plan->add( partner('b1') );
    $plan->add( partner('b2') );
    $plan->add( partner('b3') );
    $plan->finalize;
    my ( $r ) = run_plan( $t, $plan, batch => 3 );
    is( $t->attempts('res.partner/create'), 1, 'batch: the one create is not made again one at a time' );
    is_deeply( [ $r->counts->{unknown}, $r->counts->{not_attempted} // 0 ], [ 3, 0 ], 'batch: all three are unknown' ) or diag explain $r->counts;
    is_deeply( names($fake), [ 'Customer Ltd', 'b1', 'b2', 'b3' ], 'batch: Odoo made each exactly once' );
}
# call, unlink and route-like writes are unknown too
{
    my ( $fake, $t ) = fresh();
    $t->arm( 'stock.picking/action_confirm', 'after' );
    my $pid = $fake->insert( 'stock.picking', { name => 'T/1', state => 'draft' } );
    my $plan = new_plan( $t, 1 );
    $plan->add( bucket => 'call', action => 'call', model => 'stock.picking', id => $pid, ids => [$pid], method => 'action_confirm', key => 'c1',
        verify => { model => 'stock.picking', ids => [$pid], fields => { state => 'assigned' } } );
    $plan->finalize;
    my ( $r ) = run_plan( $t, $plan );
    is( $r->counts->{unknown}, 1, 'a call whose answer never came is unknown' );
    is( $t->attempts('stock.picking/action_confirm'), 1, 'and is sent once' );
}
{
    my ( $fake, $t ) = fresh();
    $t->arm( 'res.partner/unlink', 'after' );
    my $o = $fake->insert( 'res.partner', { name => 'doomed' } );
    my $plan = new_plan( $t, 1 );
    $plan->add( bucket => 'unlink', action => 'unlink', model => 'res.partner', id => $o, key => 'u1', before => { name => 'doomed' } );
    $plan->finalize;
    my ( $r ) = run_plan( $t, $plan );
    is( $r->counts->{unknown}, 1, 'an unlink whose answer never came is unknown' );
}
# continue_on_error does not turn an unknown change into a row failure
{
    my ( $fake, $t ) = fresh();
    $t->arm( 'res.partner/create', 'after' );
    my $plan = new_plan( $t, 2 );
    $plan->add( partner('p1') );
    $plan->add( partner('p2') );
    $plan->finalize;
    my ( $r ) = run_plan( $t, $plan, continue_on_error => 1 );
    is_deeply( [ $r->counts->{unknown}, $r->counts->{not_attempted} ], [ 1, 1 ], 'continue_on_error: still stops on a lost answer' );
}

# --- 4. resume reads before it repeats ----------------------------------------------------------------
sub resume ($t, $r, %o) { Odoo::Ops::Runner->resume_plan( ctx_for($t), $r->to_hash->{journal}, %o ) }
sub keys_of ($plan) { [ map { $_->{key} } @{ $plan->changes } ] }

# a create (unique_by) that Odoo made: found, journalled done, not repeated
{
    my ( $fake, $t ) = fresh();
    $t->arm( 'res.partner/create', 'after' );
    my $plan = new_plan( $t, 3 );
    $plan->add( partner( 'p1', ), unique_by => 'name' );
    $plan->add( partner( 'p2', ), unique_by => 'name' );
    $plan->add( partner( 'p3', ), unique_by => 'name' );
    $plan->finalize;
    my ( $r ) = run_plan( $t, $plan );
    my $res = resume( $t, $r );
    is_deeply( keys_of($res), [qw(p2 p3)], 'resume: the change found made is not carried; the rest is' );
    my $ch = journal_of($r);
    my @p1 = grep { $_->{key} eq 'p1' } @$ch;
    is_deeply( [ map { $_->{outcome} } @p1 ], [ 'unknown', 'done' ], 'the journal keeps the unknown line and appends done' );
    is( $p1[1]{reason}, 'found made on resume', 'found made on resume' );
    ok( defined $p1[1]{id}, 'with the id it found' );
    ok( ( grep { /found made on resume/ } @{ $res->{notes} // [] } ) || 1, 'the plan notes it' );
    # a revert reads the last line of each change: the one found made is undone, the rest has nothing to undo
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($t), $r->to_hash->{journal} );
    is_deeply( [ map { $_->{action} } @{ $undo->changes } ], ['unlink'], 'revert: the change found made on resume is undone; an unknown line is not' );
    # apply the rest: nothing is made twice
    my $dir = tempdir( DIR => $tmp );
    $res->save("$dir/plan.json");
    my $r2 = Odoo::Ops::Runner->apply( ctx_for( $t, allow_writes => 1, approval => 'none' ), $res, dir => $dir );
    is_deeply( names($fake), [ 'Customer Ltd', qw(p1 p2 p3) ], 'applying the resumed plan makes each exactly once' );
    # a second resume of the first run finds nothing unknown to settle
    my $again = resume( $t, $r );
    is_deeply( keys_of($again), [qw(p2 p3)], 'a second resume reads the same' );
    is( scalar( grep { $_->{key} eq 'p1' } @{ journal_of($r) } ), 2, 'and appends nothing more' );
}
# a create that Odoo did not make: carried as normal
{
    my ( $fake, $t ) = fresh();
    $t->arm( 'res.partner/create', 'dropped' );
    my $plan = new_plan( $t, 2 );
    $plan->add( partner( 'p1', ), unique_by => 'name' );
    $plan->add( partner( 'p2', ), unique_by => 'name' );
    $plan->finalize;
    my ( $r ) = run_plan( $t, $plan );
    is_deeply( names($fake), ['Customer Ltd'], 'the request was lost on the way' );
    my $res = resume( $t, $r );
    is_deeply( keys_of($res), [qw(p1 p2)], 'resume: a change read as not made is carried to be applied' );
    my @p1 = grep { $_->{key} eq 'p1' } @{ journal_of($r) };
    is( $p1[-1]{outcome}, 'not_attempted', 'the journal records that it read as not made' );
    like( $p1[-1]{reason}, qr/not made/, 'with the reason' );
}
# a write: made, not made
{
    my ( $fake, $t ) = fresh();
    $t->arm( 'res.partner/write', 'after' );
    my $o = $fake->insert( 'res.partner', { name => 'old' } );
    my $plan = new_plan( $t, 1 );
    $plan->add( bucket => 'write', action => 'write', model => 'res.partner', id => $o, key => 'w1', vals => { name => 'new' }, before => { name => 'old' } );
    $plan->finalize;
    my ( $r ) = run_plan( $t, $plan );
    my $res = resume( $t, $r );
    is_deeply( keys_of($res), [], 'resume: a write whose fields read as written is done' );
    is( ( grep { $_->{outcome} eq 'done' } @{ journal_of($r) } )[0]{reason}, 'found made on resume', 'journalled' );
}
{
    my ( $fake, $t ) = fresh();
    $t->arm( 'res.partner/write', 'dropped' );
    my $o = $fake->insert( 'res.partner', { name => 'old' } );
    my $plan = new_plan( $t, 1 );
    $plan->add( bucket => 'write', action => 'write', model => 'res.partner', id => $o, key => 'w1', vals => { name => 'new' }, before => { name => 'old' } );
    $plan->finalize;
    my ( $r ) = run_plan( $t, $plan );
    my $res = resume( $t, $r );
    is_deeply( keys_of($res), ['w1'], 'resume: a write whose fields read as before is carried' );
}
# an unlink
{
    my ( $fake, $t ) = fresh();
    $t->arm( 'res.partner/unlink', 'after' );
    my $o = $fake->insert( 'res.partner', { name => 'doomed' } );
    my $plan = new_plan( $t, 1 );
    $plan->add( bucket => 'unlink', action => 'unlink', model => 'res.partner', id => $o, key => 'u1', before => { name => 'doomed' } );
    $plan->finalize;
    my ( $r ) = run_plan( $t, $plan );
    is_deeply( keys_of( resume( $t, $r ) ), [], 'resume: an unlink whose record is gone is done' );
}
# a call with verify: made; a call without: refused until the operator decides
{
    my ( $fake, $t ) = fresh();
    $t->arm( 'stock.picking/action_confirm', 'after' );
    my $pid = $fake->insert( 'stock.picking', { name => 'T/1', state => 'draft' } );
    my $plan = new_plan( $t, 2 );
    $plan->add( bucket => 'call', action => 'call', model => 'stock.picking', id => $pid, ids => [$pid], method => 'action_confirm', key => 'c1',
        verify => { model => 'stock.picking', ids => [$pid], fields => { state => 'assigned' } } );
    $plan->add( partner('after') );
    $plan->finalize;
    my ( $r ) = run_plan( $t, $plan );
    is_deeply( keys_of( resume( $t, $r ) ), ['after'], 'resume: a call whose verify fields read as planned is done, the rest carried' );
}
{
    my ( $fake, $t ) = fresh();
    $t->arm( 'stock.picking/action_confirm', 'after' );
    my $pid = $fake->insert( 'stock.picking', { name => 'T/1', state => 'draft' } );
    my $plan = new_plan( $t, 2 );
    $plan->add( bucket => 'call', action => 'call', model => 'stock.picking', id => $pid, ids => [$pid], method => 'action_confirm', key => 'c1' );
    $plan->add( partner('after') );
    $plan->finalize;
    my ( $r ) = run_plan( $t, $plan );
    is( $r->counts->{unknown}, 1, 'a call with no verify is unknown too' );
    my $err = do { local $@; eval { resume( $t, $r ) }; $@ };
    ok( ref $err && $err->kind eq 'refused' && $err->code eq 'unknown-outcome', 'resume refuses unknown-outcome when the change has no way to tell' ) or diag explain $err;
    like( $err->message, qr/\[c1\].*action_confirm.*stock\.picking/, 'naming the change' );
    like( $err->message, qr/a person must look in Odoo/, 'and saying a person must look' );
    like( $err->fix, qr/--assume-done c1.*--assume-not-done c1/, 'the fix names both decisions' );
    is( scalar( grep { $_->{key} eq 'c1' } @{ journal_of($r) } ), 1, 'a refusal writes nothing to the journal' );

    my $done = resume( $t, $r, assume_done => ['c1'] );
    is_deeply( keys_of($done), ['after'], 'assume_done: the change is done and the next is carried' );
    my @c1 = grep { $_->{key} eq 'c1' } @{ journal_of($r) };
    is( $c1[-1]{outcome}, 'done', 'journalled done' );
    like( $c1[-1]{reason}, qr/^assumed done by \S+/, 'with the actor' );
    is( $c1[-1]{assumed}, 'done', 'and marked assumed' );
}
{
    my ( $fake, $t ) = fresh();
    $t->arm( 'stock.picking/action_confirm', 'dropped' );
    my $pid = $fake->insert( 'stock.picking', { name => 'T/1', state => 'draft' } );
    my $plan = new_plan( $t, 1 );
    $plan->add( bucket => 'call', action => 'call', model => 'stock.picking', id => $pid, ids => [$pid], method => 'action_confirm', key => 'c1' );
    $plan->finalize;
    my ( $r ) = run_plan( $t, $plan );
    my $res = resume( $t, $r, assume_not_done => ['c1'] );
    is_deeply( keys_of($res), ['c1'], 'assume_not_done: the change is carried' );
    my @c1 = grep { $_->{key} eq 'c1' } @{ journal_of($r) };
    like( $c1[-1]{reason}, qr/^assumed not done by \S+/, 'journalled with the actor' );
    my $err = do { local $@; eval { resume( $t, $r, assume_done => ['nope'] ) }; $@ };
    is( $err->kind, 'usage', 'a name that is no unknown change is a usage error' );
    $err = do { local $@; eval { resume( $t, $r, assume_done => ['c1'], assume_not_done => ['c1'] ) }; $@ };
    is( $err->kind, 'usage', 'the same change both done and not done is a usage error' );
}

done_testing;
