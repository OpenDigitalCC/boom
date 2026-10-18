use strict;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures experimental::builtin);
use Test::More;
use File::Temp qw(tempdir);
use File::Find ();

use lib 't/lib';
use Odoo::JSON ();
use Odoo::Ops ();

# Odoo::JSON picks the encoder (Cpanel::JSON::XS, else JSON::XS, else JSON::PP). OOM works with JSON::PP alone, and
# a plan sealed under one encoder verifies under another. Each encoder is exercised in its own process
# (ODOO_OOM_JSON names it) so the choice is the one OOM makes at start.

my %module = ( pp => 'JSON::PP', cpanel => 'Cpanel::JSON::XS' );
my @have   = grep { eval "require $module{$_}; 1" } qw(pp cpanel);    ## no critic (ProhibitStringyEval)
ok( ( grep { $_ eq 'pp' } @have ), 'JSON::PP is there' );
diag 'encoders installed: ' . join( ', ', map { $module{$_} } @have );

sub perl_out (%o) {
    my $env = $o{env} // {};
    local %ENV = ( %ENV, %$env );
    delete $ENV{ODOO_OOM_JSON} if !exists $env->{ODOO_OOM_JSON};
    my $out = qx{$^X -Ilib @{ $o{args} } 2>&1};
    chomp $out;
    return $out;
}

# ---- the choice -------------------------------------------------------------------------------------------------------

my $block = q{-e 'BEGIN { unshift @INC, sub { die "blocked\n" if $_[1] =~ m{\A(?:Cpanel/JSON/XS|JSON/XS)\.pm\z}; return } } use Odoo::JSON; print Odoo::JSON->backend'};
is( perl_out( args => [$block] ), 'JSON::PP', 'with no XS encoder installed, JSON::PP' );
is( perl_out( args => [$block], env => { ODOO_OOM_JSON => 'cpanel' } ), 'JSON::PP', '... whatever ODOO_OOM_JSON asks for' );

my $default = perl_out( args => [q{-MOdoo::JSON -e 'print Odoo::JSON->backend'}] );
is( $default, ( grep { $_ eq 'cpanel' } @have ) ? 'Cpanel::JSON::XS' : 'JSON::PP', 'by default the first that loads: Cpanel::JSON::XS, JSON::PP' );
if ( eval { require JSON::XS; 1 } ) {
    is( perl_out( args => [q{-MOdoo::JSON -e 'print Odoo::JSON->backend'}], env => { ODOO_OOM_JSON => 'xs' } ), $default, 'JSON::XS is installed and is not chosen, even when asked for (it writes a number that was printed once as a string)' );
}
for my $name (@have) {
    is( perl_out( args => [q{-MOdoo::JSON -e 'print Odoo::JSON->backend'}], env => { ODOO_OOM_JSON => $name } ), $module{$name}, "ODOO_OOM_JSON=$name picks $module{$name}" );
    is( perl_out( args => [q{-MOdoo::Ops -e 'print ref Odoo::Ops::json()'}], env => { ODOO_OOM_JSON => $name } ), $module{$name}, "... and Odoo::Ops::json() is one of it" );
}
is( perl_out( args => [q{-MOdoo::JSON -e 'print Odoo::JSON->backend'}], env => { ODOO_OOM_JSON => 'nonsense' } ), $default, 'a name that is not an encoder is ignored' );

# ---- the same bytes -----------------------------------------------------------------------------------------------------

my $sample = {
    text   => "caf\x{e9} \x{4e2d}\x{6587} \x{1F600} tab\t quote\" back\\ slash/ \x{7f} \x{2028}",
    "k\x{e9}y" => 1, Key => 2, _k => 3, nest => { b => [], a => {}, c => [ { z => 1, y => [ 1, [2] ] } ] },
    int => 12, str => '12', float => 3.25, big => 1.5e300, small => 2.5e-12, third => 1 / 3, neg => -7, zero => 0, nothing => undef,
    yes => Odoo::JSON::true, no => Odoo::JSON::false,
};
my %bytes;
for my $name (@have) {
    my $j = Odoo::JSON->new( backend => $module{$name} );
    $bytes{$name} = $j->encode($sample);
    my $back = $j->decode( $bytes{$name} );
    is( $j->encode($back), $bytes{$name}, "$module{$name}: encode, decode and encode again are the same bytes" );
}
for my $name ( grep { $_ ne 'pp' } @have ) {
    is( $bytes{$name}, $bytes{pp}, "$module{$name} writes the bytes JSON::PP writes" );
    my $pretty = sub ($n) { Odoo::JSON->new( backend => $module{$n}, pretty => 1 )->encode($sample) };
    is( $pretty->($name), $pretty->('pp'), "... pretty too" );
    my $two = sub ($n) { Odoo::JSON->new( backend => $module{$n}, pretty => 1, indent_length => 2 )->encode($sample) };
    is( $two->($name), $two->('pp'), "... and with an indent of two" );
}

# ---- the seal does not depend on the encoder ---------------------------------------------------------------------------

