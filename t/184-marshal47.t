use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Client;
use Odoo::Error;
use Odoo::Test::FakeOdoo;
use Odoo::Transport::XMLRPC;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Plan;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

# marshal-47 (docs/specs/marshal-47.md), offline. Odoo commits an object call and only then marshals its answer; a method
# that answers None over XML-RPC makes its change and then fails with "cannot marshal None unless allow_none is enabled".
# The transport reports that call as done, with no answer and a mark; the Runner journals the mark and proves the call by verify.

my $NONE = 'cannot marshal None unless allow_none is enabled';

# ---- a canned XML-RPC peer ---------------------------------------------------------------------------------------
{
    package CannedHTTP;
    sub new ( $class, $reply ) { bless { reply => $reply, posts => [] }, $class }
    sub post ( $self, $url, $args ) {
        push @{ $self->{posts} }, [ $url, $args->{content} ];
        my $body = $args->{content} =~ /<methodName>authenticate</ ? '<methodResponse><params><param><value><int>2</int></value></param></params></methodResponse>' : $self->{reply};
        return { success => 1, status => 200, reason => 'OK', content => $body };
    }
    sub objects ($self) { scalar grep { $_->[0] =~ m{/object\z} } @{ $self->{posts} } }
}

sub fault_body ($string, $code = 1) {
    return "<?xml version=\"1.0\"?><methodResponse><fault><value><struct>"
        . "<member><name>faultCode</name><value>" . ( $code =~ /\A\d+\z/ ? "<int>$code</int>" : "<string>$code</string>" ) . "</value></member>"
        . "<member><name>faultString</name><value><string>$string</string></value></member>"
        . "</struct></value></fault></methodResponse>";
}
my $TRACE = "Traceback (most recent call last):\n  File \"odoo/addons/base/controllers/rpc.py\", line 128, in _xmlrpc\n"
    . "    return xmlrpc.client.dumps((result,), methodresponse=1, allow_none=False)\nTypeError: $NONE\n";

sub wire ($reply) {
    my $http = CannedHTTP->new($reply);
    return ( Odoo::Transport::XMLRPC->new( url => 'https://odoo.example', http => $http ), $http );
}
sub execute ( $t, $method ) { $t->call( 'object', 'execute_kw', 'db', 2, 'k', 'account.move', $method, [ [1] ], {} ) }

# ---- M-1: the transport ------------------------------------------------------------------------------------------
{
    my ( $t, $http ) = wire( fault_body($TRACE) );
    my @r = eval { execute( $t, 'action_post' ) };
    is( $@, '', 'the marshalling refusal of a write method is no error (traceback as faultString)' );
    is_deeply( \@r, [undef], 'it answers undef, as JSON-RPC does for the same method' );
    is( $t->take_answer, 'none-unmarshalled', 'and leaves the mark' );
    is( $t->take_answer, undef, 'which is read once' );
    is( $http->objects, 1, 'one request was made' );
}
{
    my ($t) = wire( fault_body($NONE) );
    my $r = eval { execute( $t, 'action_post' ) };
    is( $@, '', 'the bare fault text counts' );
    is( $t->take_answer, 'none-unmarshalled', 'with the mark' );
}
{
    my ($t) = wire( fault_body( 'whatever', $NONE ) );
    my $r = eval { execute( $t, 'action_post' ) };
    is( $@, '', 'the legacy endpoint puts the text in faultCode: counts too' );
}
{
    my ($t) = wire( fault_body($TRACE) );
    my $r = eval { execute( $t, 'search_read' ) };
    my $e = $@;
    isa_ok( $e, 'Odoo::Error', 'a read method with the fault' );
    is( $e->kind, 'fault', 'is a fault, not a commit' );
    is( $t->take_answer, undef, 'no mark' );
}
for my $text ( "cannot marshal None unless allow_none is enabled, really", "TypeError: cannot marshal &lt;class 'dict'&gt; objects", "cannot marshal None", "Not cannot marshal None unless allow_none is enabled" ) {
    my ($t) = wire( fault_body($text) );
    eval { execute( $t, 'action_post' ) };
    my $e = $@;
    ok( ref $e && $e->kind eq 'fault', "similar text is an error: $text" );
    is( $t->take_answer, undef, 'no mark' );
}
{
    my ($t) = wire( fault_body($TRACE) );
    eval { $t->call( 'common', 'version' ) };
    ok( ref $@ && $@->kind eq 'fault', 'the fault on another service is an error' );
    eval { $t->call( 'object', 'execute', 'db', 2, 'k', 'account.move', 'action_post', [1] ) };
    ok( ref $@ && $@->kind eq 'fault', 'and so is it on another method of the object service' );
}

