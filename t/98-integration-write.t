use strict;
use warnings;
use Test::More;

# Live WRITE-path test. Deliberately double-gated: it needs the same
# config as t/99-integration.t AND an explicit "allow_writes = 1"
# line, so it can never run against a read-only target by accident.
# Everything it creates is deleted again, even on failure.

my $conf_path = $ENV{ODOO_OOM_TEST_CONF} // 'tmp/live-test.conf';
plan skip_all => "no live config at $conf_path" if !-r $conf_path;

my %conf;
{
    open my $fh, '<', $conf_path or plan skip_all => "cannot read $conf_path: $!";
    while (my $line = <$fh>) {
        chomp $line;
        next if $line =~ /^\s*(#|\z)/;
        my ($k, $v) = split /\s*=\s*/, $line, 2;
        $conf{$k} = $v;
    }
    close $fh;
}
plan skip_all => 'config does not set allow_writes = 1'
    if !$conf{allow_writes} || $conf{allow_writes} ne '1';

use Odoo::Client;
use Odoo::Commands qw(:all);

my $odoo = Odoo::Client->new(
    url          => $conf{url},
    db           => $conf{db},
    login        => $conf{login},
    api_key      => $conf{api_key},
    api_key_file => $conf{api_key_file},
    ssl_ca_file  => $conf{ssl_ca_file},
    transport    => $conf{transport} // 'xmlrpc',
    ( defined $conf{lang} ? ( context => { lang => $conf{lang} } ) : () ),
);

my $partner = $odoo->model('res.partner');
my $stamp   = "oom-write-test-$$-" . time;
my @cleanup;

my $ok = eval {
    # create with a nested x2many command
    my $id = $partner->create({
        name      => $stamp,
        comment   => 'created by t/98-integration-write.t; safe to delete',
        child_ids => [ x2m_create( { name => "$stamp-child", type => 'contact' } ) ],
    });
    push @cleanup, $id;
    like( $id, qr/^\d+$/, "created partner $id" );

    my $row = $partner->read_one( $id, [ 'name', 'child_ids' ] );
    is( $row->{name}, $stamp, 'created row reads back' );
    is( scalar @{ $row->{child_ids} }, 1, 'x2m_create made the child' );
    push @cleanup, @{ $row->{child_ids} };

    # write scalar field + x2many set (a char field: an html field such
    # as comment comes back wrapped in <p> on 17+, live 2026-10-13 on 19)
    ok( $partner->write( $id, { ref => 'updated' } ), 'write' );
    is( $partner->read_one( $id, ['ref'] )->{ref},
        'updated', 'write visible on re-read' );
    like( $partner->read_one( $id, ['comment'] )->{comment}, qr/safe to delete/,
        'html field keeps its text (markup may be normalised by the series)' );

    ok( $partner->write( $id, { child_ids => [ x2m_set( [] ) ] } ),
        'x2m_set([]) detaches children' );
    is( scalar @{ $partner->read_one( $id, ['child_ids'] )->{child_ids} },
        0, 'no children linked afterwards' );

    # copy
    my $clone = $partner->copy( $id, { name => "$stamp-copy" } );
    push @cleanup, $clone;
    is( $partner->read_one( $clone, ['name'] )->{name},
        "$stamp-copy", 'copy with defaults' );

    # credential verification against this same server
    is( $odoo->verify_credentials( $conf{login}, 'definitely-wrong' ),
        undef, 'wrong secret refused' );

    1;
};
my $err = $@;

# cleanup runs regardless; detached children became free-standing
# partners, so they unlink like anything else
if (@cleanup) {
    my $gone = eval { $partner->unlink( [ @cleanup ] ); 1 };
    ok( $gone, 'test records deleted (' . join( ',', @cleanup ) . ')' );
    if ($gone) {
        is( $partner->count( [ [ 'id', 'in', [@cleanup] ] ] ),
            0, 'and really gone' );
    }
}
die $err if !$ok;

done_testing;
