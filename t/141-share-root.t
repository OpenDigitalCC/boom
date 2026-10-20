use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use lib 't/lib';

use Odoo::Ops::Behaviour;
use Odoo::Ops::Profile;
use Odoo::Ops::Matrix;

# ODOO_OOM_SHARE names the installed share root that behaviours, profiles and matrix.yaml fall back to after the source
# tree (default /usr/share/odoo-oom); empty names none, so a caller's tests read nothing installed on the host.

my $share = tempdir( CLEANUP => 1 );
mkdir "$share/behaviours";
mkdir "$share/profiles";
open my $fh, '>', "$share/matrix.yaml" or die;
print {$fh} "operations: {}\n";
close $fh;

{
    local $ENV{ODOO_OOM_SHARE} = $share;
    ok( ( grep { $_ eq "$share/behaviours" } Odoo::Ops::Behaviour->core_dirs ), 'a named share root gives its behaviours/' );
    ok( ( grep { $_ eq "$share/profiles" } Odoo::Ops::Profile->core_dirs ), '... its profiles/' );
    ok( ( grep { $_ eq "$share/matrix.yaml" } Odoo::Ops::Matrix->default_files ), '... and its matrix.yaml' );
    ok( !( grep { m{^/usr/share/odoo-oom} } Odoo::Ops::Behaviour->core_dirs, Odoo::Ops::Profile->core_dirs, Odoo::Ops::Matrix->default_files ),
        '... and /usr/share/odoo-oom is not searched' );
}
{
    local $ENV{ODOO_OOM_SHARE} = '';
    my @all = ( Odoo::Ops::Behaviour->core_dirs, Odoo::Ops::Profile->core_dirs, Odoo::Ops::Matrix->default_files );
    ok( !( grep { m{^/usr/share/odoo-oom} || index( $_, $share ) == 0 } @all ), 'empty: no share root at all' );
    ok( ( grep { m{/behaviours\z} } Odoo::Ops::Behaviour->core_dirs ), '... the source tree\'s behaviours/ is still searched' );
    ok( ( grep { m{/profiles\z} } Odoo::Ops::Profile->core_dirs ), '... and its profiles/' );
}
{
    local $ENV{ODOO_OOM_SHARE};
    delete $ENV{ODOO_OOM_SHARE};
    my $sub = Odoo::Ops::Behaviour->_share('behaviours');
    is( $sub, '/usr/share/odoo-oom/behaviours', 'unset: the default share root, as before' );
}

done_testing;