# ---- the retry ladder never sends a marked call again ------------------------------------------------------------
{
    my ( $t, $http ) = wire( fault_body($TRACE) );
    my $client = Odoo::Client->new( url => 'https://odoo.example', db => 'db', login => 'u', api_key => 'k', transport => $t, retries => [ 0, 0, 0 ] );
    my $r = eval { $client->execute_kw( 'account.move', 'action_post', [ [1] ], {} ) };
    is( $@, '', 'through the client the call is done' );
    is( $r, undef, 'with no answer' );
    is( $http->objects, 1, 'it was sent once, never again by the ladder' );
    is( $client->{answer}, 'none-unmarshalled', 'the client keeps the mark for its caller' );
}
{
    my ( $t, $http ) = wire( fault_body($TRACE) );
    my $client = Odoo::Client->new( url => 'https://odoo.example', db => 'db', login => 'u', api_key => 'k', transport => $t, retries => [ 0, 0, 0 ] );
    eval { $client->execute_kw( 'account.move', 'search_read', [ [] ], { fields => ['name'] } ) };
    ok( ref $@ && $@->kind eq 'fault', 'a read with the fault is an error through the client too' );
    is( $http->objects, 1, 'a fault is never retried' );
}

# ---- M-2: the Runner ---------------------------------------------------------------------------------------------
{
    # a fake that answers like XML-RPC for the method "poke": it makes its change and answers nothing, with the mark
    package MarkFake;
    our @ISA = ('Odoo::Test::FakeOdoo');
    sub call ( $self, $service, $method, @args ) {
        my $r = $self->SUPER::call( $service, $method, @args );
        $self->{mark} = 'none-unmarshalled' if $self->{xmlrpc} && $service eq 'object' && ( $args[4] // '' ) eq 'poke';
        return $r;
    }
    sub take_answer ($self) { delete $self->{mark} }
}

my $tmp = tempdir( CLEANUP => 1 );
my $runs_dir = "$tmp/runs";
mkdir $runs_dir;
my $stamp = 0;

sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => $runs_dir, %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
my %SCOPE = ( 'x.thing' => [qw(create read write unlink search_read poke)] );
sub apply_call ( $fake, %change ) {
    my $plan = Odoo::Ops::Plan->new( op => 't.marshal', instance => ctx_for($fake)->instance, input_count => 1, scope => {%SCOPE} );
    $plan->add( bucket => 'c', action => 'call', model => 'x.thing', method => 'poke', ids => [1], key => 'k1', %change );
    $plan->finalize;
    my $dir = sprintf '%s/2026111%d%05d-%s', $runs_dir, 8, ++$stamp, $plan->op;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan );
    my $r = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir );
    my ( $hd, $ch ) = Odoo::Ops::Journal->read("$dir/journal.jsonl");
    return ( $r->to_hash, ( grep { $_->{outcome} } @$ch )[0] );
}
sub poke_fake (%o) {
    my $f = MarkFake->new(
        series => 18,
        fields  => { 'x.thing' => { name => { type => 'char', store => 1 }, qty => { type => 'integer', store => 1 } } },
        records => { 'x.thing' => [ { id => 1, name => 'one', qty => 1 } ] },
        methods => { 'x.thing.poke' => sub ( $fake, $margs, $kw ) { $fake->{data}{'x.thing'}{1}{qty} = 9 unless $o{inert}; return undef } },
    );
    $f->{xmlrpc} = $o{xmlrpc};
    return $f;
}
my %VERIFY = ( verify => { model => 'x.thing', ids => [1], fields => { qty => 9 } } );

{
    my ( $h, $j ) = apply_call( poke_fake( xmlrpc => 1 ), %VERIFY );
    is( $h->{applied}, 1, 'XML-RPC, with verify: the run ends applied' ) or diag explain $h;
    is( $h->{verified}, 1, 'the change is proven by its read-back' );
    like( $j->{answered}, qr/\Anone \(over XML-RPC Odoo cannot marshal an empty answer; the call ran\)\z/, 'the journal says answered: none' );
    is( $j->{outcome}, 'done', 'and the change is done' );
    is( $j->{after}{qty}, 9, 'the after-image is what Odoo holds' );
}
{
    my ( $h, $j ) = apply_call( poke_fake( xmlrpc => 1, inert => 1 ), %VERIFY );
    is( $h->{verified}, 0, 'a call that did not make the change is not proven by the mark' );
    is( $h->{not_verified}, 1, 'it is not verified' );
}
{
    my ( $h, $j ) = apply_call( poke_fake( xmlrpc => 1 ) );
    is( $h->{not_verified}, 1, 'XML-RPC, no verify: not verified' );
    is( $h->{verified}, 0, 'never reported proven' );
    like( $j->{unverified}, qr/\Aunverified: x\.thing poke ran but .*marshalled over XML-RPC.*no verify/, 'with the reason in the journal' );
    like( $j->{answered}, qr/\Anone/, 'and the mark' );
    is( $j->{outcome}, 'done', 'the call ran, so it is not a failure' );
}
{
    my ( $h, $j ) = apply_call( poke_fake(), %VERIFY );
    is( $h->{verified}, 1, 'JSON-RPC behaves as before: verified' );
    ok( !exists $j->{answered}, 'no answered line' );
    ( $h, $j ) = apply_call( poke_fake() );
    like( $j->{unverified} // '', qr/\Anot verified: x\.thing names no state field/, 'JSON-RPC with no verify keeps its own reason' );
    unlike( $j->{unverified}, qr/XML-RPC/, 'which does not blame the wire' );
}

done_testing;
