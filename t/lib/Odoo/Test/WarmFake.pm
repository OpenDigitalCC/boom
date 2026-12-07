package Odoo::Test::WarmFake;

use strict;
use warnings;

use Time::HiRes ();
use Odoo::Error;
use Odoo::Test::FakeOdoo;

# A fake instance for the tests of the warm-up of oomd's workers (OOM_OPS_TEST_TRANSPORT=Odoo::Test::WarmFake):
# every call a worker makes is appended to the file OOMD_WARM_LOG as "pid service.method [model.method]", never an
# argument, and the cache directory is the one OOMD_WARM_CACHE names, so what a worker keeps is what the next client
# reads. While the file OOMD_WARM_DOWN exists every call fails as a transport error, as an unreachable Odoo does. OOMD_WARM_SLOW (seconds) makes every call wait first.

{
    package Odoo::Test::WarmFake::Instance;
    our @ISA = ('Odoo::Test::FakeOdoo');

    sub call {
        my ( $self, $service, $method, @args ) = @_;
        if ( defined( my $log = $ENV{OOMD_WARM_LOG} ) ) {
            my $what = $service eq 'object' && $method eq 'execute_kw' ? " $args[3].$args[4]" : '';
            if ( open my $fh, '>>', $log ) { print {$fh} "$$ $service.$method$what\n"; close $fh }
        }
        Time::HiRes::sleep( $ENV{OOMD_WARM_SLOW} ) if $ENV{OOMD_WARM_SLOW};
        Odoo::Error->throw( kind => 'transport', message => 'warm fake: Odoo is not reachable' )
            if defined $ENV{OOMD_WARM_DOWN} && -e $ENV{OOMD_WARM_DOWN};
        return $self->SUPER::call( $service, $method, @args );
    }
}

sub context_args {
    my ( $class, %o ) = @_;
    my $c    = sub { { type => 'char', store => 1 } };
    my $fake = Odoo::Test::WarmFake::Instance->new(
        fields => {
            'res.partner'          => { name => $c->(), email => $c->(), ref => $c->() },
            'res.partner.category' => { name => $c->() },
        },
        records => { 'res.partner' => [ { id => 1, name => 'ACME Ltd', email => '', ref => 'C001' } ] },
    );
    return ( credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0],
        ( defined $ENV{OOMD_WARM_CACHE} ? ( cache_dir => $ENV{OOMD_WARM_CACHE} ) : () ) );
}

1;
