use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use Cwd ();
use File::Find ();
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib', 'packs/pay/t/lib';

BEGIN { $ENV{ODOO_OOM_PACK_DIRS} = Cwd::abs_path('packs') // 'packs' }

use Odoo::Test::PayFixture;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Pack;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Trail;
use Odoo::Util;

# pay.settle (packs/pay, docs/specs/pay-51.md) offline, on the Odoo 18.0 shaped fake of 10-pay.t: a payment the provider confirmed,
# recorded as the service login with no person. The service credential alone, the access token that binds the call to the order (one
# answer for a wrong token and a missing order, compared in constant time, in no plan, journal, audit line or answer), pay.record's
# rules in pay.record's order (a retry is recorded first), the audit (person none, provider-confirmed), pay_settle = off, and a
# timeout where Odoo may have acted ending as one transaction.
# Run from the repository root: ./scripts/run-tests.sh --pack pay

my $tmp = tempdir( CLEANUP => 1 );
my %K   = %Odoo::Test::PayFixture::KEY;
my $reg = Odoo::Ops::Registry->new( pack_dirs => ['packs'], cache_dir => "$tmp/cache" );
my $JSON = JSON::PP->new->canonical;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub code_of ($e) { ref $e && $e->can('code') ? join( '/', $e->kind, $e->code // '' ) : ( defined $e ? "not an error: $e" : 'no error' ) }
sub msg ($e) { ref $e && $e->can('message') ? $e->message : "$e" }
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub spew ( $path, $text ) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh; chmod 0600, $path; $path }
sub lines ($path) { return -e $path ? map { JSON::PP->new->decode($_) } split /\n/, slurp($path) : () }

spew( "$tmp/svc.key", "$K{paysvc}\n" );
my $svc_conf = spew( "$tmp/svc.conf", "url = https://odoo.example\ndb = d\nlogin = paysvc\napi_key_file = $tmp/svc.key\n" );
my $n = 0;
my %RUNS;    # the config of each context made: its audit file and runs dir
sub cfg (%o) {
    $n++;
    my %c = ( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs$n", allow_writes => 1, approval => 'none', pack_dirs => 'packs',
        audit_log => "$tmp/audit$n.jsonl", audit_level => 'transaction', actor => 'caller', cache => 0, act_as_conf => $svc_conf, %o );
    delete $c{$_} for grep { !defined $c{$_} } keys %c;
    return Odoo::Ops::Config->new(%c);
}
# a caller: any login (a person's session or an ops login); pay.settle asks for none and uses none
sub caller_ctx ( $cfg, $fake, $login ) {
    Odoo::Ops::Trail->reset;
    mkdir $cfg->get('runs_dir');
    my $ctx = Odoo::Ops::Context->new( config => $cfg, credential => { login => $login, api_key => $K{$login} }, transport => $fake, retries => [0], service_args => { transport => $fake, retries => [0] } );
    $RUNS{$ctx} = $cfg;
    return $ctx;
}
sub op ( $ctx, $name, %p ) { $reg->class_for($name)->new( ctx => $ctx, params => \%p ) }
my $ALICE = 'alice@x.example';
sub world (%o) { Odoo::Test::PayFixture->world( providers_readable => 1, %o ) }
sub caller_of ( $f, %o ) { caller_ctx( cfg(%o), $f, 'tester' ) }
sub version_of ($f) { op( caller_ctx( cfg(), $f, $ALICE ), 'pay.payable', order => 'S00001', access_token => $f->{data}{'sale.order'}{1}{access_token} )->run->{version} }

my $m = 0;
sub apply ( $ctx, $plan ) {
    my $dir = sprintf '%s/run%04d', $tmp, ++$m;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'test' );
    return Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
}
sub params ( $f, %o ) {
    return (
        provider => 'stripe', provider_id => 14, order => 'S00001', access_token => 'TOK-ALICE-ONE', version => version_of($f), amount => '14.40', currency => 'GBP',
        payment_intent => 'pi_MADEUP_SET1', charge => 'ch_MADEUP_SET1', checkout_session => 'cs_MADEUP_SET1', balance_transaction => 'txn_MADEUP_SET1', fee => '0.46',
        fee_currency => 'GBP', net => '13.94', paid_at => '2026-11-30T09:05:00Z', livemode => 'false', postings => '{"journal_id":6,"payment_method_line_id":5}', %o,
    );
}
sub settle_plan ( $f, %p ) { op( caller_of($f), 'pay.settle', params( $f, %p ) )->run }
sub settle_go ( $f, %p ) {
    my $ctx  = caller_of($f);
    my $plan = op( $ctx, 'pay.settle', params( $f, %p ) )->run;
    return ( $plan, apply( $ctx, $plan ), $ctx );
}
sub returned ($res) { my ($c) = @{ $res->to_hash->{custom} // [] }; return $c ? $c->{returned} : undef }
sub tx_rows ($f) { [ grep { $_->{provider_reference} && $_->{provider_reference} =~ /MADEUP/ } map { $f->record( 'payment.transaction', $_ ) } @{ $f->all_ids('payment.transaction') } ] }
sub writes ($f) { [ grep { $_->[1] eq 'execute_kw' && $_->[6] =~ /\A(?:create|write|unlink|action_\w+|button_\w+|_\w+)\z/ } @{ $f->calls } ] }

# ---- the operation ---------------------------------------------------------------------------------------------------------------
{
    my %packs = $reg->packs;
    is( $packs{pay}{version}, '1.4.0', 'the pay pack is 1.4.0' );
    my @ops = grep { /^pay\./ } $reg->names;
    is_deeply( \@ops, [qw(pay.choices pay.link pay.payable pay.record pay.settle)], 'pay.settle is the new operation, beside pay.record' );
    is_deeply( [ Odoo::Ops::Pack->lint_pack('packs/pay') ], [], 'and only the public contract is used' );
    my $s = $reg->class_for('pay.settle');
    my $r = $reg->class_for('pay.record');
    ok( $s->writes, 'it writes' );
    ok( !$s->acts_for, 'it does not declare acts_for: it never asks for a person' );
    ok( $s->service_only, 'it runs as the service credential alone' );
    is( $s->service_reason, 'provider-confirmed', '... for the reason provider-confirmed' );
    is( $r->acts_for, 1, 'pay.record is still person-bound' );
    ok( !$r->service_only, '... and is not service-only: the two are never one call with a flag' );
    is_deeply( [ sort grep { $_ ne 'access_token' } keys %{ $s->params } ], [ sort keys %{ $r->params } ], 'its parameters are pay.record\'s' );
    ok( $s->params->{access_token}{required}, '... and one more, access_token, which is required' );
    is_deeply( [ grep { /\A(?:partner|partner_id|login|uid|person|customer|journal|journal_id)\z/ } keys %{ $s->params } ], [], 'no parameter names a person or a journal' );
    is_deeply( [ map { $_->{name} } @{ $s->buckets } ], [ map { $_->{name} } @{ $r->buckets } ], 'the buckets are pay.record\'s' );
    is_deeply( $s->read_scope, $r->read_scope, 'the read scope is pay.record\'s' );
    is_deeply( $s->write_scope, { 'payment.transaction' => [ 'create', 'write' ] }, 'it writes the transaction and nothing else' );
}

# ---- recorded as the service, with no person -------------------------------------------------------------------------------------
{
    my $f = world();
    my %pp   = params($f);
    my $from = scalar @{ $f->calls };
    my $ctx  = caller_of($f);
    my $plan = op( $ctx, 'pay.settle', %pp )->run;
    is_deeply( [ map { $_->{bucket} } @{ $plan->changes } ], ['record'], 'the plan is one change, bucket record' );
    is( $plan->changes->[0]{handler}, 'pay.settle', '... carried out by pay.settle' );
    is_deeply( $plan->acts_for, { person => 'none', reason => 'provider-confirmed', login => 'paysvc', uid => 3, via => 'paysvc' }, 'the plan records the service login, person none and the reason' );
    ok( !exists $plan->{params}{access_token}, 'the plan\'s parameters hold no access token' );
    is( scalar @{ tx_rows($f) }, 0, 'planning wrote nothing' );
    my $res = apply( $ctx, $plan );
    ok( $res->ok, 'the apply succeeds' ) or diag $JSON->encode( $res->to_hash );
    my ($tx) = @{ tx_rows($f) };
    is( scalar @{ tx_rows($f) }, 1, 'one transaction is made' );
    is_deeply( [ @$tx{qw(provider_id state provider_reference currency_id partner_id)} ], [ 14, 'done', 'pi_MADEUP_SET1', 1, 70 ], 'for the provider, done, holding the PaymentIntent, for the order\'s partner' );
    is( $tx->{amount}, 14.4, '... the order\'s amount' );
    is_deeply( $tx->{sale_order_ids}, [1], '... with the order in sale_order_ids' );
    like( $tx->{state_message}, qr/recorded without a customer session \(pay\.settle\)/, 'the note says it was recorded without a customer session' );
    like( $tx->{state_message}, qr/pi_MADEUP_SET1.*ch_MADEUP_SET1.*cs_MADEUP_SET1.*txn_MADEUP_SET1.*fee 0\.46 GBP.*net 13\.94 GBP.*2026-11-30T09:05:00Z.*livemode false/, '... beside the provider\'s ids' );
    unlike( $tx->{state_message}, qr/TOK-/, '... and not the token' );
    my @names;
    for ( map { "$_->[5].$_->[6]" } @{ writes($f) } ) { push @names, $_ if !@names || $names[-1] ne $_ }
    is_deeply( \@names, [ 'payment.transaction.create', 'payment.transaction.write' ], 'the writes are a create and a write of the transaction and nothing else' );
    my $r = returned($res);
    is_deeply( [ @$r{qw(outcome created state post_processed reference order order_state)} ], [ 'recorded', 1, 'done', 0, 'S00001', 'S00001', 'draft' ], 'the answer is pay.record\'s: recorded, created, done, not yet post-processed' );
    ok( !exists $r->{access_token}, '... and holds no token' );
    # every call to Odoo went through the service login (uid 3): the caller's own credential (tester, uid 2) was never used
    my %by_uid;
    $by_uid{ $_->[3] }++ for grep { $_->[0] eq 'object' } @{ $f->calls }[ $from .. $#{ $f->calls } ];
    is_deeply( [ sort keys %by_uid ], [3], 'every call to Odoo was made as the service login' );
    # the audit: the service login, person none, the reason, no acts_for
    my @audit = lines( $RUNS{$ctx}->get('audit_log') );
    my @call  = grep { ( $_->{event} // '' ) eq 'call' } @audit;
    ok( scalar @call, 'the audit holds the calls' );
    is_deeply( [ grep { ( $_->{login} // '' ) ne 'paysvc' } @call ], [], 'every call line names the service login as the actor' );
    is_deeply( [ grep { ( $_->{via} // '' ) ne 'paysvc' } @call ], [], '... and as via' );
    is_deeply( [ grep { ( $_->{person} // '' ) ne 'none' } @audit ], [], 'every line says person: none' ) or diag $JSON->encode( [ grep { ( $_->{person} // '' ) ne 'none' } @audit ] );
    is_deeply( [ grep { ( $_->{reason} // '' ) ne 'provider-confirmed' } @audit ], [], '... with the reason provider-confirmed' );
    is_deeply( [ grep { exists $_->{acts_for} } @audit ], [], '... and carries no acts_for: no person was acted for' );
    is_deeply( [ grep { ( $_->{uid} // 3 ) != 3 } @audit ], [], 'no line carries another uid' );
    ok( ( grep { ( $_->{model} // '' ) eq 'payment.transaction' && ( $_->{method} // '' ) eq 'create' } @call ), 'the create of the transaction is in the audit' );
    # Odoo's cron then posts it, as for pay.record
    is( Odoo::Test::PayFixture->cron($f), 1, 'Odoo\'s cron post-processes the transaction' );
    my ( undef, $r2 ) = settle_go($f);
    my $q = returned($r2);
    is_deeply( [ @$q{qw(outcome created post_processed journal payment_state order_state)} ], [ 'recorded', 0, 1, 6, 'posted', 'sale' ], 'the retry after the cron answers recorded with post_processed 1, the payment posted, the order confirmed' );
}

# ---- a call made with a person's session is accepted, and the person is not used --------------------------------------------------
{
    my $f = world();
    my %pp   = params($f);
    my $from = scalar @{ $f->calls };
    my $ctx  = caller_ctx( cfg(), $f, $ALICE );
    my $plan = op( $ctx, 'pay.settle', %pp )->run;
    my $res  = apply( $ctx, $plan );
    ok( $res->ok, 'a call made with a customer\'s credential is accepted' );
    my %uids;
    $uids{ $_->[3] }++ for grep { $_->[0] eq 'object' } @{ $f->calls }[ $from .. $#{ $f->calls } ];
    ok( !$uids{7} && $uids{3}, '... and the customer\'s credential is not used: every call is the service login\'s' ) or diag $JSON->encode( \%uids );
    my @audit = lines( $RUNS{$ctx}->get('audit_log') );
    is_deeply( [ grep { ( $_->{login} // '' ) ne 'paysvc' } grep { ( $_->{event} // '' ) eq 'call' } @audit ], [], 'the audit names the service login, not the customer' );
    ok( ( grep { ( $_->{actor} // '' ) eq 'caller' } @audit ), '... and the caller as the audit\'s actor, as for any run' );
}

# ---- the service credential ------------------------------------------------------------------------------------------------------
{
    my $f = world();
    my %pp = params($f);
    my $from = scalar @{ $f->calls };
    my $e = caught { op( caller_of( $f, act_as_conf => undef ), 'pay.settle', %pp )->run };
    is( code_of($e), 'refused/no-service-credential', 'without a service credential it is refused no-service-credential' );
    like( msg($e), qr/act_as_conf/, '... naming the key' );
    is( scalar @{ writes($f) }, 0, '... and nothing was written' );
    # the credential is asked for before anything about the order: no order is read
    ok( !( grep { $_->[0] eq 'object' && ( $_->[5] // '' ) eq 'sale.order' } @{ $f->calls }[ $from .. $#{ $f->calls } ] ), '... and no order was read' );
}

# ---- pay_settle = off ---------------------------------------------------------------------------------------------------------------
{
    my $f = world();
    my $e = caught { op( caller_of( $f, pay_settle => 'off' ), 'pay.settle', params($f) )->run };
    is( code_of($e), 'refused/not-permitted', 'pay_settle = off is refused not-permitted' );
    like( msg($e), qr/pay_settle/, '... naming the key' );
    is( scalar @{ tx_rows($f) }, 0, '... and nothing was made' );
    ok( !caught { op( caller_of( $f, pay_settle => 'on' ), 'pay.settle', params($f) )->run }, 'pay_settle = on is the default, said or not' );
    ok( !caught { op( caller_of($f), 'pay.settle', params($f) )->run }, 'and with no key the operation is on' );
    # pay.record is not affected by the key
    ok( !caught { op( caller_ctx( cfg( pay_settle => 'off' ), $f, $ALICE ), 'pay.record', do { my %p = params($f); delete $p{access_token}; %p } )->run }, 'pay.record does not depend on pay_settle' );
    # a plan made while it was on is refused at apply when the config now says off
    my $ctx  = caller_of($f);
    my $plan = op( $ctx, 'pay.settle', params($f) )->run;
    my $off  = caller_of( $f, pay_settle => 'off' );
    my $e2   = caught { apply( $off, $plan ) };
    is( code_of($e2), 'refused/not-permitted', 'a plan made while it was on is refused at apply once the key is off' );
    is( scalar @{ tx_rows($f) }, 0, '... with nothing made' );
    is( ref( caught { cfg( pay_settle => 'maybe' ) } ) ? 'refused' : 'accepted', 'refused', 'a value other than on or off is a config error' );
}

# ---- the token binds the call to the order ----------------------------------------------------------------------------------------
{
    my $f = world();
    my $wrong   = caught { settle_plan( $f, access_token => 'TOK-ALICE-ONF' ) };
    my $missing = caught { settle_plan( $f, order => 'S99999' ) };
    my $other   = caught { settle_plan( $f, access_token => 'TOK-ALICE-TWO' ) };    # a real token, of another order
    my $notoken = caught { settle_plan( $f, order => 'S00012', access_token => 'anything' ) };    # an order that holds no token
    is( code_of($wrong), 'refused/not-found', 'a wrong token is refused not-found' );
    is( code_of($missing), 'refused/not-found', 'an order that is not there is refused not-found' );
    is( code_of($other), 'refused/not-found', 'another order\'s token is refused not-found' );
    is( code_of($notoken), 'refused/not-found', 'an order that holds no token matches no token' );
    is( msg($wrong), msg($missing), 'the message is the same for a wrong token and for a missing order' );
    is( $JSON->encode( { %$wrong } ), $JSON->encode( { %$missing } ), 'and so is every field of the error' );
    is( $JSON->encode( { %$wrong } ), $JSON->encode( { %$notoken } ), '... and for an order that holds no token' );
    unlike( $JSON->encode( { %$wrong } ), qr/TOK-/, 'the error names no token' );
    is( scalar @{ tx_rows($f) }, 0, 'nothing was made' );
    is( scalar @{ writes($f) }, 0, '... and nothing was written' );
    is( code_of( caught { settle_plan( $f, access_token => '' ) } ), 'usage/', 'an empty token is a usage error' );
    like( msg( caught { settle_plan( $f, access_token => '' ) } ), qr/'access_token'/, '... naming the field' );
    my %p = params($f);
    delete $p{access_token};
    is( code_of( caught { op( caller_of($f), 'pay.settle', %p )->run } ), 'usage/', 'a call with no token is a usage error' );
    # the comparison is the constant-time one
    my @seen;
    {
        my %pp = params($f);
        no warnings 'redefine';
        my $real = \&Odoo::Util::const_eq;
        local *Odoo::Util::const_eq = sub { push @seen, [@_]; $real->(@_) };
        op( caller_of($f), 'pay.settle', %pp )->run;
        caught { op( caller_of($f), 'pay.settle', %pp, access_token => 'nope' )->run };
    }
    is( scalar(@seen), 2, 'Odoo::Util::const_eq compared the token each time' );
    is_deeply( $seen[0], [ 'TOK-ALICE-ONE', 'TOK-ALICE-ONE' ], '... the caller\'s token with the order\'s own' );
    # the token check is after the version: a call with the token and an old version is changed, a wrong token never reaches it
    is( code_of( caught { settle_plan( $f, access_token => 'nope', version => 'v1:' . ( 'a' x 64 ) ) } ), 'refused/not-found', 'a wrong token is refused before the version is looked at' );
}

# ---- pay.record's rules, through pay.settle -------------------------------------------------------------------------------------
{
    my $f = world();
    my $v = version_of($f);
    $f->{data}{'sale.order.line'}{11}{product_uom_qty} = 3;
    my $e = caught { settle_plan( $f, version => $v ) };
    is( code_of($e), 'refused/changed', 'a quotation that changed since the version is refused changed' );
    my $new = version_of($f);
    like( msg($e), qr/\Q$new\E/, '... the message gives the new version' );
    $f = world();
    $e = caught { settle_plan( $f, amount => '14.41' ) };
    is( code_of($e), 'refused/amount-mismatch', 'another amount is amount-mismatch' );
    like( msg($e), qr/14\.40 GBP, not 14\.41 GBP/, '... naming both' );
    is( code_of( caught { settle_plan( $f, currency => 'JPY' ) } ), 'refused/amount-mismatch', 'another currency is amount-mismatch' );
    ok( !caught { settle_plan( $f, amount => '14.4' ) }, 'the same amount written 14.4 is the same amount' );
    for my $case ( [ S00002 => 'cancelled', 'TOK-ALICE-TWO' ], [ S00003 => 'already-paid', 'TOK-ALICE-THREE' ], [ S00004 => 'expired', 'TOK-ALICE-FOUR' ], [ S00006 => 'not-a-quotation', 'TOK-ALICE-SIX' ] ) {
        my ( $name, $why, $tok ) = @$case;
        my $pay = op( caller_ctx( cfg(), $f, $ALICE ), 'pay.payable', order => $name, access_token => $tok )->run;
        my $e2 = caught { settle_plan( $f, order => $name, access_token => $tok, version => $pay->{version}, amount => $pay->{amount}, payment_intent => "pi_MADEUP_$name" ) };
        is( code_of($e2), "refused/$why", "$name: refused $why" );
    }
    my $p5 = op( caller_ctx( cfg(), $f, $ALICE ), 'pay.payable', order => 'S00005', access_token => 'TOK-ALICE-FIVE' )->run;
    is( code_of( caught { settle_plan( $f, order => 'S00005', access_token => 'TOK-ALICE-FIVE', version => $p5->{version}, amount => '1.00', payment_intent => 'pi_MADEUP_S5' ) } ),
        'refused/amount-mismatch', 'an order with nothing to pay has no amount to record' );
    for my $case ( [ '{"journal_id":7,"payment_method_line_id":5}', qr/journal_id: given 7, the provider's journal is 6/ ], [ '{"journal_id":6,"payment_method_line_id":1}', qr/payment_method_line_id: given 1/ ] ) {
        my $e3 = caught { settle_plan( $f, postings => $case->[0] ) };
        is( code_of($e3), 'refused/postings-mismatch', 'postings-mismatch' );
        like( msg($e3), $case->[1], '... naming the values' );
    }
    is( code_of( caught { settle_plan( $f, postings => '{"journal_id":6}' ) } ), 'usage/', 'a posting left out is usage: OOM defaults none' );
    my $fd = world();
    $fd->{data}{'payment.provider'}{14}{state} = 'disabled';
    is( code_of( caught { settle_plan($fd) } ), 'refused/provider-disabled', 'a disabled provider is refused' );
    is( code_of( caught { settle_plan( $f, provider_id => 15 ) } ), 'refused/no-provider', 'a provider that is not stripe is refused' );
    is( code_of( caught { settle_plan( $f, provider_id => 99 ) } ), 'refused/no-provider', 'a provider that is not there is refused' );
    my $fm = world();
    $fm->{data}{'payment.provider'}{14}{payment_method_ids} = [43];
    is( code_of( caught { settle_plan($fm) } ), 'refused/no-payment-method', 'a provider with no card method is refused' );
    my $fu = Odoo::Test::PayFixture->world();    # providers unreadable
    my $eu = caught { settle_plan($fu) };
    is( code_of($eu), 'refused/not-permitted', 'a service login that cannot read payment.provider is refused not-permitted' );
    like( msg($eu), qr/payment\.provider/, '... naming the right' );
    for my $k (qw(provider_id order version amount currency payment_intent charge checkout_session balance_transaction fee fee_currency net paid_at livemode postings)) {
        my %q = params($f);
        delete $q{$k};
        my $ek = caught { op( caller_of($f), 'pay.settle', %q )->run };
        like( msg($ek), qr/\Apay\.settle: .*'\Q$k\E'|'\Q$k\E'/, "$k is required, and named" );
    }
    is( scalar @{ tx_rows($f) }, 0, 'no refused call made a transaction' );
    is( scalar @{ writes($f) }, 0, '... or any write' );
}

# ---- idempotent first: a retry is recorded, and a conflict is a conflict ---------------------------------------------------------------
{
    my $f = world();
    my ( undef, $res ) = settle_go($f);
    ok( $res->ok, 'the first call records' );
    my $count = scalar @{ writes($f) };
    my ( $p2, $r2 ) = settle_go($f);
    is_deeply( [ map { $_->{bucket} } @{ $p2->changes } ], ['recorded'], 'the retry plans bucket recorded' );
    ok( $r2->ok, '... and applies' );
    is( returned($r2)->{outcome}, 'recorded', '... answering recorded' );
    is( returned($r2)->{created}, 0, '... created 0' );
    is( scalar @{ tx_rows($f) }, 1, '... with no second transaction' );
    is( scalar @{ writes($f) }, $count, '... and nothing written' );
    # the token has since been regenerated: the retry is still recorded, the first record would need the new one
    $f->{data}{'sale.order'}{1}{access_token} = 'TOK-REGENERATED';
    my ( undef, $r3 ) = settle_go($f);
    is( returned($r3)->{outcome}, 'recorded', 'a retry is recorded even when the order\'s token has since been regenerated' );
    is( scalar @{ tx_rows($f) }, 1, '... still one transaction' );
    my ( undef, $r4 ) = settle_go( $f, access_token => 'TOK-REGENERATED' );
    is( returned($r4)->{outcome}, 'recorded', '... and with the new token' );
    # the version or the order's state do not matter to a retry
    $f->{data}{'sale.order.line'}{11}{price_unit} = 9;
    my ( undef, $r5 ) = settle_go( $f, version => 'v1:' . ( '0' x 64 ), access_token => 'whatever' );
    is( returned($r5)->{outcome}, 'recorded', 'the idempotency check comes first, whatever the version, the token or the order\'s state now' );
    # another payment for the same PaymentIntent
    my $e = caught { settle_plan( $f, amount => '14.41' ) };
    is( code_of($e), 'refused/conflict', 'the same PaymentIntent with another amount is a conflict' );
    like( msg($e), qr/field amount/, '... naming the amount' );
    like( msg( caught { settle_plan( $f, currency => 'JPY' ) } ), qr/field currency/, '... the currency' );
    $e = caught { settle_plan( $f, order => 'S00009', access_token => 'TOK-ALICE-NINE', version => 'v1:' . ( 'a' x 64 ) ) };
    is( code_of($e), 'refused/conflict', 'the same PaymentIntent for another order is a conflict' );
    like( msg($e), qr/field order/, '... naming the order' );
    is( scalar @{ tx_rows($f) }, 1, 'nothing more was made' );
    # a first record with the old token, after the regeneration, is not found
    my $f2 = world();
    $f2->{data}{'sale.order'}{1}{access_token} = 'TOK-REGENERATED';
    is( code_of( caught { settle_plan($f2) } ), 'refused/not-found', 'a first record always needs the current token' );
}

# ---- a timeout where Odoo may have acted ends as one transaction ---------------------------------------------------------------------
{
    # the write that makes the transaction done is sent and never answered: the draft exists
    my $f = world();
    my $ctx  = caller_of($f);
    my $plan = op( $ctx, 'pay.settle', params($f) )->run;
    $f->{fail}{'payment.transaction.write'} = Odoo::Error->new( kind => 'transport', message => 'timed out', sent => 1, write => 1 );
    my $res = apply( $ctx, $plan );
    ok( !$res->ok, 'a timeout is not a success: the caller is told to retry' );
    like( $JSON->encode( $res->to_hash ), qr/timed out/, '... the result says what happened' );
    is( scalar @{ tx_rows($f) }, 1, 'the transaction Odoo made is there' );
    is( tx_rows($f)->[0]{state}, 'draft', '... in draft' );
    delete $f->{fail}{'payment.transaction.write'};
    my ( $p2, $r2 ) = settle_go($f);
    is_deeply( [ map { $_->{bucket} } @{ $p2->changes } ], ['record'], 'the retry plans to finish it' );
    like( $p2->changes->[0]{line}, qr/finish the transaction/, '... and says so' );
    ok( $r2->ok, 'the retry applies' ) or diag $JSON->encode( $r2->to_hash );
    is( scalar @{ tx_rows($f) }, 1, 'still one transaction, never a second' );
    is( tx_rows($f)->[0]{state}, 'done', '... now done' );
    like( tx_rows($f)->[0]{state_message}, qr/recorded without a customer session \(pay\.settle\)/, '... noted as recorded by pay.settle' );
    is( returned($r2)->{outcome}, 'recorded', 'and the answer is recorded' );
    is( returned($r2)->{created}, 0, '... by the earlier attempt: created 0' );
    my ( $p3, $r3 ) = settle_go($f);
    is_deeply( [ map { $_->{bucket} } @{ $p3->changes } ], ['recorded'], 'a third call is recorded, and writes nothing' );
    is( scalar @{ tx_rows($f) }, 1, '... with one transaction' );
    is( Odoo::Test::PayFixture->cron($f), 1, 'Odoo\'s cron then posts it' );
}
{
    # the create is sent, Odoo makes the transaction, and the answer is lost
    my $f = world();
    my $orig = $f->{methods}{'payment.transaction.create'};
    my $lose = 1;
    $f->{methods}{'payment.transaction.create'} = sub ( $fk, $margs, $kw ) {
        my $id = $orig->( $fk, $margs, $kw );
        if ($lose) { $lose = 0; Odoo::Error->throw( kind => 'transport', message => 'timed out after the create', sent => 1, write => 1 ) }
        return $id;
    };
    my $ctx  = caller_of($f);
    my $plan = op( $ctx, 'pay.settle', params($f) )->run;
    my $res  = apply( $ctx, $plan );
    ok( !$res->ok, 'a timeout on the create is reported, not hidden' );
    is( scalar @{ tx_rows($f) }, 1, 'Odoo made the transaction' );
    my ( undef, $r2 ) = settle_go($f);
    ok( $r2->ok, 'the retry applies' ) or diag $JSON->encode( $r2->to_hash );
    is( scalar @{ tx_rows($f) }, 1, 'and ends as one transaction, never a second' );
    is( tx_rows($f)->[0]{state}, 'done', '... done' );
    is( returned($r2)->{outcome}, 'recorded', '... recorded' );
}
{
    # a transport failure before anything was sent: nothing made, the retry records
    my $f = world();
    my $ctx  = caller_of($f);
    my $plan = op( $ctx, 'pay.settle', params($f) )->run;
    $f->{fail}{'payment.transaction.create'} = Odoo::Error->new( kind => 'transport', message => 'connection refused' );
    ok( !apply( $ctx, $plan )->ok, 'a transport failure is reported' );
    is( scalar @{ tx_rows($f) }, 0, 'nothing was made' );
    delete $f->{fail}{'payment.transaction.create'};
    my ( undef, $r2 ) = settle_go($f);
    ok( $r2->ok && returned($r2)->{created} == 1 && scalar @{ tx_rows($f) } == 1, 'and the retry records it, once' );
}

# ---- the token is nowhere ------------------------------------------------------------------------------------------------------------
{
    my $f = world();
    my ( $plan, $res, $ctx ) = settle_go($f);
    settle_go($f);    # a retry
    caught { settle_plan( $f, access_token => 'TOK-GUESS-WRONG' ) };
    my %found;
    my @dirs = ($tmp);
    File::Find::find( { no_chdir => 1, wanted => sub {
        return if !-f $_ || $_ =~ m{/svc\.(?:key|conf)\z};
        my $t = slurp($_);
        $found{$_}++ if $t =~ /TOK-ALICE-ONE|TOK-GUESS-WRONG/;
    } }, @dirs );
    is_deeply( [ sort keys %found ], [], 'the token is in no file: no plan, journal, run folder, audit line or report' ) or diag join ', ', sort keys %found;
    unlike( $JSON->encode( $plan->to_hash ), qr/TOK-/, 'nor in the plan as it is shown' );
    unlike( $JSON->encode( $res->to_hash ), qr/TOK-/, 'nor in the result' );
    unlike( join( "\n", map { $JSON->encode($_) } lines( $RUNS{$ctx}->get('audit_log') ) ), qr/TOK-/, 'nor in the audit' );
    my @files;
    File::Find::find( { no_chdir => 1, wanted => sub { push @files, $_ if -f $_ && $_ =~ /(?:plan|journal|audit)/ } }, $tmp );
    ok( scalar(@files) >= 3, 'the files looked in include plans, journals and audits' ) or diag join ', ', @files;
}

# ---- other series --------------------------------------------------------------------------------------------------------------------
for my $s ( 16, 17, 19 ) {
    my $f = world( series => $s );
    is( code_of( caught { settle_plan($f) } ), 'refused/not-applicable', "Odoo $s is refused not-applicable" );
}

# ---- a person-bound plan and a person-less one are never confused -------------------------------------------------------------------------
{
    my $f = world();
    my $plan = op( caller_ctx( cfg(), $f, $ALICE ), 'pay.record', do { my %p = params($f); delete $p{access_token}; %p } )->run;
    is( $plan->acts_for->{login}, $ALICE, 'a pay.record plan acts for the person' );
    ok( !exists $plan->acts_for->{person}, '... and is not person none' );
    my $splan = settle_plan($f);
    is( $splan->acts_for->{person}, 'none', 'a pay.settle plan is person none' );
    isnt( $plan->changes->[0]{handler}, $splan->changes->[0]{handler}, 'and the handlers differ' );
}

# ---- the README -----------------------------------------------------------------------------------------------------------------------
{
    my $text = slurp('packs/pay/README.md');
    for my $w ( 'pay.settle', 'pay_settle', 'provider-confirmed', 'person: none', 'access_token', 'no-service-credential', 'not-permitted', 'recorded without a customer session' ) {
        like( $text, qr/\Q$w\E/, "README names $w" );
    }
    like( slurp('docs/OPS.md'), qr/pay_settle/, 'docs/OPS.md names the config key' );
}

done_testing;
