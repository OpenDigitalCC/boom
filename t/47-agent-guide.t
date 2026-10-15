use strict;
use warnings;
use Test::More;

use lib 'lib';
use Odoo::Ops::Registry;

# docs/AGENT-GUIDE.md (docs/specs/agent-guide.md): the guide exists, is the
# length and shape the specification gives it, every command it shows in a
# bash block names a subcommand, operation or tool command that exists and only
# options that command's help knows, and `oom-ops guide` prints where it is.

my $guide = 'docs/AGENT-GUIDE.md';
ok( -f $guide, 'docs/AGENT-GUIDE.md exists' ) or BAIL_OUT('no guide');
my $text = do { open my $fh, '<:encoding(UTF-8)', $guide or die $!; local $/; <$fh> };
my @lines = split /\n/, $text, -1;
# 600 until the second try-out added the stream table and the corrected sentences (docs/specs/second-try-out.md)
# 660 since section 10 (the repository's scripts) was added for agents working on the source
cmp_ok( scalar(@lines), '<', 660, 'under 660 lines' );
like( $text, qr/\A---\ntitle: ".+"\nsubtitle: ".+"\nbrand: plain\n---\n/, 'the house front matter' );
unlike( $text, qr/\x{2014}/, 'no em-dashes' );

# sections, in the order the specification gives
my @h = $text =~ /^# (\d+)\. /mg;
is_deeply( \@h, [ 1 .. 10 ], 'ten numbered sections in order' );
like( $text, qr/^\| `run-tests\.sh/m, 'section 10 tables the repository scripts' );
for my $s ( glob 'scripts/*' ) {
    my ($n) = $s =~ m{([^/]+)\z};
    next if $n =~ /^(?:deb-install-test\.sh|keep-both\.pl|changelog-fix\.pl)\z/;    # called by check-deb.sh and worktree-merge.sh
    like( $text, qr/^\| `\Q$n\E/m, "the guide tables scripts/$n" );
}

sub run_out {
    my @c = @_;
    my $out = qx($^X -Ilib bin/@{[ shift @c ]} @c 2>&1);
    return ( $out, $? >> 8 );
}

# what exists
my $reg = Odoo::Ops::Registry->new;
my %op  = map { $_ => 1 } $reg->names;
my ( $top ) = run_out( 'oom-ops', '--help' );
my %ops_cmd = map { $_ => 1 } $top =~ /^  ([a-z-]+)\s{2,}\S/mg;
my ( $mtop ) = run_out( 'oom-mailshot', '--help' );
my %ms_cmd = map { $_ => 1 } $mtop =~ /^  ([a-z-]+)\s{2,}\S/mg;
my ( $atop ) = run_out( 'oom-accounts', '--help' );
my ($acc) = $atop =~ /\{([^}]+)\}/;
my %acc_cmd = map { $_ => 1 } split /\|/, $acc // '';
ok( scalar( keys %ops_cmd ) > 8,  'oom-ops --help lists its commands' );
ok( scalar( keys %ms_cmd ) >= 8,  'oom-mailshot --help lists its commands' );
ok( scalar( keys %acc_cmd ) >= 6, 'oom-accounts --help lists its commands' );

