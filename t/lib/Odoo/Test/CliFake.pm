package Odoo::Test::CliFake;

use strict;
use warnings;

use Odoo::Test::FakeOdoo;

# A small res.partner world for driving bin/oom-ops without a server
# (OOM_OPS_TEST_TRANSPORT=Odoo::Test::CliFake). Every process builds the same
# seed, so a plan made in one command applies in the next.

sub context_args {
    my $c = sub { { type => 'char', store => 1 } };
    my $fake = Odoo::Test::FakeOdoo->new(
        fields => {
            'res.partner' => {
                ref => $c->(), name => $c->(), email => $c->(),
                category_id => { type => 'many2many', relation => 'res.partner.category', store => 1 },
                active      => { type => 'boolean', store => 1 },
            },
            'res.partner.category' => { name => $c->() },
        },
        records => {
            'res.partner' => [
                { id => 1, ref => 'C001', name => 'ACME Ltd', email => '', category_id => [], active => 1 },
                { id => 2, ref => 'C002', name => 'Same', email => 'same@acme.example', category_id => [], active => 1 },
            ],
            'res.partner.category' => [],
        },
    );
    return ( credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}

1;
