use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Trail;
use Odoo::Test::AccountsFixture qw(make_instance ctx_for);
use Odoo::Test::FakeOdoo;

# docs/specs/groups-1.md offline: core.has_groups. The answer shape, the cap, malformed ids, an unknown id told
# from a group not held, the per-series path of has_group (a model method before 18, a method on the user's own
# record from 18), a portal user refused the group itself, and what the audit records.

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }

# Odoo's has_group, strict about the shape of its arguments as each series is; the user is the caller.
sub install ( $fake, $series, %opt ) {
    my $g = $series >= 19 ? 'group_ids' : 'groups_id';
    $fake->{methods}{'res.users.has_group'} = sub ( $fk, $args, $kw ) {
        $fk->{has_group_calls}++;
        if ( $series >= 18 ) {
            Odoo::Test::FakeOdoo::_fault( 'TypeError', 'has_group() missing 1 required positional argument' ) if @$args != 2 || ref $args->[0] ne 'ARRAY';
        }
        else {
            Odoo::Test::FakeOdoo::_fault( 'TypeError', 'has_group() takes 2 positional arguments but 3 were given' ) if @$args != 1 || ref $args->[0];
        }
        my $xid = $series >= 18 ? $args->[1] : $args->[0];
        my ( $m, $n ) = split /\./, $xid;
        my ($d) = grep { $_->{module} eq $m && $_->{name} eq $n } map { $fk->record( 'ir.model.data', $_ ) } @{ $fk->all_ids('ir.model.data') };
        return 0 if !$d;
        my $u = $fk->record( 'res.users', $fk->{caller_uid} // 0 );
        return ( $u && grep { $_ == $d->{res_id} } @{ $u->{$g} // [] } ) ? 1 : 0;
    };
    $fake->{methods}{'ir.model.data.check_object_reference'} = sub ( $fk, $args, $kw ) {
        my ( $m, $n ) = @$args;
        my ($d) = grep { $_->{module} eq $m && $_->{name} eq $n } map { $fk->record( 'ir.model.data', $_ ) } @{ $fk->all_ids('ir.model.data') };
        Odoo::Test::FakeOdoo::_fault( 'ValueError', "External ID not found in the system: $m.$n" ) if !$d;
        Odoo::Test::FakeOdoo::_fault( 'AccessError', "You are not allowed to access 'Access Groups' (res.groups) records." ) if $opt{portal};
        return [ $d->{model}, $d->{res_id} ];
    };
}

sub run_op ( $ctx, $groups ) { Odoo::Ops::Registry->new->class_for('core.has_groups')->new( ctx => $ctx, params => { groups => $groups } )->run }

for my $series ( 16, 18, 19 ) {
    subtest "internal user on $series" => sub {
        my $tmp  = tempdir( CLEANUP => 1 );
        my $fake = make_instance($series);
        install( $fake, $series );
        my $ctx = ctx_for( $fake, "$tmp/runs" );
        my $r = run_op( $ctx, [ 'base.group_user', 'base.group_portal', 'sales_team.group_sale_salesman', 'x_none.group_x' ] );
        is_deeply( $r->{groups}, { 'base.group_user' => 1, 'base.group_portal' => 0, 'sales_team.group_sale_salesman' => 0, 'x_none.group_x' => 0 },
            'held 1, not held 0, an unknown id 0' );
        is_deeply( $r->{unknown}, ['x_none.group_x'], 'only the id Odoo has no group for is unknown' );
        is_deeply( [ sort keys %$r ], [qw(groups unknown)], 'the answer carries groups and unknown only' );
        my $json = JSON::PP->new->canonical->encode($r);
        like( $json, qr/"base.group_user":1/, 'the values are numbers 1 and 0' );
        unlike( $json, qr/true|false/, '... never booleans' );
        is( $fake->{has_group_calls}, 4, 'one has_group call for each id' );

        # a comma list as a CLI gives it, duplicates asked once
        $fake->{has_group_calls} = 0;
        $r = run_op( $ctx, 'base.group_user, base.group_user,base.group_system' );
        is_deeply( $r->{groups}, { 'base.group_user' => 1, 'base.group_system' => 1 }, 'a comma string is split and duplicates collapse' );
        is_deeply( $r->{unknown}, [], 'nothing unknown' );
        is( $fake->{has_group_calls}, 2, 'two calls for two distinct ids' );

        # a group that is held is not looked up
        my $before = scalar @{ $fake->object_calls('check_object_reference') };
        run_op( $ctx, ['base.group_user'] );
        is( scalar @{ $fake->object_calls('check_object_reference') }, $before, 'a held group makes no existence call' );
    };
}

subtest 'a portal user is refused the group itself, which says it exists' => sub {
    my $tmp  = tempdir( CLEANUP => 1 );
    my $fake = make_instance( 18, portal => 1 );
    install( $fake, 18, portal => 1 );
    $fake->{keys}{q(portal@acme.example)}{"PORTAL-KEY"} = 1;
    my $ctx = Odoo::Ops::Context->new( config => Odoo::Ops::Config->new( url => "https://odoo.example", db => "d", login => "tester", runs_dir => "$tmp/runs" ),
        credential => { login => q(portal@acme.example), api_key => "PORTAL-KEY" }, transport => $fake, retries => [0] );
    my $r = run_op( $ctx, [ "base.group_portal", "base.group_user", "x_none.group_x" ] );
    is( $r->{groups}{"base.group_portal"}, 1, "base.group_portal held" );
    is_deeply( $r->{unknown}, ['x_none.group_x'], 'an access refusal is not unknown; Odoo\'s not-found is' );
    is( $r->{groups}{'base.group_user'}, 0, 'base.group_user not held' );
};

subtest 'faults other than not-found die' => sub {
    my $tmp  = tempdir( CLEANUP => 1 );
    my $fake = make_instance(16);
    install( $fake, 16 );
    my $ctx = ctx_for( $fake, "$tmp/runs" );
    $fake->{fail}{'ir.model.data.check_object_reference'} = Odoo::Error->new( kind => 'fault', message => 'boom', fault_class => 'odoo.exceptions.UserError' );
    like( '' . caught { run_op( $ctx, ['x_none.group_x'] ) }, qr/boom/, 'a fault that is not the not-found answer is not swallowed' );
    delete $fake->{fail}{'ir.model.data.check_object_reference'};
    $fake->{fail}{'res.users.has_group'} = Odoo::Error->new( kind => 'fault', message => 'nope', fault_class => 'odoo.exceptions.UserError' );
    like( '' . caught { run_op( $ctx, ['base.group_user'] ) }, qr/nope/, 'nor a fault of has_group' );
};

subtest 'usage' => sub {
    my $tmp  = tempdir( CLEANUP => 1 );
    my $fake = make_instance(19);
    install( $fake, 19 );
    my $ctx = ctx_for( $fake, "$tmp/runs" );
    for my $bad ( 'nodot', 'a.b.c', '!base.group_user', 'base.', '.group_user', 'base.group user', 'base.group_user;x.y' ) {
        my $e = caught { run_op( $ctx, [$bad] ) };
        ok( ref $e && $e->kind eq 'usage' && $e->message =~ /not a group xml id/, "'$bad' is a usage error" ) or diag "$e";
    }
    my $e = caught { run_op( $ctx, [] ) };
    ok( ref $e && $e->kind eq 'usage', 'an empty list is usage' ) or diag "$e";
    $e = caught { Odoo::Ops::Registry->new->class_for('core.has_groups')->new( ctx => $ctx, params => {} )->run };
    ok( ref $e && $e->kind eq 'usage', 'no groups parameter is usage' ) or diag "$e";
    my @fifty = map { "m.g$_" } 1 .. 50;
    ok( !caught { run_op( $ctx, \@fifty ) }, '50 ids are answered' );
    $e = caught { run_op( $ctx, [ @fifty, 'm.g51' ] ) };
    ok( ref $e && $e->kind eq 'usage' && $e->message =~ /at most 50/, '51 is usage' ) or diag "$e";
    is( scalar @{ $fake->object_calls('has_group') }, 50, 'nothing was asked for the refused lists' );
    like( $e->fix // '', qr/describe core\.has_groups/, 'with the describe fix line' );
};

subtest 'the scope is has_group and the existence call, nothing else' => sub {
    my $class = Odoo::Ops::Registry->new->class_for('core.has_groups');
    is( $class->op_name, 'core.has_groups', 'registered' );
    ok( !$class->writes, 'a read' );
    is_deeply( $class->read_scope, { 'res.users' => ['has_group'], 'ir.model.data' => ['check_object_reference'] }, 'the declared scope' );
};

subtest 'the audit records the count, not the groups' => sub {
    my $tmp   = tempdir( CLEANUP => 1 );
    my $audit = "$tmp/audit.jsonl";
    Odoo::Ops::Trail->reset;
    my $fake = make_instance(18);
    install( $fake, 18 );
    my $ctx = ctx_for( $fake, "$tmp/runs", audit_log => $audit, audit_level => 'transaction' );
    run_op( $ctx, [ 'base.group_user', 'sales_team.group_sale_salesman', 'x_none.group_x' ] );
    my @l = map { JSON::PP->new->decode($_) } split /\n/, slurp($audit);
    my ($read) = grep { ( $_->{op} // '' ) eq 'core.has_groups' && ( $_->{event} // $_->{kind} // '' ) eq 'read' } @l;
    ok( $read, 'a read line for the operation' ) or diag slurp($audit);
    is( $read->{groups_asked}, 3, 'groups_asked is the count' );
    unlike( slurp($audit), qr/group_user|group_sale_salesman|group_x/, 'no group is named in the audit' );
    Odoo::Ops::Trail->reset;
};

done_testing;
