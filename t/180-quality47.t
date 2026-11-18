use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Test::FakeOdoo;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;

# quality-47: core.quality counts duplicates, empty required fields, dangling links and malformed values on one model,
# and returns counts and record ids only: a value of a record never reaches the answer or the output.

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $reg = Odoo::Ops::Registry->new;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

my $M = 'ZQMARK7731';    # in every seeded value: it must be in no answer
my $c = sub { { type => 'char', store => 1 } };

sub make ( $series, %o ) {
    my @p = (
        { name => "A $M",  email => "Bob\@Example.com ",   vat => "GB1 $M", ref => 'r1',  country_id => 1 },     # 1
        { name => "B $M",  email => " bob\@example.com",   ref => 'r1 ',    country_id => 2 },                    # 2: archived country
        { name => "C $M",  email => "mailto:BOB\@example.com" },                                                   # 3
        { name => "D $M",  email => "nobody-$M",                             country_id => 99 },                   # 4: no @, dangling
        { name => '',      email => "a\@b\@$M" },                                                                  # 5: two @, no name
        { name => "F $M",  email => "x y\@$M.com" },                                                               # 6: space inside
        { name => "G $M",  email => '',                                      country_id => 99 },                   # 7: empty
        { name => "H $M" },                                                                                        # 8: no email
        { name => "I $M",  email => "dup2\@$M.com" },                                                              # 9
        { name => "J $M",  email => "DUP2\@$M.com" },                                                              # 10
        { name => "K $M",  email => "bob\@example.com", active => 0 },                                             # 11: archived
    );
    my $fake = Odoo::Test::FakeOdoo->new(
        series => $series,
        fields => {
            'res.partner' => {
                id => { type => 'integer', store => 1 }, name => { %{ $c->() }, required => 1 }, email => $c->(), vat => $c->(), ref => $c->(),
                phone => { type => 'char', store => 0 }, comment => { type => 'text', store => 1 },
                active => { type => 'boolean', store => 1 },
                type   => { type => 'selection', store => 1, required => 1, default => 'contact' },
                flag   => { type => 'boolean', store => 1, required => 1 },
                country_id => { type => 'many2one', relation => 'res.country', store => 1 },
                parent_id  => { type => 'many2one', relation => 'res.partner', store => 1 },
            },
            'res.country' => { id => { type => 'integer', store => 1 }, name => $c->(), active => { type => 'boolean', store => 1 } },
            'x.plain'     => { id => { type => 'integer', store => 1 }, qty => { type => 'integer', store => 1 } },
        },
        records => {
            'res.partner' => [ @p[ 0 .. ( $o{n} // $#p ) ] ],
            'res.country' => [ { id => 1, name => "Alpha $M" }, { id => 2, name => "Beta $M", active => 0 } ],
            'x.plain'     => [ { qty => 1 } ],
        },
        %{ $o{fake} // {} },
    );
    my $ctx = Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs" ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
    return ( $fake, sub (%p) { $reg->class_for('core.quality')->new( ctx => $ctx, params => {%p} )->run } );
}
sub find ( $r, $check, $field, $kind = undef ) {
    my ($x) = grep { $_->{check} eq $check && ( $_->{field} // '' ) eq $field && ( !defined $kind || $_->{kind} eq $kind ) } @{ $r->{findings} };
    return $x;
}

my $class = $reg->class_for('core.quality');
ok( !$class->writes, 'core.quality is a read operation' );
is( $class->pack, undef, '... of no pack' );

for my $series ( 16, 18 ) {
    note "=== series $series";
    my ( $fake, $run ) = make($series);

    my $r = $run->( model => 'res.partner' );
    is( $r->{model}, 'res.partner', 'the answer names the model' );
    is( $r->{series}, $series, '... and the series' );
    is( $r->{checked}, 10, '... and counts the records in the domain (archived ones are not)' );
    ok( !$r->{clean}, '... which is not clean' );
    is_deeply( $r->{skipped}, [], '... with no check skipped' );

    # duplicates: case, spaces and mailto: are normalised, empty values are not duplicates
    my $d = find( $r, 'duplicates', 'email' );
    is( $d->{groups}, 2, 'duplicates: two groups of equal emails' ) or diag explain $r;
    is( $d->{records}, 5, '... of five records' );
    is_deeply( $d->{sample}, [ [ 1, 2, 3 ], [ 9, 10 ] ], '... largest first, as ids (case, spaces and mailto: ignored; the archived one left out)' );
    is_deeply( find( $r, 'duplicates', 'ref' )->{sample}, [ [ 1, 2 ] ], '... a trailing space does not make a ref differ' );
    ok( !find( $r, 'duplicates', 'vat' ), '... a value met once is no finding' );
    ok( !find( $r, 'duplicates', 'phone' ), '... a field that is not stored is not looked at' );

    # format
    is_deeply( find( $r, 'format', 'email', 'email' ), { check => 'format', field => 'email', kind => 'email', records => 3, sample => [ 4, 5, 6 ] },
        'format: no @, two @ and a space inside are malformed emails' ) or diag explain $r;
    is_deeply( find( $r, 'format', 'email', 'whitespace' )->{sample}, [ 1, 2 ], '... leading and trailing whitespace is its own kind' );
    is_deeply( find( $r, 'format', 'ref', 'whitespace' )->{sample}, [2], '... on any field checked' );
    ok( !find( $r, 'format', 'ref', 'email' ), '... a ref is not judged as an email' );

    # required: the name is, the typed field has a default, the boolean is never empty
    is_deeply( find( $r, 'required', 'name' ), { check => 'required', field => 'name', records => 1, sample => [5] }, 'required: the empty name' );
    ok( !find( $r, 'required', 'type' ), '... a field Odoo fills with a default is skipped' );
    ok( !find( $r, 'required', 'flag' ), '... and a boolean' );

    # dangling: an archived target exists, id 99 does not
    is_deeply( find( $r, 'dangling', 'country_id' ), { check => 'dangling', field => 'country_id', comodel => 'res.country', targets => 1, records => 2, sample => [ 4, 7 ] },
        'dangling: two records point at a country that is gone; the archived country is not dangling' ) or diag explain $r;
    ok( !find( $r, 'dangling', 'parent_id' ), '... a many2one nobody sets is no finding' );

    # no value anywhere in the answer
    ok( index( JSON::PP->new->canonical->encode($r), $M ) < 0, 'no seeded value is in the answer' );

    # the parameters
    my $only = $run->( model => 'res.partner', checks => 'duplicates', fields => 'ref' );
    is_deeply( [ map { "$_->{check}:$_->{field}" } @{ $only->{findings} } ], ['duplicates:ref'], 'checks and fields narrow what is looked at' );
    my $dom = $run->( model => 'res.partner', domain => q([["id","=",8]]), checks => 'duplicates,format' );
    is( $dom->{checked}, 1, 'domain limits the records checked' );
    ok( $dom->{clean}, '... and a clean slice is clean' );
    is_deeply( $dom->{findings}, [], '... with no findings' );
    my $arch = $run->( model => 'res.partner', archived => 1, checks => 'duplicates', fields => 'email' );
    is( $arch->{checked}, 11, 'archived includes inactive records' );
    is_deeply( find( $arch, 'duplicates', 'email' )->{sample}[0], [ 1, 2, 3, 11 ], '... and the archived duplicate is found' );

    # ids_per_finding and its cap
    my $one = $run->( model => 'res.partner', checks => 'duplicates', fields => 'email', ids_per_finding => 1 );
    is_deeply( find( $one, 'duplicates', 'email' )->{sample}, [ [1] ], 'ids_per_finding caps the groups and the ids of each' );
    my $two = $run->( model => 'res.partner', checks => 'duplicates', fields => 'email', ids_per_finding => 2 );
    is_deeply( find( $two, 'duplicates', 'email' )->{sample}, [ [ 1, 2 ], [ 9, 10 ] ], '... two of each' );
    my $e = caught { $run->( model => 'res.partner', ids_per_finding => 201 ) };
    like( "$e", qr/ids_per_finding must be a whole number from 1 to 200/, 'above 200 is a usage error' );
    is( $e->kind, 'usage', '... of kind usage' );

    # usage errors name the thing
    $e = caught { $run->( model => 'res.partner', checks => 'duplicates,bogus' ) };
    like( "$e", qr/unknown check 'bogus'/, 'an unknown check is a usage error naming it' );
    $e = caught { $run->( model => 'res.partner', fields => 'email,nope' ) };
    like( "$e", qr/res\.partner has no field 'nope'/, 'a named field the model lacks is a usage error naming it' );
    is( $e->kind, 'usage', '... of kind usage' );
    $e = caught { $run->( model => 'res.partner', domain => '{}' ) };
    like( "$e", qr/domain must be a JSON list/, 'a domain that is not a list is refused' );

    # a check with nothing to look at is named, not silent
    my $sk = $run->( model => 'res.country' );
    is_deeply( [ sort map { $_->{check} } @{ $sk->{skipped} } ], [qw(dangling duplicates format required)], 'a model with no field of a check\'s kind skips each check' ) or diag explain $sk;
    ok( $sk->{clean}, '... and is clean' );
    like( ( grep { $_->{check} eq 'duplicates' } @{ $sk->{skipped} } )[0]{reason}, qr/none of the usual identifier fields/, '... with the reason' );
    my $np = $run->( model => 'x.plain' );
    is( scalar @{ $np->{skipped} }, 4, 'a model of integers skips all four' );
    my $kind = $run->( model => 'res.partner', checks => 'duplicates', fields => 'country_id' );
    like( $kind->{skipped}[0]{reason}, qr/none of the fields named is a stored char or text field/, 'a named field of another kind is not looked at by duplicates' );

    # the size refusal
    my ( undef, $big ) = make( $series, fake => { methods => { 'res.partner.search_count' => sub { 200_001 } } } );
    $e = caught { $big->( model => 'res.partner' ) };
    is( ref $e && $e->can('code') ? $e->code : '', 'too-large', 'above 200000 records is refused too-large' );
    is( $e->kind, 'refused', '... a refusal' );
    like( "$e", qr/200001 records/, '... naming the count' );
    like( $e->fix, qr/narrow domain/, '... and saying what to do' );

    # batching across pages: five records, two per page
    my ( $bf, $brun ) = make( $series, n => 4 );
    my $b = $brun->( model => 'res.partner', checks => 'duplicates', fields => 'email', batch => 2 );
    my @pages = grep { ( $_->[8]{limit} // 0 ) == 2 && ref $_->[8]{fields} && grep { $_ eq 'email' } @{ $_->[8]{fields} } } grep { ( $_->[6] // '' ) eq 'search_read' } @{ $bf->calls };
    is( scalar @pages, 3, 'batch: five records are read as pages of two' );
    is_deeply( [ map { $_->[8]{offset} // 0 } @pages ], [ 0, 2, 4 ], '... at offsets 0, 2 and 4' );
    is_deeply( find( $b, 'duplicates', 'email' )->{sample}, [ [ 1, 2, 3 ] ], '... and a group spanning pages is one group' );

    # Odoo's refusal of read_group is not passed on: its message could name a value
    my ( undef, $faulty ) = make( $series, fake => { fail => { 'res.partner.read_group' => Odoo::Error->new( kind => 'fault', message => "violates $M", fault_class => 'odoo.exceptions.UserError' ) } } );
    $e = caught { $faulty->( model => 'res.partner', checks => 'dangling' ) };
    like( "$e", qr/refused read_group of res\.partner by (?:country_id|parent_id)/, 'a refusal of read_group is named by model and field' );
    unlike( "$e", qr/\Q$M\E/, '... and carries no value' );

    # no value in the output either
    {
        my $out = '';
        open my $o, '>', \$out or die;
        open my $er, '>', \( my $err = '' ) or die;
        local *STDOUT = $o;
        local *STDERR = $er;
        my $all = $run->( model => 'res.partner', archived => 1 );
        close $o;
        close $er;
        is( $out, '', 'a run prints nothing to STDOUT' );
        is( $err, '', '... and nothing to STDERR' );
        ok( index( JSON::PP->new->canonical->encode($all), $M ) < 0, '... and the archived answer holds no seeded value' );
    }
}

done_testing;
