use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Ops::Core::User;
use Odoo::Ops::Journal;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Totp;
use Odoo::Test::AccountsFixture qw(make_instance ctx_for);

# The one-time code of RFC 6238, and core.user's totp action: the wizard a
# person walks, over the user's web session, with the code computed here.

# --- RFC 6238 appendix B, SHA-1, secret "12345678901234567890" (8 digits there; the last 6 here) ---
my $secret = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ';
is( Odoo::Ops::Totp->base32_decode($secret), '12345678901234567890', 'base32 decode' );
is( Odoo::Ops::Totp->base32_decode('gezd gnbv-gy3t qojq gezd gnbv gy3t qojq'), '12345678901234567890', 'spaces, hyphens and case do not matter' );
is( Odoo::Ops::Totp->base32_decode('MZXW6==='), 'foo', 'padding' );
my %vector = ( 59 => '94287082', 1111111109 => '07081804', 1111111111 => '14050471', 1234567890 => '89005924', 2000000000 => '69279037', 20000000000 => '65353130' );
for my $t ( sort { $a <=> $b } keys %vector ) {
    is( Odoo::Ops::Totp->code( $secret, time => $t, digits => 8 ), $vector{$t}, "RFC 6238 vector at T=$t (8 digits)" );
    is( Odoo::Ops::Totp->code( $secret, time => $t ), substr( $vector{$t}, 2 ), "and 6 digits at T=$t" );
}
is( Odoo::Ops::Totp->code( $secret, time => 59, offset => 1 ), Odoo::Ops::Totp->code( $secret, time => 89 ), 'offset is a step' );
like( Odoo::Ops::Totp->code($secret), qr/^\d{6}\z/, 'now: six digits' );
ok( !eval { Odoo::Ops::Totp->base32_decode('NOT*BASE32'); 1 }, 'a character outside the alphabet dies' );

# --- core.user totp on the fake ------------------------------------------------------------------------
sub spew ($path, $text) { open my $fh, '>', $path or die $!; print {$fh} $text; close $fh; chmod 0600, $path }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