# awkward floats read from Odoo's text: Cpanel::JSON::XS keeps 5.0 as 5.0, JSON::PP writes 5, and negative zero differs
my $text   = '[1.0,-0.0,100.0,1E2,2.50,0.0,-0,1e0]';
my %sealed = map { $_ => Odoo::Ops::seal_json()->encode( Odoo::JSON->new( backend => $module{$_} )->decode($text) ) } @have;
is( $sealed{$_}, $sealed{pp}, "$module{$_}: the seal of floats read from text is JSON::PP's" ) for grep { $_ ne 'pp' } @have;
is( Odoo::Ops::fingerprint( { a => [ 1.0, 2.5 ] } ), Odoo::Ops::fingerprint( { a => [ 1, 2.5 ] } ), 'a fingerprint is taken over the same text whichever encoder reads the data' );

my $dir = tempdir( CLEANUP => 1 );
my %fp;
for my $w (@have) {
    mkdir "$dir/$w";
    $fp{$w} = perl_out( args => ["t/lib/seal-probe.pl write $dir/$w"], env => { ODOO_OOM_JSON => $w } );
    like( $fp{$w}, qr/\A[0-9a-f]{64}\z/, "a plan carrying awkward values is sealed under $module{$w}" ) or diag $fp{$w};
}
for my $w (@have) {
    is( $fp{$w}, $fp{pp}, "... with the fingerprint JSON::PP gives" );
    for my $r (@have) {
        is( perl_out( args => ["t/lib/seal-probe.pl verify $dir/$w"], env => { ODOO_OOM_JSON => $r } ), $fp{$w}, "the plan sealed under $module{$w} loads under $module{$r}" );
    }
}

# ---- booleans ---------------------------------------------------------------------------------------------------------------

for my $name (@have) {
    my $j = Odoo::JSON->new( backend => $module{$name} );
    my $d = $j->decode('{"t":true,"f":false,"one":1,"zero":0,"s":"true"}');
    my $m = $module{$name};
    ok( Odoo::JSON::is_bool( $d->{t} ) && Odoo::JSON::is_bool( $d->{f} ), "$m: true and false decode to booleans" );
    ok( $d->{t} && !$d->{f}, "... that are true and false" );
    ok( !Odoo::JSON::is_bool( $d->{one} ) && !Odoo::JSON::is_bool( $d->{zero} ) && !Odoo::JSON::is_bool( $d->{s} ), "... and 1, 0 and \"true\" are not booleans" );
    ok( Odoo::JSON::is_bool( Odoo::JSON::true() ) && Odoo::JSON::is_bool( Odoo::JSON::false() ), "... Odoo::JSON::true and false are" );
    is( $j->encode( { a => Odoo::JSON::true, b => Odoo::JSON::false, c => $d->{t}, d => $d->{f} } ), '{"a":true,"b":false,"c":true,"d":false}', "... and write true and false" );
    is( $j->encode( [ \1, \0 ] ), '[true,false]', "... as do \\1 and \\0" );

    my $pj = Odoo::JSON->new( backend => $m, plain_bools => 1 );
    my $in = '{"t":true,"f":false,"n":[true,{"x":false}]}';
    is( $pj->encode( $pj->decode($in) ), '{"f":0,"n":[1,{"x":0}],"t":1}', "$m, plain_bools: a boolean is written back as 1 and 0, as JSON::PP's own boolean_values(0, 1) does" );
    my $p = $pj->decode($in);
    ok( !ref $p->{t} && $p->{t} eq '1' && $p->{t} == 1, "$m, plain_bools: true is the number 1" );
    ok( !ref $p->{f} && $p->{f} eq '0' && $p->{f} == 0, "... false is the number 0" );
    ok( $p->{n}[0] eq '1' && $p->{n}[1]{x} eq '0', "... also inside lists and hashes" );
    ok( !builtin::is_bool( $p->{t} ) && !builtin::is_bool( $p->{f} ), "... not Perl booleans, which an encoder writes as true and false" ) if defined &builtin::is_bool;
}

# ---- one place -------------------------------------------------------------------------------------------------------------

my @direct;
File::Find::find( { no_chdir => 1, wanted => sub {
    return if $File::Find::name =~ m{lib/Odoo/JSON\.pm\z};
    return if !-f || !( /\.pm\z/ || $File::Find::name =~ m{\Abin/} || $File::Find::name =~ m{/bin/} );
    open my $fh, '<', $_ or return;
    while ( my $l = <$fh> ) {
        next if $l =~ /^\s*#/;
        push @direct, "$File::Find::name:$.: $l" if $l =~ /JSON::PP->new|JSON::PP::(?:de|en)code_json|isa\(\s*'JSON::PP::Boolean'\s*\)|JSON::PP::is_bool/;
    }
} }, 'lib', 'bin', glob('packs/*/lib'), glob('packs/*/bin') );
is_deeply( \@direct, [], 'lib/ and bin/ build no encoder and test no boolean class except in Odoo::JSON' ) or diag @direct;

done_testing;
