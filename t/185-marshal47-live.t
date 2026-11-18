use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

# marshal-47 live (docs/specs/marshal-47.md), Odoo 16 and 18: a method that answers None, over XML-RPC.
# Under a fresh stamp two draft customer invoices are made (over the config's own transport, JSON-RPC). The first is sent
# The first is cancelled with account.cancel (button_cancel answers None on 16 and 18; account.move action_post answers False on 16
# and button_draft answers True on 18, so neither meets the fault) over XML-RPC: Odoo cancels it, commits, and then cannot marshal
# the answer. The run must end applied, the journal must say "answered: none", and the read-back must show state = cancel. The
# second is cancelled the same way over JSON-RPC and behaves as before (no answered line). Everything the stamp made is removed.
#
# Gated: ODOO_OOM_OPS_CONF is an ops config with allow_writes = 1 for a disposable Odoo; ODOO_OOM_LIVE_MARSHAL47=1. The XML-RPC
# variant is a copy of that config with `transport = xmlrpc`, written by this test to a 0600 file in a temporary directory:
# the shared config is never edited.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_MARSHAL47=1 to run the live marshal-47 test' if ( $ENV{ODOO_OOM_LIVE_MARSHAL47} // '' ) ne '1';

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Journal;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';

# the XML-RPC variant: every line of the config but its transport, then the transport
my $tmp = tempdir( 'marshal47-XXXX', TMPDIR => 1, CLEANUP => 1 );
chmod 0700, $tmp;
my $x_path = "$tmp/ops-xmlrpc.conf";
{
    open my $in, '<', $conf_path or die "cannot read the config: $!";
    my @lines = grep { !/^\s*transport\s*=/ } <$in>;
    close $in;
    push @lines, "\n" if @lines && $lines[-1] !~ /\n\z/;
    umask 0077;
    open my $out, '>', $x_path or die "$x_path: $!";
    print {$out} @lines, "transport = xmlrpc\n";
    close $out;
    chmod 0600, $x_path;
}
my $cfg_x = Odoo::Ops::Config->load($x_path);
is( $cfg_x->get('transport'), 'xmlrpc', 'the variant speaks XML-RPC' );
isnt( ( $cfg->get('transport') // 'jsonrpc' ), 'xmlrpc', 'the shared config is not XML-RPC: it is the JSON-RPC side of the comparison' );

my $reg = Odoo::Ops::Registry->new;
sub ctx_of ($c) { Odoo::Ops::Context->new( config => $c ) }
sub apply_with ( $c, $plan ) {
    my $dir = tempdir( 'marshal47-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    $plan->save("$dir/plan.json");
    return Odoo::Ops::Runner->apply( ctx_of($c), $plan, dir => $dir );
}
sub cancel_by ( $c, $id ) {
    my $plan = $reg->class_for('account.cancel')->new( ctx => ctx_of($c), params => { move => $id } )->run;
    return ( $plan, apply_with( $c, $plan ) );
}
sub journal ($res) { my ( undef, $ch ) = Odoo::Ops::Journal->read( $res->to_hash->{journal} ); return @$ch }
sub fact ( $what, $value ) { ( my $v = $value // '' ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }

my %conn = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file);
$conn{api_key_file} //= $cfg->get('password_file');
my $odoo   = Odoo::Client->new(%conn);
my $series = $odoo->server_series;
plan skip_all => "marshal-47 is met on Odoo 16 and 18, this is $series" if $series != 16 && $series != 18;
my $installed = scalar @{ $odoo->model('ir.module.module')->search_read( [ [ 'name', '=', 'account' ], [ 'state', '=', 'installed' ] ], ['name'] ) };
plan skip_all => 'account is needed' if !$installed;

my $stamp = 'M47L' . substr( time, -6 );
my ( $partner, @invoices, @left );
sub gone ( $model, $id ) { return !@{ $odoo->model($model)->search( [ [ 'id', '=', $id ] ], context => { active_test => JSON::PP::false } ) } }

my $cleanup = sub {
    local $@;
    for my $mv ( reverse @invoices ) {
        next if gone( 'account.move', $mv );
        eval { $odoo->execute_kw( 'account.move', 'button_draft', [ [$mv] ] ) };
        eval { $odoo->execute_kw( 'account.move', 'button_cancel', [ [$mv] ] ) };
        eval { $odoo->model('account.move')->unlink( [$mv] ) };
        push @left, "account.move $mv" if !gone( 'account.move', $mv );
    }
    if ($partner) {
        eval { $odoo->model('res.partner')->unlink( [$partner] ) };
        if ( !gone( 'res.partner', $partner ) ) {
            eval { $odoo->model('res.partner')->write( [$partner], { active => JSON::PP::false } ) };
            push @left, "res.partner $partner (archived)";
        }
    }
    undef $partner;
};
END { $cleanup->() if $cleanup && $partner }

$partner = $odoo->model('res.partner')->create( { name => "OOM marshal47 $stamp", email => "$stamp\@example.invalid" } );
my $journal = $odoo->model('account.journal')->search( [ [ 'type', '=', 'sale' ] ], limit => 1 )->[0];
sub draft_invoice ($amount) {
    my $id = $odoo->model('account.move')->create( { move_type => 'out_invoice', partner_id => $partner, journal_id => $journal,
        invoice_line_ids => [ [ 0, 0, { name => "$stamp line", quantity => 1, price_unit => $amount } ] ] } );
    push @invoices, $id;
    return $id;
}
sub state_of ($id) { return $odoo->model('account.move')->read_one( $id, ['state'] )->{state} }

my ( $inv_x, $inv_j ) = ( draft_invoice(100), draft_invoice(200) );
is( state_of($inv_x), 'draft', 'the first invoice is a draft' );
is( state_of($inv_j), 'draft', 'the second invoice is a draft' );

# ---- XML-RPC ---------------------------------------------------------------------------------------------------
{
    my ( $plan, $res ) = cancel_by( $cfg_x, $inv_x );
    my $h = $res->to_hash;
    ok( $res->ok, 'over XML-RPC, account.cancel (button_cancel) ends applied' ) or diag explain $h->{failed_changes};
    my ($c) = grep { ( $_->{action} // '' ) eq 'custom' } journal($res);
    is( $c->{outcome}, 'done', 'the change is done' );
    like( $c->{answered} // '', qr/\Anone \(over XML-RPC Odoo cannot marshal an empty answer; the call ran\)\z/, 'the journal says answered: none' );
    is( $c->{returned}{state}, 'cancel', 'the read-back in the journal shows state = cancel' );
    is( state_of($inv_x), 'cancel', 'and Odoo holds the invoice cancelled' );
    fact( "series $series XML-RPC button_cancel answered", $c->{answered} );
}

# ---- JSON-RPC, as before ---------------------------------------------------------------------------------------
{
    my ( $plan, $res ) = cancel_by( $cfg, $inv_j );
    ok( $res->ok, 'over JSON-RPC, the same cancel ends applied' ) or diag explain $res->to_hash->{failed_changes};
    my ($c) = grep { ( $_->{action} // '' ) eq 'custom' } journal($res);
    is( $c->{outcome}, 'done', 'the change is done' );
    ok( !exists $c->{answered}, 'no answered line: JSON-RPC answers null and says nothing of it' );
    is( $c->{returned}{state}, 'cancel', 'the read-back shows state = cancel' );
    is( state_of($inv_j), 'cancel', 'and Odoo holds the invoice cancelled' );
}

$cleanup->();
is_deeply( \@left, [], 'everything the stamp made is removed' );

done_testing;
