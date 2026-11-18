use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Path qw(make_path);
use JSON::PP ();
use lib 't/lib';

# Live, on a disposable Odoo 16, 18 or 19 (docs/specs/quality-47.md): core.quality on stamped partners: two emails that
# differ only in case and spacing, an email with no @, and a ref with a trailing space. The domain is the stamp, the
# findings and their counts are asserted exactly, and no seeded value appears in the answer or in what oom-ops prints.
# Odoo's foreign keys keep a dangling many2one from being made, so dangling is run against the whole of res.partner and
# is asserted to find nothing; the offline test t/180 holds the positive case.
# Gated twice: an ops config with allow_writes = 1 (ODOO_OOM_OPS_CONF), and ODOO_OOM_LIVE_QUALITY=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_QUALITY=1 to run the live quality-47 test' if ( $ENV{ODOO_OOM_LIVE_QUALITY} // '' ) ne '1';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
make_path($runs);

my $reg = Odoo::Ops::Registry->new;
my $ctx = Odoo::Ops::Context->new( config => $cfg );
my $F   = JSON::PP::false;

sub rpc ( $model, $method, $args = [], $kw = {} ) {
    return $ctx->guard->with_scope( { $model => [$method] }, 'live-test', sub { $ctx->client->execute_kw( $model, $method, $args, $kw ) } );
}
sub run_op ( $op, %params ) { $reg->class_for($op)->new( ctx => $ctx, params => \%params )->run }
sub fact ( $what, $value ) { ( my $v = $value // '' ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }

my $series = $ctx->client->server_series;
ok( $ctx->client->uid, "signed in on Odoo $series" );
plan skip_all => "quality-47 is proved on 16, 18 and 19; this server is $series" if $series !~ /\A(?:16|18|19)/;

my $stamp = 'OOMQ47 ' . substr( time, -6 );
my $mark  = 'zqv' . substr( time, -6 ) . 'x';    # in every seeded value, and not in the stamp the domain names
my @made;
sub mk ( $vals ) { my $id = rpc( 'res.partner', 'create', [$vals] ); $id = $id->[0] if ref $id; push @made, $id; return $id }

my $a = mk( { name => "$stamp a", email => "$mark-dup\@example.test" } );
my $b = mk( { name => "$stamp b", email => " " . uc("$mark-dup") . '@Example.Test' } );
my $n = mk( { name => "$stamp c", email => "$mark-noat" } );
my $r = mk( { name => "$stamp d", ref => "$mark-ref " } );
my $dom = JSON::PP->new->encode( [ [ 'name', '=like', "$stamp %" ] ] );

# what Odoo kept of the values (it may normalise on write): the test asserts on what is there
my $kept = rpc( 'res.partner', 'read', [ [ $a, $b, $n, $r ], [ 'email', 'ref' ] ] );
my %kept = map { $_->{id} => $_ } @$kept;
is( $kept{$b}{email}, " " . uc("$mark-dup") . '@Example.Test', 'Odoo kept the spaced, upper-cased email as written' ) or fact( 'email on write', 'normalised' );
is( $kept{$r}{ref}, "$mark-ref ", 'Odoo kept the trailing space of the ref' ) or fact( 'ref on write', 'trimmed' );

my $res = run_op( 'core.quality', model => 'res.partner', domain => $dom );
is( $res->{series}, 0 + ( $series =~ /\A(\d+)/ )[0], 'the answer names the series' );
is( $res->{checked}, 4, 'four partners are in the stamped domain' );
my %f = map { join( ':', $_->{check}, $_->{field}, $_->{kind} // '' ) => $_ } @{ $res->{findings} };
is_deeply( [ sort keys %f ], [ 'duplicates:email:', 'duplicates:email_normalized:', 'format:email:email', 'format:email:whitespace', 'format:ref:whitespace' ],
    'exactly the findings of the seeded values (Odoo stores email_normalized, which the two emails share)' ) or diag explain $res->{findings};
is_deeply( $f{'duplicates:email:'}, { check => 'duplicates', field => 'email', groups => 1, records => 2, sample => [ [ $a, $b ] ] }, 'the two emails that differ in case and spacing are one duplicate group' );
is_deeply( $f{'format:email:email'}, { check => 'format', field => 'email', kind => 'email', records => 1, sample => [$n] }, 'the email with no @ is one malformed email' );
is_deeply( $f{'format:email:whitespace'}{sample}, [$b], 'the spaced email has whitespace around it' );
is_deeply( $f{'format:ref:whitespace'}{sample}, [$r], 'the ref with a trailing space has whitespace around it' );
ok( !$res->{clean}, 'the answer is not clean' );
is_deeply( $f{'duplicates:email_normalized:'}, { check => 'duplicates', field => 'email_normalized', groups => 1, records => 2, sample => [ [ $a, $b ] ] }, '... the same group under email_normalized' );
is_deeply( [ map { $_->{check} } @{ $res->{skipped} } ], [ 'required' ], 'one check was skipped: res.partner has no required stored field without a default' );
ok( index( JSON::PP->new->canonical->encode($res), $mark ) < 0, 'no seeded value is in the answer' );

# the printed form
my @cmd = ( $^X, '-Ilib', 'bin/oom-ops', 'run', 'core.quality', '--conf', $conf_path, '--set', 'model=res.partner', '--set', "domain=$dom" );
open my $ph, '-|', @cmd or die "cannot run oom-ops: $!";
my $text = do { local $/; <$ph> } // '';
close $ph;
my @lines = split /\n/, $text;
is( $lines[-1], '5 findings', 'oom-ops run prints the findings and a count' ) or diag $text =~ s/\Q$mark\E/<m>/gr;
is( scalar( grep { /\A\{.*"check":"/ } @lines ), 5, '... one JSON line per finding' );
ok( index( $text, $mark ) < 0, '... and no seeded value' );

# the checks on all of res.partner: counts only, to say what the series does with read_group by a many2one and default_get
my $all = run_op( 'core.quality', model => 'res.partner', archived => 1 );
my %by;
$by{ $_->{check} }++ for @{ $all->{findings} };
fact( "res.partner whole, series $series", join( ', ', "checked $all->{checked}", map { "$_ $by{$_}" } sort keys %by ) . '; skipped ' . scalar @{ $all->{skipped} } );
ok( !( grep { $_->{check} eq 'dangling' } @{ $all->{findings} } ), 'no many2one of res.partner dangles (Odoo\'s foreign keys)' );
ok( !( grep { $_->{check} eq 'required' } @{ $all->{findings} } ), 'no stamped-or-demo partner lacks a required field' );
ok( index( JSON::PP->new->canonical->encode($all), $mark ) < 0, 'no value is in the answer of the whole-model run' );

# the clean-up: the stamped partners are archived
for my $id ( reverse @made ) {
    my $ok = eval { rpc( 'res.partner', 'write', [ [$id], { active => $F } ] ); 1 };
    ok( $ok, "clean-up: partner $id archived" ) or diag "$@";
}
is( scalar @{ rpc( 'res.partner', 'search_read', [ [ [ 'name', '=like', "$stamp %" ] ] ], { fields => ['id'] } ) }, 0, 'clean-up: no stamped partner is left active' );

done_testing;
