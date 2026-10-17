use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Find ();
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Client;
use Odoo::Error;
use Odoo::Tools::Accounts;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Trail;
use Odoo::Test::AccountsFixture qw(make_instance ctx_for);

# docs/specs/keys-1.md offline: an API key given in memory (never printed, journalled or audited, the audit's login is that
# person), core.whoami's credential and keys block (values absent), the credential fault's fix line, and what oom-accounts
# probe reads when a key is refused.

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub lines ($path) { return map { JSON::PP->new->decode($_) } split /\n/, slurp($path) }
sub tree ($dir) { my @f; File::Find::find( { wanted => sub { push @f, $File::Find::name if -f }, no_chdir => 1 }, $dir ); return @f }

# ---- the credential fault names what reads the cause --------------------------------------------------------------
{
    my $e = Odoo::Error->new( kind => 'fault', fault_class => 'odoo.exceptions.AccessDenied', message => 'Access Denied' );
    ok( $e->is_invalid_credential, 'AccessDenied is a credential fault' );
    like( $e->fix, qr/oom-accounts probe/, 'its fix names oom-accounts probe' );
    like( $e->fix, qr/archived/, '... and what it reads: the login archived, the key expired' );
    like( $e->fix, qr/expired/, '... the key expired' );
    is( $e->message, 'Access Denied', 'the message stays what Odoo said' );
    my $own = Odoo::Error->new( kind => 'fault', fault_class => 'odoo.exceptions.AccessDenied', message => 'x', fix => 'a caller\'s own line' );
    is( $own->fix, 'a caller\'s own line', 'a fix a caller set stands' );
    ok( !defined Odoo::Error->new( kind => 'fault', fault_class => 'odoo.exceptions.UserError', message => 'x' )->fix, 'a fault that is not a refusal of credentials has none' );
    ok( !defined Odoo::Error->new( kind => 'transport', message => 'x' )->fix, '... nor a transport error' );

    # a login call Odoo answers with false: the same fault, with the same fix, and the key in no word of it
    my $fake = make_instance(16);
    my $c = Odoo::Client->new( url => 'https://odoo.example', db => 'd', login => 'tester', api_key => 'WRONG-KEY-VALUE', transport => $fake, retries => [0] );
    my $f = caught { $c->uid };
    ok( ref $f && $f->is_invalid_credential, 'a refused key at the login call is a credential fault' ) or diag $f;
    like( $f->message, qr/authentication failed for 'tester' on 'd'/, 'its message names the login and the database' );
    like( $f->fix, qr/oom-accounts probe/, 'with the fix line' );
    unlike( $f->message . $f->fix, qr/WRONG-KEY-VALUE/, 'the key is in neither' );
}

