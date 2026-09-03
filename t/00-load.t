use strict;
use warnings;
use Test::More;

use_ok($_) for qw(
    Odoo::Error
    Odoo::Transport::XMLRPC
    Odoo::Transport::JSONRPC
    Odoo::Client
    Odoo::Model
    Odoo::Commands
);

done_testing;
