use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Client;
use Odoo::Test::FakeOdoo;
use Odoo::Ops;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Portable;

# What Odoo's false is, and what OOM then says: an empty char, text, html, date,
# datetime, selection, binary or many2one is undef (JSON null) on every read; a
# real "0" is a value; a boolean and a number stay as they are. The undo writes
# an empty field back empty. A lookup that names several records is held, a JSON
# true is a boolean, a date or datetime can be a key.

my $tmp = tempdir( CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new;
my $n   = 0;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

my $c = sub { { type => 'char', store => 1 } };
my %fields = (
    'x.person' => {
        name => $c->(), nick => $c->(), phone => $c->(),
        bio    => { type => 'html', store => 1 },
        notes  => { type => 'text', store => 1 },
        born   => { type => 'date', store => 1 },
        seen   => { type => 'datetime', store => 1 },
        kind   => { type => 'selection', store => 1, selection => [ [ a => 'A' ], [ b => 'B' ] ] },
        boss_id  => { type => 'many2one', relation => 'x.person', store => 1 },
        level_id => { type => 'many2one', relation => 'x.level', store => 1 },
        age    => { type => 'integer', store => 1 },
        score  => { type => 'float', store => 1 },
        flag   => { type => 'boolean', store => 1 },
        active => { type => 'boolean', store => 1 },
    },
    'x.level' => { name => $c->(), type_id => { type => 'many2one', relation => 'x.type', store => 1 }, active => { type => 'boolean', store => 1 } },
    'x.type'  => { name => $c->() },
    'x.attendance' => {
        person_id => { type => 'many2one', relation => 'x.person', store => 1 },
        check_in  => { type => 'datetime', store => 1 },
        day       => { type => 'date', store => 1 },
        note      => $c->(),
    },
);

sub make_fake () {
    return Odoo::Test::FakeOdoo->new( fields => \%fields, records => {
        'x.person' => [
            { id => 1, name => 'Ann', nick => '0', age => 0, score => 0, flag => 0, active => 1 },
            { id => 2, name => 'Bob', nick => 'bobby', bio => '<p>hi</p>', born => '1990-01-02', kind => 'a', boss_id => 1, flag => 1, age => 41, active => 1 },
            { id => 3, name => 'Cat', active => 1 },
        ],
        'x.type'  => [ { id => 1, name => 'Soft' }, { id => 2, name => 'Technical' } ],
        'x.level' => [
            { id => 1, name => 'Expert', type_id => 1, active => 1 },
            { id => 2, name => 'Expert', type_id => 2, active => 1 },
            { id => 3, name => 'Novice', type_id => 2, active => 1 },
            { id => 4, name => 'Master', type_id => 2, active => 1 },
            { id => 5, name => 'Master', type_id => 1, active => 0 },
        ],
        'x.attendance' => [
            { id => 1, person_id => 1, check_in => '2026-10-16 08:00:00', day => '2026-10-16', note => 'in' },
            { id => 2, person_id => 1, check_in => '2026-10-17 08:00:00', day => '2026-10-17', note => 'in' },
        ],
    } );
}
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
# unguarded, for the checks: an operation's client refuses reads outside its scope
sub client ($fake) { Odoo::Client->new( url => 'https://odoo.example', db => 'd', login => 'tester', api_key => 'k', transport => $fake, retries => [0] ) }
sub run_op ($fake, $op, %p) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%p )->run }
sub apply ($fake, $plan) { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) ) }
sub hold ($plan, $key) { ( grep { $_->{action} eq 'hold' && ( $_->{key} // '' ) eq "src:$key" } @{ $plan->changes } )[0] }

# --- 1. every read gives an empty value as undef ------------------------------------------
my $fake = make_fake();
my @all  = qw(name nick phone bio notes born seen kind boss_id level_id age score flag);
{
    my $m = client($fake)->model('x.person');
    my $r = $m->read( [ 1, 2, 3 ], [@all] );
    my %by = map { $_->{id} => $_ } @$r;
    is( $by{3}{$_}, undef, "an empty $_ reads as undef" ) for qw(nick phone bio notes born seen kind boss_id level_id);
    is( $by{1}{nick}, '0', 'a real string "0" is a value, not empty' );
    ok( defined $by{1}{nick} && $by{1}{nick} eq '0', 'and it is still the string' );
    is( $by{1}{age}, 0, 'an integer 0 is 0' );
    is( $by{1}{score}, 0, 'a float 0 is 0' );
    ok( defined $by{1}{flag} && !$by{1}{flag}, 'a boolean false stays defined and false' );
    ok( defined $by{3}{flag} && !$by{3}{flag}, 'an unset boolean is false, not undef' );
    is_deeply( $by{2}{boss_id}, [ 1, 'Ann' ], 'a set many2one is [id, label]' );

    my $sr = $m->search_read( [ [ 'id', '=', 3 ] ], [@all] );
    is( $sr->[0]{born}, undef, 'search_read: an empty date is undef' );
    is( $m->all( [], ['born'] )->[2]{born}, undef, 'all: the same' );

    my $rec = $m->browse(3);
    is( $rec->born, undef, 'a record accessor gives undef for an empty date' );
    is( $rec->get('boss_id'), undef, 'and the raw get gives undef for an empty many2one' );
    is( $rec->boss_id, undef, 'and the many2one accessor gives undef' );
    is( $rec->to_hash->{nick}, undef, 'to_hash carries the empties as undef' );
    is( $m->browse(1)->nick, '0', 'a record with the string "0" gives "0"' );
}

# core.read prints the same
{
    my $rep = run_op( $fake, 'core.read', model => 'x.person', ids => '1,3', fields => 'nick,born,boss_id,age,flag,bio', order => 'id' );
    my ( $r1, $r3 ) = @{ $rep->{rows} };
    is( $r3->{born}, undef, 'core.read: an empty date is null' );
    is( $r3->{bio}, undef, 'core.read: an empty html is null' );
    is( $r3->{boss_id}, undef, 'core.read: an empty many2one is null' );
    is( $r3->{boss_id_name}, undef, 'and its label' );
    is( $r1->{nick}, '0', 'core.read: the string "0" is "0"' );
    is( $r1->{age}, 0, 'core.read: an integer 0 is 0' );
    my $json = JSON::PP->new->canonical->encode($rep->{rows});
    like( $json, qr/"nick":"0"/, 'as JSON the string "0" is quoted' );
    like( $json, qr/"born":null/, 'and the empty date is null' );
    like( $json, qr/"age":0/, 'and the integer is a bare 0' );
}

# the one rule, by type
{
    ok( Odoo::Portable::empty_is_false($_), "$_ is a type whose empty Odoo sends as false" ) for qw(char text html date datetime selection binary many2one);
    ok( !Odoo::Portable::empty_is_false($_), "$_ is not" ) for qw(boolean integer float monetary many2many one2many);
    is( Odoo::Portable::empty_value( char => 0 ), undef, 'a 0 in a char is empty' );
    is( Odoo::Portable::empty_value( char => JSON::PP::false ), undef, 'a false in a char is empty' );
    is( Odoo::Portable::empty_value( char => '0' ), '0', 'the string "0" in a char is a value' );
    is( Odoo::Portable::empty_value( char => '' ), '', 'an empty string stays' );
    is( Odoo::Portable::empty_value( integer => 0 ), 0, 'a 0 in an integer is 0' );
    is( Odoo::Portable::empty_value( boolean => 0 ), 0, 'a 0 in a boolean is false' );
}

# --- 2. the undo writes an empty field back empty ----------------------------------------------
{
    my $f    = make_fake();
    my $plan = run_op( $f, 'core.import', model => 'x.person', key => ['name'],
        records => [ { name => 'Cat', nick => 'kitty', bio => 'About Cat', born => '2001-02-03', seen => '2026-10-16 09:00:00', kind => 'b' } ] );
    is_deeply( $plan->buckets, { update => 1 }, 'the empty fields of Cat are filled' ) or diag explain $plan->buckets;
    my ($w) = grep { $_->{action} eq 'write' } @{ $plan->changes };
    ok( exists $w->{before}{nick} && !defined $w->{before}{nick}, 'the before-image records an empty char as null' );
    ok( exists $w->{before}{born} && !defined $w->{before}{born}, 'and an empty date' );
    my $r = apply( $f, $plan );
    ok( $r->ok, 'applied' );
    is( $f->record( 'x.person', 3 )->{nick}, 'kitty', 'written' );
    my $journal = $r->to_hash->{journal};

    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($f), $journal );
    my ($uw) = grep { $_->{action} eq 'write' } @{ $undo->changes };
    ok( exists $uw->{vals}{nick} && !defined $uw->{vals}{nick}, 'the undo writes an empty char as empty' ) or diag explain $uw->{vals};
    ok( !defined $uw->{vals}{born} && !defined $uw->{vals}{bio} && !defined $uw->{vals}{kind}, 'and an empty date, html and selection' );
    my $ur = apply( $f, $undo );
    ok( $ur->ok, 'the undo is applied' );
    my $row = $f->record( 'x.person', 3 );
    ok( !defined $row->{$_}, "$_ is empty again, not 0 and not \"0\"" ) for qw(nick bio born seen kind);
    my $back = client($f)->model('x.person')->read_one( 3, [qw(nick bio born)] );
    ok( !defined $back->{nick} && !defined $back->{bio} && !defined $back->{born}, 'and reads back empty' );
    is( $f->record( 'x.person', 3 )->{name}, 'Cat', 'the rest of the record is as it was' );

    # an old journal holds 0 for the empty field: a char, html or date reads that 0 as empty
    my $f2   = make_fake();
    my $r2   = apply( $f2, run_op( $f2, 'core.import', model => 'x.person', key => ['name'], on_match => 'overwrite',
        records => [ { name => 'Cat', nick => 'kitty', bio => 'About Cat', born => '2001-02-03', age => 7 } ] ) );
    my $jp = $r2->to_hash->{journal};
    open my $in, '<', $jp or die $!;
    my $text = do { local $/; <$in> };
    close $in;
    my $old = $text =~ s/"(nick|bio|born)":null/"$1":0/gr;
    isnt( $old, $text, 'the journal is rewritten as an old one was: 0 for the empty fields' );
    open my $out, '>', $jp or die $!;
    print {$out} $old;
    close $out;
    my $u2 = Odoo::Ops::Runner->revert_plan( ctx_for($f2), $jp );
    my ($w2) = grep { $_->{action} eq 'write' } @{ $u2->changes };
    ok( exists $w2->{vals}{$_} && !defined $w2->{vals}{$_}, "an old journal's 0 for $_ is written back empty" ) for qw(nick bio born);
    ok( exists $w2->{vals}{age} && defined $w2->{vals}{age} && $w2->{vals}{age} == 0, 'but a 0 for an integer is a 0' ) or diag explain $w2->{vals};
    ok( apply( $f2, $u2 )->ok, 'applied' );
    ok( !defined $f2->record( 'x.person', 3 )->{nick}, 'and the char is empty' );

    # a real "0" restored is "0"
    my $f3 = make_fake();
    my $p3 = run_op( $f3, 'core.import', model => 'x.person', key => ['name'], on_match => 'overwrite', records => [ { name => 'Ann', nick => 'annie' } ] );
    my ($w3) = grep { $_->{action} eq 'write' } @{ $p3->changes };
    is( $w3->{before}{nick}, '0', 'the before-image keeps the string "0"' );
    my $r3 = apply( $f3, $p3 );
    my $u3 = Odoo::Ops::Runner->revert_plan( ctx_for($f3), $r3->to_hash->{journal} );
    my ($uw3) = grep { $_->{action} eq 'write' } @{ $u3->changes };
    is( $uw3->{vals}{nick}, '0', 'and the undo writes the string "0" back' );
    apply( $f3, $u3 );
    is( $f3->record( 'x.person', 1 )->{nick}, '0', 'the record has the string "0" again' );
}

# --- 3. a lookup that names several records is held ----------------------------------------------
{
    my $f = make_fake();
    my %p = ( model => 'x.person', key => ['name'], lookup => { level_id => 'name' } );
    my $plan = run_op( $f, 'core.import', %p, records => [
        { key => 'a', values => { name => 'Cat', level_id => 'Expert' } },
        { key => 'b', values => { name => 'Bob', level_id => 'novice' } },
        { key => 'c', values => { name => 'Ann', level_id => 'Master' } },
        { key => 'd', values => { name => 'Cat2', level_id => 'Nobody' } },
    ] );
    is_deeply( $plan->buckets, { update => 1, ambiguous => 2, unresolved => 1 }, 'the ambiguous values are held, not guessed' ) or diag explain $plan->buckets;
    my $h = hold( $plan, 'a' );
    is( $h->{bucket}, 'ambiguous', 'bucket ambiguous' );
    like( $h->{reason}, qr/level_id 'Expert' matches x\.level 1, 2 by name/, 'the reason names the field, the value and the ids' );
    like( $h->{reason}, qr/lookup \{"level_id":"id"\}/, 'and the way out' );
    like( hold( $plan, 'c' )->{reason}, qr/matches x\.level 4, 5 by name/, 'an archived record counts: the lookup reaches the archived ones' );
    my ($w) = grep { $_->{action} eq 'write' } @{ $plan->changes };
    is( $w->{vals}{level_id}, 3, 'the one match is taken' );
    is( $w->{id}, 2, 'for the row that named it' );

    # the id is the way out
    my $by_id = run_op( $f, 'core.import', model => 'x.person', key => ['name'], lookup => { level_id => 'id' },
        records => [ { name => 'Cat', level_id => '2' } ] );
    is_deeply( $by_id->buckets, { update => 1 }, 'the id of the one meant is not ambiguous' );

    # a key that is a many2one by an ambiguous name is held too
    my $keyed = run_op( $f, 'core.import', model => 'x.level', key => [ 'name', 'type_id' ], lookup => { type_id => 'name' },
        records => [ { name => 'Expert', type_id => 'Soft' }, { name => 'Expert', type_id => 'Nobody' } ] );
    is_deeply( $keyed->buckets, { unchanged => 1, unresolved => 1 }, 'a composite key with a many2one still matches' ) or diag explain $keyed->buckets;
}

# --- 4. a JSON true is a boolean ------------------------------------------------------------------------
{
    my $f = make_fake();
    my $T = JSON::PP::true;
    my $F = JSON::PP::false;
    my $plan = run_op( $f, 'core.import', model => 'x.person', key => ['name'], on_match => 'overwrite', records => [
        { key => 't',  values => { name => 'Cat', flag => $T } },
        { key => 'f',  values => { name => 'Bob', flag => $F } },
        { key => 'one', values => { name => 'Ann', flag => 1 } },
    ] );
    is_deeply( $plan->buckets, { update => 3 }, 'true, false and 1 are all booleans' ) or diag explain $plan->buckets;
    my %w = map { $_->{id} => $_->{vals}{flag} } grep { $_->{action} eq 'write' } @{ $plan->changes };
    ok( JSON::PP::is_bool( $w{3} ) && $w{3}, 'true is a boolean true' );
    ok( JSON::PP::is_bool( $w{2} ) && !$w{2}, 'false is a boolean false' );
    ok( JSON::PP::is_bool( $w{1} ) && $w{1}, '1 is a boolean true' );
    my $zero = run_op( $f, 'core.import', model => 'x.person', key => ['name'], on_match => 'overwrite', records => [ { name => 'Bob', flag => 0 } ] );
    my ($zw) = grep { $_->{action} eq 'write' } @{ $zero->changes };
    ok( JSON::PP::is_bool( $zw->{vals}{flag} ) && !$zw->{vals}{flag}, '0 is a boolean false' );
    ok( apply( $f, $plan )->ok, 'applied' );

    my $bad = run_op( $f, 'core.import', model => 'x.person', key => ['name'], records => [
        { key => 'c', values => { name => 'Cat', nick => $T } },
        { key => 'l', values => { name => 'Bob', nick => [ 'a', 'b' ] } },
        { key => 'o', values => { name => 'Ann', nick => { a => 1 } } },
        { key => 'i', values => { name => 'Cat', age => $F } },
        { key => 'w', values => { name => 'Cat', flag => 'maybe' } },
    ] );
    like( hold( $bad, 'c' )->{reason}, qr/nick: a boolean true where one char value is expected/, 'a true for a char names the type, not a list' );
    like( hold( $bad, 'l' )->{reason}, qr/nick: a list where one char value is expected/, 'a list names the type' );
    like( hold( $bad, 'o' )->{reason}, qr/nick: an object where one char value is expected/, 'an object is an object' );
    like( hold( $bad, 'i' )->{reason}, qr/age: a boolean false where one integer value is expected/, 'a false for an integer names integer' );
    like( hold( $bad, 'w' )->{reason}, qr/flag: 'maybe' is not a boolean/, 'a word that is no boolean is named' );
}

# --- 7. a date or a datetime is a key -------------------------------------------------------------------
{
    my $f = make_fake();
    my %p = ( model => 'x.attendance', key => [ 'person_id', 'check_in' ], lookup => { person_id => 'name' }, on_match => 'overwrite' );
    my $plan = run_op( $f, 'core.import', %p, records => [
        { key => 'same',   values => { person_id => 'Ann', check_in => '2026-10-16 08:00:00', note => 'in' } },
        { key => 'iso',    values => { person_id => 'Ann', check_in => '2026-10-17T08:00:00', note => 'changed' } },
        { key => 'new',    values => { person_id => 'Ann', check_in => '2026-10-18 08:00:00', note => 'new' } },
        { key => 'dup',    values => { person_id => 'Ann', check_in => '2026-10-18 08:00:00', note => 'again' } },
        { key => 'bad',    values => { person_id => 'Ann', check_in => 'tomorrow' } },
        { key => 'nokey',  values => { person_id => 'Ann', check_in => '' } },
    ] );
    is_deeply( $plan->buckets, { unchanged => 1, update => 1, create => 1, 'duplicate-in-source' => 1, invalid => 1, 'no-key' => 1 },
        'the datetime key matches the stored datetime, however the row spells it' ) or diag explain $plan->buckets;
    my ($u) = grep { $_->{action} eq 'write' } @{ $plan->changes };
    is( $u->{id}, 2, 'the T-separated row found the stored record' );
    my ($cr) = grep { $_->{action} eq 'create' } @{ $plan->changes };
    is( $cr->{vals}{check_in}, '2026-10-18 08:00:00', 'a new row is created with the stored form' );
    is_deeply( $cr->{unique_by}, { fields => [ 'person_id', 'check_in' ] }, 'and re-checked at apply by both parts' );
    like( hold( $plan, 'bad' )->{reason}, qr/check_in: 'tomorrow' is not a datetime/, 'a datetime that is not one is invalid' );
    ok( apply( $f, $plan )->ok, 'applied' );
    my $again = run_op( $f, 'core.import', %p, records => [
        { key => 'same', values => { person_id => 'Ann', check_in => '2026-10-16 08:00:00', note => 'in' } },
        { key => 'new',  values => { person_id => 'Ann', check_in => '2026-10-18 08:00:00', note => 'new' } },
    ] );
    is_deeply( $again->buckets, { unchanged => 2 }, 'a re-run recognises every row' ) or diag explain $again->buckets;

    my $day = run_op( $f, 'core.import', model => 'x.attendance', key => ['day'], on_match => 'overwrite', records => [
        { key => 'd1', values => { day => '2026-10-16', note => 'by day' } },
        { key => 'd9', values => { day => '2027-01-01', note => 'later' } },
    ] );
    is_deeply( $day->buckets, { update => 1, create => 1 }, 'a date alone is a key' ) or diag explain $day->buckets;
    my $e = caught { run_op( $f, 'core.import', model => 'x.person', key => ['score'], records => [] ) };
    like( "$e", qr/key field 'score' is float; a key is a char, integer, date, datetime or many2one field/, 'a float is still no key' );
}

done_testing;
