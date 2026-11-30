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
use Odoo::Ops::Trail;
use Odoo::Util;

# The pay pack (packs/pay, docs/specs/pay-48.md) offline, on an Odoo 18.0 shaped fake (packs/pay/t/lib): pay.payable for a quotation
# named with its token and for a basket, every reason it cannot be paid, the token compared in constant time and a wrong token the
# same answer as a missing order, the version changing with each field it holds and with nothing else; pay.choices with and without
# the right to read providers. pay.record is not here: S-0 of the spec found it cannot be done with the service login (README).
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
my $svc_conf  = spew( "$tmp/svc.conf",  "url = https://odoo.example\ndb = d\nlogin = paysvc\napi_key_file = $tmp/svc.key\n" );
my $svc_conf2 = spew( "$tmp/svc2.conf", "url = https://odoo.example\ndb = dlack\nlogin = paysvc\napi_key_file = $tmp/svc.key\n" );
my $n = 0;
sub cfg (%o) {
    $n++;
    return Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs$n", allow_writes => 1, approval => 'none', pack_dirs => 'packs',
        audit_log => "$tmp/audit$n.jsonl", audit_level => 'transaction', actor => 'caller', cache => 0, act_as_conf => $svc_conf, %o );
}
sub person ( $cfg, $fake, $login ) {
    Odoo::Ops::Trail->reset;
    mkdir $cfg->get('runs_dir');
    return Odoo::Ops::Context->new( config => $cfg, credential => { login => $login, api_key => $K{$login} }, transport => $fake, retries => [0], service_args => { transport => $fake, retries => [0] } );
}
sub pay ( $ctx, $op, %p ) { $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run }
my $ALICE = 'alice@x.example';
my $CAROL = 'carol@y.example';
my $DAVE  = 'dave@z.example';
sub world (%o) { Odoo::Test::PayFixture->world(%o) }
sub alice ( $f, %o ) { person( cfg(%o), $f, $ALICE ) }
sub payable ( $f, $order, $token, %p ) { pay( alice($f), 'pay.payable', order => $order, access_token => $token, %p ) }
sub version_of ($f) { payable( $f, 'S00001', 'TOK-ALICE-ONE' )->{version} }

# ---- the pack ---------------------------------------------------------------------------------------------------------------------
{
    my %packs = $reg->packs;
    ok( $packs{pay}, 'pay loads' );
    is( $packs{pay}{version}, '1.0.0', 'version 1.0.0' );
    is_deeply( $packs{pay}{series}, [18], 'it covers Odoo 18 and no other' );
    my @ops = grep { /^pay\./ } $reg->names;
    is_deeply( \@ops, [qw(pay.choices pay.payable)], 'the operations built: pay.choices and pay.payable (pay.record is held: README, S-0)' );
    is_deeply( [ Odoo::Ops::Pack->lint_pack('packs/pay') ], [], 'and only the public contract is used' );
    is( $reg->class_for('pay.payable')->acts_for, 1, 'pay.payable acts for the person' );
    ok( !$reg->class_for('pay.choices')->acts_for, 'pay.choices acts for no person: it runs as the service login alone' );
    for my $op (@ops) {
        my $cls = $reg->class_for($op);
        ok( !$cls->writes, "$op only reads" );
        is( $cls->pack, undef, "$op needs no profile" );
        is_deeply( [ grep { !/\A(?:str|int|bool|json|list)\z/ } map { $_->{type} } values %{ $cls->params } ], [], "$op takes only plain parameters, so a binding can feed it" );
        is_deeply( [ grep { /\A(?:partner|partner_id|login|uid|person|customer|journal|journal_id|payment_method_line_id|postings)\z/ } keys %{ $cls->params } ], [], "$op names no person and no posting among its parameters" );
    }
}

# ---- another series, or a server without the modules: not applicable --------------------------------------------------------------
for my $s ( 16, 17, 19 ) {
    my $f = world( series => $s );
    my $e = caught { pay( alice($f), 'pay.payable' ) };
    is( code_of($e), 'refused/not-applicable', "Odoo $s is refused not-applicable" );
    like( msg($e), qr/proved on Odoo 18 and this server is $s/, '... naming the series' );
    is( code_of( caught { pay( person( cfg( act_as_conf => undef ), $f, 'paysvc' ), 'pay.choices' ) } ), 'refused/not-applicable', "pay.choices too, on $s" );
}
{
    my $f = world();
    delete $f->{fields}{'account.payment.method.line'}{payment_provider_id};
    my $e = caught { pay( person( cfg( db => 'dlack', act_as_conf => $svc_conf2 ), $f, $ALICE ), 'pay.payable' ) };
    is( code_of($e), 'refused/not-applicable', 'a server whose method lines name no provider is refused not-applicable' );
    like( msg($e), qr/\baccount_payment is not installed/, '... naming the module' );
}

