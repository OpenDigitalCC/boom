use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use Time::HiRes ();
use JSON::PP ();
use lib q(t/lib);

# docs/specs/groups-1.md live: core.has_groups on a disposable Odoo. A stamped internal user and a stamped portal user
# are made, each signs in with their own web session (a password credential) and asks for base.group_user,
# base.group_portal, sales_team.group_sale_salesman and a made-up x_none.group_x; the answers are compared with the
# groups the user holds, read by the administrator. Passwords are made here, held in memory and never printed. The
# users are removed (archived where Odoo will not delete). The path Odoo takes for has_group is a diag line.
# Gated: an ops config with allow_writes = 1 and ODOO_OOM_LIVE_SESSION=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_SESSION=1 to run the live groups test' if ( $ENV{ODOO_OOM_LIVE_SESSION} // '' ) ne '1';

use Odoo::Client;
use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
mkdir $runs if !-d $runs;

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub audit_calls ($path) {
    return () if !-r $path;
    open my $fh, '<', $path or die "$path: $!";
    my @l = map { JSON::PP->new->decode($_) } grep { length } <$fh>;
    close $fh;
    return grep { ( $_->{event} // '' ) eq 'call' && ( $_->{op} // '' ) eq 'core.has_groups' && ( $_->{service} // '' ) eq 'object' } @l;
}
sub why ($e) { ref $e && $e->isa('Odoo::Error') ? ( $e->fault_category // $e->kind ) . ': ' . $e->message : "$e" }

my %http = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url ssl_ca_file);
my $db   = $cfg->get('db');
my $odoo = Odoo::Client->new( %http, db => $db, login => $cfg->get('login'),
    api_key_file => $cfg->get('api_key_file') // $cfg->get('password_file'),
    transport => $cfg->get('transport') // 'jsonrpc', retries => [0] );
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );

my $users  = $odoo->model('res.users');
my $gfield = $users->fields->{group_ids} ? 'group_ids' : 'groups_id';
my $data   = $odoo->model('ir.model.data');
sub gid ( $module, $name ) {
    my $x = $data->search_read( [ [ 'module', '=', $module ], [ 'name', '=', $name ], [ 'model', '=', 'res.groups' ] ], ['res_id'] );
    return $x->[0] ? $x->[0]{res_id} : undef;
}
my %xid_id = map { $_ => gid( split /\./, $_ ) } qw(base.group_user base.group_portal sales_team.group_sale_salesman);
plan skip_all => 'this instance has no sales_team.group_sale_salesman' if !$xid_id{'sales_team.group_sale_salesman'};

my $stamp = 'gr1-1018-' . substr( time, -5 );
my ( %login, %pw, %uid );
END {
    for my $k ( sort keys %uid ) {
        next if !$uid{$k};
        my $ok = eval { $users->unlink( [ $uid{$k} ] ); 1 };
        if ( !$ok ) { eval { $users->write( [ $uid{$k} ], { active => 0 } ) }; diag "user $login{$k} could not be deleted; archived" }
    }
}
my %groups = (
    internal => [ @xid_id{qw(base.group_user sales_team.group_sale_salesman)} ],
    portal   => [ $xid_id{'base.group_portal'} ],
);
for my $k (qw(internal portal)) {
    $login{$k} = "$stamp-$k\@oom.example";
    $pw{$k}    = join '', map { ( 'a' .. 'z', 'A' .. 'Z', 0 .. 9 )[ rand 62 ] } 1 .. 24;
    $uid{$k}   = $users->create( { name => "OOM groups test $stamp $k", login => $login{$k}, email => $login{$k}, password => $pw{$k},
            $gfield => [ [ 6, 0, $groups{$k} ] ] } );
    ok( $uid{$k}, "$k user made" );
}
is( $users->read_one( $uid{portal}, ['share'] )->{share}, 1, 'the portal user is a share user' );

my @ask = qw(base.group_user base.group_portal sales_team.group_sale_salesman x_none.group_x);
my %want = (
    internal => { 'base.group_user' => 1, 'base.group_portal' => 0, 'sales_team.group_sale_salesman' => 1, 'x_none.group_x' => 0 },
    portal   => { 'base.group_user' => 0, 'base.group_portal' => 1, 'sales_team.group_sale_salesman' => 0, 'x_none.group_x' => 0 },
);

for my $k (qw(internal portal)) {
    subtest "$k user on $series, on their own session" => sub {
        my $tmp = tempdir( 'groups-XXXX', DIR => $runs, CLEANUP => 1 );
        my $audit = "$tmp/audit.jsonl";
        my $c   = Odoo::Ops::Config->new( %http, db => $db, login => $cfg->get('login'), runs_dir => "$tmp/runs", audit_log => $audit, audit_level => 'transaction' );
        my $ctx = Odoo::Ops::Context->new( config => $c, credential => { login => $login{$k}, password => $pw{$k} } );
        is( $ctx->credential_kind, 'password', 'their own password, over a web session' );
        my $op = Odoo::Ops::Registry->new->class_for('core.has_groups');
        my $t0 = Time::HiRes::time();
        my $r  = $op->new( ctx => $ctx, params => { groups => \@ask } )->run;
        diag sprintf 'FACT %s %s: %d ids answered in %.0f ms', $series, $k, scalar(@ask), 1000 * ( Time::HiRes::time() - $t0 );
        # the transaction audit: one has_group call for each id and no ir.model.data call
        my @calls = audit_calls($audit);
        diag sprintf 'FACT %s %s: %d object calls for %d ids (%s)', $series, $k, scalar @calls, scalar @ask, join ' ', map { "$_->{model}.$_->{method}" } @calls;
        is( scalar @calls, scalar @ask, 'one call for each id, the made-up one included' );
        is( scalar( grep { $_->{model} eq 'ir.model.data' } @calls ), 0, 'no ir.model.data call' );
        is_deeply( $r->{groups}, $want{$k}, 'the answers match the groups the user holds' ) or diag explain $r;
        is_deeply( [ sort keys %$r ], ['groups'], 'the answer carries groups only; the made-up id is 0' );

        # the administrator's read of what the user holds agrees
        my $held = $users->read_one( $uid{$k}, [$gfield] )->{$gfield};
        my %have = map { $_ => 1 } @$held;
        for my $x ( keys %xid_id ) {
            is( $r->{groups}{$x}, ( $have{ $xid_id{$x} } ? 1 : 0 ), "$x: the answer is what the user's groups say" );
        }

        # a made-up id and the existing ones in different order; 50 ids in one call
        my @many = ( @ask, map { "x_none.g$_" } 1 .. 46 );
        $t0 = Time::HiRes::time();
        my $big = $op->new( ctx => $ctx, params => { groups => \@many } )->run;
        diag sprintf 'FACT %s %s: 50 ids answered in %.0f ms', $series, $k, 1000 * ( Time::HiRes::time() - $t0 );
        is( scalar keys %{ $big->{groups} }, 50, '50 ids answered' );
        is( scalar( grep { $big->{groups}{$_} == 0 } grep { /\Ax_none\./ } keys %{ $big->{groups} } ), 47, 'all 47 made-up ids answered 0' );

        my $e = caught { $op->new( ctx => $ctx, params => { groups => [ @many, 'x_none.g47' ] } )->run };
        ok( ref $e && $e->kind eq 'usage', '51 ids: usage' ) or diag why($e);
        $e = caught { $op->new( ctx => $ctx, params => { groups => ['nodot'] } )->run };
        ok( ref $e && $e->kind eq 'usage', 'a malformed id: usage' ) or diag why($e);

        my $s = $ctx->session_transport;
        ok( $s && $s->destroy, 'sign-out' ) if $s;
    };
}

done_testing;
