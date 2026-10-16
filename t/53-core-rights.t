use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use lib 't/lib';

use Odoo::Test::FakeOdoo;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;

# core.rights prints the implication chain of a group as group names, root
# first, never a Perl reference.

my $tmp = tempdir( CLEANUP => 1 );
my $c   = sub { { type => 'char', store => 1 } };
my %fields = (
    'res.users'       => { login => $c->(), name => $c->(), share => { type => 'boolean', store => 1 }, groups_id => { type => 'many2many', relation => 'res.groups', store => 1 } },
    'res.groups'      => { full_name => $c->(), implied_ids => { type => 'many2many', relation => 'res.groups', store => 1 } },
    'ir.model.data'   => { module => $c->(), name => $c->(), model => $c->(), res_id => { type => 'integer', store => 1 } },
    'ir.model'        => { model => $c->() },
    'ir.model.access' => { name => $c->(), model_id => { type => 'many2one', relation => 'ir.model', store => 1 }, group_id =>{ type => 'many2one', relation => 'res.groups', store => 1 },
        perm_read => { type => 'boolean', store => 1 }, perm_write => { type => 'boolean', store => 1 },
        perm_create => { type => 'boolean', store => 1 }, perm_unlink => { type => 'boolean', store => 1 } },
);
my $fake = Odoo::Test::FakeOdoo->new( fields => \%fields, records => {
    'res.users'  => [ { id => 2, login => 'tester', name => 'Test User', share => 0, groups_id => [ 1, 2, 3, 4 ] } ],
    # Sales / Administrator implies Settings, which implies Internal User; Access Rights stands alone
    'res.groups' => [
        { id => 1, full_name => 'Sales / Administrator', implied_ids => [ 2 ] },
        { id => 2, full_name => 'Administration / Settings', implied_ids => [ 3 ] },
        { id => 3, full_name => 'User types / Internal User', implied_ids => [] },
        { id => 4, full_name => 'Administration / Access Rights', implied_ids => [] },
    ],
    'ir.model.data' => [
        { id => 1, module => 'sales_team', name => 'group_sale_manager', model => 'res.groups', res_id => 1 },
        { id => 2, module => 'base', name => 'group_system', model => 'res.groups', res_id => 2 },
        { id => 3, module => 'base', name => 'group_user', model => 'res.groups', res_id => 3 },
        { id => 4, module => 'base', name => 'group_erp_manager', model => 'res.groups', res_id => 4 },
    ],
    'ir.model' => [ { id => 1, model => 'x.leave' } ],
    'ir.model.access' => [
        { id => 1, name => 'leave user', model_id => 1, group_id => 3, perm_read => 1, perm_write => 0, perm_create => 0, perm_unlink => 0 },
        { id => 2, name => 'leave admin', model_id => 1, group_id => 2, perm_read => 1, perm_write => 1, perm_create => 1, perm_unlink => 1 },
    ],
} );
my $ctx = Odoo::Ops::Context->new(
    config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs" ),
    credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
my $r = Odoo::Ops::Registry->new->class_for('core.rights')->new( ctx => $ctx, params => { model => 'x.leave', groups => ['base.group_user'] } )->run;

my @all = ( @{ $r->{traced}{'base.group_system'} }, @{ $r->{traced}{'base.group_user'} }, @{ $r->{traced}{'base.group_erp_manager'} },
    map { @{ $_->{via} // [] } } @{ $r->{model_access}{'x.leave'} } );
ok( @all >= 5, 'chains were traced' );
ok( !grep( { /ARRAY\(0x|HASH\(0x/ } @all ), 'no chain prints a Perl reference' ) or diag explain \@all;
is_deeply( $r->{traced}{'base.group_system'},
    ['Sales / Administrator [sales_team.group_sale_manager] -> Administration / Settings [base.group_system]'],
    'a chain runs from the group nobody implies to the group asked about, by name' ) or diag explain $r->{traced};
is_deeply( $r->{traced}{'base.group_erp_manager'}, ['Administration / Access Rights [base.group_erp_manager]'], 'a group no other implies is its own chain' );
is_deeply( $r->{traced}{'base.group_user'},
    ['Sales / Administrator [sales_team.group_sale_manager] -> Administration / Settings [base.group_system] -> User types / Internal User [base.group_user]'],
    'a longer chain lists every step' );
my %via = map { $_->{rule} => $_->{via} } @{ $r->{model_access}{'x.leave'} };
is_deeply( $via{'leave user'}, $r->{traced}{'base.group_user'}, 'the access rows carry the same chain' );

done_testing;
