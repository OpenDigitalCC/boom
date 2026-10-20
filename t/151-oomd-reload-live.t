use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Path qw(make_path remove_tree);
use POSIX ();
use Time::HiRes ();
use lib 't/lib';

# oomd-39 live (docs/specs/oomd-39.md) on a disposable Odoo: a daemon with one pack (crm_page), a second pack (shop)
# put into the pack directory and taken by `reload` while requests for crm_page.stages are sent without pause. Reads
# only: nothing in Odoo is written. FACT lines are what the run saw.
#
# Gated: ODOO_OOM_OPS_CONF=<ops config of a disposable Odoo> and ODOO_OOM_LIVE_OOMD_RELOAD=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_OOMD_RELOAD=1 to run the live reload test' if ( $ENV{ODOO_OOM_LIVE_OOMD_RELOAD} // '' ) ne '1';

use Odoo::Test::Oomd qw(oomd_live_world oomd_start oomd_stop oomd_ask slurp spew);

sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }

my $w = oomd_live_world($conf_path);
$w->{env}{OOMD_TEST_STAMP_GENERATION} = 1;
my $packs = "$w->{dir}/packs";
make_path($packs);
my $cp = sub ($name) { system( 'cp', '-r', "packs/$name", "$packs/$name" ) == 0 or die "cp $name" };
$cp->('crm_page');
my $conf_extra = "workers = 3\npack_dirs = $packs\n";
my $pid = oomd_start( $w, name => 'rlive', extra => $conf_extra );
like( $w->{ready}{rlive}, qr/\Aoomd rlive ready /, 'the daemon is up with one pack' ) or BAIL_OUT('no daemon');
END { oomd_stop( $w, 'rlive' ) if $w && $w->{pids} && $w->{pids}{rlive} }

my $h = oomd_ask( $w, 'rlive', { verb => 'health' } )->{result};
is_deeply( [ sort keys %{ $h->{packs} } ], ['crm_page'], 'health: the one pack' );
is( $h->{generation}, 1, '... generation 1' );
my $r = oomd_ask( $w, 'rlive', { op => 'crm_page.stages' } );
ok( $r->{ok}, 'crm_page.stages is served' ) or diag( $r->{error}{message} // '' );
my $none = oomd_ask( $w, 'rlive', { op => 'shop.catalogue' } );
like( $none->{error}{message} // '', qr/no operation 'shop\.catalogue'/, 'shop.catalogue is not (the second pack is not there yet)' );

my $CLIENTS = 3;
my @kids;
for my $k ( 1 .. $CLIENTS ) {
    my $kid = fork // die;
    if ( !$kid ) {
        open my $out, '>', "$w->{dir}/live.$k.out" or POSIX::_exit(1);
        $out->autoflush(1);
        while ( !-e "$w->{dir}/live.stop" ) {
            my $t0 = Time::HiRes::time();
            my $a = eval { oomd_ask( $w, 'rlive', { op => 'crm_page.stages' }, timeout => 60 ) };
            my $t1 = Time::HiRes::time();
            my $msg = $a ? ( $a->{ok} ? 'ok' : ( $a->{error}{message} // 'error' ) ) : "died: $@";
            $msg =~ s/\s+/ /g;
            print {$out} join( "\t", $t0, $t1, $msg, $a ? ( $a->{oomd_generation} // '-' ) : '-' ), "\n";
        }
        POSIX::_exit(0);
    }
    push @kids, $kid;
}
Time::HiRes::sleep(1);

# the second pack arrives: the files are put there, the verb is called, the answer means it is served
$cp->('shop');
my $t0  = Time::HiRes::time();
my $ans = oomd_ask( $w, 'rlive', { verb => 'reload' }, timeout => 120 );
my $t1  = Time::HiRes::time();
ok( $ans->{ok}, 'reload: answered' ) or diag( $ans->{error}{message} // '' );
is( $ans->{result}{generation}, 2, '... generation 2' );
is_deeply( [ sort keys %{ $ans->{result}{packs} } ], [ 'crm_page', 'shop' ], '... both packs' );
my $shop = oomd_ask( $w, 'rlive', { op => 'shop.catalogue' } );
unlike( $shop->{error}{message} // '', qr/no operation/, 'shop.catalogue is served the moment the verb answered' );
fact( 'shop.catalogue', $shop->{ok} ? 'answered ok' : ( $shop->{error}{kind} . ': ' . ( $shop->{error}{message} // '' ) ) );
fact( 'the reload', sprintf( '%.2f s from the verb to its answer', $t1 - $t0 ) );

# and a second change: the pack taken away again
remove_tree("$packs/shop");
my $ans2 = oomd_ask( $w, 'rlive', { verb => 'reload' }, timeout => 120 );
is( $ans2->{result}{generation}, 3, 'a second reload (the pack removed): generation 3' );
like( oomd_ask( $w, 'rlive', { op => 'shop.catalogue' } )->{error}{message} // '', qr/no operation 'shop\.catalogue'/, '... and its operations are gone' );
Time::HiRes::sleep(1);
spew( "$w->{dir}/live.stop", "1\n" );
waitpid $_, 0 for @kids;

my @req;
for my $k ( 1 .. $CLIENTS ) {
    open my $in, '<', "$w->{dir}/live.$k.out" or die;
    while (<$in>) { chomp; my ( $a, $b, $msg, $g ) = split /\t/; push @req, { t0 => $a, t1 => $b, msg => $msg, gen => $g } }
}
my @failed = grep { $_->{msg} ne 'ok' } @req;
my @stale  = grep { $_->{t0} > $t1 && $_->{msg} eq 'ok' && $_->{gen} < 2 } @req;
my %by;
$by{ $_->{gen} }++ for @req;
my $slowest = ( sort { $b <=> $a } map { $_->{t1} - $_->{t0} } @req )[0];
fact( 'requests across the reloads', sprintf '%d requests from %d clients; %d failed; %d sent after the first reload answered reached generation 1; slowest %.2f s; per generation %s',
    scalar @req, $CLIENTS, scalar @failed, scalar @stale, $slowest, join( ' ', map { "$_:$by{$_}" } sort keys %by ) );
cmp_ok( scalar @req, '>', 20, 'requests were sent without pause (' . scalar(@req) . ')' );
is( scalar @failed, 0, 'none failed' ) or diag( join ' | ', map { $_->{msg} } @failed[ 0 .. ( $#failed < 3 ? $#failed : 3 ) ] );
is( scalar @stale, 0, 'none sent after the reload answered reached the old generation' );
is( oomd_stop( $w, 'rlive' ), 0, 'the daemon stops cleanly' );
done_testing;
