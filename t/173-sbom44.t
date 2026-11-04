use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();

use lib 'lib', 'packs/recon/lib', 'packs/credit/lib';
use Odoo::Error;
use Odoo::Ops;
use Odoo::Ops::Config;
use Odoo::Ops::Input;
use Odoo::Ops::Rows;
use Odoo::Ops::Plan;
use Odoo::Ops::Source;
use Odoo::Ops::Core::Doctor;
require Odoo::Pack::Credit::Common;
require Odoo::Pack::Recon::PartnerCompare;

# docs/specs/sbom-44.md: S-1 scripts/sbom.sh writes a CycloneDX bill of materials offline; S-2 the files an outside
# party supplies are refused over max_input_bytes before any parser sees a byte; S-3 doctor names the parser versions.

my $tmp = tempdir( CLEANUP => 1 );
sub put ( $name, $bytes ) { my $p = "$tmp/$name"; open my $fh, '>:raw', $p or die $!; print {$fh} $bytes; close $fh; return $p }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub code_of ($e) { ref $e && $e->can('code') ? join( '/', $e->kind, $e->code // '' ) : ( defined $e ? "other: $e" : 'no error' ) }

# ---- S-1 ----------------------------------------------------------------------------------------------------------
SKIP: {
    skip 'dpkg-query is not here', 12 if !-x '/usr/bin/dpkg-query';
    ok( -x 'scripts/sbom.sh', 'scripts/sbom.sh exists and is executable' );
    my $src = do { open my $fh, '<', 'scripts/sbom.sh' or die $!; local $/; <$fh> };
    unlike( $src, qr/\b(?:curl|wget|ssh|scp|rsync|apt-get|git\s+push)\b/, '... and makes no network call' );
    my $rel = do { open my $fh, '<', 'scripts/release.sh' or die $!; local $/; <$fh> };
    like( $rel, qr{^\./scripts/check-deb\.sh\n\./scripts/sbom\.sh\n}m, 'release.sh runs sbom.sh after the build and the check' );

    my $out = "$tmp/dist";
    my $text = qx(./scripts/sbom.sh $out 2>&1);
    is( $? >> 8, 0, 'sbom.sh runs' ) or diag $text;
    my ($ver) = qx(dpkg-parsechangelog -S Version) =~ /(\S+)/;
    my $file = "$out/sbom-$ver.json";
    ok( -s $file, "... and writes sbom-$ver.json" );
    like( $text, qr/^RELATION\s+PACKAGE\s+VERSION$/m, '... and prints the text form' );
    like( $text, qr/^Depends\s+libtext-csv-xs-perl\s+\S+/m, '... which lists a dependency with its version' );

    my $bom = JSON::PP->new->decode( do { open my $fh, '<:raw', $file or die $!; local $/; <$fh> } );
    is( $bom->{bomFormat}, 'CycloneDX', 'the file is CycloneDX' );
    is( $bom->{specVersion}, '1.6', '... 1.6' );
    like( $bom->{serialNumber}, qr/\Aurn:uuid:[0-9a-f-]{36}\z/, '... with a serial number' );
    is_deeply( [ @{ $bom->{metadata}{component} }{qw(name version)} ], [ 'libodoo-oom-perl', $ver ], '... whose subject is libodoo-oom-perl at the changelog version' );
    my %c = map { $_->{name} => $_ } @{ $bom->{components} };

    my $control = do { open my $fh, '<', 'debian/control' or die $!; local $/; <$fh> };
    my @own = $control =~ /^Package:\s*(\S+)/mg;
    is( scalar(@own), 3, 'debian/control has three binary packages' );
    ok( !( grep { !$c{$_} || $c{$_}{version} ne $ver || !@{ $c{$_}{licenses} } } @own ), '... each a component at the version, with a licence' );
    like( $c{ $own[0] }{licenses}[0]{expression}, qr/Artistic-1\.0-Perl OR GPL-1\.0-or-later/, '... taken from debian/copyright' );

    # one component per dependency named in the binary stanzas
    my ($bin) = $control =~ /^(Package:.*)\z/ms;
    my %dep;
    for my $stanza ( split /\n\n/, $bin ) {
        my ($fields) = join "\n", $stanza =~ /^((?:Depends|Recommends):.*?(?=^\S|\z))/msg;
        for my $name ( $fields =~ /^\s+([a-z][a-z0-9.+-]+)\s*(?:\([^)]*\))?,?$/mg ) { $dep{$name} = 1 }
    }
    delete @dep{@own};
    cmp_ok( scalar( keys %dep ), '>=', 8, 'the stanzas name their dependencies (' . scalar( keys %dep ) . ')' );
    my @absent = grep { !$c{$_} } sort keys %dep;
    is_deeply( \@absent, [], '... and each has a component' );
    my @noversion = grep { !length( $_->{version} // '' ) } @{ $bom->{components} };
    is( scalar(@noversion), 0, 'every component has a non-empty version' );
    ok( !( grep { $_ ne 'libodoo-oom-perl' && $_ !~ /^odoo-oom-/ && ( $c{$_}{version} eq 'not-installed' ? 0 : $c{$_}{purl} !~ m{\Apkg:deb/debian/\Q$_\E\@\S+\?distro=trixie\z} ) } keys %c ), 'an installed package carries pkg:deb/debian/<name>@<version>?distro=trixie' );
    ok( $c{perl} && $c{perl}{version}, 'perl itself is a component' );
    ok( $c{libxml2} && $c{'libxml2'}{properties}[1]{value} eq 'libxml-libxml-perl', 'a bound C library is a component naming the package that binds it' );
}

# ---- S-2 ----------------------------------------------------------------------------------------------------------
is( Odoo::Ops::Input->bound, 67108864, 'the default bound is 64 MiB' );
my $conf = sub (%o) { Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'l', %o ) };
is( $conf->( max_input_bytes => 1000 )->get('max_input_bytes'), 1000, 'max_input_bytes is a known config key' );
for my $bad ( 0, -1, '1k', 'x' ) {
    like( ( caught { $conf->( max_input_bytes => $bad ) } ) // '', qr/max_input_bytes must be a whole number/, "max_input_bytes '$bad' is a config error" );
}
{
    my $path = put( 'k.conf', "url = https://odoo.example\ndb = d\nlogin = l\nmax_input_bytes = 2048\n" );
    is( Odoo::Ops::Config->load($path)->get('max_input_bytes'), 2048, '... read from a config file' );
}

Odoo::Ops::Input->configure(10);
END { Odoo::Ops::Input->configure(undef) }

my $at   = '[' . ( '1,' x 4 ) . '1]';    # 11 bytes: one over
$at = substr( $at, 0, 10 );
my $over = $at . 'x';
is( length($at), 10, 'a file at the bound is 10 bytes' );

sub refused ( $label, $code ) {
    my $e = caught { $code->() };
    is( code_of($e), 'refused/input-too-large', $label );
    like( ref $e ? $e->message : '', qr/is 11 bytes; the limit is 10 \(max_input_bytes\)/, '... naming the size and the bound' ) if $label =~ /Rows json/;
}

# Rows.pm: three readers and the rows text
for my $ext (qw(json jsonl csv)) {
    my $p = put( "rows.$ext", $over );
    refused( "Rows $ext file one byte over", sub { Odoo::Ops::Rows::read_file( $p, 'test.op' ) } );
    my $q = put( "ok.$ext", $at );
    isnt( code_of( caught { Odoo::Ops::Rows::read_file( $q, 'test.op' ) } ), 'refused/input-too-large', "... and one at the bound is read ($ext)" );
}
refused( 'Rows json message', sub { Odoo::Ops::Rows::read_file( put( 'm.json', $over ), 'test.op' ) } );
refused( 'Rows::check text one byte over', sub {
    Odoo::Ops::Rows->check( { type => 'rows', max => 5, row => { a => 'int' } }, $over, 'lines' );
} );

# Source.pm: readers and the mapping file
refused( 'Source csv reader', sub { Odoo::Ops::Source->_read_csv( {}, put( 's.csv', $over ) ) } );
refused( 'Source jsonl reader', sub { Odoo::Ops::Source->_read_jsonl( {}, put( 's.jsonl', $over ) ) } );
refused( 'Source json reader', sub { Odoo::Ops::Source::_read_json( put( 's.json', $over ) ) } );
refused( 'Source mapping file', sub { Odoo::Ops::Source->load( put( 'm.yaml', $over ) ) } );

# a plan file given to apply
refused( 'Plan file', sub { Odoo::Ops::Plan->load( put( 'plan.json', $over ) ) } );

# credit pack rows file
for my $ext (qw(json jsonl csv)) {
    refused( "credit rows $ext file", sub { Odoo::Pack::Credit::Common::rows( 'credit.test', put( "c.$ext", $over ), undef ) } );
}

# recon.partner_compare: the counterparty statement
{
    package T::PartnerCompare;
    our @ISA = ('Odoo::Pack::Recon::PartnerCompare');
    sub param { $_[0]{p}{ $_[1] } }
}
my $pc = sub ($bytes) { bless { p => { file => { name => 's.csv', bytes => $bytes }, date_format => 'ymd', decimal => '.', col_date => 'date', col_reference => 'reference', col_amount => 'amount' } }, 'T::PartnerCompare' };
refused( 'partner_compare statement', sub { $pc->($over)->_statement } );
my $good = "date,reference,amount\n";
Odoo::Ops::Input->configure(1000);
is( code_of( caught { $pc->( $good . "2026-01-01,A,1\n" )->_statement } ), 'no error', '... a statement under the bound is read' );

# a per-call override
Odoo::Ops::Input->configure(10);
is( code_of( caught { Odoo::Ops::Input->check_file( put( 'o.json', $over ), 'op', max => 11 ) } ), 'no error', 'a per-call max overrides the configured bound' );
is( code_of( caught { Odoo::Ops::Input->slurp( put( 'g.json', $over ), 'op', max => 5 ) } ), 'refused/input-too-large', '... and a smaller one refuses' );
is( caught { Odoo::Ops::Input->check_file( "$tmp/nope.json", 'op' ) }, undef, 'a missing path is left to the caller' );

# the bin reads the bound from the config it is given
{
    my $c = put( 'b.conf', "url = https://odoo.example\ndb = d\nlogin = l\nmax_input_bytes = 5\n" );
    my $rows = put( 'rows.json', '[{"a":1}]' );
    my $out = qx($^X -Ilib bin/oom-ops run stock.adjust --conf $c --rows rows=$rows 2>&1);
    like( $out, qr/input-too-large|is 9 bytes; the limit is 5/, 'oom-ops --rows refuses a file over the config bound' );
}
Odoo::Ops::Input->configure(undef);

# ---- S-3 ----------------------------------------------------------------------------------------------------------
{
    my $c = Odoo::Ops::Core::Doctor::_deps_check();
    is( $c->{name}, 'config.deps', 'doctor has a config.deps line' );
    is( $c->{status}, 'info', '... facts only, no judgement' );
    like( $c->{detail}, qr/Text::CSV_XS \S+; (?:Cpanel::JSON::XS|JSON::PP) \S+; XML::LibXML \S+, libxml2 \S+; IO::Socket::SSL \S+, OpenSSL \S+; Template \S+/, '... naming the parser, JSON, XML, TLS and template versions' );
    unlike( $c->{detail}, qr/advisor|vulnerab|CVE/i, '... and keeps no advisory list' );
}

done_testing;
