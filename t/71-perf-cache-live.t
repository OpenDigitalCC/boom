use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

# docs/specs/perf-1.md live: on a disposable Odoo, a new client uses the uid the cache remembers and calls
# no authenticate; a wrong remembered uid costs one authenticate and the call is made again; a wrong key is
# still refused; a model's fields are read from the cache and read again when ir.model.fields changes (a
# field made, then removed: the state moves both ways). The cache holds no key. Cleans up after itself.
#
# Gated twice: an ops config with an api_key_file and allow_writes = 1, and ODOO_OOM_LIVE_PERF=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_PERF=1 to run the live cache test' if ( $ENV{ODOO_OOM_LIVE_PERF} // '' ) ne '1';

use Odoo::Cache;
use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;

my $config = Odoo::Ops::Config->load($conf_path);
# every process reads the state of ir.model.fields itself here: the test makes a field and expects the next process to see it
$config->{cache_ttl_fields_stamp} = 0;
plan skip_all => 'this config has no api_key_file (the remembered uid is for an API key)'
    if !defined $config->get('api_key_file') || ( $config->get('credential') // 'file' ) ne 'file';
plan skip_all => 'allow_writes = 1 is needed (the test makes and removes one field)' if !$config->allow_writes;

sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

package Counter { sub new ($c, $t) { bless { t => $t, n => {} }, $c } sub name { 'counter' }
    sub call ($s, $svc, $m, @a) { $s->{n}{"$svc.$m"}++; $s->{n}{"$a[3].$a[4]"}++ if $svc eq 'object' && @a > 4; $s->{t}->call( $svc, $m, @a ) }
    sub n ($s, $k) { $s->{n}{$k} // 0 } }

my $dir = tempdir( CLEANUP => 1 );
my $key = slurp( $config->get('api_key_file') );
$key =~ s/\s+//g;
sub context (%o) {
    my $ctx = Odoo::Ops::Context->new( config => $config, cache_dir => $dir, %o );
    my $count = Counter->new( $ctx->guard->inner );
    $ctx->guard->{inner} = $count;
    return ( $ctx, $count );
}
# one read of a partner, inside a scope as an operation's would be
sub read_partner ($ctx) {
    return $ctx->guard->with_scope( { 'res.partner' => ['search_read'] }, 'perf-live', sub { $ctx->client->model('res.partner')->search_read( [], ['id'], limit => 1 ) } );
}
sub field_files { my @f = glob "$dir/fields-res.partner-*.json"; @f }

# ---- the first client signs in and remembers --------------------------------------------------------------
my ( $c1, $n1 ) = context();
my $uid = $c1->client->uid;
ok( $uid > 0, "signed in (uid $uid)" );
is( $n1->n('common.authenticate'), 1, 'the first client authenticates' );
my $series = $c1->client->server_series;
ok( -f "$dir/uid.json" && -f "$dir/version.json", 'the uid and the version are kept' );
is( sprintf( '%04o', ( stat "$dir/uid.json" )[2] & 0777 ), '0600', 'uid.json is mode 0600' );
$c1->client->model('res.partner')->fields;
my ($ff) = field_files();
ok( $ff, 'the fields of res.partner are kept' );
for my $f ( glob "$dir/*.json" ) {
    unlike( slurp($f), qr/\Q$key\E/, "the key is not in " . ( $f =~ s{.*/}{}r ) ) if length $key;
}

# ---- a new client uses them ---------------------------------------------------------------------------------
my ( $c2, $n2 ) = context();
my $rows = read_partner($c2);
is( $c2->client->uid, $uid, 'a new client has the same uid' );
is( $n2->n('common.authenticate'), 0, '... with no authenticate' );
is( $n2->n('common.version') + 0, 0, '... and no version probe' ) if 0;
is( $n2->n('res.partner.fields_get'), 0, '... and no fields_get for res.partner' );
ok( ref $rows eq 'ARRAY', '... and the read answers' );

# ---- a wrong remembered uid: one authenticate, the call made again ---------------------------------------------
{
    my $kept = JSON::PP->new->utf8->decode( slurp("$dir/uid.json") );
    $_->{uid} = 987654 for values %$kept;
    open my $w, '>', "$dir/uid.json" or die;
    print {$w} JSON::PP->new->utf8->encode($kept);
    close $w;
    chmod 0600, "$dir/uid.json";
    my ( $c3, $n3 ) = context();
    my $r = caught { read_partner($c3) };
    ok( !$r, 'a call carrying a wrong remembered uid is answered' ) or diag $r;
    is( $n3->n('common.authenticate'), 1, '... after exactly one authenticate' );
    is( $c3->client->uid, $uid, '... the uid is the real one' );
    like( slurp("$dir/uid.json"), qr/"uid":$uid\b/, '... and the file holds it again' );
}

# ---- a wrong key is refused, in Odoo's words -----------------------------------------------------------------------
{
    my ( $bad ) = context( credential => { login => $config->get('login'), api_key => 'not-the-key-' . $$ } );
    my $e = caught { $bad->client->uid };
    ok( ref $e && $e->is_invalid_credential, 'a wrong key is refused though a uid is remembered for the right one' ) or diag $e;
    unlike( ( $e->message // '' ) . ( $e->fix // '' ), qr/not-the-key/, '... with the key in no word of it' ) if ref $e;
}

# ---- fields are read again when ir.model.fields changes -------------------------------------------------------------
my ( $admin, $na ) = context();
my $stamp = 'pf1' . time . $$;
my $fname = "x_$stamp";
my $made;
END {
    if ($made) {
        my $ctx = Odoo::Ops::Context->new( config => $config, cache => 0 );
        eval { $ctx->guard->with_scope( { 'ir.model.fields' => [ 'unlink', 'search' ] }, 'perf-cleanup', sub {
            my $c = $ctx->client;
            my $ids = $c->execute_kw( 'ir.model.fields', 'search', [ [ [ 'name', '=', $fname ] ] ] );
            $c->execute_kw( 'ir.model.fields', 'unlink', [$ids] ) if @$ids;
        } ) };
    }
}
$admin->guard->with_scope( { 'ir.model' => ['search'], 'ir.model.fields' => [ 'create', 'unlink', 'search' ] }, 'perf-live', sub {
    my $c = $admin->client;
    my ($mid) = @{ $c->execute_kw( 'ir.model', 'search', [ [ [ 'model', '=', 'res.partner' ] ] ] ) };
    $made = $c->execute_kw( 'ir.model.fields', 'create', [ { name => $fname, model_id => $mid, field_description => "perf $stamp", ttype => 'char', state => 'manual' } ] );
    ok( $made, "a field $fname made on res.partner" );
    my ( $c4, $n4 ) = context();
    my $f = $c4->client->model('res.partner')->fields;
    is( $n4->n('res.partner.fields_get'), 1, 'the fields of res.partner are read again' );
    ok( $f->{$fname}, '... and hold the new field' );
    my ( $c5, $n5 ) = context();
    ok( $c5->client->model('res.partner')->fields->{$fname}, 'the next process reads them from the cache' );
    is( $n5->n('res.partner.fields_get'), 0, '... with no fields_get' );

    $c->execute_kw( 'ir.model.fields', 'unlink', [ [$made] ] );
    $made = undef;
    my ( $c6, $n6 ) = context();
    my $g = $c6->client->model('res.partner')->fields;
    is( $n6->n('res.partner.fields_get'), 1, 'when the field is removed they are read again (the number of rows moved)' );
    ok( !$g->{$fname}, '... and no longer hold it' );
} );
done_testing;
