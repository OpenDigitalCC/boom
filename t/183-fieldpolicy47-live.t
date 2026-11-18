use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use JSON::PP ();
use File::Temp qw(tempdir);
use lib 't/lib';

# Live, on a disposable Odoo (docs/specs/fieldpolicy-47.md): a policy that denies res.partner email and ref, written by
# this test (mode 0600) into a copy of the ops config; stamped partners are read, grouped and set under it.
# Gated: ODOO_OOM_OPS_CONF names the ops config (the 18 one) and ODOO_OOM_LIVE_FIELDPOLICY=1 runs it.
# ODOO_OOM_STAMP names the stamp (default: a fresh one). The partners are removed at the end.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_FIELDPOLICY=1 to run the live field policy test' if ( $ENV{ODOO_OOM_LIVE_FIELDPOLICY} // '' ) ne '1';

use Odoo::Client;
use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;

my $base = Odoo::Ops::Config->load($conf_path);
my %http = map { $_ => $base->get($_) } grep { defined $base->get($_) } qw(url ssl_ca_file);
my $plain_ctx = Odoo::Ops::Context->new( config => $base );
my $odoo = defined $base->get('api_key_file')
    ? Odoo::Client->new( %http, db => $base->get('db'), login => $base->get('login'), api_key_file => $base->get('api_key_file'),
        transport => $base->get('transport') // 'jsonrpc', retries => [0] )
    : Odoo::Client->new( %http, db => $base->get('db'), transport => $plain_ctx->guard->{inner}, retries => [0] );
my $series = eval { $odoo->uid; $odoo->model('res.partner')->fields; $odoo->server_series };
plan skip_all => 'the instance is not usable: ' . ( $@ ? ( split /\n/, "$@" )[0] : 'no answer' ) if !$series;

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub msg ($e) { my $m = ref $e && $e->can('message') ? $e->message : "$e"; $m =~ s/\s+/ /g; return substr( $m, 0, 260 ) }
sub spew ( $path, $text, $mode = 0600 ) { open my $fh, '>:raw', $path or die "$path: $!"; print {$fh} $text; close $fh; chmod $mode, $path }

mkdir 'tmp' if !-d 'tmp';
my $work = tempdir( 'fieldpolicy47-XXXX', DIR => '/tmp', CLEANUP => 1 );
chmod 0700, $work;
mkdir "$work/runs";

# the policy, and a copy of the ops config that names it (the lines are copied, never printed)
spew( "$work/policy.yaml", "deny:\n  res.partner: [email, ref]\n" );
open my $in, '<', $conf_path or die "cannot read the ops config: $!";
my @lines = grep { !/^\s*(?:runs_dir|field_policy|audit_log|audit_required|allow_writes)\s*=/ } <$in>;
close $in;
spew( "$work/ops.conf", join( '', @lines ) . "runs_dir = $work/runs\nallow_writes = 1\napproval = none\nfield_policy = $work/policy.yaml\n" );
my $cfg = Odoo::Ops::Config->load("$work/ops.conf");
my $ctx = Odoo::Ops::Context->new( config => $cfg );
my $reg = Odoo::Ops::Registry->new;
sub run_op ( $op, %p ) { $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run }

ok( $odoo->uid, "signed in on Odoo $series" );
ok( ref $ctx->client->field_policy, 'the context carries the policy' );

my $stamp = $ENV{ODOO_OOM_STAMP} // 'fp47-' . substr( time, -6 );
my @ids = map { $odoo->model('res.partner')->create( { name => "OOM $stamp $_", email => lc("$stamp-$_") . '@oom.example', ref => "$stamp-$_" } ) } qw(a b);
ok( scalar(@ids) == 2 && !grep( { !$_ } @ids ), 'two stamped partners made (through a client with no policy)' );

my $done = eval {
    my $dom = [ [ 'name', 'like', "OOM $stamp" ] ];

    my $r = run_op( 'core.read', model => 'res.partner', domain => JSON::PP::encode_json($dom) );
    my @rows = @{ $r->{rows} // [] };
    is( scalar @rows, 2, 'core.read of the stamped partners returns both' );
    ok( !grep( { exists $_->{email} || exists $_->{ref} } @rows ), 'core.read without fields returns no email or ref key' );

    # core.read names its own default fields, so the substitution is shown on the client: the same read with no
    # field list returns email and ref without a policy and neither under one
    require Odoo::FieldPolicy;
    my $bare  = $odoo->model('res.partner')->call( 'read', [ [ $ids[0] ] ] );
    ok( exists $bare->[0]{email} && exists $bare->[0]{ref}, 'a read with no field list returns email and ref when there is no policy' );
    my %pc = ( %http, db => $base->get('db'), login => $base->get('login'), retries => [0], field_policy => Odoo::FieldPolicy->load("$work/policy.yaml"),
        ( defined $base->get('api_key_file') ? ( api_key_file => $base->get('api_key_file') ) : ( transport => $plain_ctx->guard->{inner} ) ) );
    my $held = Odoo::Client->new(%pc)->execute_kw( 'res.partner', 'read', [ [ $ids[0] ] ], {} );
    ok( !exists $held->[0]{email} && !exists $held->[0]{ref} && exists $held->[0]{name}, 'the same read under the policy returns neither, and still the name' );

    my $e = caught { run_op( q(core.read), model => q(res.partner), domain => JSON::PP::encode_json($dom), fields => q(email) ) };
    ok( ref $e && $e->isa('Odoo::Error') && $e->kind eq 'refused' && ( $e->code // '' ) eq 'field-denied', 'core.read with fields=email is refused field-denied' ) or diag( $e ? msg($e) : 'no error' );
    like( $e ? msg($e) : '', qr/res\.partner.*email.*read|email.*res\.partner/, 'the refusal names the model, the field and the method' );
    unlike( $e ? msg($e) : '', qr/\Q$stamp\E/, 'and no value' );

    $e = caught { run_op( 'core.group', model => 'res.partner', domain => JSON::PP::encode_json($dom), groupby => 'email' ) };
    ok( ref $e && $e->isa('Odoo::Error') && ( $e->code // '' ) eq 'field-denied', 'core.group by email is refused field-denied' ) or diag( $e ? msg($e) : 'no error' );

    $e = caught { run_op( 'core.read', model => 'res.partner', domain => JSON::PP::encode_json( [ [ 'ref', '=', "$stamp-a" ] ] ), fields => 'name' ) };
    ok( ref $e && ( $e->code // '' ) eq 'field-denied', 'a domain on ref is refused' ) or diag( $e ? msg($e) : 'no error' );

    $e = caught { run_op( 'core.set', model => 'res.partner', id => $ids[0], 'set.ref' => "$stamp-changed" ) };
    ok( ref $e && $e->isa('Odoo::Error') && ( $e->code // '' ) eq 'field-denied', 'core.set of ref is refused at plan time' ) or diag( $e ? msg($e) : 'no error' );
    my $now = $odoo->model('res.partner')->read_one( $ids[0], ['ref'] );
    is( $now->{ref}, "$stamp-a", 'and the record is unchanged' );

    $r = run_op( 'core.read', model => 'res.partner', domain => JSON::PP::encode_json($dom), fields => 'name' );
    is( scalar @{ $r->{rows} }, 2, 'core.read of name works' );
    ok( !grep( { !defined $_->{name} || $_->{name} !~ /\AOOM \Q$stamp\E/ } @{ $r->{rows} } ), 'and returns the names' );
    1;
};
my $err = $@;
$odoo->model('res.partner')->call( 'unlink', [ \@ids ] ) if @ids;
ok( $done, 'the run completed' ) or diag( ref $err && $err->can('message') ? $err->message : $err );
done_testing;
