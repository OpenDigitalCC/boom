use strict;
use warnings;
use Test::More;

use_ok($_) for qw(
    Odoo::Error
    Odoo::Transport
    Odoo::Transport::XMLRPC
    Odoo::Transport::JSONRPC
    Odoo::Client
    Odoo::Model
    Odoo::Commands
    Odoo::Record
    Odoo::RecordSet
);

done_testing;
