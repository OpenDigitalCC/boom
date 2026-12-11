#!/bin/bash
# Read-only report of what OOM's live tests left on an instance: ir.mail_server rows named oom-test-*, and active
# res.users whose login matches oomu*, oomacc*, p2-* or td*-test, each with its number of groups, and the open website quotations
# (draft or sent) of the shop's test customers (the consumer, business and visitor logins of the config's shop role configs,
# ops-<name>-<role>.conf in $ODOO_OOM_SHOP_DIR, else in <name>-secrets/ beside it, else beside it), with name and create date. Removes nothing.
# Usage: ./scripts/test-leftovers.sh <ops conf>
set -euo pipefail
repo=$(dirname -- "$(readlink -f -- "$0")")/..
cd -- "$repo"
if [[ $# -ne 1 ]]; then
    echo "usage: test-leftovers.sh <ops conf>" >&2
    exit 2
fi
exec perl -Ilib - "$1" <<'PERL'
# Read-only: lists what OOM's live tests may have left on an instance. Removes nothing.
#   perl scripts/test-leftovers.pl <ops conf>        (see scripts/test-leftovers.sh)
# Mail servers whose name starts oom-test-, and active users whose login is one of the stamped test patterns:
# oomu*, oomacc*, p2-*, td*-test. For each user the number of groups it holds is shown, so an over-privileged one stands out.
use strict;
use warnings;
use feature qw(say signatures);
no warnings 'experimental::signatures';
use JSON::PP ();
use Odoo::Ops::Config;
use Odoo::Client;
use Odoo::Ops::Credential;
use File::Basename ();

my $conf = shift @ARGV or die "usage: test-leftovers.sh <ops conf>\n";
my $cfg  = Odoo::Ops::Config->load($conf);
# an unguarded client: this reads models no operation declares, and writes nothing
my %cred = Odoo::Ops::Credential->resolve($cfg);
my $odoo = Odoo::Client->new( url => $cfg->get('url'), db => $cfg->get('db'), ( $cfg->get('ssl_ca_file') ? ( ssl_ca_file => $cfg->get('ssl_ca_file') ) : () ),
    %cred, transport => $cfg->get('transport') // 'jsonrpc', retries => [0] );
my $gf   = $odoo->model('res.users')->fields->{group_ids} ? 'group_ids' : 'groups_id';

my $servers = $odoo->model('ir.mail_server')->search_read( [ [ 'name', '=like', 'oom-test-%' ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ], [ 'name', 'smtp_host', 'smtp_port', 'active' ] );
my $dom = [ [ 'active', '=', JSON::PP::true ], '|', '|', '|', [ 'login', '=like', 'oomu%' ], [ 'login', '=like', 'oomacc%' ], [ 'login', '=like', 'p2-%' ], [ 'login', '=like', 'td%-test' ] ];
my $users = $odoo->model('res.users')->search_read( $dom, [ 'login', 'share', $gf ] );

say 'test-leftovers: series ' . $odoo->server_series . ', read only, nothing removed';
say scalar(@$servers) . ' mail server(s) named oom-test-*';
say sprintf( '  id %d  %s  %s:%s  %s', $_->{id}, $_->{name}, $_->{smtp_host} // '-', $_->{smtp_port} // '-', $_->{active} ? 'active' : 'inactive' ) for @$servers;
say scalar(@$users) . ' active user(s) with a stamped test login';
say sprintf( '  id %d  %s  %s  %d group(s)', $_->{id}, $_->{login}, $_->{share} ? 'portal' : 'internal', scalar @{ $_->{$gf} || [] } ) for sort { $a->{id} <=> $b->{id} } @$users;
# the shop's test customers: a basket a live run cut off mid-way leaves open (draft or sent, of the website). The role configs are the ones the
# shop's live test reads (packs/shop/t/20-shop-live.t): ops-<name>-<role>.conf, the name from this config's (ops-<name>.conf)
my @open;
my ( $base, $dir ) = File::Basename::fileparse($conf);
my ($shop) = $base =~ /\Aops-(.+)\.conf\z/;
my @dirs = grep { length } ( $ENV{ODOO_OOM_SHOP_DIR} // '' ), ( $shop ? ( "$dir/$shop-secrets", $dir ) : () );
my %login;
for my $role (qw(consumer business visitor)) {
    my ($rc) = grep { -r } map { "$_/ops-$shop-$role.conf" } @dirs;
    next if !$shop || !$rc;
    my $c = eval { Odoo::Ops::Config->load($rc) } or next;
    $login{$role} = $c->get('login') if $c->get('login');
}
my %role_of = reverse %login;
my $shop_users = %login ? $odoo->model('res.users')->search_read( [ [ 'login', 'in', [ sort values %login ] ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ], [ 'login', 'partner_id' ] ) : [];
my %who = map { ( ref $_->{partner_id} ? $_->{partner_id}[0] : $_->{partner_id} ) => $_->{login} } @$shop_users;
if (%who) {
    my $web = $odoo->model('sale.order')->fields->{website_id} ? [ [ 'website_id', '!=', JSON::PP::false ] ] : [];
    @open = @{ $odoo->model('sale.order')->search_read( [ [ 'partner_id', 'in', [ sort { $a <=> $b } keys %who ] ], [ 'state', 'in', [ 'draft', 'sent' ] ], @$web ],
        [ 'name', 'state', 'partner_id', 'create_date' ], order => 'create_date, id' ) };
}
say scalar(@open) . ' open website quotation(s) of a test customer' . ( %login ? ' (' . join( ', ', map { "$_ $login{$_}" } sort keys %login ) . ')' : ( $shop ? " (no shop role configs ops-$shop-*.conf found)" : '' ) );
for my $o (@open) {
    my $p = ref $o->{partner_id} ? $o->{partner_id}[0] : $o->{partner_id};
    say sprintf( '  %s  %s  created %s  %s (%s)', $o->{name}, $o->{state}, $o->{create_date} // '-', $who{$p} // '-', $role_of{ $who{$p} // '' } // '-' );
}
say( @$servers || @$users || @open ? 'found leftovers' : 'nothing left behind' );
PERL
