use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use Cwd ();
use File::Find ();
use File::Temp qw(tempdir);
use JSON::PP ();
use Time::Local ();
use lib 't/lib', 'packs/shop/t/lib';

BEGIN { $ENV{ODOO_OOM_PACK_DIRS} = Cwd::abs_path('packs') // 'packs' }

use Odoo::Test::ShopFixture;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Pack;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Trail;

# shop-62 (docs/specs/shop-62.md) offline, for each series: shop.abandoned (the selection, the payments that keep an order, the order that changed between
# the plan and the apply, never an unlink, the revert, refused for a visitor), shop.confirm with paid (oversold, no cancel, the activity and who it is for,
# a refusal of the activity, off as before), shop.guest_match (one, none and ambiguous, the email as Odoo holds it, the token, the revert, who may run it).

my $tmp = tempdir( CLEANUP => 1 );
my %K   = %Odoo::Test::ShopFixture::KEY;
my $reg = Odoo::Ops::Registry->new( pack_dirs => ['packs'], cache_dir => "$tmp/cache" );
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub code_of ($e) { return defined $e ? "not an error: $e" : "no error" if !( ref $e && $e->can("kind") ); my $c = $e->can("code") ? $e->code : undef; return ( defined $c && $c ne $e->kind ) ? join( "/", $e->kind, $c ) : $e->kind }
sub msg ($e) { ref $e && $e->can('message') ? $e->message : "$e" }
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub spew ( $path, $text ) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh; chmod 0600, $path; $path }
spew( "$tmp/svc.key", "$K{shopsvc}\n" );
my $svc_conf = spew( "$tmp/svc.conf", "url = https://odoo.example\ndb = d\nlogin = shopsvc\napi_key_file = $tmp/svc.key\n" );
my $n = 0;
sub cfg (%o) {
    $n++;
    return Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs$n", allow_writes => 1, approval => 'none', pack_dirs => 'packs',
        audit_log => "$tmp/audit$n.jsonl", audit_level => 'transaction', actor => 'caller', cache => 0, act_as_conf => $svc_conf, service_only_allow => 'shop.abandoned, shop.guest_match', %o );
}
sub person ( $cfg, $fake, $login ) {
    Odoo::Ops::Trail->reset;
    mkdir $cfg->get('runs_dir');
    return Odoo::Ops::Context->new( config => $cfg, credential => { login => $login, api_key => $K{$login} }, transport => $fake, retries => [0], service_args => { transport => $fake, retries => [0] } );
}
my $NOW = Time::Local::timegm( 0, 0, 12, 10, 11, 2026 );    # 2026-12-10 12:00:00 UTC
sub svc ($f) { my $c = person( cfg(), $f, 'shopsvc' ); $c->{now} = sub { $NOW }; return $c }
sub shop ( $ctx, $op, %p ) { $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run }
my $m = 0;
sub apply ( $ctx, $plan ) {
    my $dir = sprintf '%s/run%04d', $tmp, ++$m;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    # the plan is made at the test's fixed $NOW and applied at the real time: its life covers the gap, so it never expires here
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, ttl => time - $NOW + 86400, by => 'test' );
    my $r = Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
    $r->save("$dir/result.json");
    return ( $r, $dir );
}
sub go ( $ctx, $op, %p ) { my $plan = shop( $ctx, $op, %p ); my ( $r, $dir ) = apply( $ctx, $plan ); return ( $plan, $r, $dir ) }
sub undo ( $ctx, $dir ) {
    my $plan = Odoo::Ops::Runner->revert_plan( $ctx, "$dir/journal.jsonl" );
    my $udir = sprintf '%s/undo%04d', $tmp, ++$m;
    mkdir $udir;
    return ( $plan, Odoo::Ops::Runner->apply( $ctx, $plan, dir => $udir ) );
}
sub files_with ( $needle, @roots ) {
    my @hit;
    File::Find::find( { no_chdir => 1, wanted => sub { push @hit, $File::Find::name if -f $_ && slurp($_) =~ /\Q$needle\E/ } }, @roots );
    return @hit;
}
my ( $ALICE, $VIS ) = ( 'alice@x.example', 'visitor@shop.example' );
our $SER = 16;
sub world () { Odoo::Test::ShopFixture->world( series => $SER ) }
sub state ( $f, $id ) { $f->record( 'sale.order', $id )->{state} }
sub ids_of ($plan) { [ map { $_->{id} } grep { $_->{action} eq 'custom' } @{ $plan->changes } ] }

