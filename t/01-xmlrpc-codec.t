use strict;
use warnings;
use utf8;
use Test::More;
use XML::LibXML;

use Odoo::Transport::XMLRPC;

# --- encoding ----------------------------------------------------------------

sub xml_of {
    my $xml = Odoo::Transport::XMLRPC::encode_request(@_);
    return XML::LibXML->load_xml(string => $xml);
}

{
    my $doc = xml_of('version');
    is( $doc->findvalue('/methodCall/methodName'), 'version', 'methodName' );
    is( $doc->findnodes('/methodCall/params/param')->size, 0, 'no params' );
}

{
    # The 0.48 regression: a db name that looks numeric must stay a string.
    my $doc = xml_of( 'authenticate', '12345', 'user', 'secret', {} );
    is( $doc->findvalue('//param[1]/value/string'),
        '12345', 'numeric-looking db name encoded as string' );
}

{
    my $doc = xml_of( 'execute_kw', 'db', 7, 'k', 'res.partner', 'search',
        [ [ [ 'name', 'ilike', 'x' ] ] ], { limit => 5 } );
    is( $doc->findvalue('//param[2]/value/int'), '7', 'uid as int' );
    is( $doc->findvalue('//param[5]/value/string'), 'search', 'method name' );

    # args: array > array (domain) > array (criterion) > strings
    my ($crit) = $doc->findnodes(
        '//param[6]/value/array/data/value/array/data/value[1]/array/data');
    ok( $crit, 'domain criterion nested three arrays deep' );
    is( $crit->findvalue('./value[2]/string'), 'ilike', 'operator in place' );

    is( $doc->findvalue('//param[7]/value/struct/member[name="limit"]/value/int'),
        '5', 'kwargs limit as int in struct' );
}

{
    my $doc = xml_of( 'm', undef, \1, \0, !!1, !!0, 2**33, 1.5 );
    is( $doc->findvalue('//param[1]/value/boolean'), '0', 'undef -> false' );
    is( $doc->findvalue('//param[2]/value/boolean'), '1', '\\1 -> true' );
    is( $doc->findvalue('//param[3]/value/boolean'), '0', '\\0 -> false' );
    is( $doc->findvalue('//param[4]/value/boolean'), '1', 'builtin true' );
    is( $doc->findvalue('//param[5]/value/boolean'), '0', 'builtin false' );
    is( $doc->findvalue('//param[6]/value/i8'), 2**33, 'large int -> i8' );
    is( $doc->findvalue('//param[7]/value/double'), '1.5', 'float -> double' );
}

{
    my $doc = xml_of( 'm', 'Müller & <söhne>' );
    is( $doc->findvalue('//param[1]/value/string'),
        'Müller & <söhne>', 'utf8 and markup survive escaping' );
}

# --- decoding ----------------------------------------------------------------

sub decode { Odoo::Transport::XMLRPC::decode_response(@_) }

{
    my $r = decode(<<'XML');
<?xml version="1.0"?>
<methodResponse><params><param><value><struct>
  <member><name>server_version</name><value><string>16.0</string></value></member>
  <member><name>protocol_version</name><value><int> 1 </int></value></member>
  <member><name>active</name><value><boolean>1</boolean></value></member>
  <member><name>gone</name><value><nil/></value></member>
  <member><name>bare</name><value>plain text</value></member>
  <member><name>ids</name><value><array><data>
     <value><int>3</int></value><value><i4>4</i4></value>
  </data></array></value></member>
</struct></value></param></params></methodResponse>
XML
    is( $r->{server_version}, '16.0', 'string member' );
    cmp_ok( $r->{protocol_version}, '==', 1, 'int member, whitespace tolerated' );
    is( $r->{active}, 1, 'boolean true -> 1' );
    ok( !defined $r->{gone}, 'nil -> undef' );
    is( $r->{bare}, 'plain text', 'untyped value -> string' );
    is_deeply( $r->{ids}, [ 3, 4 ], 'array of ints' );
}

{
    my $err = do {
        local $@;
        eval {
            decode(<<'XML');
<?xml version="1.0"?>
<methodResponse><fault><value><struct>
  <member><name>faultCode</name><value><int>2</int></value></member>
  <member><name>faultString</name><value><string>Access Denied</string></value></member>
</struct></value></fault></methodResponse>
XML
        };
        $@;
    };
    isa_ok( $err, 'Odoo::Error', 'fault dies with Odoo::Error' );
    ok( $err->is_fault, 'kind is fault' );
    like( $err->message, qr/Access Denied/, 'faultString surfaced' );
    is( $err->code, 2, 'faultCode surfaced' );
}

{
    my $err = do {
        local $@;
        eval { decode('<html>proxy interception page</html>') };
        $@;
    };
    isa_ok( $err, 'Odoo::Error', 'non-RPC response dies' );
    ok( $err->is_transport, 'and is a transport error (retryable)' );
}

done_testing;