for my $series ( 16, 18, 19 ) {
    subtest "series $series" => sub {
        my $tmp  = tempdir( CLEANUP => 1 );
        my $fake = make_instance($series);
        my $g    = $series >= 19 ? 'group_ids' : 'groups_id';
        $fake->insert( 'res.users', { login => 'ana@acme.example',  name => 'Ana', share => 0, $g => [10], partner_id => 8 } );
        $fake->insert( 'res.users', { login => 'cy@acme.example',   name => 'Cy',  share => 0, $g => [10], partner_id => 8, active => 0 } );
        $fake->insert( 'res.users', { login => 'pia@acme.example',  name => 'Pia', share => 1, $g => [12], partner_id => 8 } );
        $fake->{pw}{$_} = "pw-$_" for qw(ana@acme.example cy@acme.example pia@acme.example);
        spew( "$tmp/ana.pw", "pw-ana\@acme.example\n" );
        spew( "$tmp/cy.pw",  "pw-cy\@acme.example\n" );
        spew( "$tmp/pia.pw", "pw-pia\@acme.example\n" );
        my $runs = "$tmp/runs";
        my $run  = sub (@rows) {
            my $ctx = ctx_for( $fake, $runs );
            return ( $ctx, Odoo::Ops::Core::User->new( ctx => $ctx, params => { records => \@rows } )->run );
        };
        my $apply = sub ($ctx, $plan) {
            my $dir = $ctx->run_dir('core.user');
            $plan->save("$dir/plan.json");
            Odoo::Ops::Runs->index_plan( $dir, $plan, now => $ctx->now, ttl => $ctx->plan_ttl, by => 'test' );
            Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'test' );
            return Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
        };

        my ( $ctx, $plan ) = $run->(
            { action => 'totp', login => 'ana@acme.example', two_factor => 'on', password_file => "$tmp/ana.pw" },
            { action => 'totp', login => 'ana@acme.example', two_factor => 'maybe' },
            { action => 'totp', login => 'cy@acme.example',  two_factor => 'on', password_file => "$tmp/cy.pw" },
            { action => 'totp', login => 'pia@acme.example', two_factor => 'on', password_file => "$tmp/pia.pw" },
            { action => 'totp', login => 'ana@acme.example', two_factor => 'off' },
        );
        is_deeply( $plan->buckets, { totp => 1, unchanged => 1, invalid => 1, 'inactive-user' => 1, 'not-internal' => 1 }, 'plan buckets (off for a user that is off is unchanged)' ) or diag explain $plan->buckets;
        my %hold = map { $_->{bucket} => $_->{reason} } grep { $_->{action} eq 'hold' } @{ $plan->changes };
        like( $hold{'inactive-user'}, qr/cy\@acme.example.*inactive/, 'inactive held by name' );
        like( $hold{invalid}, qr/two_factor on or off, got 'maybe'/, 'a bad value named' );

        # on, then off in one plan would be two rows on the same user planned independently: apply the first alone
        ( $ctx, $plan ) = $run->( { action => 'totp', login => 'ana@acme.example', two_factor => 'on', password_file => "$tmp/ana.pw" } );
        my $r = $apply->( $ctx, $plan );
        ok( $r->ok, 'two-factor on applied' ) or diag explain [ ( Odoo::Ops::Journal->read( $r->to_hash->{journal} ) )[1] ];
        my ($ana) = grep { $_->{login} eq 'ana@acme.example' } map { $fake->record( 'res.users', $_ ) } @{ $fake->all_ids('res.users') };
        is( $ana->{totp_enabled}, 1, 'Odoo has two-factor on for the user' );
        my ($j) = grep { $_->{bucket} eq 'totp' } @{ ( Odoo::Ops::Journal->read( $r->to_hash->{journal} ) )[1] };
        is( $j->{returned}{verified}, 1, 'the journal says it was read back' );
        ok( scalar( grep { $_ eq 'ana@acme.example' } @{ $fake->{sessions} } ), 'it ran over the user\'s own web session' );
        my $secret_used = $fake->{totp_secret_for}{'ana@acme.example'};
        ok( $secret_used, 'the wizard held a secret' );
        {
            local $/;
            my $all = join '', map { open my $fh, '<', $_ or die; <$fh> } glob("$runs/*/*");
            unlike( $all, qr/\Q$secret_used\E/, 'the wizard secret is in no plan, journal or audit line' );
            unlike( $all, qr/pw-ana/, 'nor the password' );
        }

        # re-plan: quiet; the password of a two-factor user is still proved (accepted, no session)
        ( $ctx, $plan ) = $run->(
            { action => 'totp', login => 'ana@acme.example', two_factor => 'on', password_file => "$tmp/ana.pw" },
            { action => 'password', login => 'ana@acme.example', password_file => "$tmp/ana.pw" },
        );
        is_deeply( $plan->buckets, { unchanged => 2 }, 're-plan: on again and the password are unchanged' ) or diag explain $plan->buckets;
        $fake->{pw}{'ana@acme.example'} = 'changed elsewhere';
        ( $ctx, $plan ) = $run->( { action => 'password', login => 'ana@acme.example', password_file => "$tmp/ana.pw" } );
        is_deeply( $plan->buckets, { password => 1 }, 'a wrong password for a two-factor user is told from the right one' );
        $fake->{pw}{'ana@acme.example'} = 'pw-ana@acme.example';

        # a key cannot be minted for a user with two-factor on
        ( $ctx, $plan ) = $run->( { action => 'api-key', login => 'ana@acme.example', password_file => "$tmp/ana.pw", key_file => "$tmp/ana.key" } );
        is_deeply( $plan->buckets, { 'two-factor-on' => 1 }, 'api-key is held for a two-factor user' );

        # off: as the administrator's own web session
        ( $ctx, $plan ) = $run->( { action => 'totp', login => 'ana@acme.example', two_factor => 'off' } );
        is_deeply( $plan->buckets, { totp => 1 }, 'off is planned' );
        $r = $apply->( $ctx, $plan );
        ok( $r->ok, 'two-factor off applied' );
        $ana = $fake->record( 'res.users', $ana->{id} );
        is( $ana->{totp_enabled}, 0, 'Odoo has two-factor off' );
        ok( scalar( grep { $_ eq 'tester' } @{ $fake->{sessions} } ), 'it ran over the connection\'s own web session' );
        ( $ctx, $plan ) = $run->( { action => 'totp', login => 'ana@acme.example', two_factor => 'off' } );
        is_deeply( $plan->buckets, { unchanged => 1 }, 'off again is unchanged' );

        # a wrong password in the file fails the apply by name, with nothing half-done
        spew( "$tmp/bad.pw", "not-the-password\n" );
        ( $ctx, $plan ) = $run->( { action => 'totp', login => 'ana@acme.example', two_factor => 'on', password_file => "$tmp/bad.pw" } );
        $r = $apply->( $ctx, $plan );
        ok( !$r->ok, 'a wrong password: the apply fails' );
        is( $fake->record( 'res.users', $ana->{id} )->{totp_enabled}, 0, 'and two-factor stays off' );

        # no auth_totp: a hold by name
        delete $fake->{fields}{'res.users'}{totp_enabled};
        ( $ctx, $plan ) = $run->( { action => 'totp', login => 'ana@acme.example', two_factor => 'on', password_file => "$tmp/ana.pw" } );
        is_deeply( $plan->buckets, { 'no-totp' => 1 }, 'without auth_totp the row is held, named' );
    };
}

