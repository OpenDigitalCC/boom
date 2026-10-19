# shared helpers for the shop16 survey scripts (not shipped)
use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use lib '/srv/projects/odoo/oom/.claude/worktrees/sh1/lib';
use File::Temp qw(tempdir);
use JSON::PP ();
use Time::HiRes qw(time);
use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Journal;

our $CONF = $ENV{SHOP_CONF} // '/srv/projects/odoo/oom/tmp/ops-shop16.conf';
our $cfg = Odoo::Ops::Config->load($CONF);
our $reg = Odoo::Ops::Registry->new;
our $runs = $cfg->get('runs_dir');
mkdir $runs if !-d $runs;
our $T = JSON::PP::true;
our $F = JSON::PP::false;
our $SHARE = 0; our $_ctx;
sub ctx () { return $_ctx //= Odoo::Ops::Context->new( config => $cfg ) if $SHARE; Odoo::Ops::Context->new( config => $cfg ) }
sub run_op ( $op, %params ) { $reg->class_for($op)->new( ctx => ctx(), params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'shop-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'survey' );
    $plan->save("$dir/plan.json");
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub go ( $op, %params ) { my $plan = run_op( $op, %params ); return ( $plan, apply($plan) ) }
sub trap :prototype(&) ($c) { local $@; return eval { $c->(); 1 } ? undef : $@ }
sub journal ($res) { my ( undef, $ch ) = Odoo::Ops::Journal->read( $res->to_hash->{journal} ); return @$ch }
sub admin () {
    our $_a;
    return $_a if $_a;
    my $pf = $cfg->get("password_file");
    open my $fh, "<", $pf or die "pw: $!";
    chomp( my $pw = <$fh> );
    close $fh;
    return $_a = Odoo::Client->new( ( map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login ssl_ca_file) ), password => $pw, transport => "jsonrpc" );
}
sub say_json ($x) { say JSON::PP->new->canonical->allow_nonref->allow_blessed->convert_blessed->encode($x) }
1;

# run an operation as whoever the config is: a read gives its report, a write is planned, approved and applied.
# returns { ok, took, report | result, error }. Never dies.
our $QUIET = 0;
sub attempt ( $op, %p ) {
    my $t0 = time;
    my $out = { op => $op };
    my $x = eval { $reg->class_for($op)->new( ctx => ctx(), params => \%p )->run };
    if ( my $e = $@ ) { $out->{ok} = 0; $out->{stage} = 'plan'; $out->{error} = _errtext($e); $out->{took} = time - $t0; return $out }
    if ( ref $x && eval { $x->isa('Odoo::Ops::Plan') } ) {
        $out->{plan_buckets} = $x->buckets;
        my @holds = grep { ( $_->{action} // '' ) eq 'hold' } @{ $x->changes };
        if (@holds) { $out->{ok} = 0; $out->{stage} = 'held'; $out->{error} = join '; ', map { ( $_->{bucket} // '' ) . ': ' . ( $_->{reason} // '' ) } @holds; $out->{took} = time - $t0; return $out }
        my $res = eval { apply($x) };
        if ( my $e = $@ ) { $out->{ok} = 0; $out->{stage} = 'apply'; $out->{error} = _errtext($e); $out->{took} = time - $t0; return $out }
        $out->{took}   = time - $t0;
        $out->{ok}     = $res->counts->{failed} ? 0 : 1;
        $out->{counts} = $res->counts;
        $out->{created} = $res->created;
        $out->{custom} = $res->custom;
        if ( !$out->{ok} ) { my ($f) = grep { ( $_->{outcome} // '' ) eq 'failed' } journal($res); $out->{error} = $f ? ( $f->{error} // $f->{message} // JSON::PP->new->canonical->encode($f) ) : 'failed'; $out->{stage} = 'apply' }
        return $out;
    }
    $out->{ok} = 1;
    $out->{report} = $x;
    $out->{took} = time - $t0;
    return $out;
}
sub _errtext ($e) { return ref $e && $e->can('message') ? join( ' | ', grep { defined && length } ( ( $e->kind // '' ), $e->message ) ) : "$e" }
sub show ( $label, $r, $keep = undef ) {
    my %c = %$r;
    delete $c{plan_buckets} if !$c{plan_buckets} || !%{ $c{plan_buckets} };
    if ( $c{report} ) { my $rep = $c{report}; $c{report} = $keep ? $keep->($rep) : { count => $rep->{count}, rows => $rep->{rows}, cached => $rep->{cached} } }
    $c{took} = sprintf '%.2fs', $c{took} if defined $c{took};
    my $json = JSON::PP->new->canonical->allow_nonref->allow_blessed->convert_blessed->encode( \%c );
    $json = substr( $json, 0, 1600 ) . ' ...' if length $json > 1700;
    say "## $label\n$json\n";
}
1;