# ---- a key in memory ---------------------------------------------------------------------------------------------------
for my $series ( 16, 19 ) {
    subtest "key in memory on $series" => sub {
        my $tmp  = tempdir( CLEANUP => 1 );
        my $fake = make_instance($series);
        my $g    = $series >= 19 ? 'group_ids' : 'groups_id';
        $fake->insert( 'res.users', { id => 40, login => 'bob@acme.example', name => 'Bob', share => 0, $g => [ 10 ], partner_id => 8 } );
        $fake->{keys}{'bob@acme.example'}{'BOB-SECRET-KEY-0123456789'} = 1;
        my $audit = "$tmp/audit.jsonl";
        Odoo::Ops::Trail->reset;
        my $cfg = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", audit_log => $audit,
            audit_level => 'transaction', actor => 'caller' );
        my $ctx = Odoo::Ops::Context->new( config => $cfg, credential => { login => 'bob@acme.example', api_key => 'BOB-SECRET-KEY-0123456789' },
            transport => $fake, retries => [0] );
        is( $ctx->credential_kind, 'api_key', 'credential_kind: api_key' );
        my $dir = $ctx->run_dir('core.whoami');
        my $who = Odoo::Ops::Registry->new->class_for('core.whoami')->new( ctx => $ctx )->run;
        is( $who->{login}, 'bob@acme.example', 'core.whoami is the person whose key it holds' );
        is( $who->{credential}, 'api_key', 'core.whoami says api_key' );
        my @l = lines($audit);
        ok( scalar(@l) >= 2, 'the audit has lines (' . scalar(@l) . ')' );
        is( scalar( grep { ( $_->{login} // '' ) ne 'bob@acme.example' } @l ), 0, 'the login of every audit line is that person, not the config\'s' );
        my $blob = join "\n", map { slurp($_) } grep { -f } tree($tmp);
        unlike( $blob, qr/BOB-SECRET-KEY/, 'the key is in no file: audit, run folder, journal' );
        unlike( JSON::PP->new->canonical->encode($who), qr/BOB-SECRET-KEY/, 'nor in the report' );

        # without a credential given, the config's login stands
        Odoo::Ops::Trail->reset;
        my $plain = ctx_for( $fake, "$tmp/runs2", audit_log => "$tmp/audit2.jsonl", audit_level => 'transaction' );
        Odoo::Ops::Registry->new->class_for('core.whoami')->new( ctx => $plain )->run;
        is( scalar( grep { ( $_->{login} // '' ) ne 'tester' } lines("$tmp/audit2.jsonl") ), 0, 'with no credential given the config\'s login is the audit\'s' );
        Odoo::Ops::Trail->reset;
    };
}

# ---- core.whoami: the credential and the login's own keys ----------------------------------------------------------------
for my $series ( 16, 18, 19 ) {
    subtest "whoami keys on $series" => sub {
        my $tmp  = tempdir( CLEANUP => 1 );
        my $fake = make_instance($series);
        my $ctx  = ctx_for( $fake, "$tmp/runs" );
        $fake->insert( 'res.users.apikeys', { name => 'first', user_id => 2, scope => '', create_date => '2026-10-01 09:00:00', ( $series >= 18 ? ( expiration_date => '2026-12-01 00:00:00' ) : () ) } );
        $fake->insert( 'res.users.apikeys', { name => 'second', user_id => 2, scope => 'rpc', create_date => '2026-10-02 09:00:00', ( $series >= 18 ? ( expiration_date => '' ) : () ) } );
        $fake->insert( 'res.users.apikeys', { name => 'someone else', user_id => 99, scope => '', create_date => '2026-10-03 09:00:00' } );
        $fake->{data}{'res.users.apikeys'}{$_}{key} = 'HASHED-VALUE-NOBODY-READS' for keys %{ $fake->{data}{'res.users.apikeys'} };
        my $out = Odoo::Ops::Registry->new->class_for('core.whoami')->new( ctx => $ctx )->run;
        is( $out->{credential}, 'api_key', 'credential: api_key' );
        is( $out->{keys_readable}, 1, 'keys_readable 1' );
        is_deeply( [ map { $_->{name} } @{ $out->{keys} } ], [ 'first', 'second' ], 'the login\'s own keys, oldest first, no one else\'s' );
        is( $out->{keys}[0]{scope}, undef, 'a key for any RPC has scope undef' );
        is( $out->{keys}[1]{scope}, 'rpc', 'a scoped key names its scope' );
        is( $out->{keys}[0]{create_date}, '2026-10-01 09:00:00', 'the creation date' );
        if ( $series >= 18 ) {
            is( $out->{keys}[0]{expiration_date}, '2026-12-01 00:00:00', 'the expiry where the series has one' );
            is( $out->{keys}[1]{expiration_date}, undef, 'a key with none: undef' );
        }
        else { ok( !exists $out->{keys}[0]{expiration_date}, 'no expiration_date key on a series that has none' ) }
        my $json = JSON::PP->new->canonical->encode($out);
        unlike( $json, qr/HASHED-VALUE/, 'no key value, hashed or not' );
        is_deeply( [ sort keys %{ $out->{keys}[0] } ], [ sort qw(name scope create_date), ( $series >= 18 ? ('expiration_date') : () ) ], 'a key row carries those fields only' );

        $fake->{fail}{'res.users.apikeys.search_read'} = Odoo::Error->new( kind => 'fault', message => 'not allowed', fault_class => 'odoo.exceptions.AccessError' );
        my $no = Odoo::Ops::Registry->new->class_for('core.whoami')->new( ctx => $ctx )->run;
        is( $no->{keys_readable}, 0, 'where Odoo refuses the read: keys_readable 0' );
        is_deeply( $no->{keys}, [], '... and no keys' );
        is( $no->{login}, 'tester', '... and the rest of the report stands' );
        $fake->{fail}{'res.users.apikeys.search_read'} = Odoo::Error->new( kind => 'fault', message => 'boom', fault_class => 'odoo.exceptions.UserError' );
        like( '' . caught { Odoo::Ops::Registry->new->class_for('core.whoami')->new( ctx => $ctx )->run }, qr/boom/, 'any other fault still dies' );
    };
}

# ---- probe says what it can read of a refused key ----------------------------------------------------------------------------
for my $series ( 16, 19 ) {
    subtest "probe on $series" => sub {
        my $tmp  = tempdir( CLEANUP => 1 );
        my $runs = "$tmp/runs";
        my $fake = make_instance($series);
        my $spec = {
            secrets_dir => "$tmp/secrets",
            accounts    => [ { login => 'conn@oom.example', name => 'Connection', groups => ['sales_team.group_sale_salesman'], password => 'generate',
                               api_key => { name => 'conn key', duration => 90 } } ],
        };
        my ( $out, $err ) = ( '', '' );
        my $refused = 0;
        my $new = sub (%o) {
            $out = $err = '';
            open my $oh, '>', \$out or die;
            open my $eh, '>', \$err or die;
            return Odoo::Tools::Accounts->new(
                spec => Odoo::Tools::Accounts->check_spec($spec), config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester' ),
                context => sub { ctx_for( $fake, $runs ) }, out => $oh, err => $eh,
                client_for => sub ( $login, $kf ) {
                    Odoo::Client->new( url => 'https://odoo.example', db => 'd', login => $login, ( $refused ? ( api_key => 'REFUSED-KEY' ) : ( api_key_file => $kf ) ),
                        transport => $fake, retries => [0] ) },
                now => sub { 1_800_000_000 }, %o );
        };
        is( $new->( yes => 1 )->provision, 0, 'provision exits 0' ) or diag "$out\n$err";
        is( $new->()->probe, 0, 'probe is clean while the key works' ) or diag $out;
        unlike( $out, qr/REFUSED/, 'and says nothing of a refusal' );

        $refused = 1;
        my ($row) = map { $fake->record( 'res.users', $_ ) } grep { $fake->record( 'res.users', $_ )->{login} eq 'conn@oom.example' } @{ $fake->all_ids('res.users') };

        # archived
        $row->{active} = 0;
        is( $new->()->probe, 1, 'archived: probe exits 1' );
        like( $out, qr/key: REFUSED - credential: authentication failed/, 'the refusal, as Odoo gave it' ) or diag $out;
        like( $out, qr/key: the login is archived in Odoo/, 'and that the login is archived (read from the user)' ) or diag $out;
        like( $out, qr/key: the key 'conn key' (?:has no expiry|expires at|expired at)/, 'and what Odoo holds of the key' ) or diag $out;
        $row->{active} = 1;

        # expired (18 and later hold a date)
        if ( $series >= 18 ) {
            my ($kid) = @{ $fake->all_ids('res.users.apikeys') };
            $fake->record( 'res.users.apikeys', $kid )->{expiration_date} = '2026-01-01 00:00:00';
            is( $new->()->probe, 1, 'expired: probe exits 1' );
            like( $out, qr/key: the key 'conn key' expired at 2026-01-01 00:00:00 \(UTC\)/, 'it says the key expired, and when' ) or diag $out;
            unlike( $out, qr/the login is archived/, 'and does not say the login is archived' );
            $fake->record( 'res.users.apikeys', $kid )->{expiration_date} = '';
        }

        # deleted
        $fake->{data}{'res.users.apikeys'} = {};
        is( $new->()->probe, 1, 'deleted: probe exits 1' );
        like( $out, qr/key: Odoo holds no key named 'conn key' for this login/, 'it says Odoo holds no key of that name' ) or diag $out;
        my $report = JSON::PP->new->decode( slurp("$tmp/secrets/probe.last.json") );
        ok( ref $report->{accounts}[0]{key}{because} eq 'ARRAY' && @{ $report->{accounts}[0]{key}{because} }, 'probe.last.json carries the facts' );
        unlike( $out . $err . slurp("$tmp/secrets/probe.last.json"), qr/REFUSED-KEY/, 'no key value in the output or the report' );
    };
}

done_testing;