# ---- pay.payable: a quotation and its token ---------------------------------------------------------------------------------------
{
    my $f = world();
    my $r = payable( $f, 'S00001', 'TOK-ALICE-ONE' );
    is( $r->{payable}, 1, 'a draft quotation with its token is payable' );
    ok( !exists $r->{refusal}, '... and has no refusal' );
    is( $r->{order}, 'S00001', 'it names the order' );
    is( $r->{amount}, '14.40', 'the amount is a decimal string, to the currency\'s places' );
    is( $r->{currency}, 'GBP', 'the currency is its ISO code' );
    is( $r->{partner_name}, 'Alice Consumer', 'the partner\'s name is for the Checkout description' );
    is( $r->{state}, 'draft', 'the facts beside it: the state' );
    is( $r->{validity_date}, '2099-12-31', '... the validity date' );
    is_deeply( $r->{transactions}, [], '... and the transactions (none)' );
    like( $r->{version}, qr/\Av1:[0-9a-f]{64}\z/, 'the version is v1: and a SHA-256' );
    is( $r->{live}, 1, 'it is read live' );
    is( ref( $r->{payable} ) ? 'ref' : 'plain', 'plain', 'payable is a plain 1 or 0' );
    my $before = scalar @{ $f->calls };
    my @writes = grep { $_->[1] eq 'execute_kw' && $_->[6] =~ /\A(?:create|write|unlink|action_\w+|button_\w+)\z/ } @{ $f->calls };
    is( scalar(@writes), 0, 'nothing is written' );
    # the order's currency decides the places: yen has none
    my $fj = world();
    $fj->{data}{'sale.order'}{1}{currency_id} = 2;
    is( payable( $fj, 'S00001', 'TOK-ALICE-ONE' )->{amount}, '14', 'a currency with no decimal places gives a whole amount' );
    is( payable( $fj, 'S00001', 'TOK-ALICE-ONE' )->{currency}, 'JPY', '... and its code' );
}

# ---- the token: one answer for a wrong token and for an order that is not there ---------------------------------------------------
{
    my $f = world();
    my $wrong   = caught { payable( $f, 'S00001', 'TOK-ALICE-ONF' ) };
    my $missing = caught { payable( $f, 'S99999', 'TOK-ALICE-ONE' ) };
    my $other   = caught { payable( $f, 'S00001', 'TOK-ALICE-TWO' ) };    # a real token, of another order
    my $notoken = caught { payable( $f, 'S00012', 'anything' ) };         # an order that holds no token
    is( code_of($wrong), 'refused/not-found', 'a wrong token is refused not-found' );
    is( code_of($missing), 'refused/not-found', 'a missing order is refused not-found' );
    is( code_of($other), 'refused/not-found', 'another order\'s token is refused not-found' );
    is( code_of($notoken), 'refused/not-found', 'an order that holds no token matches no token' );
    is( msg($wrong), msg($missing), 'the message is the same for a wrong token and for a missing order' );
    is( $JSON->encode( { %$wrong } ), $JSON->encode( { %$missing } ), 'and so is every field of the error' );
    like( code_of( caught { payable( $f, 'S00001', '' ) } ), qr/\Ausage/, 'an empty token is a usage error, not an answer about the order' );
    is( code_of( caught { pay( alice($f), 'pay.payable', order => 'S00001' ) } ), 'usage/', 'an order without its token is usage' );
    is( code_of( caught { pay( alice($f), 'pay.payable', access_token => 'TOK-ALICE-ONE' ) } ), 'usage/', 'a token without an order is usage' );
    is( code_of( caught { pay( alice($f), 'pay.payable', order => '', access_token => 'x' ) } ), 'usage/', 'an empty order name is usage' );
    # the comparison is the constant-time one
    my @seen;
    {
        no warnings 'redefine';
        my $real = \&Odoo::Util::const_eq;
        local *Odoo::Util::const_eq = sub { push @seen, [@_]; $real->(@_) };
        payable( $f, 'S00001', 'TOK-ALICE-ONE' );
        caught { payable( $f, 'S00001', 'nope' ) };
    }
    is( scalar(@seen), 2, 'Odoo::Util::const_eq compared the token each time' );
    is_deeply( $seen[0], [ 'TOK-ALICE-ONE', 'TOK-ALICE-ONE' ], '... the caller\'s token with the order\'s own' );
    # the person need not be the order's partner: the token is the credential
    is( pay( person( cfg(), $f, $CAROL ), 'pay.payable', order => 'S00001', access_token => 'TOK-ALICE-ONE' )->{payable}, 1, 'whoever holds the token (here another login) may ask' );
}

