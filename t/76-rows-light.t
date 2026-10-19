use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use Config;

# lab-36 L-1: the rows rule and the file check load nothing of OOM beyond a few
# plain modules, so a caller can run them without the registry or the operations.

sub loaded ($mod) {
    my $code = "use $mod (); print join(q( ), sort map { s{/}{::}gr =~ s{\\.pm\\z}{}r } grep { m{^Odoo/} } keys %INC), qq(\\n)";
    open my $ph, '-|', $^X, '-Ilib', '-e', $code or die "cannot run perl: $!";
    my $out = do { local $/; <$ph> };
    close $ph;
    return { map { $_ => 1 } split ' ', $out // '' };
}

my @heavy = qw(Odoo::Ops::Registry Odoo::Ops::Operation Odoo::Ops::Client Odoo::Ops::Plan Odoo::Ops::Runner Odoo::Ops::Guard Odoo::Ops::Context);

for my $mod (qw(Odoo::Ops::Rows Odoo::Ops::File Odoo::Ops::Client::Daemon)) {
    my $inc = loaded($mod);
    ok( $inc->{$mod}, "$mod loads" );
    ok( !$inc->{$_}, "$mod does not load $_" ) for @heavy;
    ok( !$inc->{'Odoo::Model'} && !$inc->{'Odoo::Client'}, "$mod loads neither the mapper nor the client" );
}

# the daemon client is the one asked about: name what it does load, so a new
# dependency is a decision
my $d = loaded('Odoo::Ops::Client::Daemon');
is_deeply( [ sort keys %$d ],
    [ sort qw(Odoo::Error Odoo::JSON Odoo::Ops::Calls Odoo::Ops::Client::Daemon Odoo::Ops::Daemon::Path Odoo::Ops::File Odoo::Ops::Wire) ],
    'the daemon client loads the seven light modules and nothing else' );

my $r = loaded('Odoo::Ops::Rows');
is_deeply( [ sort keys %$r ], [ sort qw(Odoo::Error Odoo::JSON Odoo::Ops Odoo::Ops::Rows) ], 'Odoo::Ops::Rows loads Odoo::Error, Odoo::JSON and Odoo::Ops only' );

# the same rule from either place
require Odoo::Ops::Rows;
require Odoo::Ops::Operation;
my $decl = { type => 'rows', max => 2, row => { a => 'int', b => 'str?' } };
is_deeply( Odoo::Ops::Rows->check( $decl, [ { a => '4' } ], 'x' ), [ { a => 4 } ], 'Rows->check types a row' );
is_deeply( Odoo::Ops::Rows->check( $decl, [ { a => 1, b => "l1\nl2\t\r" } ], 'x' ), [ { a => 1, b => "l1\nl2\t\r" } ], 'Rows->check allows lines and tabs' );
my $long = { type => 'rows', max => 1, row => { a => 'int', b => { type => 'str?', max => 9000 } } };
is( length Odoo::Ops::Rows->check( $long, [ { a => 1, b => 'x' x 9000 } ], 'x' )->[0]{b}, 9000, 'Rows->check takes a key\'s own max' );
for my $bad ( [ { a => 'z' } ], [ {}, {}, {} ], [ { a => 1, c => 2 } ], [ { a => 1, b => "a\x01" } ], [ { a => 1, b => 'x' x 4097 } ] ) {
    my $e1 = eval { Odoo::Ops::Rows->check( $decl, $bad, 'x' ); 1 } ? undef : $@;
    my $e2 = eval { Odoo::Ops::Operation->check_rows( $decl, $bad, 'x' ); 1 } ? undef : $@;
    ok( $e1 && $e2, 'both refuse' );
    is( $e1->kind, 'usage', 'usage' );
    is( $e1->message, $e2->message, 'the same words from both' );
}

done_testing;
