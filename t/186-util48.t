use strict;
use warnings;
use Test::More;
use lib 'lib';
use Odoo::Util;

# Odoo::Util::const_eq (docs/specs/pay-48.md S-1): equal texts are equal, any difference is not, and an absent or empty
# side never matches (an order with no token matches no token).

ok( Odoo::Util::const_eq( 'abc123', 'abc123' ), 'the same text is equal' );
ok( !Odoo::Util::const_eq( 'abc123', 'abc124' ), 'a last byte that differs is not equal' );
ok( !Odoo::Util::const_eq( 'xbc123', 'abc123' ), 'a first byte that differs is not equal' );
ok( !Odoo::Util::const_eq( 'abc', 'abc123' ), 'a prefix is not equal' );
ok( !Odoo::Util::const_eq( 'abc123', 'abc' ), 'a longer guess is not equal' );
ok( !Odoo::Util::const_eq( '', '' ), 'two empty texts are not equal: no token is no match' );
ok( !Odoo::Util::const_eq( undef, undef ), 'two absent texts are not equal' );
ok( !Odoo::Util::const_eq( undef, 'a' ), 'an absent side matches nothing' );
ok( !Odoo::Util::const_eq( 'a', undef ), 'an absent guess matches nothing' );
ok( Odoo::Util::const_eq( "t\x{f6}ken", "t\x{f6}ken" ), 'a text beyond ASCII compares as its bytes' );
ok( !Odoo::Util::const_eq( "t\x{f6}ken", "token" ), 'and differs from its ASCII look-alike' );
ok( Odoo::Util::const_eq( 1234, '1234' ), 'a number compares as its text' );

done_testing;