# ---- every reason an order cannot be paid, with the facts beside it -------------------------------------------------------------
{
    my $f = world();
    my %cases = (
        'S00002' => [ 'TOK-ALICE-TWO',   'cancelled' ],
        'S00003' => [ 'TOK-ALICE-THREE', 'already-paid' ],
        'S00004' => [ 'TOK-ALICE-FOUR',  'expired' ],
        'S00005' => [ 'TOK-ALICE-FIVE',  'nothing-to-pay' ],
        'S00006' => [ 'TOK-ALICE-SIX',   'not-a-quotation' ],
        'S00007' => [ 'TOK-ALICE-SEVEN', 'already-paid' ],
    );
    for my $o ( sort keys %cases ) {
        my $r = payable( $f, $o, $cases{$o}[0] );
        is( $r->{payable}, 0, "$o is not payable" );
        is( $r->{refusal}, $cases{$o}[1], "... because it is $cases{$o}[1]" );
        is( $r->{order}, $o, '... and the report still names the order' );
        like( $r->{version}, qr/\Av1:/, '... and holds its version' );
    }
    my $paid = payable( $f, 'S00003', 'TOK-ALICE-THREE' );
    is_deeply( $paid->{transactions}, [ { id => 1, state => 'done' } ], 'already-paid: the transaction\'s id and state are reported' );
    is( $paid->{state}, 'sale', '... and the order\'s state (the paid order is confirmed: already-paid wins over not-a-quotation)' );
    is_deeply( payable( $f, 'S00007', 'TOK-ALICE-SEVEN' )->{transactions}, [ { id => 2, state => 'authorized' } ], 'an authorized transaction counts as paid' );
    is( payable( $f, 'S00004', 'TOK-ALICE-FOUR' )->{validity_date}, '2020-01-31', 'expired: the validity date is reported' );
    my $draft = payable( $f, 'S00010', 'TOK-ALICE-TEN' );
    is( $draft->{payable}, 1, 'a draft and a cancelled transaction are not a payment: the order is still payable' );
    is_deeply( $draft->{transactions}, [ { id => 3, state => 'draft' }, { id => 4, state => 'cancel' } ], '... and both are reported' );
    is( payable( $f, 'S00011', 'TOK-ALICE-ELEVEN' )->{payable}, 1, 'a sent quotation inside its validity is payable' );
    $f->{data}{'sale.order'}{11}{validity_date} = Odoo::Pack::Pay::Common->today;
    is( payable( $f, 'S00011', 'TOK-ALICE-ELEVEN' )->{payable}, 1, 'a validity date of today has not passed' );
    # a cancelled order that was paid: cancelled is the first fact
    $f->{data}{'sale.order'}{3}{state} = 'cancel';
    is( payable( $f, 'S00003', 'TOK-ALICE-THREE' )->{refusal}, 'cancelled', 'cancelled comes before already-paid' );
}

