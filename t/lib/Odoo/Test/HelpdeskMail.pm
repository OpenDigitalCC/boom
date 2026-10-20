package Odoo::Test::HelpdeskMail;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use HTTP::Tiny;

# The outgoing mail of a helpdesk live test: the cluster's mail catcher when it answers, with an outgoing server that
# points at it made for the run when the instance has none; when the catcher does not answer, a server that refuses at
# once, so that Odoo's mail does not wait on a dead one (the checks of what the catcher holds are then skipped).
#
#   my ($up, $server) = Odoo::Test::HelpdeskMail::prepare( $odoo, $catcher_url, $stamp );
#   ... Odoo::Test::HelpdeskMail::remove( $odoo, $server ) at the end
#
# A server made here and not removed by the test (the test died first) is removed at exit, so an instance's mail is
# never left pointing at the refusing server.

my @MADE;
END { local $@; remove( @$_ ) for reverse @MADE }

sub prepare ( $odoo, $catcher, $stamp ) {
    my $up = HTTP::Tiny->new( timeout => 3 )->get("$catcher/api/v1/info")->{success} ? 1 : 0;
    my $have = $odoo->model('ir.mail_server')->search_read( [], [ 'smtp_host', 'sequence' ] );
    my ($low) = sort { $a <=> $b } map { $_->{sequence} // 10 } @$have;
    my $seq = defined $low ? $low - 1 : 10;
    my $server;
    if ($up) {
        $server = $odoo->model('ir.mail_server')->create( { name => "oom-test-$stamp-catcher", smtp_host => 'mailcatcher', smtp_port => 1025, smtp_encryption => 'none', sequence => $seq } )
            if !grep { ( $_->{smtp_host} // '' ) eq 'mailcatcher' } @$have;
    }
    else {
        $server = $odoo->model('ir.mail_server')->create( { name => "oom-test-$stamp-void", smtp_host => '127.0.0.1', smtp_port => 9, smtp_encryption => 'none', sequence => $seq } );
    }
    push @MADE, [ $odoo, $server ] if $server;
    return ( $up, $server );
}

sub remove ( $odoo, $server ) {
    return if !$server;
    @MADE = grep { $_->[1] != $server } @MADE;
    eval { $odoo->model('ir.mail_server')->unlink( [$server] ) };
    return;
}

1;
