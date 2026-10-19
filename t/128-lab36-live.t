use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Basename qw(dirname);
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

# lab-36 live, on a disposable Odoo 16, 18 or 19: O-24 search_count; O-25 ids that are strings of digits in a domain and in
# a change's ids (Odoo answers a string id with no rows and no error: the raw answer is a diag line); O-26 the answer of an
# apply that stops on a failed change, through the library, oom-ops --json and oomd; O-29 Odoo::Ops::Pack->may and
# ->has_groups as an ordinary login, against what Odoo does when that login tries. (O-28 is in t/64-discuss-live.t and O-27
# in t/129-pack-compose-live.t.) Everything is made under a fresh stamp and removed at the end.
# Gated twice: an ops config with allow_writes = 1, and ODOO_OOM_LIVE_LAB36=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_LAB36=1 to run the lab-36 live test' if ( $ENV{ODOO_OOM_LIVE_LAB36} // '' ) ne '1';

use Odoo::Client;
use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Pack;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Test::GroupOperator;
use Odoo::Test::Oomd qw(oomd_live_world oomd_start oomd_stop oomd_ask);

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
my %http = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url ssl_ca_file);
my $ADMIN = Odoo::Ops::Context->new( config => $cfg );
my $odoo = defined $cfg->get('api_key_file')
    ? Odoo::Client->new( %http, db => $cfg->get('db'), login => $cfg->get('login'), api_key_file => $cfg->get('api_key_file'),
        transport => $cfg->get('transport') // 'jsonrpc', retries => [0] )
    : Odoo::Client->new( %http, db => $cfg->get('db'), transport => $ADMIN->guard->{inner}, retries => [0] );
my $series = eval { $odoo->uid; $odoo->model('res.users')->fields; $odoo->server_series };
plan skip_all => 'the instance is not usable: ' . ( $@ ? ( split /\n/, "$@" )[0] : 'no answer' ) if !$series;
plan skip_all => "probed on 16, 18 and 19; $series is not probed" if !grep { $series == $_ } 16, 18, 19;

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub msg ($e) { my $m = ref $e && $e->can('message') ? $e->message : "$e"; $m =~ s/\s+/ /g; return substr( $m, 0, 240 ) }
ok( $odoo->uid, "signed in on Odoo $series" );

my $stamp = 'l36-' . substr( time, -6 );
my $P     = $odoo->model('res.partner');
my @made;    # [model, id] to remove
END { for my $m ( reverse @made ) { eval { $odoo->model( $m->[0] )->unlink( [ $m->[1] ] ) } } }
sub make ( $model, $vals ) { my $id = $odoo->model($model)->create($vals); $id = $id->[0] if ref $id; push @made, [ $model, $id ]; return $id }

# ---- O-24
{
    my $dom = [ [ 'name', 'like', $stamp ] ];
    my $a = $P->search_count($dom);
    is( $a, $P->count($dom), 'O-24: search_count and count agree' );
}

# ---- O-25
my $cat = make( 'res.partner.category', { name => "$stamp tag" } );
my $p1  = make( 'res.partner', { name => "$stamp parent" } );
my $p2  = make( 'res.partner', { name => "$stamp child", parent_id => $p1, category_id => [ [ 6, 0, [$cat] ] ] } );
{
    my %h = ( $p1 => 1, $p2 => 1 );
    my $raw = eval { $odoo->execute_kw( 'res.partner', 'search', [ [ [ 'id', 'in', [ sort keys %h ] ] ] ] ) };
    diag 'FACT raw search with string ids in id in: ' . ( $raw ? ( scalar @$raw ) . ' rows' : 'refused: ' . msg($@) );
    $raw = eval { $odoo->execute_kw( 'res.partner', 'search', [ [ [ 'parent_id', '=', "$p1" ] ] ] ) };
    diag 'FACT raw search with a string id for a many2one: ' . ( $raw ? ( scalar @$raw ) . ' rows' : 'refused: ' . msg($@) );

    is_deeply( [ sort { $a <=> $b } @{ $P->search( [ [ 'id', 'in', [ sort keys %h ] ] ] ) } ], [ sort { $a <=> $b } $p1, $p2 ], 'O-25: id in hash keys finds both records' );
    is_deeply( $P->search( [ [ 'parent_id', '=', "$p1" ] ] ), [$p2], 'O-25: a many2one = a digit string finds the child' );
    is_deeply( $P->search( [ [ 'child_ids', 'in', ["$p2"] ] ] ), [$p1], 'O-25: a one2many in a digit string finds the parent' );
    is_deeply( $P->search( [ [ 'category_id', 'in', ["$cat"] ] ] ), [$p2], 'O-25: a many2many in a digit string finds the tagged partner' );
    is( $P->count( [ [ 'id', 'in', [ "$p1", $p2 ] ] ] ), 2, 'O-25: strings and integers mixed' );
    is( scalar @{ $P->search_read( [ [ 'id', '=', "$p1" ] ], ['name'] ) }, 1, 'O-25: search_read' );
    my $e = caught { $P->search( [ [ 'id', 'in', [ $p1, 'abc' ] ] ] ) };
    is( $e && $e->kind, 'usage', 'O-25: a non-numeric string for id is refused usage' );
    like( $e->message, qr/value for 'id'.*got 'abc'/, '... naming the field and the value' );
    $e = caught { $P->search( [ [ 'category_id', 'in', ['Tag'] ] ] ) };
    like( $e && $e->message, qr/value for 'category_id'.*got 'Tag'/, 'O-25: and for a many2many' );

    # through an operation (the guard in the way): core.read with a domain that holds strings
    my $r = $ADMIN->guard && Odoo::Ops::Registry->new->class_for('core.read')->new( ctx => $ADMIN,
        params => { model => 'res.partner', domain => [ [ 'id', 'in', [ "$p1", "$p2" ] ] ], fields => 'name' } )->run;
    is( $r->{count}, 2, 'O-25: core.read with string ids in its domain returns both' );

    # ids of a plan's change
    require Odoo::Ops::Plan;
    my $plan = Odoo::Ops::Plan->new( op => 'l36', instance => { url => 'u', db => 'd' } );
    $plan->add( bucket => 'b', action => 'call', model => 'res.partner', method => 'read', ids => [ "$p1" ], key => 'k' );
    is_deeply( $plan->changes->[0]{ids}, [ $p1 + 0 ], 'O-25: a change\'s ids are numbers' );
    like( JSON::PP->new->encode( $plan->changes->[0]{ids} ), qr/\A\[\d+\]\z/, '... on the wire' );
}

# ---- O-26: the library, oom-ops --json and oomd
{
    $ENV{ODOO_OPS_NAMESPACES} = 'Odoo::Test::Ops';
    require Odoo::Test::Ops::BadWrite;
    my $plan = Odoo::Test::Ops::BadWrite->new( ctx => $ADMIN, params => { partner => $p1 } )->run;
    my $dir  = File::Temp::tempdir( 'l36-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    $plan->save("$dir/plan.json");
    my $res = Odoo::Ops::Runner->apply( $ADMIN, $plan, dir => $dir );
    ok( !$res->ok, 'O-26: Odoo refuses the write' );
    my ($f) = @{ $res->failed_changes };
    is_deeply( [ @$f{qw(seq key action model id)} ], [ 1, "partner:$p1", 'write', 'res.partner', $p1 ], 'O-26 library: the failed change\'s key, model and action' );
    like( $f->{message}, qr/no-such-type|Wrong value/i, 'O-26 library: Odoo\'s own message' );
    diag "FACT O-26 Odoo's words on $series: " . msg( $f->{message} );
    my ( undef, $jl ) = Odoo::Ops::Journal->read( $res->to_hash->{journal} );
    is( $jl->[0]{error}{message}, $f->{message}, '... the same words the journal holds' );

    # oom-ops --json (stdout and stderr read apart)
    my $w = oomd_live_world($conf_path);
    {
        local %ENV = ( %ENV, %{ $w->{env} } );
        my $run = sub (@a) { my $cmd = join ' ', $^X, 'bin/oom-ops', @a, "2>$w->{dir}/err"; my $o = qx($cmd); return ( $o, $? >> 8 ) };
        my ($o) = $run->( 'run', 'test.badwrite', '--conf', $w->{ops_conf}, '--set', "partner=$p1", '--json' );
        my $pj = eval { JSON::PP->new->decode($o) };
        ok( $pj && $pj->{plan}, 'O-26 --json: the plan' ) or diag $o;
        $run->( 'approve', '--conf', $w->{ops_conf}, '--plan', $pj->{plan} );
        my ( $ao, $rc ) = $run->( 'apply', '--conf', $w->{ops_conf}, '--plan', $pj->{plan}, '--json' );
        is( $rc, 3, 'O-26 --json: apply exits 3' );
        my $aj = JSON::PP->new->decode($ao);
        is_deeply( [ map { @$_{qw(key action model)} } @{ $aj->{failed_changes} } ], [ "partner:$p1", 'write', 'res.partner' ], 'O-26 --json: the failed change\'s key, action and model' );
        like( $aj->{failed_changes}[0]{message}, qr/no-such-type|Wrong value/i, 'O-26 --json: Odoo\'s message' );
        open my $eh, '<', "$w->{dir}/err" or die;
        my $err = do { local $/; <$eh> };
        unlike( $err, qr/applied\. Verify|fields \(what/, 'O-30 --json: nothing of the answer on stderr' );
    }
    # oomd
    {
        local %ENV = ( %ENV, %{ $w->{env} }, ODOO_OPS_NAMESPACES => 'Odoo::Test::Ops' );
        oomd_start( $w, name => 'l36', extra => "workers = 1\n" );
        my $pl = oomd_ask( $w, 'l36', { op => 'test.badwrite', params => { partner => $p1 } } );
        ok( $pl->{ok}, 'O-26 oomd: the plan' ) or diag JSON::PP->new->encode($pl);
        oomd_ask( $w, 'l36', { phase => 'approve', plan => $pl->{result}{path} } );
        my $do = oomd_ask( $w, 'l36', { phase => 'apply', plan => $pl->{result}{path} } );
        ok( $do->{ok}, 'O-26 oomd: the apply is answered' ) or diag JSON::PP->new->encode($do);
        my $fc = $do->{result}{result}{failed_changes} // [];
        is_deeply( [ map { @$_{qw(key action model)} } @$fc ], [ "partner:$p1", 'write', 'res.partner' ], 'O-26 oomd: the failed change\'s key, action and model' );
        like( $fc->[0]{message} // '', qr/no-such-type|Wrong value/i, 'O-26 oomd: Odoo\'s message' );
        oomd_stop( $w, 'l36' );
    }
}

# ---- O-29: may and has_groups as an ordinary login, against what Odoo does when that login tries
{
    my $conf = dirname($conf_path) . "/ops-l36op$series.conf";
    my $op = Odoo::Test::GroupOperator->make( cfg => $cfg, odoo => $odoo, stamp => $stamp, conf => $conf, groups => ['base.group_user'], label => 'l36op' );
    my $ok = eval {
        my $ctx = Odoo::Ops::Context->new( config => $op->config );
        my @models = qw(res.partner ir.cron ir.model res.partner.category);
        my $r = Odoo::Ops::Registry->new->class_for('test.mayask')->new( ctx => $ctx, params => { models => \@models, groups => [qw(base.group_user base.group_system x_none.group_x)] } )->run;
        is_deeply( $r->{has}{groups}, { 'base.group_user' => 1, 'base.group_system' => 0, 'x_none.group_x' => 0 }, 'O-29 has_groups: an internal user, not an administrator, no such group' );
        is_deeply( [ sort keys %{ $r->{has} } ], ['groups'], '... and the answer carries groups only' );
        diag 'FACT ' . $series . ' may (an internal user, base.group_user only): ' . JSON::PP->new->canonical->encode( $r->{may} );
        my $user = $op->client;
        my ( $yes, $no ) = ( 0, 0 );
        my $denied = sub ($e) { ref $e && $e->can('is_access_denied') && $e->is_access_denied };
        for my $m (@models) {
            my $victim;
            $victim = make( 'res.partner', { name => "$stamp victim $m" } ) if $m eq 'res.partner';
            my %try = (
                read   => sub { $user->execute_kw( $m, 'search_read', [ [] ], { fields => ['id'], limit => 1 } ) },
                write  => sub { $user->execute_kw( $m, 'write', [ [ $m eq 'res.partner' ? $p1 : 0 ], { name => "$stamp w" } ] ) },
                create => sub { my $n = $user->execute_kw( $m, 'create', [ { name => "$stamp c $m" } ] ); push @made, [ $m, ref $n ? $n->[0] : $n ] if $n; $n },
                unlink => sub { $user->execute_kw( $m, 'unlink', [ [ $m eq 'res.partner' ? $victim : 0 ] ] ) },
            );
            for my $o (qw(read write create unlink)) {
                my $may = $r->{may}{$m}{$o};
                my $ret = eval { $try{$o}->(); 1 };
                my $e = $@;
                # truth: Odoo let the login do it, or refused it for want of access; any other refusal (a missing record,
                # a required field) says nothing about access and is not counted
                my $truth = $ret ? 1 : $denied->($e) ? 0 : undef;
                if ( !defined $truth ) { diag "FACT $series $m $o: may says $may; the try was refused for another reason: " . msg($e); next }
                is( $may, $truth, "O-29 $series: may( $m, $o ) is $may, and Odoo " . ( $truth ? 'let the login do it' : 'refused it for want of access' ) );
                $truth ? $yes++ : $no++;
            }
        }
        cmp_ok( $yes, '>', 0, 'O-29: the table has an operation the login may do' );
        cmp_ok( $no, '>', 0, 'O-29: and one it may not' );
        1;
    };
    my $err = $@;
    ok( $ok, 'the access check ran' ) or diag msg($err);
    $op->remove;
}

done_testing;