# --- api-key-revoke ----------------------------------------------------------------------------------------------
{
    my $tmp  = tempdir( CLEANUP => 1 );
    my $fake = make_instance(19);
    $fake->insert( 'res.users', { login => 'ana@acme.example', name => 'Ana', share => 0, group_ids => [10], partner_id => 8 } );
    $fake->{pw}{'ana@acme.example'} = 'pw-ana';
    spew( "$tmp/ana.pw", "pw-ana\n" );
    my $runs = "$tmp/runs";
    my $mint = sub ($n) {
        my $ctx  = ctx_for( $fake, $runs );
        my $plan = Odoo::Ops::Core::User->new( ctx => $ctx, params => { records => [
            { action => 'api-key', login => 'ana@acme.example', password_file => "$tmp/ana.pw", key_file => "$tmp/k$n", name => 'svc' } ] } )->run;
        my $dir = $ctx->run_dir('core.user');
        $plan->save("$dir/plan.json");
        Odoo::Ops::Runs->index_plan( $dir, $plan, now => $ctx->now, ttl => $ctx->plan_ttl, by => 't' );
        Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 't' );
        Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir )->ok or die "mint $n failed";
    };
    $mint->($_) for 1 .. 3;
    is( scalar( keys %{ $fake->{data}{'res.users.apikeys'} } ), 3, 'three keys named svc' );
    my $ctx  = ctx_for( $fake, "$tmp/runs2" );
    my $plan = Odoo::Ops::Core::User->new( ctx => $ctx, params => { records => [
        { action => 'api-key-revoke', login => 'ana@acme.example', password_file => "$tmp/ana.pw", name => 'svc' },
        { action => 'api-key-revoke', login => 'ana@acme.example', password_file => "$tmp/ana.pw" },
    ] } )->run;
    is_deeply( $plan->buckets, { 'api-key-revoke' => 1, invalid => 1 }, 'revoke planned; a missing name is invalid' );
    my ($c) = grep { $_->{bucket} eq 'api-key-revoke' } @{ $plan->changes };
    is_deeply( $c->{key_ids}, [ 1, 2 ], 'all but the newest' );
    my $dir = $ctx->run_dir('core.user');
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => $ctx->now, ttl => $ctx->plan_ttl, by => 't' );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 't' );
    ok( Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir )->ok, 'revoked' );
    is_deeply( [ sort keys %{ $fake->{data}{'res.users.apikeys'} } ], [3], 'the newest remains' );
    ok( !$fake->{keys}{'ana@acme.example'}{'KEY-ana@acme.example-1'} && $fake->{keys}{'ana@acme.example'}{'KEY-ana@acme.example-3'}, 'the older keys no longer authenticate' );
    my $again = Odoo::Ops::Core::User->new( ctx => ctx_for( $fake, "$tmp/runs3" ), params => { records => [
        { action => 'api-key-revoke', login => 'ana@acme.example', password_file => "$tmp/ana.pw", name => 'svc' } ] } )->run;
    is_deeply( $again->buckets, { unchanged => 1 }, 're-plan: one key left is unchanged' );
}

done_testing;
