use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use JSON::PP ();

# res.partner behaviour, live (behaviours/res.partner/*.yaml): the rules
# the file grades "live" are the ones this test meets. A company with
# contacts is seeded under a fresh stamp, then written, then read:
# address and commercial fields travelling to the children, not
# travelling up, company_type, commercial_partner_id, display_name,
# website and email normalisation, and the Tax ID check when base_vat
# is installed. Needs `usecases = 1` and `allow_writes = 1` in the live
# config (a disposable instance), and ODOO_OOM_TEST_CONF pointing at it.

my $conf_path = $ENV{ODOO_OOM_TEST_CONF} // 'tmp/live-test.conf';
plan skip_all => "no live config at $conf_path" if !-r $conf_path;
my %conf;
{
    open my $fh, '<', $conf_path or plan skip_all => "cannot read $conf_path: $!";
    while ( my $line = <$fh> ) {
        chomp $line;
        next if $line =~ /^\s*(#|\z)/;
        my ( $k, $v ) = split /\s*=\s*/, $line, 2;
        $conf{$k} = $v;
    }
    close $fh;
}
plan skip_all => 'config does not set usecases = 1' if ( $conf{usecases} // '' ) ne '1';
plan skip_all => 'config does not set allow_writes = 1' if ( $conf{allow_writes} // '' ) ne '1';

use Odoo::Client;
use Odoo::Error;

my $odoo = Odoo::Client->new(
    url => $conf{url}, ssl_ca_file => $conf{ssl_ca_file}, db => $conf{db}, login => $conf{login},
    api_key => $conf{api_key}, api_key_file => $conf{api_key_file},
    transport => $conf{transport} // 'jsonrpc', retries => [0],
    ( defined $conf{lang} ? ( context => { lang => $conf{lang} } ) : () ),
);
my $series = $odoo->server_series;
my $stamp  = 'oom-partner-' . time;
my $P      = $odoo->model('res.partner');
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub why ($err) { ref $err && $err->isa('Odoo::Error') ? $err->message : "$err" }
sub rd ($id, @f) { $P->read_one( $id, \@f ) }
sub id_of ($v) { ref $v eq 'ARRAY' ? $v->[0] : $v }
note "Odoo $series, stamp $stamp";

my $vat_installed = do {
    my $m = $odoo->model('ir.module.module')->search_read( [ [ 'name', '=', 'base_vat' ], [ 'state', '=', 'installed' ] ], ['id'] );
    scalar @$m;
};
note 'base_vat ' . ( $vat_installed ? 'installed' : 'not installed' );

# --- a company with a contact: the address travels down at creation ---------------------------
# the Tax ID is checked against the commercial partner's country: 19 checks nothing for a partner with no country
my ($be) = @{ $odoo->model('res.country')->search_read( [ [ 'code', '=', 'BE' ] ], ['id'], limit => 1 ) };
my $co = $P->create( { name => "$stamp Co", is_company => JSON::PP::true, street => '1 Old Road', city => 'Oldtown', zip => 'OL1 1AA', country_id => $be->{id} } );
my $k  = $P->create( { name => "$stamp Contact", parent_id => $co, type => 'contact' } );
my $kr = rd( $k, qw(street city zip parent_id commercial_partner_id type) );
is( $kr->{street}, '1 Old Road', 'a contact created under a company takes the company address at creation' );
is( $kr->{city} . '/' . $kr->{zip}, 'Oldtown/OL1 1AA', 'all of it' );

# --- P2: writing the company's address reaches the contact -------------------------------------
$P->write( $co, { street => '2 New Road' } );
is( rd( $k, 'street' )->{street}, '2 New Road', 'write street on the company: the contact follows (_children_sync, update_address)' );

# --- P3: a delivery address is not a contact: it keeps its own --------------------------------
my $dl = $P->create( { name => "$stamp Warehouse", parent_id => $co, type => 'delivery', street => '9 Dock Lane' } );
$P->write( $co, { street => '3 Third Road' } );
is( rd( $dl, 'street' )->{street}, '9 Dock Lane', 'a child of type delivery keeps its own address when the company moves' );
is( rd( $k, 'street' )->{street}, '3 Third Road', 'while the contact follows again' );

# --- P4: a vat written on the contact: up to 18 it stays there, from 19 it travels to the company ---
my ( $v_co, $v_k ) = ( 'BE0428759497', 'BE0477472701' );
$P->write( $k, { vat => $v_k } );
if ( $series >= 19 ) {
    is( rd( $co, 'vat' )->{vat}, $v_k, 'write vat on the contact: the company takes it (19: vat is a synced commercial field, updated up to the commercial entity)' );
}
else {
    ok( !rd( $co, 'vat' )->{vat}, 'write vat on the contact: the company has none (commercial fields sync down, never up)' );
}
is( rd( $k, 'vat' )->{vat}, $v_k, 'and the contact keeps what was written' );

# --- P4b: an address written on a contact: up to 18 it stays, from 19 it travels to the company --
$P->write( $k, { street => '7 Contact Close' } );
if ( $series >= 19 ) {
    is( rd( $co, 'street' )->{street}, '7 Contact Close', 'write street on the contact: the company takes it (19: a contact\'s address is synchronised up)' );
}
else {
    is( rd( $co, 'street' )->{street}, '3 Third Road', 'write street on the contact: the company keeps its own' );
}
$P->write( $co, { street => '3 Third Road' } );

# --- P5: a vat written on the company overwrites the contact's --------------------------------
$P->write( $co, { vat => $v_co } );
is( rd( $co, 'vat' )->{vat}, $v_co, 'write vat on the company: set' );
is( rd( $k, 'vat' )->{vat}, $v_co, 'the contact now carries the company\'s, replacing its own (_commercial_sync_to_children)' );
is( rd( $dl, 'vat' )->{vat}, $v_co, 'and so does the delivery address (any child that is not a company)' );

# --- P6: the Tax ID check, when base_vat is installed -----------------------------------------
if ($vat_installed) {
    my $err = caught { $P->write( $co, { vat => 'BE0000000000' } ) };
    ok( $err, 'an invalid Tax ID is refused at write (base_vat check_vat constraint)' );
    like( why($err), qr/VAT|Tax ID|tax/i, 'naming the Tax ID' ) if $err;
    is( rd( $co, 'vat' )->{vat}, $v_co, 'the company still has the valid one' );
    my $err2 = caught { $P->create( { name => "$stamp BadVat", is_company => JSON::PP::true, country_id => $be->{id}, vat => 'BE0000000000' } ) };
    ok( $err2, 'and at create' );
    my $ok = caught { $P->create( { name => "$stamp SkipVat", is_company => JSON::PP::true, country_id => $be->{id}, vat => 'BE0000000000' }, context => { no_vat_validation => JSON::PP::true } ) };
    ok( !$ok, 'the no_vat_validation context key lets it through' ) or diag why($ok);
}
else { note 'base_vat is not installed here: the Tax ID check is not met on this instance' }

# --- P7: company_type is the interface to is_company ------------------------------------------
my $cr = rd( $co, qw(is_company company_type) );
is( $cr->{company_type}, 'company', 'is_company true reads company_type company' );
my $solo = $P->create( { name => "$stamp Solo", company_type => 'person' } );
is( rd( $solo, 'is_company' )->{is_company} ? 1 : 0, 0, 'creating with company_type person leaves is_company false (the inverse writes it)' );
$P->write( $solo, { company_type => 'company' } );
ok( rd( $solo, 'is_company' )->{is_company}, 'writing company_type company sets is_company' );

# --- P8/P9: commercial_partner_id and display_name --------------------------------------------
is( id_of( rd( $k, 'commercial_partner_id' )->{commercial_partner_id} ), $co, 'a contact\'s commercial partner is its company' );
is( id_of( rd( $co, 'commercial_partner_id' )->{commercial_partner_id} ), $co, 'a company\'s is itself' );
is( rd( $k, 'display_name' )->{display_name}, "$stamp Co, $stamp Contact", 'a contact of a company displays as "Company, Contact"' );
$P->write( $co, { name => "$stamp Co Ltd" } );
is( rd( $k, 'display_name' )->{display_name}, "$stamp Co Ltd, $stamp Contact", 'and follows the company\'s rename' );

# --- P10: website, email ------------------------------------------------------------------------
$P->write( $co, { website => 'example.org' } );
is( rd( $co, 'website' )->{website}, 'http://example.org', 'a website without a scheme is written with http://' );
if ( $P->fields->{email_normalized} ) {
    $P->write( $co, { email => 'Foo.Bar@Example.COM' } );
    my $e = rd( $co, qw(email email_normalized) );
    is( $e->{email}, 'Foo.Bar@Example.COM', 'email is kept as written' );
    is( $e->{email_normalized}, 'foo.bar@example.com', 'email_normalized is lower-cased' );
    my $bad = caught { $P->write( $co, { email => 'not an address' } ) };
    ok( !$bad, 'an address that is not one is accepted (no check on write)' ) or diag why($bad);
    ok( !rd( $co, 'email_normalized' )->{email_normalized}, 'and normalises to nothing' );
}

done_testing;
