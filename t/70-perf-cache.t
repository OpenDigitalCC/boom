use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use JSON::PP ();
use Digest::SHA ();
use lib 't/lib';

use Odoo::Cache;
use Odoo::Client;
use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Test::FakeOdoo;

# docs/specs/perf-1.md offline: the lazy registry and its index, the remembered uid, the kept version and
# fields_get, the files' modes and contents, and cache = 0.

sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub mode_of ($path) { sprintf '%04o', ( stat $path )[2] & 0777 }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
my $tmp = tempdir( CLEANUP => 1 );
local $ENV{XDG_CACHE_HOME} = "$tmp/xdg";

# ---- Q1: the registry -----------------------------------------------------------------------------------------
{
    my $idx = JSON::PP->new->decode( slurp('lib/Odoo/Ops/registry-index.json') );
    my %want = map { $_ => 1 } Odoo::Ops::Registry->default_namespaces;
    is_deeply( [ sort keys %{ $idx->{namespaces} } ], [ sort keys %want ], 'the shipped index covers each default namespace' );
    for my $ns ( sort keys %want ) {
        my $now = Odoo::Ops::Registry->scan_namespace($ns);
        is_deeply( $idx->{namespaces}{$ns}{ops}, $now, "the shipped index of $ns agrees with the modules (scripts/build-registry-index.pl)" );
        is( $idx->{namespaces}{$ns}{files}, Odoo::Ops::Registry->_names_of($ns), "... and with their file names" );
    }

    my $probe = sub ($code) {
        my $out = qx($^X -Ilib -e 'use Odoo::Ops::Registry; my \$r = Odoo::Ops::Registry->new; $code' 2>&1);
        return $out;
    };
    like( $probe->(q{ print scalar(my @n = $r->names), " ", ( $INC{"Odoo/Ops/Core/Doctor.pm"} ? "loaded" : "not loaded" ) }),
        qr/^\d{2,} not loaded$/, 'names are known with no operation module loaded' );
    like( $probe->(q{ my $c = $r->class_for("core.doctor"); print $c, " ", join ",", grep { m{Odoo/Ops/(?:Core|CRM|Stock)/} } sort keys %INC }),
        qr{^Odoo::Ops::Core::Doctor Odoo/Ops/Core/Doctor\.pm$}, 'class_for loads that one module' );
    unlike( $probe->(q{ $r->class_for("crm.export") }), qr/scanning/, 'a name in the index says nothing on stderr' );

    # a namespace the shipped index does not cover: scanned once, kept 0600, used without loading its modules
    my $lib = "$tmp/lib/Pf/Ops";
    make_path($lib);
    my $mod = sub ($file, $name) {
        open my $fh, '>', "$lib/$file.pm" or die;
        print {$fh} "package Pf::Ops::$file; use parent 'Odoo::Ops::Operation'; sub op_name { '$name' } sub summary { 's' } sub pack { undef }\n"
            . "sub params { +{} } sub read_scope { +{} } sub write_scope { +{} } sub report { +{} }\n1;\n";
        close $fh;
    };
    $mod->( 'Alpha', 'pf.alpha' );
    local @INC = ( "$tmp/lib", @INC );
    my $reg = Odoo::Ops::Registry->new( namespaces => ['Pf::Ops'] );
    is_deeply( [ $reg->names ], ['pf.alpha'], 'a namespace outside the shipped index is scanned' );
    my $kept = "$tmp/xdg/oom/registry-index.json";
    ok( -f $kept, '... and its index kept in the cache directory' );
    is( mode_of($kept), '0600', '... mode 0600' );
    is( mode_of("$tmp/xdg/oom"), '0700', '... in a directory of mode 0700' );
    unlike( slurp($kept), qr/pf\.alpha.*pf\.alpha/s, 'the kept index lists a name once' );
    delete $INC{'Pf/Ops/Alpha.pm'};
    my $reg2 = Odoo::Ops::Registry->new( namespaces => ['Pf::Ops'] );
    is_deeply( [ $reg2->names ], ['pf.alpha'], 'a second registry reads the kept index' );
    ok( !$INC{'Pf/Ops/Alpha.pm'}, '... without loading the module' );
    is( $reg2->class_for('pf.alpha'), 'Pf::Ops::Alpha', '... and loads it when asked' );
    # a module added is seen at once
    $mod->( 'Beta', 'pf.beta' );
    is_deeply( [ Odoo::Ops::Registry->new( namespaces => ['Pf::Ops'] )->names ], [ 'pf.alpha', 'pf.beta' ], 'a module added is seen' );
    # two claiming one name is an error
    $mod->( 'Gamma', 'pf.alpha' );
    my $e = caught { Odoo::Ops::Registry->new( namespaces => ['Pf::Ops'] ) };
    like( "$e", qr/operation 'pf\.alpha' claimed by both/, 'two modules claiming one name are refused' );
    unlink "$lib/Gamma.pm";

    # a name the index lacks: a full scan, said once on stderr
    my $stale = JSON::PP->new->utf8->canonical->decode( slurp($kept) );
    delete $stale->{'Pf::Ops'}{ops}{'pf.beta'};
    open my $w, '>', $kept or die;
    print {$w} JSON::PP->new->utf8->encode($stale);
    close $w;
    chmod 0600, $kept;
    my $reg3 = Odoo::Ops::Registry->new( namespaces => ['Pf::Ops'] );
    is_deeply( [ $reg3->names ], ['pf.alpha'], 'the index as kept lacks pf.beta' );
    my $err = '';
    {
        open my $save, '>&', \*STDERR or die;
        close STDERR;
        open STDERR, '>', \$err or die;
        is( $reg3->class_for('pf.beta'), 'Pf::Ops::Beta', 'a name missing from the index is found by a full scan' );
        my $none = caught { $reg3->class_for('pf.nope') };
        like( "$none", qr/no operation 'pf\.nope' \(known: .*pf\.beta/, '... and a name nothing holds is refused as before' );
        close STDERR;
        open STDERR, '>&', $save or die;
    }
    is( scalar( () = $err =~ /scanning every namespace/g ), 1, '... said once on stderr' );
}

# ---- fake server for the client tests ------------------------------------------------------------------------------
my $KEY = 'KEY-VALUE-NEVER-STORED-9f3a';
sub fake (%o) {
    my $f = Odoo::Test::FakeOdoo->new(
        series  => 16,
        secrets => { tester => 'pw' },
        fields  => { 'res.users' => { login => { type => 'char', string => 'Login', store => 1 } }, 'res.partner' => { name => { type => 'char', string => 'Name', store => 1 }, email => { type => 'char', string => 'Email', store => 1 } } },
        records => {
            'res.users'   => [ { id => 2, login => 'tester', name => 'Tester', partner_id => 8 }, { id => 5, login => 'other', name => 'Other' } ],
            'res.partner' => [ { id => 8, name => 'DISTINCTIVE-FIELD-VALUE', email => 'e@x.example' } ],
        },
        methods => {
            # ir.model.fields as the cache reads it: the newest row, the number of rows, the newest dated row
            ( exists $o{wd} ? (
                'ir.model.fields.search_read' => sub ($fk, $a, $kw) {
                    die Odoo::Error->new( kind => 'fault', fault_class => 'odoo.exceptions.AccessError', message => 'no ir.model.fields for you' ) if $o{wd} eq 'denied';
                    return [ { id => $o{maxid} // 900, write_date => 0 } ] if $kw->{order} =~ /^id desc/;
                    return $o{wd} eq 'none' ? [] : [ { id => 1, write_date => $o{wd} } ] },
                'ir.model.fields.search_count' => sub ($fk, $a, $kw) { $o{count} // 500 },
            ) : () ),
            %{ $o{methods} // {} },
        },
    );
    $f->add_key( tester => $KEY );
    return $f;
}
sub client ($fake, $dir, %o) {
    return Odoo::Client->new( url => 'https://odoo.example', db => 'd', login => 'tester', api_key => $o{key} // $KEY,
        transport => $fake, retries => [0], cache => Odoo::Cache->new( dir => $dir ), cache_ttl_fields_stamp => 0, %o{ grep { $_ ne 'key' } keys %o } );
}
sub n ($fake, $m) { scalar grep { $_->[1] eq 'authenticate' && $m eq 'authenticate' || $_->[1] eq 'version' && $m eq 'version' } @{ $fake->calls } }
sub count_fields_get ($fake) { scalar grep { $_->[1] eq 'execute_kw' && $_->[6] eq 'fields_get' } @{ $fake->calls } }

# ---- Q2: the remembered uid ---------------------------------------------------------------------------------------
{
    my $dir  = "$tmp/uid";
    my $fake = fake();
    my $c1   = client( $fake, $dir );
    is( $c1->uid, 2, 'the first client authenticates' );
    is( n( $fake, 'authenticate' ), 1, '... once' );
    my $file = "$dir/uid.json";
    ok( -f $file, 'the uid is kept' );
    is( mode_of($file), '0600', '... 0600' );
    my $text = slurp($file);
    unlike( $text, qr/\Q$KEY\E/, 'the file does not hold the key' );
    unlike( $text, qr/\Q@{[ Digest::SHA::sha256_hex($KEY) ]}\E/, '... nor its digest' );
    unlike( $text, qr/\bpw\b/, '... nor the password' );

    my $fake2 = fake();
    my $c2    = client( $fake2, $dir );
    is( scalar @{ $c2->model('res.partner')->search_read( [], ['name'] ) }, 1, 'a new client reads' );
    is( n( $fake2, 'authenticate' ), 0, '... with no authenticate: the remembered uid is used' );
    is( $fake2->object_calls('search_read')->[0][3] // $fake2->object_calls('search_read')->[0][4], 2, '... and it is the uid the call carried' );

    # the uid is wrong now (the user was replaced): one authenticate, the file rewritten, the call made again
    my $kept = JSON::PP->new->utf8->decode($text);
    $_->{uid} = 99 for values %$kept;
    open my $w, '>', $file or die;
    print {$w} JSON::PP->new->utf8->encode($kept);
    close $w;
    chmod 0600, $file;
    my $seen = 0;
    my $fake3 = fake( methods => { 'res.partner.search_read' => sub ($fk, $a, $kw) {
        die Odoo::Error->new( kind => 'fault', fault_class => 'odoo.exceptions.AccessDenied', message => 'Access Denied' ) if $fk->{caller_uid} == 99;
        $seen++;
        return [ { id => 8, name => 'x' } ] } } );
    my $c3 = client( $fake3, $dir );
    my $rows = $c3->model('res.partner')->search_read( [], ['name'] );
    is( scalar @$rows, 1, 'a call refused for a wrong remembered uid is retried and answers' );
    is( n( $fake3, 'authenticate' ), 1, '... after exactly one authenticate' );
    is( $seen, 1, '... and made once more, not more' );
    like( slurp($file), qr/"uid":2/, '... the file holds the uid Odoo gave' );
    $c3->model('res.partner')->search_read( [], ['name'] );
    is( n( $fake3, 'authenticate' ), 1, '... and the next call authenticates no more' );

    # a refusal that is the call's own (the same uid comes back): raised as Odoo gave it, the call made once
    my $calls = 0;
    my $fake3b = fake( methods => { 'res.partner.read' => sub ($fk, $a, $kw) {
        $calls++;
        die Odoo::Error->new( kind => 'fault', fault_class => 'odoo.exceptions.MissingError', message => 'Record does not exist' ) } } );
    my $c3b = client( $fake3b, $dir );
    my $own = caught { $c3b->model('res.partner')->read( [77], ['name'] ) };
    like( $own, qr/Record does not exist/, 'a refusal that was the call\'s own is raised as it came' );
    is( n( $fake3b, 'authenticate' ), 1, '... after one authenticate that gave the same uid' );
    is( $calls, 1, '... and the call was not made again' );

    # a key Odoo no longer accepts: the retry's authenticate is refused, in Odoo's words
    my $revoked = 0;
    my $fake4 = fake( methods => { 'res.partner.search_read' => sub ($fk, $a, $kw) {
        die Odoo::Error->new( kind => 'fault', fault_class => 'odoo.exceptions.AccessDenied', message => 'Access Denied' ) if $revoked;
        return [] } } );
    $revoked = 1;
    delete $fake4->{keys}{tester}{$KEY};
    my $c4 = client( $fake4, $dir );
    my $err = caught { $c4->model('res.partner')->search_read( [], ['name'] ) };
    ok( ref $err && $err->is_invalid_credential, 'a key revoked since is refused' ) or diag $err;
    like( $err->message, qr/authentication failed for 'tester' on 'd'/, '... by authenticate, naming the login' );
    unlike( slurp($file), qr/"uid":2/, '... and the uid is no longer remembered' );

    # a wrong key is refused though a uid is remembered for the right one
    my $fake5 = fake();
    my $c5 = client( $fake5, $dir );
    $c5->uid;    # remember again
    my $fake6 = fake();
    my $bad = caught { client( $fake6, $dir, key => 'WRONG-KEY-VALUE' )->uid };
    ok( ref $bad && $bad->is_invalid_credential, 'a wrong key is refused' ) or diag $bad;
    is( n( $fake6, 'authenticate' ), 1, '... by authenticate' );
    unlike( $bad->message . $bad->fix, qr/WRONG-KEY-VALUE/, '... with the key in no word of it' );

    # a cache owned by someone else, or open to others, is not read
    chmod 0644, $file;
    my $fake7 = fake();
    client( $fake7, $dir )->uid;
    is( n( $fake7, 'authenticate' ), 1, 'a cache file open to group or other is not read' );
    is( mode_of($file), '0600', '... and is written again 0600' );

    # another login or database does not share the uid
    my $fake8 = fake();
    Odoo::Client->new( url => 'https://odoo.example', db => 'other-db', login => 'tester', api_key => $KEY, transport => $fake8, retries => [0],
        cache => Odoo::Cache->new( dir => $dir ) )->uid;
    is( n( $fake8, 'authenticate' ), 1, 'another database authenticates for itself' );
}

# ---- Q3: the version ------------------------------------------------------------------------------------------------
{
    my $dir = "$tmp/ver";
    my $t   = 1000;
    my $fake = fake();
    my $c = client( $fake, $dir, now => sub { $t } );
    is( $c->server_series, 16, 'the series is read' );
    is( n( $fake, 'version' ), 1, '... from the server' );
    like( slurp("$dir/version.json"), qr/server_version/, 'the version is kept' );
    is( mode_of("$dir/version.json"), '0600', '... 0600' );
    $t += 100;
    my $fake2 = fake();
    is( client( $fake2, $dir, now => sub { $t } )->server_series, 16, 'a new client within the life uses it' );
    is( n( $fake2, 'version' ), 0, '... without asking' );
    $t += 250;
    my $fake3 = fake();
    client( $fake3, $dir, now => sub { $t } )->server_series;
    is( n( $fake3, 'version' ), 1, 'past the life (300 s) it asks again' );
    my $fake4 = fake();
    client( $fake4, $dir, now => sub { $t } )->version( fresh => 1 );
    is( n( $fake4, 'version' ), 1, 'fresh => 1 always asks' );
    my $fake5 = fake();
    client( $fake5, $dir, now => sub { $t }, cache_ttl_version => 0 )->server_series;
    is( n( $fake5, 'version' ), 1, 'a life of 0 keeps nothing' );
}

# ---- Q3: fields_get ---------------------------------------------------------------------------------------------------
{
    my $dir = "$tmp/fld";
    my $fake = fake( wd => '2026-10-01 10:00:00' );
    my $f1 = client( $fake, $dir )->model('res.partner')->fields;
    ok( $f1->{name}, 'fields are read' );
    is( count_fields_get($fake), 1, '... from the server' );
    my ($file) = glob "$dir/fields-res.partner-*.json";
    ok( $file, 'and kept' );
    is( mode_of($file), '0600', '... 0600' );
    my $text = slurp($file);
    unlike( $text, qr/DISTINCTIVE-FIELD-VALUE|e\@x\.example/, 'the file holds definitions, no value of a record' );
    unlike( $text, qr/\Q$KEY\E|\bpw\b/, '... no key or password' );

    my $fake2 = fake( wd => '2026-10-01 10:00:00' );
    my $c2 = client( $fake2, $dir );
    is_deeply( $c2->model('res.partner')->fields, $f1, 'a new client has the same fields' );
    is( count_fields_get($fake2), 0, '... without fields_get' );
    my $stamps = grep { $_->[6] eq 'search_read' } @{ $fake2->object_calls };
    is( $stamps, 2, '... after cheap reads of ir.model.fields (the newest row and the newest date, and a count)' );
    $c2->model('res.partner')->fields;
    is( scalar( grep { $_->[6] eq 'search_read' } @{ $fake2->object_calls } ), 2, '... checked once per process' );
    $c2->model('res.users')->fields;
    is( scalar( grep { $_->[6] eq 'search_read' } @{ $fake2->object_calls } ), 2, '... for every model together: not a set of reads for each' );

    my $fake3 = fake( wd => '2026-10-02 09:00:00' );
    client( $fake3, $dir )->model('res.partner')->fields;
    is( count_fields_get($fake3), 1, 'when the write date moves the fields are read again' );
    like( slurp($file), qr/2026-10-02 09:00:00/, '... and kept at the new date' );

    # a field made (a newer row), a module uninstalled (fewer rows): the fields are read again each time
    my $fake6 = fake( wd => '2026-10-02 09:00:00', maxid => 901 );
    client( $fake6, $dir )->model('res.partner')->fields;
    is( count_fields_get($fake6), 1, 'a newer row in ir.model.fields refills' );
    my $fake7 = fake( wd => '2026-10-02 09:00:00', maxid => 901, count => 480 );
    client( $fake7, $dir )->model('res.partner')->fields;
    is( count_fields_get($fake7), 1, 'fewer rows refill (an uninstall moves no date)' );
    my $fake8 = fake( wd => '2026-10-02 09:00:00', maxid => 901, count => 480 );
    client( $fake8, $dir )->model('res.partner')->fields;
    is( count_fields_get($fake8), 0, '... and the same state is used again' );
    # a server whose field rows carry no write_date at all (Odoo 16's) still works on the other two
    my $fake9 = fake( wd => 'none' );
    my $dir9 = "$tmp/fld9";
    client( $fake9, $dir9 )->model('res.partner')->fields;
    my $fake10 = fake( wd => 'none' );
    client( $fake10, $dir9 )->model('res.partner')->fields;
    is( count_fields_get($fake10), 0, 'rows with no write_date are kept by their number and newest id' );

    my $fake4 = fake( wd => 'denied' );
    my $dir4 = "$tmp/fld4";
    client( $fake4, $dir4, cache_ttl_fields_unstamped => 0 )->model('res.partner')->fields;
    client( $fake4, $dir4, cache_ttl_fields_unstamped => 0 )->model('res.partner')->fields;
    is( count_fields_get($fake4), 2, 'a login that may not read ir.model.fields keeps nothing with cache_ttl_fields_unstamped = 0: read each time' );
    ok( !glob("$dir4/fields-res.partner-*"), '... and no file' );

    # another login does not share the file
    my $fake5 = fake( wd => '2026-10-02 09:00:00' );
    $fake5->add_key( other => 'k2' );
    Odoo::Client->new( url => 'https://odoo.example', db => 'd', login => 'other', api_key => 'k2', transport => $fake5, retries => [0],
        cache => Odoo::Cache->new( dir => $dir ) )->model('res.partner')->fields;
    is( count_fields_get($fake5), 1, 'another login has its own file' );
    is( scalar( () = glob "$dir/fields-res.partner-*.json" ), 2, '... two files' );
}

# ---- config: cache, cache_dir, cache_ttl_version; cache = 0 ---------------------------------------------------------
{
    my %base = ( url => 'https://odoo.example', db => 'd', login => 'tester' );
    my $c = Odoo::Ops::Config->new(%base);
    ok( $c->cache_enabled, 'the cache is on by default' );
    is( $c->cache_ttl_version, 300, '... with a version life of 300 s' );
    ok( !Odoo::Ops::Config->new( %base, cache => 0 )->cache_enabled, 'cache = 0 turns it off' );
    like( caught { Odoo::Ops::Config->new( %base, cache => 'yes' ) }, qr/cache must be 0 or 1/, 'a cache that is not 0 or 1 is refused' );
    like( caught { Odoo::Ops::Config->new( %base, cache_ttl_version => 'soon' ) }, qr/cache_ttl_version must be a whole number/, '... and a life that is not a number' );

    my $dir = "$tmp/ctx";
    for my $on ( 1, 0 ) {
        my $fake = fake();
        my $ctx = Odoo::Ops::Context->new(
            config     => Odoo::Ops::Config->new( %base, cache => $on, runs_dir => "$tmp/runs" ),
            credential => { login => 'tester', api_key => $KEY },
            transport  => $fake,
            cache_dir  => $dir . $on,
        );
        $ctx->client->uid;
        $ctx->client->server_series;
        is( -d "$dir$on" ? 1 : 0, $on, $on ? 'with cache on a context keeps uid and version' : 'with cache = 0 nothing is written' );
        is( defined $ctx->cache ? 1 : 0, $on, '... the context says which' );
    }
    my $plain = Odoo::Ops::Context->new( config => Odoo::Ops::Config->new( %base, runs_dir => "$tmp/runs" ),
        credential => { login => 'tester', api_key => $KEY }, transport => fake() );
    ok( !defined $plain->cache, 'a context given a transport remembers nothing unless told where' );
}

# ---- a resident program lends the state of ir.model.fields from one client to the next (oomd) ----------------------------
{
    my $dir = "$tmp/mem";
    my $now = 1_000_000;
    my %mem;
    my $reads = sub ($fake) { scalar grep { $_->[6] eq 'search_read' } @{ $fake->object_calls } };
    my $f1 = fake( wd => '2026-10-01 10:00:00' );
    client( $f1, $dir, stamp_memory => \%mem, now => sub { $now } )->model('res.partner')->fields;
    is( $reads->($f1), 2, 'the first client reads the state of ir.model.fields (the newest row and the newest date)' );
    my $f2 = fake( wd => '2026-10-01 10:00:00' );
    my $c2 = client( $f2, $dir, stamp_memory => \%mem, now => sub { $now + 10 } );
    $c2->model('res.partner')->fields;
    is( $reads->($f2), 0, 'the next client, within cache_ttl_version, reads none: the memory is lent' );
    is( count_fields_get($f2), 0, '... and the fields come from the cache directory' );
    my $f3 = fake( wd => '2026-10-01 10:00:00' );
    client( $f3, $dir, stamp_memory => \%mem, now => sub { $now + 400 } )->model('res.partner')->fields;
    is( $reads->($f3), 2, 'after cache_ttl_version seconds (300) it is read again' );
    my $f4 = fake( wd => '2026-10-01 10:00:00' );
    client( $f4, $dir, stamp_memory => \%mem, now => sub { $now + 401 }, cache_ttl_version => 0 )->model('res.partner')->fields;
    is( $reads->($f4), 2, 'with cache_ttl_version = 0 it is read for every client' );
    my $f5 = fake( wd => '2026-10-01 10:00:00' );
    client( $f5, $dir, now => sub { $now + 402 } )->model('res.partner')->fields;
    is( $reads->($f5), 2, 'a client given no memory reads it, as before' );
    is_deeply( [ sort keys %mem ], ['tester'], 'the memory is kept per login' );
    unlike( JSON::PP->new->encode( \%mem ), qr/\Q$KEY\E|DISTINCTIVE/, '... and holds no key and no value' );
}

# ---- doctor names the directory and the files, never what is in them ----------------------------------------------------
{
    require Odoo::Ops::Core::Doctor;
    my $dir = "$tmp/doc";
    client( fake(), $dir )->uid;
    my $r = Odoo::Ops::Core::Doctor->_cache_check( Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', cache_dir => $dir ) );
    is( $r->{status}, 'info', 'doctor reports the cache directory' );
    like( $r->{detail}, qr/\Q$dir\E, mode 0700; holds uid\.json \(0600\)/, '... its mode and the file names' );
    unlike( $r->{detail}, qr/"uid"|\b2\b.*tester/, '... and none of what they hold' );
    my $off = Odoo::Ops::Core::Doctor->_cache_check( Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', cache => 0 ) );
    like( $off->{detail}, qr/cache = 0/, 'cache = 0 is said' );
    chmod 0755, $dir;
    is( Odoo::Ops::Core::Doctor->_cache_check( Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', cache_dir => $dir ) )->{status},
        'warn', 'a directory open to others warns' );
}

done_testing;