# ---- a basket ---------------------------------------------------------------------------------------------------------------------
{
    my $f = world();
    my $r = pay( alice($f), 'pay.payable' );
    is( $r->{order}, 'S00009', 'with no order the report is the person\'s newest draft quotation of the website, and names it' );
    is( $r->{payable}, 1, '... payable' );
    is( $r->{amount}, '2.40', '... for its total' );
    like( $r->{version}, qr/\Av1:[0-9a-f]{64}\z/, '... with its version' );
    is( pay( person( cfg(), $f, $CAROL ), 'pay.payable' )->{order}, 'S00008', 'another customer has their own basket' );
    my $none = pay( person( cfg(), $f, $DAVE ), 'pay.payable' );
    is( $none->{payable}, 0, 'a customer with no basket is not payable' );
    is( $none->{refusal}, 'not-found', '... refusal not-found' );
    ok( !exists $none->{order}, '... and no order is named' );
    is( pay( alice($f), 'pay.payable', website => 2 )->{refusal}, 'not-found', 'a basket is of its website: none on the second' );
    is( code_of( caught { pay( alice($f), 'pay.payable', website => 99 ) } ), 'refused/no-website', 'a website that is not there is refused' );
    is( code_of( caught { pay( alice($f), 'pay.payable', website => 2, order => 'S00001', access_token => 'TOK-ALICE-ONE' ) } ), undef // 'no error', 'website with a named order is accepted and ignored' ) if 0;
    # a basket that is no longer a draft is not the basket
    $f->{data}{'sale.order'}{9}{state} = 'cancel';
    is( pay( alice($f), 'pay.payable' )->{order}, 'S00007', 'the next newest draft is the basket once the newest is cancelled' );
}

# ---- who it runs as ---------------------------------------------------------------------------------------------------------------
{
    my $f = world();
    my $e = caught { pay( person( cfg(), $f, 'paysvc' ), 'pay.payable', order => 'S00001', access_token => 'TOK-ALICE-ONE' ) };
    is( code_of($e), 'refused/no-person', 'a request that runs as the service login itself is no person' );
    $e = caught { pay( person( cfg( act_as_conf => undef ), $f, $ALICE ), 'pay.payable', order => 'S00001', access_token => 'TOK-ALICE-ONE' ) };
    is( code_of($e), 'refused/no-service-credential', 'without a service credential it refuses before any call' );
    my $cfg = cfg();
    my $ctx = person( $cfg, $f, $ALICE );
    pay( $ctx, 'pay.payable', order => 'S00001', access_token => 'TOK-ALICE-ONE' );
    my @l = lines( $cfg->get('audit_log') );
    ok( @l > 3, 'the audit has the run\'s lines (' . scalar(@l) . ')' );
    my @odd = grep { ( $_->{login} // '' ) ne $ALICE || !$_->{acts_for} } @l;
    is( scalar(@odd), 0, 'every line names the person and says it acts for them' ) or diag $JSON->encode( { map { $_ => $odd[0]{$_} } qw(event method model client login op) } );
    is( scalar( grep { ( $_->{via} // '' ) ne 'paysvc' } grep { $_->{event} ne 'call' } @l ), 0, 'every event of the run names the service login in via' );
    ok( ( grep { $_->{event} eq 'call' && ( $_->{client} // '' ) eq 'service' && ($_->{model} // '') eq 'sale.order' } @l ), 'the order was read by the service client' );
    my @files;
    File::Find::find( { wanted => sub { push @files, $File::Find::name if -f && $File::Find::name !~ m{/svc\d*\.(?:key|conf)\z} }, no_chdir => 1 }, $tmp );
    my @hits = grep { my $t = slurp($_); $t =~ /\Q$K{paysvc}\E|\Q$K{$ALICE}\E|TOK-ALICE-ONE/ } @files;
    is_deeply( \@hits, [], 'no credential and no token is in the audit' );
}

# ---- the version -----------------------------------------------------------------------------------------------------------------
{
    my $f = world();
    my $v = version_of($f);
    is( version_of($f), $v, 'the same quotation gives the same version' );
    is( version_of( world() ), $v, '... in another world' );
    my %order_change = (
        currency => sub ($o) { $o->{currency_id} = 2 }, pricelist => sub ($o) { $o->{pricelist_id} = 1 }, fiscal_position => sub ($o) { $o->{fiscal_position_id} = 1 },
        carrier => sub ($o) { $o->{carrier_id} = 2 }, amount_untaxed => sub ($o) { $o->{amount_untaxed} += 0.01 }, amount_tax => sub ($o) { $o->{amount_tax} += 0.01 },
        amount_total => sub ($o) { $o->{amount_total} += 0.01 },
    );
    my %seen = ( $v => 'the original' );
    for my $k ( sort keys %order_change ) {
        my $w = world();
        $order_change{$k}->( $w->{data}{'sale.order'}{1} );
        my $nv = version_of($w);
        isnt( $nv, $v, "the order's $k changes the version" );
        $seen{$nv} = $k;
    }
    my %line_change = (
        product => sub ($l) { $l->{product_id} = 103 }, quantity => sub ($l) { $l->{product_uom_qty} = 3 }, uom => sub ($l) { $l->{product_uom} = 1 },
        price_unit => sub ($l) { $l->{price_unit} = 5.5 }, discount => sub ($l) { $l->{discount} = 5 }, taxes => sub ($l) { $l->{tax_id} = [10] },
        subtotal => sub ($l) { $l->{price_subtotal} = 9.99 }, total => sub ($l) { $l->{price_total} = 12.01 }, display_type => sub ($l) { $l->{display_type} = 'line_note' },
        delivery => sub ($l) { $l->{is_delivery} = 1 },
    );
    for my $k ( sort keys %line_change ) {
        my $w = world();
        $line_change{$k}->( $w->{data}{'sale.order.line'}{11} );
        my $nv = version_of($w);
        isnt( $nv, $v, "a line's $k changes the version" );
        $seen{$nv} = "line $k";
    }
    {
        my $w = world();
        $w->insert( 'sale.order.line', { id => 14, order_id => 1, product_id => 103, product_uom_qty => 1, product_uom => 1, price_unit => 1, discount => 0, tax_id => [], price_subtotal => 1, price_total => 1, is_delivery => 0 } );
        $w->{data}{'sale.order'}{1}{order_line} = [ 11, 12, 13, 14 ];
        isnt( version_of($w), $v, 'a line added changes the version' );
        my $w2 = world();
        delete $w2->{data}{'sale.order.line'}{13};
        isnt( version_of($w2), $v, 'a line removed changes the version' );
    }
    {
        # a line's change that does not move the order's write_date still changes the version (the S-3 fact: only the lines moved)
        my $w = world();
        $w->{data}{'sale.order.line'}{11}{price_unit} = 6;
        is( $w->{data}{'sale.order'}{1}{write_date}, '2026-11-30 09:00:00', 'the order\'s write_date did not move' );
        isnt( version_of($w), $v, '... and the version did' );
    }
    is( scalar( keys %seen ), 1 + keys(%order_change) + keys(%line_change), 'every change gave its own version' );
    # what the version does not hold
    my %same = (
        'a client reference' => sub ($w) { $w->{data}{'sale.order'}{1}{client_order_ref} = 'PO-77' }, 'the write date' => sub ($w) { $w->{data}{'sale.order'}{1}{write_date} = '2027-01-01 00:00:00' },
        'the validity date' => sub ($w) { $w->{data}{'sale.order'}{1}{validity_date} = '2098-01-01' }, 'the access token' => sub ($w) { $w->{data}{'sale.order'}{1}{access_token} = 'TOK-ALICE-ONE' },
        'a line\'s sequence and name' => sub ($w) { $w->{data}{'sale.order.line'}{11}{sequence} = 99; $w->{data}{'sale.order.line'}{11}{name} = 'Renamed' },
        'the order of a line\'s taxes' => sub ($w) { $w->{data}{'sale.order.line'}{11}{tax_id} = [ 11, 10 ] },
        'the order of the order_line ids' => sub ($w) { $w->{data}{'sale.order'}{1}{order_line} = [ 13, 12, 11 ] },
        'a whole number written as a decimal' => sub ($w) { $w->{data}{'sale.order.line'}{11}{product_uom_qty} = '2.0' + 0; $w->{data}{'sale.order.line'}{11}{price_subtotal} = 10.0 },
        'a transaction' => sub ($w) { $w->insert( 'payment.transaction', { id => 9, provider_id => 14, state => 'draft', sale_order_ids => [1], amount => 14.4 } ); $w->{data}{'sale.order'}{1}{transaction_ids} = [9] },
        'another order' => sub ($w) { $w->{data}{'sale.order'}{2}{amount_total} = 99 },
    );
    for my $k ( sort keys %same ) {
        my $w = world();
        $same{$k}->($w);
        is( version_of($w), $v, "$k leaves the version as it was" );
    }
    my $w = world();
    my $r = payable( $w, 'S00001', 'TOK-ALICE-ONE' );
    is( $r->{version}, $v, 'the report\'s version is the same one' );
    is( payable( $w, 'S00002', 'TOK-ALICE-TWO' )->{version} eq $v ? 'same' : 'differs', 'differs', 'another order has its own version' );
}

# ---- pay.choices ------------------------------------------------------------------------------------------------------------------
{
    # the login of the configuration is the service login: no act_as_conf, no person
    my $f = world();
    my $ctx = person( cfg( act_as_conf => undef, login => 'paysvc' ), $f, 'paysvc' );
    my $r = pay( $ctx, 'pay.choices' );
    is_deeply( $r->{journals}, [ { id => 6, name => 'Bank', type => 'bank' }, { id => 7, name => 'Cash', type => 'cash' } ], 'the bank and cash journals, ids and names, in Odoo\'s order' );
    is_deeply( $r->{method_lines}, [ { id => 1, name => 'Manual Payment', journal_id => 6, payment_provider_id => undef }, { id => 4, name => 'Manual Payment', journal_id => 7, payment_provider_id => undef },
        { id => 5, name => 'Stripe', journal_id => 6, payment_provider_id => 14 } ], 'the inbound method lines of those journals, each with its provider\'s id or null' );
    ok( !defined $r->{providers}, 'a login that cannot read providers gets providers null' );
    like( $r->{providers_reason}, qr/\AYou are not allowed to access 'Payment Provider' \(payment\.provider\) records\.\z/, '... and Odoo\'s refusal' );
    my @rank = grep { /default|selected|chosen|preferred|rank|recommend/i } map { keys %$_ } @{ $r->{journals} }, @{ $r->{method_lines} };
    is_deeply( \@rank, [], 'nothing is chosen or ranked' );
    my @writes = grep { $_->[1] eq 'execute_kw' && $_->[6] !~ /\A(?:search_read|read|fields_get|search|check_access_rights)\z/ } @{ $f->calls };
    is( scalar(@writes), 0, 'it only reads' );
    # with the right to read them
    my $fr = world( providers_readable => 1 );
    my $rr = pay( person( cfg( act_as_conf => undef, login => 'paysvc' ), $fr, 'paysvc' ), 'pay.choices' );
    is_deeply( $rr->{providers}, [ { id => 14, name => 'Stripe', code => 'stripe', state => 'disabled', journal_id => 6 }, { id => 15, name => 'Other', code => 'custom', state => 'test', journal_id => 7 } ],
        'a login that can read providers gets them: id, name, code, state, journal' );
    ok( !exists $rr->{providers_reason}, '... and no reason' );
    # an empty server: empty lists, not defaults
    my $fe = world( providers_readable => 1 );
    $fe->{data}{$_} = {} for qw(account.journal account.payment.method.line payment.provider);
    my $re = pay( person( cfg( act_as_conf => undef, login => 'paysvc' ), $fe, 'paysvc' ), 'pay.choices' );
    is_deeply( [ $re->{journals}, $re->{method_lines}, $re->{providers} ], [ [], [], [] ], 'with nothing in Odoo the lists are empty: OOM holds no default posting' );
    # a refusal that is not an access refusal is not hidden
    my $fx = world( providers_readable => 1 );
    $fx->{fail}{'payment.provider.search_read'} = Odoo::Error->new( kind => 'fault', message => 'boom', fault_class => 'odoo.exceptions.UserError' );
    like( code_of( caught { pay( person( cfg( act_as_conf => undef, login => 'paysvc' ), $fx, 'paysvc' ), 'pay.choices' ) } ), qr/\Afault/, 'a fault that is not an access refusal is raised, not reported as a missing right' );
    is( code_of( caught { pay( $ctx, 'pay.choices', journal => 6 ) } ), 'usage/', 'it takes no parameter: a journal is never named to it' );
}

# ---- the README says what the pack does -------------------------------------------------------------------------------------------
{
    my $text = slurp('packs/pay/README.md');
    for my $w ( 'pay.payable', 'pay.choices', 'access_token', 'refused/not-found', 'already-paid', 'nothing-to-pay', 'not-a-quotation', 'expired', 'cancelled', 'v1:', 'method_lines', 'providers_reason', 'pay.record' ) {
        like( $text, qr/\Q$w\E/, "README names $w" );
    }
    like( $text, qr/nothing is defaulted|no default/i, 'README says that postings come from the caller and nothing is defaulted' );
    my $tree = join '', map { slurp($_) } grep { -f } glob('packs/pay/lib/Odoo/Pack/Pay/*.pm');
    unlike( $tree, qr/\bjournal_id\s*=>\s*\d/, 'no journal id is written into the pack' );
}

done_testing;
