use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Test::DiscussFixture;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Plan;
use Odoo::Ops::Runner;

# lab-36 O-28: a web route as a first-class change: path, params, an optional precondition (a read that must hold at
# apply, else refused stale) and an optional verify read-back. The operation declares the routes it may call
# (routes => [...]); that makes it a write operation without a write_scope; the guard holds apply to them.

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $audit = "$tmp/audit.jsonl";
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub lines ($path) { return () if !-e $path; open my $fh, '<', $path or die; my @l = map { JSON::PP->new->decode($_) } <$fh>; close $fh; @l }

my $SEEN = '/discuss/channel/mark_as_read';
{
    package Odoo::Test::RouteOp;
    use parent 'Odoo::Ops::Operation';
    sub op_name { 't.route' }
    sub summary { 'mark a channel read by its route' }
    sub params { { member => { type => 'int', required => 1 }, seen => { type => 'int', required => 1 }, was => { type => 'int' }, expect => { type => 'int' },
        path => { type => 'str', default => '/discuss/channel/mark_as_read' }, mode => { type => 'str', default => 'both' } } }
    sub buckets { [ { name => 'seen', meaning => 'the route is called' } ] }
    sub read_scope { { 'discuss.channel.member' => [ 'search_read', 'read' ] } }
    sub routes { ['/discuss/channel/mark_as_read'] }
    sub plan ( $self ) {
        my $plan = $self->new_plan( input_count => 1 );
        my %c = ( bucket => 'seen', action => 'route', key => 'm', model => 'discuss.channel.member', path => $self->param('path'),
            params => { channel_id => 1, last_message_id => $self->param('seen') }, reason => 'moves forward only' );
        $c{precondition} = { model => 'discuss.channel.member', ids => [ $self->param('member') ], fields => { seen_message_id => $self->param('was') } } if $self->param('mode') =~ /both|pre/;
        $c{verify} = { model => 'discuss.channel.member', ids => [ $self->param('member') ], fields => { seen_message_id => $self->param('expect') // $self->param('seen') } } if $self->param('mode') =~ /both|ver/;
        $plan->add(%c);
        return $plan;
    }
}

my $fake = Odoo::Test::DiscussFixture->new( series => 18 );
sub ctx_for (%conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'ann', runs_dir => "$tmp/runs", audit_log => $audit, audit_level => 'transaction', %conf ),
        credential => $fake->credential('ann'), transport => $fake, retries => [0] );
}
sub run_op (%p) { Odoo::Test::RouteOp->new( ctx => ctx_for(), params => \%p )->run }
sub apply ($plan) { Odoo::Ops::Runner->apply( ctx_for( allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) ) }
sub member_id { $fake->member( 1, 101 )->{id} }
sub calls_of ($path) { scalar grep { $_->[0] eq $path } @{ $fake->{routes} // [] } }

ok( Odoo::Test::RouteOp->writes, 'an operation that declares routes is a write operation, with no write_scope' );
is_deeply( Odoo::Test::RouteOp->new( ctx => ctx_for(), params => { member => 1, seen => 2 } )->scope_for('apply')->{'web.route'}, [$SEEN], 'the apply scope holds the declared route' );
ok( !Odoo::Test::RouteOp->new( ctx => ctx_for(), params => { member => 1, seen => 2 } )->scope_for('read')->{'web.route'}, '... and the read scope does not' );

# ---- plan: what the change must hold, and what a route may be
my $m = member_id();
$fake->member( 1, 101 )->{seen_message_id} = 1;
my $plan = run_op( member => $m, seen => 3, was => 1 );
my $c = $plan->changes->[0];
is( $c->{action}, 'route', 'the change is a route' );
is( $c->{path}, $SEEN, 'with its path' );
is_deeply( $c->{precondition}{ids}, [$m], 'a precondition on the member row' );
is_deeply( $c->{verify}{fields}, { seen_message_id => 3 }, 'a verify' );
my $e = caught { Odoo::Ops::Plan->new( op => 'x', instance => {} )->add( bucket => 'b', action => 'route', path => 'discuss/x' ) };
like( $e && $e->message, qr/needs a path starting with \//, 'a path that does not start with / is usage' );
$e = caught { Odoo::Ops::Plan->new( op => 'x', instance => {} )->add( bucket => 'b', action => 'route', path => '/x', precondition => { model => 'a.b', ids => [], fields => { f => 1 } } ) };
like( $e && $e->message, qr/precondition is \{ model, ids/, 'a precondition with no ids is usage' );
$e = caught { Odoo::Ops::Plan->new( op => 'x', instance => {} )->add( bucket => 'b', action => 'route', path => '/x', verify => { model => 'a.b', ids => ['x'], fields => { f => 1 } } ) };
like( $e && $e->message, qr/verify ids must be record ids.*'x'/, 'a non-numeric id in a verify is usage, named' );

# a route the operation did not declare is refused at plan time, naming it
$e = caught { run_op( member => $m, seen => 3, was => 1, path => '/mail/other' ) };
is( $e && $e->code, 'scope', 'an undeclared route is refused scope at plan time' );
like( $e->message, qr{route /mail/other \(change 1\)}, '... naming the path and the change' );

# ---- apply
my $res = apply($plan);
ok( $res->ok, 'applied' ) or diag explain $res->to_hash->{failed_changes};
is( $res->verified, 1, 'the verify read the member row as planned' );
is( $fake->member( 1, 101 )->{seen_message_id}, 3, 'the route moved the seen message' );
my ( undef, $jc ) = Odoo::Ops::Journal->read( $res->to_hash->{journal} );
is_deeply( [ @{ $jc->[0] }{qw(action path outcome)} ], [ 'route', $SEEN, 'done' ], 'the journal holds the route, by path' );
is( $jc->[0]{params}{last_message_id}, 3, '... and what was sent' );
my @al = grep { ( $_->{service} // '' ) eq 'web' && ( $_->{method} // '' ) =~ /^route / } lines($audit);
is( $al[-1]{method}, "route $SEEN", 'the audit line names the route' );
is( $al[-1]{outcome}, 'answered', '... and its outcome' );
ok( !( grep { /last_message_id/ } map { JSON::PP->new->encode($_) } @al ), '... and holds no parameter' );
my @act = grep { $_->{event} eq 'action' } lines($audit);
like( $act[-1]{answer} // '', qr/web route \Q$SEEN\E answered; read back as planned/, 'the trail names the action' );

# revert: no inverse
my $undo = Odoo::Ops::Runner->revert_plan( ctx_for(), $res->to_hash->{journal} );
is_deeply( $undo->buckets, { irreversible => 1 }, 'a revert holds the route' );
like( $undo->changes->[0]{reason}, qr{the web route \Q$SEEN\E has no inverse: moves forward only}, '... saying why' );

# ---- precondition: refused stale, nothing sent
$fake->member( 1, 101 )->{seen_message_id} = 1;
$plan = run_op( member => $m, seen => 2, was => 1 );
$fake->member( 1, 101 )->{seen_message_id} = 2;    # another client got there first
my $before = calls_of($SEEN);
$res = apply($plan);
ok( !$res->ok, 'a changed record: the change fails' );
my $f = $res->to_hash->{failed_changes}[0];
like( $f->{message}, qr/planned for records that have changed since: discuss\.channel\.member $m: seen_message_id was planned as 1 and reads 2; nothing was sent/, 'refused stale, with what changed' );
is( calls_of($SEEN), $before, 'and the route was not called' );
my ( undef, $jf ) = Odoo::Ops::Journal->read( $res->to_hash->{journal} );
is_deeply( [ @{ $jf->[0]{error} }{qw(kind code)} ], [ 'refused', 'stale' ], 'the journal holds kind refused, code stale' );

# a precondition of an empty field
$fake->member( 1, 101 )->{seen_message_id} = undef;
$plan = run_op( member => $m, seen => 2, mode => 'both' );
ok( apply($plan)->ok, 'an empty precondition value matches an empty field' );

# ---- verify that does not hold: done, not verified
$fake->member( 1, 101 )->{seen_message_id} = 1;
$plan = run_op( member => $m, seen => 3, was => 1, expect => 2 );
$res = apply($plan);
ok( $res->ok, 'the route is called' );
is( $res->verified, 0, '... and is not counted verified when the read-back differs' );
is( $res->not_verified, 1, '... but not verified' );
my ( undef, $jv ) = Odoo::Ops::Journal->read( $res->to_hash->{journal} );
like( $jv->[0]{returned}{says}, qr/the read-back differs from the plan/, '... and says so' );

# no verify: no claim
$fake->member( 1, 101 )->{seen_message_id} = 1;
$res = apply( run_op( member => $m, seen => 3, was => 1, mode => 'pre' ) );
is( $res->not_verified, 1, 'a route with no verify is not verified' );
unlike( ( Odoo::Ops::Journal->read( $res->to_hash->{journal} ) )[1][0]{returned}{says}, qr/read back/, '... and does not say it was read back' );

# ---- the guard holds apply to the declared routes
{
    my $ctx = ctx_for();
    my $guard = $ctx->guard;
    my $r = $guard->with_scope( { 'web.route' => [$SEEN] }, 't.route', sub { $guard->route( $SEEN, sub { 'answer' } ) } );
    is( $r, 'answer', 'a declared route is called' );
    my $x = caught { $guard->with_scope( { 'web.route' => [$SEEN] }, 't.route', sub { $guard->route( '/mail/other', sub { die "must not run\n" } ) } ) };
    is( $x && $x->code, 'scope', 'any other path is refused scope' );
    like( $x->message, qr{route /mail/other is outside the scope of t\.route}, '... naming the path and the operation' );
    like( $x->fix, qr{routes => \[ '/mail/other' \]}, '... and the declaration' );
    $x = caught { $guard->route( $SEEN, sub { 1 } ) };
    is( $x && $x->code, 'scope', 'outside any operation nothing is called' );
    ok( ( grep { ( $_->{method} // '' ) eq '' . "route /mail/other" && $_->{outcome} eq 'refused' } lines($audit) ), 'a refusal is audited' );
}

done_testing;
