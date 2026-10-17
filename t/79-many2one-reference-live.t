use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

{
    package Odoo::Test::LiveModel;
    sub new { my ($c, %a) = @_; bless {%a}, $c }
    sub uid { $_[0]{ctx}->client->uid }
    sub server_series { $_[0]{ctx}->client->server_series }
    sub model { my ($s, $m) = @_; bless { %$s, m => $m }, 'Odoo::Test::LiveModel::M' }
    package Odoo::Test::LiveModel::M;
    for my $op (qw(create search search_read unlink)) {
        no strict 'refs';
        *{$op} = sub { my ($s, @a) = @_; $s->{ctx}->guard->with_scope( { %{ $s->{scope} } }, 'fx33.live', sub { $s->{ctx}->client->model( $s->{m} )->$op(@a) } ) };
    }
}

# docs/specs/fixes-33.md F-1 live, on a disposable Odoo: core.import of an ir.attachment linked to a stamped partner
# (res_model, res_id given as text, as a CSV row gives them) is made, linked and read back, then removed. Odoo 19
# refuses res_id sent as a string. Stamped fx33-1018. Gated: an ops config with allow_writes = 1 and
# ODOO_OOM_LIVE_IMPORT=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_IMPORT=1 to run the live import' if ( $ENV{ODOO_OOM_LIVE_IMPORT} // '' ) ne '1';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Core::Import;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';

sub ctx () { Odoo::Ops::Context->new( config => $cfg ) }
sub apply ($plan) {
    my $dir = tempdir( 'fx33-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
my $ctx = ctx();
my $client = $ctx->client;
my %SC = map { $_ => [qw(create read write unlink search search_read)] } qw(res.partner ir.attachment);
# the checks read outside an operation's scope: a test-only guard scope, as t/78 does
my $odoo = Odoo::Test::LiveModel->new( ctx => $ctx, scope => \%SC );
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );

my $stamp = 'fx33-1018-' . substr( time, -6 );
my ( $pid, @att );
END {
    if ($odoo) {
        my $a = eval { $odoo->model('ir.attachment')->search( [ [ 'name', 'like', 'fx33-1018' ] ] ) } // [];
        eval { $odoo->model('ir.attachment')->unlink($a) } if @$a;
        my $p = eval { $odoo->model('res.partner')->search( [ [ 'name', 'like', 'fx33-1018' ] ] ) } // [];
        eval { $odoo->model('res.partner')->unlink($p) } if @$p;
    }
}
$pid = $odoo->model('res.partner')->create( { name => "$stamp partner" } );
ok( $pid, 'stamped partner made' );

my $plan = Odoo::Ops::Core::Import->new( ctx => ctx(), params => {
    model => 'ir.attachment', key => ['name'],
    records => [ { key => 'a1', values => { name => "$stamp.txt", res_model => 'res.partner', res_id => "$pid", type => 'binary', datas => 'ZngzMw==' } } ],
} )->run;
is( $plan->buckets->{create}, 1, 'one attachment to create' ) or diag explain $plan->buckets;
my $r = apply($plan);
ok( $r->ok, 'applied' ) or diag explain $r->to_hash;
my $got = $odoo->model('ir.attachment')->search_read( [ [ 'name', '=', "$stamp.txt" ] ], [qw(res_model res_id)] );
is( scalar @$got, 1, 'the attachment exists' );
is( $got->[0]{res_id}, $pid, 'linked to the partner' );
is( $got->[0]{res_model}, 'res.partner', 'res_model read back' );

$odoo->model('ir.attachment')->unlink( [ map { $_->{id} } @$got ] );
$odoo->model('res.partner')->unlink( [$pid] );
is( scalar @{ $odoo->model('ir.attachment')->search( [ [ 'name', '=', "$stamp.txt" ] ] ) }, 0, 'attachment removed' );
done_testing;
