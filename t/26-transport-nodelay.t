use strict;
use warnings;
use Test::More;
use IO::Socket::INET;
use Socket qw(IPPROTO_TCP TCP_NODELAY);
use Odoo::Transport;

# The client every transport builds turns Nagle off on its connections
# (Odoo::Transport::HTTP): measured 2026-12-07, ~40 ms a call with it on.

plan skip_all => 'HTTP::Tiny has no _open_handle here' unless HTTP::Tiny->can('_open_handle');

my $srv = IO::Socket::INET->new( Listen => 5, LocalAddr => '127.0.0.1', LocalPort => 0, Proto => 'tcp', ReuseAddr => 1 )
    or plan skip_all => "no loopback listener: $!";
my $port = $srv->sockport;

my $pid = fork // die "fork: $!";
if ( !$pid ) {    # one connection, two requests (keep-alive), then out
    my $c = $srv->accept or exit 1;
    for ( 1 .. 2 ) {
        my $len = 0;
        while ( my $l = <$c> ) {
            $len = $1 if $l =~ /^Content-Length:\s*(\d+)/i;
            last if $l eq "\r\n";
        }
        read $c, my $body, $len if $len;
        print {$c} "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}";
    }
    close $c;
    exit 0;
}
close $srv;

my $http = Odoo::Transport::http_client( timeout => 5 );
isa_ok $http, 'HTTP::Tiny', 'the client';
isa_ok $http, 'Odoo::Transport::HTTP', 'the client';

my $before = Odoo::Transport::HTTP::nodelay_set();
my $r = $http->post( "http://127.0.0.1:$port/x", { headers => { 'Content-Type' => 'application/json' }, content => '{"a":1}' } );
ok $r->{success}, 'a POST is answered' or diag "$r->{status} $r->{content}";
is Odoo::Transport::HTTP::nodelay_set() - $before, 1, 'the new connection had TCP_NODELAY set';

my $fh = $http->{handle} && $http->{handle}{fh};
SKIP: {
    skip 'the kept-alive handle is not where HTTP::Tiny 0.088 keeps it', 1 unless $fh;
    my $v = getsockopt( $fh, IPPROTO_TCP, TCP_NODELAY );
    ok $v && unpack( 'i', $v ), 'the socket reports TCP_NODELAY on';
}

my $r2 = $http->post( "http://127.0.0.1:$port/x", { headers => { 'Content-Type' => 'application/json' }, content => '{"a":2}' } );
ok $r2->{success}, 'a second POST on the kept-alive connection is answered';
is Odoo::Transport::HTTP::nodelay_set() - $before, 1, 'a reused connection is not set again';

waitpid $pid, 0;
done_testing;
