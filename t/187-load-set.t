#!/usr/bin/perl
use strict;
use warnings;
use feature qw(signatures);
no warnings "experimental::signatures";
use Test::More;
use File::Temp qw(tempdir);

# docs/specs/perf-51.md Q-1 and Q-2: a fresh process that loads a read operation (alone, and with the service, context,
# client and registry a call goes through) holds none of the import, source, zone, date or YAML machinery. A later change
# that brings one back silently fails here.

my @ops = qw(Core::Read Core::Get Core::Group Core::Check Core::Report Core::Reports Core::Whoami);
my @bad = ( 'DateTime.pm', 'YAML/PP.pm', 'Odoo/Ops/Core/Import.pm', 'Odoo/Ops/Source.pm', 'Odoo/Ops/Zone.pm', 'Template.pm', 'Text/CSV_XS.pm' );

sub inc_of ($code) {
    my $out = qx{$^X -Ilib -e 'use strict; $code; print join(",", sort keys %INC), "\\n"' 2>&1};
    return { map { $_ => 1 } split /,/, $out =~ s/\s+\z//r };
}

for my $op (@ops) {
    my $m = "Odoo::Ops::$op";
    my $bare = inc_of("require $m");
    ok( $bare->{ ( $m =~ s{::}{/}gr ) . '.pm' }, "$m loads in a fresh perl" );
    is_deeply( [ grep { $bare->{$_} } @bad ], [], "$m alone holds none of the import, source, zone, date or YAML modules" );
    my $svc = inc_of("require Odoo::Ops::Config; require Odoo::Ops::Context; require Odoo::Ops::Service; require Odoo::Ops::Registry; require Odoo::Client; require $m");
    ok( $svc->{'Odoo/Ops/Service.pm'}, "$m with the service loads" );
    is_deeply( [ grep { $svc->{$_} } @bad ], [], "$m with the service, context, client and registry holds none of them" );
}

# Q-2: the context and its profile hold no YAML until a profile is asked for; a profile asked for loads it, and a file
# that is not one is refused as before
{
    my $ctx = inc_of('require Odoo::Ops::Context; require Odoo::Ops::Profile; require Odoo::Ops::Behaviour; require Odoo::Ops::Pack');
    ok( !$ctx->{'YAML/PP.pm'}, 'Context, Profile, Behaviour and Pack hold no YAML::PP until used' );
    my $dir = tempdir( CLEANUP => 1 );
    open my $fh, '>', "$dir/bad.yaml" or die $!;
    print {$fh} "pack: [unclosed\n";
    close $fh;
    my $out = qx{$^X -Ilib -e 'use strict; require Odoo::Ops::Profile; eval { Odoo::Ops::Profile->from_file(shift); 1 } and die "no error"; print \$INC{"YAML/PP.pm"} ? "loaded\\n" : "not loaded\\n"; print \$\@->kind, ": ", \$\@->message =~ s/\\s+/ /gr, "\\n"' $dir/bad.yaml 2>&1};
    like( $out, qr/\Aloaded\n/, 'asking for a profile loads YAML::PP' );
    like( $out, qr/config: cannot load profile \Q$dir\E\/bad\.yaml/, 'a profile that cannot be read is refused as a config error naming the file' );
}

done_testing;