# every command in a bash fence
my @cmds;
my $in = 0;
my $buf;
for my $l (@lines) {
    if ( !$in && $l =~ /^```bash\s*$/ ) { $in = 1; next }
    if ( $in && $l =~ /^```\s*$/ ) { $in = 0; next }
    next if !$in;
    $buf = defined $buf ? "$buf $l" : $l;
    if ( $buf =~ s/\\\s*$// ) { $buf =~ s/\s+\z/ /; next }
    push @cmds, $buf;
    undef $buf;
}
cmp_ok( scalar(@cmds), '>', 25, 'the guide shows its commands (' . scalar(@cmds) . ')' );

my %help;
sub help_of {
    my ( $tool, $sub ) = @_;
    return $help{"$tool $sub"} //= ( run_out( $tool, $sub, '--help' ) )[0];
}

for my $c (@cmds) {
    $c =~ s/\s*#.*\z//;
    my ( $tool, $sub, @rest ) = split ' ', $c;
    if ( $tool eq 'oom-ops' ) {
        ok( $ops_cmd{$sub}, "oom-ops $sub is a subcommand ($c)" ) or next;
        if ( $sub eq 'run' || $sub eq 'describe' ) {
            my ($opname) = $rest[0] =~ /^([a-z]+\.[a-z-]+)\z/;
            ok( defined $opname && $op{$opname}, "$sub: '$rest[0]' is an operation in the registry" );
        }
    }
    elsif ( $tool eq 'oom-mailshot' ) { ok( $ms_cmd{$sub}, "oom-mailshot $sub is a command ($c)" ) or next }
    elsif ( $tool eq 'oom-accounts' ) { ok( $acc_cmd{$sub}, "oom-accounts $sub is a command ($c)" ) or next }
    else                              { fail("a bash block runs only the OOM tools, not '$tool'"); next }
    next if $sub eq 'run' && 0;
    my $h = help_of( $tool, $sub );
    for my $flag ( grep { /^--[a-z]/ } @rest ) {
        $flag =~ s/=.*//;
        like( $h, qr/\Q$flag\E\b/, "$tool $sub takes $flag" );
    }
    # --set keys of a run: the operation's own parameters
    if ( $tool eq 'oom-ops' && $sub eq 'run' && $rest[0] && $op{ $rest[0] } ) {
        my $class = $reg->class_for( $rest[0] );
        my $p     = $class->params;
        my $s     = join ' ', @rest;
        while ( $s =~ /--set\s+([\w.-]+)=/g ) {
            my $k = $1;
            ok( exists $p->{$k} || $k eq 'fields', "$rest[0] takes --set $k" );
        }
    }
}

# every fix: line the guide quotes names a command that exists: the program, its subcommand and, for run
# and describe, the operation. A fix in prose ('add allow_writes = 1 ...') names no command and is skipped.
{
    my @fixes = $text =~ /^fix: (.+)$/mg;
    cmp_ok( scalar(@fixes), '>=', 8, 'the guide quotes its fix: lines (' . scalar(@fixes) . ')' );
    my $bad = 0;
    for my $fix (@fixes) {
        while ( $fix =~ /\boom-(ops|mailshot) ([a-z][\w-]*)(?: ([a-z]+\.[a-z-]+))?/g ) {
            my ( $prog, $sub, $opname ) = ( $1, $2, $3 );
            my $ok = $prog eq 'ops' ? $ops_cmd{$sub} : $ms_cmd{$sub};
            $ok &&= $op{$opname} if $prog eq 'ops' && $sub =~ /^(?:run|describe)\z/ && defined $opname;
            if ( !$ok ) { $bad++; diag("fix names a command that does not exist: oom-$prog $sub" . ( defined $opname ? " $opname" : '' ) . " (fix: $fix)") }
        }
    }
    is( $bad, 0, 'every fix: line in the guide names a command that exists' );
    ok( ( grep { /^oom-ops run mailing\.status --conf \$C lists the mailings\z/ } @fixes ), 'the no-mailing fix is quoted' );
}

# every mailing operation is mentioned in the guide
for my $name ( grep { /^mailing\./ } sort keys %op ) {
    like( $text, qr/\Q$name\E/, "the guide names $name" );
}

# oom-ops guide prints the path and the first section
my ( $out, $rc ) = run_out( 'oom-ops', 'guide' );
is( $rc, 0, 'oom-ops guide exits 0' );
like( $out, qr{^AGENT-GUIDE\.md: \S*AGENT-GUIDE\.md(?:\.gz)?$}m, 'it prints the path' );
my ($path) = $out =~ m{^AGENT-GUIDE\.md: (\S+)$}m;
ok( defined $path && -r $path, 'the path is readable' );
like( $out, qr/^# 1\. What OOM is/m, 'it prints the first section' );
unlike( $out, qr/^# 2\./m, 'and stops at the second' );
( $out, $rc ) = run_out( 'oom-ops', 'guide', '--help' );
is( $rc, 0, 'oom-ops guide --help exits 0' );

# packaging
my $docs = do { open my $fh, '<', 'debian/libodoo-oom-perl.docs' or die $!; local $/; <$fh> };
like( $docs, qr{^docs/AGENT-GUIDE\.md$}m, 'debian/libodoo-oom-perl.docs installs it' );
my $usage = join "\n", ( split /\n/, do { open my $fh, '<', 'docs/USAGE.md' or die $!; local $/; <$fh> } )[ 0 .. 9 ];
like( $usage, qr/AGENT-GUIDE\.md/, 'docs/USAGE.md points at it in its first ten lines' );
my $readme = do { open my $fh, '<', 'README.md' or die $!; local $/; <$fh> };
like( $readme, qr/AGENT-GUIDE\.md/, 'README.md points at it' );

done_testing;
