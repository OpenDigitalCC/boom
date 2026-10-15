package Odoo::Test::Ops::Echo;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';

# A read that touches no server and returns rows with a fields block, for the
# tests of what the command line prints (ODOO_OPS_NAMESPACES=Odoo::Test::Ops).

sub op_name ($class) { 'test.echo' }
sub summary ($class) { 'Rows and a descriptor block, for tests' }
sub fields  ($class) { [ { name => 'n', meaning => 'the row number' } ] }
sub report ($self) {
    return {
        count  => 2,
        fields => { n => { portable_type => 'integer', string => 'Row number' } },
        rows   => [ { n => 1 }, { n => 2 } ],
    };
}

1;