for my $series ( 16, 18 ) {
    local $SER = $series;
    note "series $series";

    # ---- the pack
    {
        my %packs = $reg->packs;
        is( $packs{shop}{version}, '1.11.0', "$series: shop is 1.11.0" );
        is_deeply( [ Odoo::Ops::Pack->lint_pack('packs/shop') ], [], '... and only the public contract is used' );
        for my $op (qw(shop.abandoned shop.guest_match)) {
            my $c = $reg->class_for($op);
            ok( $c->writes && !$c->acts_for && $c->service_only, "$op writes, as the service credential alone (service_only, no person)" );
        }
        is( $reg->class_for('shop.abandoned')->service_reason, 'abandoned-basket', 'abandoned: the audit reason is abandoned-basket' );
        is( $reg->class_for('shop.guest_match')->service_reason, 'guest-email-confirmed', 'guest_match: the audit reason is guest-email-confirmed' );
        is( $reg->class_for('shop.abandoned')->params->{days}{default}, 30, 'abandoned: days defaults to 30' );
        is( $reg->class_for('shop.abandoned')->params->{limit}{default}, 200, '... and limit to 200' );
        is( $reg->class_for('shop.confirm')->params->{paid}{type}, 'bool', 'shop.confirm takes paid, a boolean' );
        ok( !defined $reg->class_for('shop.confirm')->params->{paid}{default}, '... off by default' );
    }

    # ---- 1. shop.abandoned
    {
        my $f = world();
        my $ord = sub ( $name, $wd, %o ) {
            $f->insert( 'sale.order', { name => $name, state => 'draft', partner_id => 70, website_id => 1, amount_total => 12.5, currency_id => 1, write_date => $wd, order_line => [], %o } );
        };
        my $tx = sub ( $order, $state, $ref = '' ) { $f->insert( 'payment.transaction', { state => $state, provider_reference => $ref, sale_order_ids => [$order] } ) };
        my %o;
        $o{old_draft}  = $ord->( 'S9001', '2026-10-01 09:00:00' );                        # 70 days
        $o{old_sent}   = $ord->( 'S9002', '2026-10-15 09:00:00', state => 'sent' );       # 56 days
        $o{recent}     = $ord->( 'S9003', '2026-12-05 09:00:00' );                        # 5 days
        $o{confirmed}  = $ord->( 'S9004', '2026-09-01 09:00:00', state => 'sale' );
        $o{cancelled}  = $ord->( 'S9005', '2026-09-01 09:00:00', state => 'cancel' );
        $o{other_site} = $ord->( 'S9006', '2026-09-01 09:00:00', website_id => 2 );
        $o{tx_done}    = $ord->( 'S9007', '2026-09-02 09:00:00' );    $tx->( $o{tx_done}, 'done', 'pi_1' );
        $o{tx_pend}    = $ord->( 'S9008', '2026-09-02 09:00:00' );    $tx->( $o{tx_pend}, 'pending' );
        $o{tx_auth}    = $ord->( 'S9009', '2026-09-02 09:00:00' );    $tx->( $o{tx_auth}, 'authorized' );
        $o{tx_settle}  = $ord->( 'S9010', '2026-09-02 09:00:00' );    $tx->( $o{tx_settle}, 'draft', 'pi_unfinished' );    # what a pay.settle retry finishes
        $o{tx_draft}   = $ord->( 'S9011', '2026-11-01 09:00:00' );    $tx->( $o{tx_draft}, 'draft' );                        # a checkout started, no payment
        $o{tx_cancel}  = $ord->( 'S9012', '2026-11-02 09:00:00' );    $tx->( $o{tx_cancel}, 'cancel' );
        $o{tx_error}   = $ord->( 'S9013', '2026-11-03 09:00:00' );    $tx->( $o{tx_error}, 'error' );
        my $orders = scalar @{ $f->all_ids('sale.order') };

        my $plan = shop( svc($f), 'shop.abandoned' );
        is_deeply( ids_of($plan), [ @o{qw(old_draft old_sent tx_draft tx_cancel tx_error)} ], "$series: abandoned selects the old, unpaid draft and sent quotations of the website, oldest first" );
        is_deeply( [ map { $_->{bucket} } @{ $plan->changes } ], [ ('cancel') x 5 ], '... in the bucket cancel' );
        my $c0 = $plan->changes->[0];
        is_deeply( [ @{ $c0->{vals} }{qw(order name partner amount_total write_date)} ], [ $o{old_draft}, 'S9001', 'Alice Consumer', 12.5, '2026-10-01 09:00:00' ], '... a line for the order, its name, partner, total and last change' );
        like( $c0->{line}, qr/S9001.*Alice Consumer.*12\.50.*2026-10-01 09:00:00/, '... which the plan says in words' );
        is( state( $f, $o{old_draft} ), 'draft', '... and the plan wrote nothing' );
        is_deeply( ids_of( shop( svc($f), 'shop.abandoned', days => 60 ) ), [ $o{old_draft} ], "$series: days 60 takes only what is older than that" );
        is_deeply( ids_of( shop( svc($f), 'shop.abandoned', limit => 2 ) ), [ @o{qw(old_draft old_sent)} ], '... limit 2 takes the two oldest' );
        is( code_of( caught { shop( svc($f), 'shop.abandoned', days => 0 ) } ), 'usage', '... days 0 is usage' );
        is( code_of( caught { shop( svc($f), 'shop.abandoned', limit => 1001 ) } ), 'usage', '... limit 1001 is usage' );
        is( code_of( caught { shop( svc($f), 'shop.abandoned', limit => 0 ) } ), 'usage', '... limit 0 is usage' );
        is( code_of( caught { shop( svc($f), 'shop.abandoned', website => 99 ) } ), 'refused/no-website', '... a website that is not there is refused' );
        is( scalar @{ shop( svc($f), 'shop.abandoned', days => 90 )->changes }, 0, '... nothing found is an empty plan' );

        # who may run it: the service credential alone; the request's own credential, a portal login's included, is accepted and not used
        for my $who ( $VIS, $ALICE ) {
            my $p2 = shop( person( cfg(), $f, $who ), 'shop.abandoned' );
            is_deeply( ids_of($p2), ids_of($plan), "$series: a request as $who runs it with the service credential: the same plan" );
            is( $p2->acts_for->{person}, 'none', '... person none in the plan' );
            is( $p2->acts_for->{reason}, 'abandoned-basket', '... and the reason abandoned-basket' );
        }
        {
            my $e = caught { shop( person( cfg( service_only_allow => undef ), $f, $VIS ), 'shop.abandoned' ) };
            is( code_of($e), 'refused/not-permitted', "$series: without service_only_allow it is refused/not-permitted" );
            like( msg($e), qr/service_only_allow/, '... naming the key' );
            $e = caught { shop( person( cfg( service_only_allow => 'pay.link' ), $f, $VIS ), 'shop.abandoned' ) };
            is( code_of($e), 'refused/not-permitted', '... and when the list names other operations only' );
            $e = caught { shop( person( cfg( act_as_conf => undef ), $f, $VIS ), 'shop.abandoned' ) };
            is( code_of($e), 'refused/no-service-credential', "$series: without a service credential it is refused/no-service-credential" );
        }

        # the apply: Odoo's own action_cancel, never an unlink
        my ( $res, $dir );
        {
            my $ctx = svc($f);
            my $p   = shop( $ctx, 'shop.abandoned' );
            # between the plan and the apply: one is written, one leaves draft/sent, one gains a payment
            $f->record( 'sale.order', $o{old_sent} )->{write_date} = '2026-12-09 09:00:00';
            $f->record( 'sale.order', $o{tx_draft} )->{state} = 'sale';
            $tx->( $o{tx_cancel}, 'pending' );
            ( $res, $dir ) = apply( $ctx, $p );
        }
        ok( $res->ok, "$series: the apply works" ) or diag( JSON::PP->new->canonical->encode( $res->to_hash->{failed_changes} ) );
        is_deeply( [ map { state( $f, $o{$_} ) } qw(old_draft old_sent tx_draft tx_cancel tx_error) ], [ qw(cancel sent sale draft cancel) ], '... the quotations that did not change are cancelled, the three that did are left' );
        my %by = map { $_->{returned}{order} => $_->{returned} } @{ $res->custom };
        is( $by{ $o{old_sent} }{skipped}, 'it was written since the plan (its last change is now 2026-12-09 09:00:00)', '... the one written since is skipped with a note' );
        like( $by{ $o{tx_draft} }{skipped}, qr/its state is now sale/, '... the one that left draft is skipped with a note' );
        is( $by{ $o{tx_cancel} }{skipped}, 'it carries a payment now', '... the one that gained a payment is skipped with a note' );
        is_deeply( [ map { $by{ $o{$_} }{cancelled} } qw(old_draft tx_error) ], [ 1, 1 ], '... the others say cancelled' );
        is_deeply( $f->object_calls('unlink'), [], '... and nothing was unlinked' );
        is( scalar @{ $f->all_ids('sale.order') }, $orders, '... no order is gone' );
        my @cancels = @{ $f->object_calls('action_cancel') };
        ok( @cancels == 2 && !grep( { !$_->[-1]{context}{disable_cancel_warning} } @cancels ), '... only Odoo\'s own action_cancel ran, with the context that stops its confirmation wizard' );
        for my $id ( @o{qw(recent confirmed cancelled other_site tx_done tx_pend tx_auth tx_settle)} ) { }
        is_deeply( [ map { state( $f, $o{$_} ) } qw(recent confirmed cancelled other_site tx_done tx_pend tx_auth tx_settle) ], [ qw(draft sale cancel draft draft draft draft draft) ], '... every other order is as it was' );

        # the revert: Odoo's own action_draft on what the apply cancelled
        my ( $rplan, $rres ) = undo( svc($f), $dir );
        ok( $rres->ok, "$series: the revert works" ) or diag( JSON::PP->new->canonical->encode( $rres->to_hash->{failed_changes} ) );
        is_deeply( [ map { $_->{bucket} } @{ $rplan->changes } ], [ qw(undo-cancel skipped skipped skipped undo-cancel) ], '... it undoes the two cancelled and says nothing is undone for the three skipped' );
        is_deeply( [ map { state( $f, $o{$_} ) } qw(old_draft tx_error) ], [ 'draft', 'draft' ], '... the two are quotations again' );
        is( scalar @{ $f->object_calls('action_draft') }, 2, '... through Odoo\'s own action_draft' );
    }
    {
        # the apply, revert and resume check the config again: an instance that does not allow it refuses a plan whoever holds it
        my $f = world();
        $f->insert( 'sale.order', { name => 'S9100', state => 'draft', partner_id => 70, website_id => 1, amount_total => 5, currency_id => 1, write_date => '2026-01-01 09:00:00', order_line => [] } );
        my $plan = shop( svc($f), 'shop.abandoned' );
        my $e = caught { apply( person( cfg( service_only_allow => undef ), $f, $VIS ), $plan ) };
        is( code_of($e), 'refused/not-permitted', "$series: an apply under a config that does not allow it is refused/not-permitted" );
        my ($o) = grep { ( $_->{name} // '' ) eq 'S9100' } values %{ $f->{data}{'sale.order'} };
        is( $o->{state}, 'draft', '... and the order is untouched' );
        my ( $res, $dir ) = apply( person( cfg(), $f, $VIS ), $plan );
        ok( $res->ok, "$series: a visitor's login that holds the plan applies it, with the service credential" );
        is( $o->{state}, 'cancel', '... and the order is cancelled' );
        $e = caught { undo( person( cfg( service_only_allow => undef ), $f, $VIS ), $dir ) };
        is( code_of($e), 'refused/not-permitted', "$series: a revert under a config that does not allow it is refused/not-permitted" );
        is( $o->{state}, 'cancel', '... and nothing is undone' );
    }

    # ---- 2. shop.confirm with paid
    {
        my $fs  = world();
        my $ben = person( cfg(), $fs, 'ben@bramble.example' );
        my $short_order = sub ( $f, %set ) {
            my $bc = person( cfg(), $f, 'ben@bramble.example' );
            go( $bc, 'shop.basket_from', lines => '[{"variant":103,"quantity":50}]' );
            my $bo = ( sort { $b <=> $a } grep { ( $f->record( 'sale.order', $_ )->{partner_id} // 0 ) == 71 } @{ $f->all_ids('sale.order') } )[0];
            $f->record( 'sale.order', $bo )->{$_} = $set{$_} for keys %set;
            return ( $bc, $bo );
        };
        # a competing order takes the stock after the plan was made
        my $compete = sub ( $f, $qty = 30 ) {
            my $comp = $f->insert( 'sale.order', { partner_id => 70, state => 'draft', order_line => [] } );
            my $cl   = $f->insert( 'sale.order.line', { order_id => $comp, product_id => 103, product_uom_qty => $qty, ( $series == 16 ? ( product_qty => $qty ) : () ) } );
            $f->record( 'sale.order', $comp )->{order_line} = [$cl];
            $f->call( 'object', 'execute_kw', 'd', 3, 'k', 'sale.order', 'action_confirm', [ [$comp] ], {} );
        };
        my $acts = sub ($f) { [ map { $f->record( 'mail.activity', $_ ) } @{ $f->all_ids('mail.activity') } ] };

        # paid and short: oversold, confirmed, one activity for the salesperson
        my ( $bk, $bo ) = $short_order->( $fs, user_id => 2 );
        my $plan = shop( $bk, 'shop.confirm', order => $bo, paid => 1, notify => 1 );
        ok( ( grep { $_->{kind} eq 'confirm' && $_->{vals}{paid} } @{ $plan->changes } ), "$series: the plan carries paid" );
        $compete->($fs);
        my ($res) = apply( $bk, $plan );
        ok( $res->ok, "$series: a paid, short order applies" ) or diag( JSON::PP->new->canonical->encode( $res->to_hash->{failed_changes} ) );
        my $r = $res->custom->[0]{returned};
        is_deeply( [ @$r{qw(outcome cancelled fully_reserved flagged)} ], [ 'oversold', 0, 0, 1 ], '... the outcome is oversold, not cancelled, flagged 1' );
        is( $r->{state}, 'sale', '... and Odoo\'s own state is sale' );
        is( state( $fs, $bo ), 'sale', '... the order stays confirmed' );
        my ($short) = grep { $_->{short} } @{ $r->{lines} };
        is( $short->{variant}, 103, '... the lines are the detail short gives' );
        is_deeply( [ @$short{qw(demand reserved)} ], [ 50, 25.125 ], '... demand and reserved' );
        is_deeply( $fs->object_calls('action_cancel'), [], '... and nothing was cancelled' );
        my ($act) = @{ $acts->($fs) };
        is( scalar @{ $acts->($fs) }, 1, '... one activity' );
        is_deeply( [ @$act{qw(res_model res_id activity_type summary user_id)} ], [ 'sale.order', $bo, 'mail.mail_activity_data_todo', 'Oversold: paid order short of stock', 2 ], '... To Do, on the order, for the salesperson' );
        like( $act->{note}, qr/product 103: short by 24\.875 \(wanted 50, reserved 25\.125\)/, '... the note names the line and the quantity' );
        is_deeply( [ map { $_->{kind} } @{ $fs->{shop}{mails} // [] } ], ['order-confirmation'], '... notify applies to oversold: the confirmation mail is sent' );
        is( $r->{notified}, 1, '... and says notified' );

        # no salesperson: the sales team's leader
        {
            my $f = world();
            $f->record( 'crm.team', 2 )->{user_id} = 9;
            my ( $bk2, $bo2 ) = $short_order->($f);
            my $p2 = shop( $bk2, 'shop.confirm', order => $bo2, paid => 1 );
            $compete->($f);
            my ($r2) = apply( $bk2, $p2 );
            is( $acts->($f)->[0]{user_id}, 9, "$series: with no salesperson the activity is for the sales team's leader" );
            is( $r2->custom->[0]{returned}{flagged}, 1, '... flagged 1' );
        }
        # neither: Odoo's default, which is the login that makes it
        {
            my $f = world();
            my ( $bk2, $bo2 ) = $short_order->($f);
            my $p2 = shop( $bk2, 'shop.confirm', order => $bo2, paid => 1 );
            $compete->($f);
            apply( $bk2, $p2 );
            is( $acts->($f)->[0]{user_id}, 3, "$series: with neither the activity is left to Odoo's default assignee, the service login" );
        }
        # assign_to: first in the order, before the salesperson and the team leader; an unknown or non-internal login is usage at the plan
        {
            my $f = world();
            $f->record( 'crm.team', 2 )->{user_id} = 2;
            my ( $bk2, $bo2 ) = $short_order->( $f, user_id => 2 );
            my $p2 = shop( $bk2, 'shop.confirm', order => $bo2, paid => 1, assign_to => 'shopsvc' );
            $compete->($f);
            my ($r2) = apply( $bk2, $p2 );
            is( $acts->($f)->[0]{user_id}, 3, "$series: assign_to comes before the salesperson and the team leader" );
            is( $r2->custom->[0]{returned}{flagged}, 1, '... flagged 1' );
            for my $bad ( [ 'an unknown login' => 'nobody@example.com' ], [ 'a portal login' => 'carol@y.example' ], [ 'an archived login' => 'public' ] ) {
                my $f3 = world();
                my ( $bk3, $bo3 ) = $short_order->($f3);
                is( code_of( caught { shop( $bk3, 'shop.confirm', order => $bo3, paid => 1, assign_to => $bad->[1] ) } ), 'usage', "$series: $bad->[0] is usage at the plan" );
                is( state( $f3, $bo3 ), 'draft', '... and nothing was confirmed' );
            }
        }
        # Odoo refuses the activity: still confirmed, flagged 0, and says why
        {
            my $f = world();
            $f->{shop}{refuse_activity} = 1;
            my ( $bk2, $bo2 ) = $short_order->($f);
            my $p2 = shop( $bk2, 'shop.confirm', order => $bo2, paid => 1 );
            $compete->($f);
            my ($r2) = apply( $bk2, $p2 );
            ok( $r2->ok, "$series: an activity Odoo refuses does not fail the apply" );
            my $rr = $r2->custom->[0]{returned};
            is_deeply( [ @$rr{qw(outcome flagged state)} ], [ 'oversold', 0, 'sale' ], '... oversold, flagged 0, still confirmed' );
            like( $rr->{flag_note}, qr/the activity was refused/, '... and the answer says why' );
            is( scalar @{ $acts->($f) }, 0, '... no activity' );
        }
        # paid and enough: confirmed, no activity, no flagged
        {
            my $f = world();
            my $bb = person( cfg(), $f, 'ben@bramble.example' );
            go( $bb, 'shop.basket_from', lines => '[{"variant":103,"quantity":5}]' );
            my $o2 = ( sort { $b <=> $a } grep { ( $f->record( 'sale.order', $_ )->{partner_id} // 0 ) == 71 } @{ $f->all_ids('sale.order') } )[0];
            my ( undef, $r2 ) = go( $bb, 'shop.confirm', order => $o2, paid => 1 );
            my $rr = $r2->custom->[0]{returned};
            is_deeply( [ @$rr{qw(outcome cancelled fully_reserved)} ], [ 'confirmed', 0, 1 ], "$series: paid with enough stock is confirmed" );
            ok( !exists $rr->{flagged}, '... with no flag' );
            is( scalar @{ $acts->($f) }, 0, '... and no activity' );
        }
        # off (the default): a short order is cancelled, as before
        {
            my $f = world();
            my ( $bk2, $bo2 ) = $short_order->($f);
            my $p2 = shop( $bk2, 'shop.confirm', order => $bo2 );
            $compete->($f);
            my ($r2) = apply( $bk2, $p2 );
            my $rr = $r2->custom->[0]{returned};
            is_deeply( [ @$rr{qw(outcome cancelled)} ], [ 'short', 1 ], "$series: without paid a short order is cancelled" );
            is( state( $f, $bo2 ), 'cancel', '... by Odoo' );
            ok( !exists $rr->{flagged}, '... with no flag' );
            is( scalar @{ $acts->($f) }, 0, '... and no activity' );
        }
    }

    # ---- 3. shop.guest_match
    {
        my $mk = sub (%o) {
            my $f   = world();
            my $vis = sub { person( cfg(), $f, $VIS ) };
            my %g   = ( lines => [ { variant => 101, quantity => '1' } ], email => 'gail@example.com', name => 'Guest Gail', street => '5 Quay St', city => 'Bristol', zip => 'BS1 4AA', country => 'GB', website => 1 );
            my ( undef, $gres ) = go( $vis->(), 'shop.guest_basket', %g );
            my $ret = $gres->custom->[0]{returned};
            my $gp  = $f->record( 'sale.order', $ret->{order} )->{partner_id};
            return ( $f, $ret, $gp );
        };
        my ( $f, $ret, $gp ) = $mk->();
        my %t = ( order => $ret->{order}, access_token => $ret->{access_token}, website => 1 );
        my $outcome = sub ( $f, %p ) { my ( $plan, $res ) = go( svc($f), 'shop.guest_match', %p ); return $res->custom->[0]{returned} };
        # none
        my $r = $outcome->( $f, %t );
        is_deeply( $r, { outcome => 'none', order => $ret->{order} }, "$series: no customer holds the address: none, and the answer has no partner" );
        is( $f->record( 'sale.order', $ret->{order} )->{partner_id}, $gp, '... nothing is changed' );
        # one, whatever the case and the spaces
        $f->record( 'res.partner', 72 )->{email} = '  Gail@Example.COM ';
        my ( $mplan, $mres, $mdir ) = go( svc($f), 'shop.guest_match', %t );
        $r = $mres->custom->[0]{returned};
        is_deeply( [ @$r{qw(outcome order partner)} ], [ 'matched', $ret->{order}, 72 ], '... one customer holds it (case and spaces do not matter): matched, with the customer\'s id' );
        my $o = $f->record( 'sale.order', $ret->{order} );
        is_deeply( [ @$o{qw(partner_id partner_invoice_id partner_shipping_id)} ], [ 72, 72, $gp ], '... the order\'s partner and invoice address are the customer, its delivery address the guest\'s own' );
        my $g = $f->record( 'res.partner', $gp );
        is_deeply( [ $g->{parent_id}, $g->{type}, $g->{active} ], [ 72, 'delivery', 1 ], '... the guest\'s partner is a delivery address of the customer, not archived' );
        is( $g->{street}, '5 Quay St', '... with the address the guest typed' );
        ok( ( grep { $_ == 72 } @{ $o->{message_partner_ids} } ), '... and the customer follows the order' );
        my $answer = JSON::PP->new->canonical->encode( $r );
        unlike( $answer, qr/Carol|gail\@example/i, '... the answer has neither the customer\'s name nor an email' );
        is( scalar( files_with( 'Carol', "$tmp/runs$n", $mdir ) ) + scalar( files_with( 'gail@example.com', $mdir ) ), 0, '... and neither is in a plan, journal or result file' );
        unlike( JSON::PP->new->canonical->encode( $mplan->to_hash ), qr/Carol|gail\@example|\Q$ret->{access_token}\E/i, '... nor is the token or an email in the plan' );
        # the revert
        my ( $rplan, $rres ) = undo( svc($f), $mdir );
        ok( $rres->ok, "$series: the revert works" ) or diag( JSON::PP->new->canonical->encode( $rres->to_hash->{failed_changes} ) );
        $o = $f->record( 'sale.order', $ret->{order} );
        is_deeply( [ @$o{qw(partner_id partner_invoice_id partner_shipping_id)} ], [ $gp, $gp, $gp ], '... the order\'s partners are as they were' );
        $g = $f->record( 'res.partner', $gp );
        ok( !$g->{parent_id} && $g->{type} eq 'contact', '... and the guest\'s partner has no parent and its type' );
        # the same company: two partners of one commercial partner are one customer
        $f->record( 'res.partner', 720 )->{email} = 'gail@example.com';
        $r = $outcome->( $f, %t );
        is( $r->{outcome}, 'matched', "$series: two partners of one commercial partner are one customer" );
        is( $r->{partner}, 72, '... the commercial partner' );
        go( svc($f), 'shop.guest_match', %t ) if 0;
        # two commercial partners: ambiguous
        my ( $f2, $ret2, $gp2 ) = $mk->();
        $f2->record( 'res.partner', $_ )->{email} = 'gail@example.com' for 70, 72;
        $r = $outcome->( $f2, order => $ret2->{order}, access_token => $ret2->{access_token}, website => 1 );
        is_deeply( $r, { outcome => 'ambiguous', order => $ret2->{order} }, "$series: two commercial partners: ambiguous, nothing changed" );
        is( $f2->record( 'sale.order', $ret2->{order} )->{partner_id}, $gp2, '... the order is as it was' );
        is( $f2->record( 'res.partner', $gp2 )->{parent_id}, undef, '... and so is the guest' );
        # a returning guest: two earlier unmatched guest orders (guest partners, same address) and one real customer is one match; two real customers stay ambiguous
        {
            my ( $f4, $ret4, $gp4 ) = $mk->();
            for my $k ( 1, 2 ) {
                my %g = ( lines => [ { variant => 101, quantity => '1' } ], email => 'gail@example.com', name => "Guest Gail $k", street => '5 Quay St', city => 'Bristol', zip => 'BS1 4AA', country => 'GB', website => 1 );
                go( person( cfg(), $f4, 'visitor@shop.example' ), 'shop.guest_basket', %g );
            }
            my %t4 = ( order => $ret4->{order}, access_token => $ret4->{access_token}, website => 1 );
            my @same = grep { lc( $f4->record( 'res.partner', $_ )->{email} // '' ) eq 'gail@example.com' && $_ != $gp4 } @{ $f4->all_ids('res.partner') };
            is( scalar @same, 2, "$series: two earlier guest partners hold the address" );
            $f4->record( 'res.partner', 72 )->{email} = 'gail@example.com';
            my $r4 = $outcome->( $f4, %t4 );
            is_deeply( [ @$r4{qw(outcome partner)} ], [ 'matched', 72 ], '... they are not customers: the one real customer is matched' );
            my ( $f5, $ret5 ) = $mk->();
            go( person( cfg(), $f5, 'visitor@shop.example' ), 'shop.guest_basket', lines => [ { variant => 101, quantity => '1' } ], email => 'gail@example.com', name => 'Guest Gail 2', street => '5 Quay St', city => 'Bristol', zip => 'BS1 4AA', country => 'GB', website => 1 );
            $f5->record( 'res.partner', $_ )->{email} = 'gail@example.com' for 70, 72;
            is( $outcome->( $f5, order => $ret5->{order}, access_token => $ret5->{access_token}, website => 1 )->{outcome}, 'ambiguous', "$series: two real customers stay ambiguous beside a guest partner" );
            # a partner shop.signup made (website, a login) counts; so does a customer staff made (no website); a guest with a parent is a delivery address of its customer
            my ( $f6, $ret6 ) = $mk->();
            my $su = $f6->insert( 'res.partner', { name => 'Signed up', email => 'gail@example.com', website_id => 1, active => 1 } );
            $f6->insert( 'res.users', { login => 'gail@example.com', name => 'Signed up', partner_id => $su, active => 1, share => 1 } );
            $f6->record( 'res.partner', 72 )->{email} = 'gail@example.com';
            is( $outcome->( $f6, order => $ret6->{order}, access_token => $ret6->{access_token}, website => 1 )->{outcome}, 'ambiguous', "$series: a partner with a login counts as a customer, beside one staff made" );
        }
        # the customer's own record may be an archived one: not a customer
        my ( $f3, $ret3, $gp3 ) = $mk->();
        $f3->record( 'res.partner', 70 )->{email} = 'gail@example.com';
        $f3->record( 'res.partner', 70 )->{active} = 0;
        is( $outcome->( $f3, order => $ret3->{order}, access_token => $ret3->{access_token} )->{outcome}, 'none', "$series: an archived partner is not a customer" );
        # a wrong token, the token of another order, an order that is not there
        for my $bad ( [ 'a wrong token' => { access_token => 'nope' } ], [ 'no such order' => { order => 9999 } ], [ 'an empty token' => { access_token => '' } ] ) {
            my $e = caught { shop( svc($f), 'shop.guest_match', %t, %{ $bad->[1] } ) };
            is( code_of($e), $bad->[0] eq 'an empty token' ? 'usage' : 'refused/not-yours', "$series: $bad->[0] is refused" );
        }
        my ( $fw, $rw ) = $mk->();    # a guest's order the earlier matches have not moved
        my %tw = ( order => $rw->{order}, access_token => $rw->{access_token}, website => 1 );
        # who may run it
        for my $who ( $VIS, $ALICE ) {
            my $p3 = shop( person( cfg(), $fw, $who ), 'shop.guest_match', %tw );
            is( $p3->acts_for->{person}, 'none', "$series: a request as $who runs it with the service credential: person none" );
            is( $p3->acts_for->{reason}, 'guest-email-confirmed', '... and the reason guest-email-confirmed' );
        }
        is( code_of( caught { shop( person( cfg( service_only_allow => undef ), $fw, $VIS ), 'shop.guest_match', %tw ) } ), 'refused/not-permitted', "$series: without service_only_allow it is refused/not-permitted" );
        is( code_of( caught { shop( person( cfg( act_as_conf => undef ), $fw, $VIS ), 'shop.guest_match', %tw ) } ), 'refused/no-service-credential', "$series: without a service credential it is refused/no-service-credential" );
        # the state of the order
        for my $case ( [ sent => 'matched' ], [ sale => 'matched' ], [ cancel => 'refused' ], [ done => 'refused' ] ) {
            my ( $fx, $rx, $gx ) = $mk->();
            $fx->record( 'res.partner', 72 )->{email} = 'gail@example.com';
            $fx->record( 'sale.order', $rx->{order} )->{state} = $case->[0];
            my %tx = ( order => $rx->{order}, access_token => $rx->{access_token} );
            if ( $case->[1] eq 'matched' ) { is( $outcome->( $fx, %tx )->{outcome}, 'matched', "$series: a $case->[0] order of the website is matched" ) }
            else { is( code_of( caught { shop( svc($fx), 'shop.guest_match', %tx ) } ), 'refused/not-a-basket', "$series: a $case->[0] order is refused/not-a-basket" ) }
        }
        {
            my ( $fx, $rx ) = $mk->();
            $fx->record( 'sale.order', $rx->{order} )->{website_id} = 2;
            is( code_of( caught { shop( svc($fx), 'shop.guest_match', order => $rx->{order}, access_token => $rx->{access_token} ) } ), 'refused/not-a-basket', "$series: an order of another website is refused/not-a-basket" );
        }
        # a partner that is not a guest's: a customer's own basket is not matched
        {
            my ( $fx, $rx, $gx ) = $mk->();
            $fx->record( 'res.partner', $gx )->{parent_id} = 72;
            is( code_of( caught { shop( svc($fx), 'shop.guest_match', order => $rx->{order}, access_token => $rx->{access_token} ) } ), 'refused/not-a-guest', "$series: a partner with a parent is refused/not-a-guest" );
            my ( $fy, $ry ) = $mk->();
            my ($gy) = $fy->record( 'sale.order', $ry->{order} )->{partner_id};
            $fy->insert( 'res.users', { login => 'someone@example.com', name => 'S', partner_id => $gy, active => 1, share => 1 } );
            is( code_of( caught { shop( svc($fy), 'shop.guest_match', order => $ry->{order}, access_token => $ry->{access_token} ) } ), 'refused/not-a-guest', '... and so is one that holds a login' );
        }
        # a guest with no email address matches nobody
        {
            my ( $fx, $rx, $gx ) = $mk->();
            $fx->record( 'res.partner', $gx )->{email} = '';
            $fx->record( 'res.partner', 72 )->{email} = '';
            is( $outcome->( $fx, order => $rx->{order}, access_token => $rx->{access_token} )->{outcome}, 'none', "$series: no email address on the guest matches nobody" );
        }
    }
}

done_testing;
