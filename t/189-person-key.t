#!/usr/bin/perl
use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Ops::Acting;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Trail;
use Odoo::Test::ActingFake;

# docs/specs/perf-51.md Q-4: the person of a key credential (login, name, partner) is read from res.users once, then kept in
# the cache directory beside the commercial partner: named by url, db and a digest of the key, for cache_ttl_version
# seconds; not kept when the read is refused; forgotten when the key's uid changes. The second process asks nothing.

my %K   = %Odoo::Test::ActingFake::KEY;
my $tmp = tempdir( CLEANUP => 1 );
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }

my $n   = 0;
my $now = 7_000_000;
sub ctx ( $fake, $dir, %o ) {
    $n++;
    my $cfg = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs$n", allow_writes => 1, approval => 'none',
        audit_log => "$tmp/audit$n.jsonl", audit_level => 'transaction', actor => 'caller', cache => 1, cache_dir => $dir, ( exists $o{ttl} ? ( cache_ttl_version => $o{ttl} ) : () ) );
    Odoo::Ops::Trail->reset;
    mkdir $cfg->get('runs_dir');
    return Odoo::Ops::Context->new( config => $cfg, credential => { login => $o{login} // 'alice@x.example', api_key => $o{key} // $K{'alice@x.example'} },
        transport => $fake, retries => [0], now => sub { $now }, cache_dir => $dir );
}
sub user_reads ($fake) { scalar grep { $_->[5] eq 'res.users' && $_->[6] =~ /\A(?:read|search_read)\z/ } @{ $fake->object_calls } }
sub files ($dir) { [ sort glob "$dir/person-key-*.json" ] }

# the first process asks; the second asks nothing
{
    my $dir = "$tmp/c1";
    my $f1  = Odoo::Test::ActingFake::world();
    my $p1  = Odoo::Ops::Acting->person( ctx( $f1, $dir ) );
    is( $p1->{login}, 'alice@x.example', 'the person is what Odoo answers' );
    is( user_reads($f1), 1, '... res.users read once' );
    my @f = @{ files($dir) };
    is( scalar @f, 1, '... and kept in the cache directory' );
    is( sprintf( '%04o', ( stat $f[0] )[2] & 07777 ), '0600', '... mode 0600' );
    my $text = slurp( $f[0] );
    unlike( $text, qr/KEY-/, '... with no key in the file' );
    my %all = map { $_ => slurp($_) } glob "$dir/*";
    ok( !( grep { /\Q$K{'alice@x.example'}\E/ } values %all ), '... nor in any file of the directory' );
    unlike( $f[0], qr/\Q$K{'alice@x.example'}\E/, '... nor in its name' );

    my $f2 = Odoo::Test::ActingFake::world();
    my $p2 = Odoo::Ops::Acting->person( ctx( $f2, $dir ) );
    is_deeply( $p2, $p1, 'a new process gets the same person' );
    is( user_reads($f2), 0, '... without asking res.users' );
    is( scalar( grep { $_->[5] eq 'res.partner' } @{ $f2->object_calls } ), 0, '... or the commercial partner' );

    # another key of the same login is another file: its own question
    $K{'alice@x.example#2'} = 'KEY-ALICE-ROTATED-0009';
    my $f3 = Odoo::Test::ActingFake::world();
    $f3->add_key( 'alice@x.example' => $K{'alice@x.example#2'} );
    my $p3 = Odoo::Ops::Acting->person( ctx( $f3, $dir, key => $K{'alice@x.example#2'} ) );
    is( user_reads($f3), 1, 'another key asks for itself: the file is named by a digest of the key' );
    is( scalar( @{ files($dir) } ), 2, '... and has a file of its own' );

    # past cache_ttl_version (300 s) it is asked again
    $now += 301;
    my $f4 = Odoo::Test::ActingFake::world();
    Odoo::Ops::Acting->person( ctx( $f4, $dir ) );
    is( user_reads($f4), 1, 'past cache_ttl_version it is asked again' );
    $now -= 301;
}

# a person Odoo refuses is not kept
{
    my $dir = "$tmp/c2";
    my $f   = Odoo::Test::ActingFake::world();
    $f->refuse_model( 'res.users', 'User', 'base.group_system' );
    my $e = caught { Odoo::Ops::Acting->person( ctx( $f, $dir ) ) };
    ok( $e, 'a refused read of res.users is refused' );
    is( $e && $e->can('code') ? $e->code : '', 'no-person', '... as no-person' );
    is( scalar( @{ files($dir) } ), 0, '... and nothing is kept' );
}

# a user with no partner is no person and is not kept
{
    my $dir = "$tmp/c3";
    my $f   = Odoo::Test::ActingFake::world();
    $f->{data}{'res.users'}{7}{partner_id} = 0;
    my $e = caught { Odoo::Ops::Acting->person( ctx( $f, $dir ) ) };
    ok( $e, 'a user with no partner is refused' );
    is( scalar( @{ files($dir) } ), 0, '... and nothing is kept' );
}

# the key's uid changes: what was kept is forgotten
{
    my $dir = "$tmp/c4";
    my $f1  = Odoo::Test::ActingFake::world();
    Odoo::Ops::Acting->person( ctx( $f1, $dir ) );
    my ($file) = @{ files($dir) };
    my $kept = JSON::PP->new->decode( slurp($file) );
    $kept->{uid} = 99;    # the file now belongs to another uid than the one Odoo answers for this key
    $kept->{login} = 'someone@else.example';
    open my $fh, '>', $file or die;
    print {$fh} JSON::PP->new->encode($kept);
    close $fh;
    chmod 0600, $file;
    my $f2 = Odoo::Test::ActingFake::world();
    my $p  = Odoo::Ops::Acting->person( ctx( $f2, $dir ) );
    is( user_reads($f2), 1, 'a file kept for another uid is not used: res.users is read' );
    is( $p->{login}, 'alice@x.example', '... and the answer is Odoo\'s, not the file\'s' );
    is( JSON::PP->new->decode( slurp($file) )->{uid}, 7, '... and the file now holds the uid Odoo answers for' );

    # forgotten, not only skipped: with the file's uid wrong and the read refused, no file is left behind
    $kept->{uid} = 99;
    open $fh, '>', $file or die;
    print {$fh} JSON::PP->new->encode($kept);
    close $fh;
    chmod 0600, $file;
    my $f3 = Odoo::Test::ActingFake::world();
    $f3->refuse_model( 'res.users', 'User', 'base.group_system' );
    caught { Odoo::Ops::Acting->person( ctx( $f3, $dir ) ) };
    ok( !-e $file, 'a file kept for another uid is forgotten' );
}

# cache_ttl_version = 0 keeps nothing; cache = 0 neither
{
    my $dir = "$tmp/c5";
    my $f   = Odoo::Test::ActingFake::world();
    Odoo::Ops::Acting->person( ctx( $f, $dir, ttl => 0 ) );
    is( scalar( @{ files($dir) } ), 0, 'cache_ttl_version = 0 keeps nothing' );
}

done_testing;
