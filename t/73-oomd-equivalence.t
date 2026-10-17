use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use JSON::PP ();
use lib 't/lib';

use Odoo::Test::Oomd qw(oomd_world oomd_start oomd_stop slurp spew);

# oomd is a host, not a second implementation (docs/specs/oomd-1.md, Clients): the same oom-ops commands, run once in
# their own process and once with --daemon, print the same bytes on both streams and exit with the same status. The
# commands cover reads, plans (text, --json, --check), the approval gate, apply, revert, a failed apply and resume,
# every refusal the commands make, and the global --actor. Each side has its own runs directory and its own copy of
# the fake instance's state, so ids and times are normalised; nothing else is.

my $JSON = JSON::PP->new->canonical;

# one side of the comparison; $via is '' (in this process) or a daemon name
sub drive ($w, $via) {
    my @out;
    my $conf = $w->{ops_conf};
    my $dir  = $w->{dir};
    my $prefix = $via eq '' ? '' : "--daemon $via ";
    my $oom = sub ($label, @args) {
        local %ENV = ( %ENV, %{ $w->{env} } );
        my $err = "$dir/stderr";
        my $cmd = join ' ', $^X, 'bin/oom-ops', ( $via eq '' ? () : ( '--daemon', $via ) ), @args, "2>$err";
        my $out = qx($cmd);
        my $rc  = $? >> 8;
        my $e = slurp($err) // '';
        push @out, { label => $label, out => $out, err => $e, rc => $rc };
        return ( $out, $rc, $e );
    };
    my $json = sub ($t) { my $j = eval { JSON::PP->new->decode($t) }; return $j };
    my @import = ( 'run', 'core.import', '--conf', $conf, '--set', 'model=res.partner', '--set', 'key=ref' );
    my $rows = "$dir/rows.jsonl";
    spew( $rows, join '', map { $JSON->encode($_) . "\n" } { ref => 'C001', email => 'one@equivalence.example' }, { ref => 'N001', name => 'New One' } );
    my $holds = "$dir/holds.jsonl";
    spew( $holds, join '', map { $JSON->encode( { name => "No Key $_" } ) . "\n" } 1 .. 12 );
    my $none = "$dir/none.jsonl";
    spew( $none, $JSON->encode( { ref => 'C002', email => 'same@acme.example' } ) . "\n" );

    # reads
    $oom->( 'echo',            'run', 'test.echo', '--conf', $conf );
    $oom->( 'echo json',       'run', 'test.echo', '--conf', $conf, '--json' );
    $oom->( 'echo check',      'run', 'test.echo', '--conf', $conf, '--check' );
    $oom->( 'echo schema',     'run', 'test.echo', '--conf', $conf, '--schema' );
    $oom->( 'echo fields=1',   'run', 'test.echo', '--conf', $conf, '--set', 'fields=1' );
    $oom->( 'echo wide chars', 'run', 'test.echo', '--conf', $conf, '--set', 'wide=1', '--json' );
    $oom->( 'get',             'run', 'core.get', '--conf', $conf, '--set', 'model=res.partner', '--set', 'id=1', '--set', 'fields=name,email' );
    $oom->( 'get missing',     'run', 'core.get', '--conf', $conf, '--set', 'model=res.partner', '--set', 'id=999' );
    $oom->( 'read',            'run', 'core.read', '--conf', $conf, '--set', 'model=res.partner', '--set', 'fields=name', '--json' );

    # plans: text, json, check, holds, nothing to apply
    $oom->( 'plan text',    @import, '--set', "rows=$rows" );
    $oom->( 'plan check',   @import, '--set', "rows=$rows", '--check' );
    $oom->( 'plan holds',   @import, '--set', "rows=$holds" );
    $oom->( 'plan nothing', @import, '--set', "rows=$none" );
    my ($o) = $oom->( 'plan json', @import, '--set', "rows=$rows", '--json' );
    my $pj = $json->($o) // {};
    my $plan = $pj->{plan};
    $oom->( 'plan json check', @import, '--set', "rows=$rows", '--json', '--check' );
    my ($on) = $oom->( 'plan nothing json', @import, '--set', "rows=$none", '--json' );
    my $np = ( $json->($on) // {} )->{plan};

    # the gate
    $oom->( 'apply unapproved',      'apply', '--conf', $conf, '--plan', $plan );
    $oom->( 'apply unapproved json', 'apply', '--conf', $conf, '--plan', $plan, '--json' );
    $oom->( 'approve nothing',       'approve', '--conf', $conf, '--plan', $np ) if $np;
    $oom->( 'apply nothing',         'apply', '--conf', $conf, '--plan', $np ) if $np;
    $oom->( 'approve',               '--actor', 'bob', 'approve', '--conf', $conf, '--plan', $plan, '--note', 'checked' );
    $oom->( 'approve json',          'approve', '--conf', $conf, '--plan', $plan, '--json' );
    $oom->( 'apply',                 'apply', '--conf', $conf, '--plan', $plan );
    $oom->( 'apply again json',      'apply', '--conf', $conf, '--plan', $plan, '--json' );
    $oom->( 'runs',                  'runs', '--conf', $conf );
    my $journal = $plan =~ s{plan\.json\z}{journal.jsonl}r;
    $oom->( 'show',                  'show', ( $plan =~ m{/([^/]+)/plan\.json\z} )[0], '--conf', $conf );

    # revert, and apply the revert
    $oom->( 'revert check',  'revert', '--conf', $conf, '--journal', $journal, '--check' );
    $oom->( 'revert check json', 'revert', '--conf', $conf, '--journal', $journal, '--check', '--json' );
    my ($ro) = $oom->( 'revert json', 'revert', '--conf', $conf, '--journal', $journal, '--json' );
    my $rplan = ( $json->($ro) // {} )->{plan};
    $oom->( 'revert text', 'revert', '--conf', $conf, '--journal', $journal );
    $oom->( 'approve revert', 'approve', '--conf', $conf, '--plan', $rplan );
    $oom->( 'apply revert json', 'apply', '--conf', $conf, '--plan', $rplan, '--json' );

    # apply with options, a plan worked in parts
    my ($po) = $oom->( 'plan again', @import, '--set', "rows=$rows", '--json' );
    my $plan2 = ( $json->($po) // {} )->{plan};
    $oom->( 'approve 2', 'approve', '--conf', $conf, '--plan', $plan2, '--json' );
    $oom->( 'apply only', 'apply', '--conf', $conf, '--plan', $plan2, '--only', 'src:row1', '--json' );

    # a change Odoo refuses: apply stops (exit 3), resume plans the rest
    my ($fo) = $oom->( 'fail plan', 'run', 'test.fail', '--conf', $conf, '--set', "'why=No can do.'", '--json' );
    my $fplan = ( $json->($fo) // {} )->{plan};
    $oom->( 'fail approve', 'approve', '--conf', $conf, '--plan', $fplan );
    $oom->( 'fail apply', 'apply', '--conf', $conf, '--plan', $fplan );
    my $fjournal = $fplan =~ s{plan\.json\z}{journal.jsonl}r;
    $oom->( 'resume check', 'resume', '--conf', $conf, '--journal', $fjournal, '--check' );
    $oom->( 'resume json', 'resume', '--conf', $conf, '--journal', $fjournal, '--json' );

    # refusals
    $oom->( 'unknown op',      'run', 'nope.nothing', '--conf', $conf );
    $oom->( 'unknown op json', 'run', 'nope.nothing', '--conf', $conf, '--json' );
    $oom->( 'bad param',       'run', 'core.import', '--conf', $conf, '--set', 'bogus=1' );
    $oom->( 'bad param json',  'run', 'core.import', '--conf', $conf, '--set', 'bogus=1', '--json' );
    $oom->( 'missing param',   'run', 'core.get', '--conf', $conf );
    $oom->( 'stray pair',      'run', 'test.echo', '--conf', $conf, '--set', 'a=1', 'b=2' );
    $oom->( 'no plan file',    'apply', '--conf', $conf, '--plan', "$dir/runs/none/plan.json" );
    $oom->( 'no journal',      'revert', '--conf', $conf, '--journal', "$dir/runs/none/journal.jsonl" );
    $oom->( 'approve a result', 'approve', '--conf', $conf, '--plan', $journal =~ s{journal\.jsonl\z}{result.json}r );
    $oom->( 'instance',        'approve', '--conf', $conf, '--plan', $plan );
    return \@out;
}

sub normalise ($w, $t) {
    # the registry says once, on the standard error of the process it runs in, that it scanned every namespace; a daemon's
    # workers have no standard error (they say nothing outside the protocol)
    $t =~ s/^oom: operation index does not hold the name asked for; scanning every namespace \(slow once\)\n//mg;
    $t =~ s/\Q$w->{dir}\E/<DIR>/g;
    $t =~ s/\b\d{14}-[A-Za-z][\w.-]*/<RUN>/g;
    # a table pads its columns to the longest run id, and an id made in the same second as another has a suffix
    $t =~ s/(<RUN>) +/$1 /g;
    $t =~ s/\b[0-9a-f]{64}\b/<FP>/g;
    $t =~ s/\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ/<TS>/g;
    $t =~ s{oomd-[A-Za-z0-9]{6}}{<DIR>}g;
    return $t;
}

my $direct = oomd_world();
my $served = oomd_world();
oomd_start( $served, name => 'eq', extra => "workers = 2\n" );
like( $served->{ready}{eq}, qr/\Aoomd eq ready /, 'the daemon is up' );

my $a = drive( $direct, '' );
my $b = drive( $served, 'eq' );

is( scalar @$b, scalar @$a, 'the same commands ran on both sides (' . scalar(@$a) . ')' );
my ( $same, $diff ) = ( 0, 0 );
for my $i ( 0 .. $#$a ) {
    my ( $x, $y ) = ( $a->[$i], $b->[$i] );
    my $ok = 1;
    for my $f (qw(rc out err)) {
        my ( $xv, $yv ) = $f eq 'rc' ? ( $x->{rc}, $y->{rc} ) : ( normalise( $direct, $x->{$f} ), normalise( $served, $y->{$f} ) );
        next if $xv eq $yv;
        $ok = 0;
        diag "$x->{label}: $f differs\n--- in-process\n$xv\n--- daemon\n$yv";
    }
    is( $ok, 1, "$x->{label}: same stdout, stderr and exit status (rc $x->{rc})" );
    $ok ? $same++ : $diff++;
}
cmp_ok( $same, '>=', 50, "$same commands answered identically through the daemon" );
is( $diff, 0, 'none differed' );

# the runs the daemon made are the ones the library makes: the same files
for my $f (qw(plan.json run.json journal.jsonl result.json)) {
    my @x = glob("$direct->{runs}/*-core.import*/$f");
    my @y = glob("$served->{runs}/*-core.import*/$f");
    is( scalar @y, scalar @x, "the same number of $f files in the runs directory" );
}

oomd_stop( $served, 'eq' );
done_testing;
