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
# 780 since the third try-out (docs/specs/mailshot-4.md): the error table names every code (about 35 rows), and
# click-check, cleanup --check and the archived read each have the output a live run printed
# 860 since the fourth try-out (docs/specs/guide-5.md): the documents walk from nothing to three PDFs, the state operations,
# the usage/config kinds, the hold rows and the revert order
# 880 since the fifth try-out (docs/specs/guide-6.md): the run states, core.read, the archive end state and three rows
# 920 since the seventh try-out (docs/specs/guide-8.md): the report names by series, the stored copy by series, the line holds,
# doctor on a series a pack does not cover, the blacklisted row in prepare
# 940 since the eighth try-out (docs/specs/guide-9.md): the 19 column of the report table, section 7.3 (a mailing operator
# from start to finish), the cleanup of a part-applied run
cmp_ok( scalar(@lines), '<', 940, 'under 940 lines' );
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

# the error table names every kind/code the tools can print (docs/specs/mailshot-4.md): each code literal of
# lib/Odoo/Ops, lib/Odoo/Tools and bin (code => '...' and code => q(...)) has a row, `refused/<code>` or, for a code
# that is its own kind, the code at the start of a row. A new code in either tool fails here until it is tabled.
{
    my ($table) = $text =~ /^# 5\. Errors\n(.*?)^# 6\. /ms;
    ok( defined $table, 'section 5 is found' );
    my %code;
    my @files = ( ( map { glob "$_" } 'lib/Odoo/Ops/*.pm', 'lib/Odoo/Ops/*/*.pm', 'lib/Odoo/Tools/*.pm' ), glob 'bin/*' );
    for my $f (@files) {
        next if -d $f;
        open my $fh, '<:encoding(UTF-8)', $f or next;
        my $src = do { local $/; <$fh> };
        $code{$1 // $2}{$f} = 1 while $src =~ /\bcode\s*=>\s*(?:'([^']+)'|q\(([^)]+)\))/g;
    }
    cmp_ok( scalar( keys %code ), '>', 25, 'the code inventory found the codes (' . scalar( keys %code ) . ')' );
    my @missing = grep { $table !~ /^(?:[a-z]+\/)?\Q$_\E[ \t]/m } sort keys %code;
    is_deeply( \@missing, [], 'every code of the Ops, the Tools and the bins has a row in the error table' )
        or diag( 'not in the table of section 5: ' . join( ', ', map { "$_ (" . join( ', ', sort keys %{ $code{$_} } ) . ')' } @missing ) );
    # the rows this piece added are in, by name
    # the hold rows of the documents pack (docs/specs/documents-pack.md), tabled on the spec's names
    for my $c (qw(already state state-field ambiguous posted unknown-sale.order unknown-purchase.order unknown-account.move)) {
        like( $table, qr/^hold\/\Q$c\E[ \t]/m, "hold/$c is a row" );
    }
    # rows taken on trust from docs/specs/primitives-5.md until the merge
    for my $c (qw(unknown-record no-active-field)) {
        like( $table, qr/^hold\/\Q$c\E[ \t]/m, "hold/$c is a row" );
    }
    like( $table, qr/^refused\/exists[ \t]/m, 'refused/exists is a row' );
    for my $c (qw(state needs-approval untested no-mail not-recipient sent-before unknown-mailing archived no-tracking-image no-tracked-link)) {
        like( $table, qr/^refused\/\Q$c\E[ \t]/m, "refused/$c is a row" );
    }
    # the inventory itself finds a code a table lacks
    my $fake_src = q(Odoo::Error->throw( kind => 'refused', code => 'no-such-code-xyz', message => 'x' ));
    my ($found) = $fake_src =~ /\bcode\s*=>\s*(?:'([^']+)'|q\(([^)]+)\))/;
    ok( $found eq 'no-such-code-xyz' && $table !~ /^(?:[a-z]+\/)?no-such-code-xyz[ \t]/m, 'a code literal the table lacks would be reported' );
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
# .docs files install flat, so the use case goes in by the .install file, into the use-cases/ directory the guide names
my $inst = do { open my $fh, '<', 'debian/libodoo-oom-perl.install' or die $!; local $/; <$fh> };
like( $inst, qr{^docs/use-cases/documents\.md\s+usr/share/doc/libodoo-oom-perl/use-cases/?$}m, 'debian/libodoo-oom-perl.install ships the documents use case under use-cases/' );
my $rules = do { open my $fh, '<', 'debian/rules' or die $!; local $/; <$fh> };
like( $rules, qr/dh_compress -X AGENT-GUIDE\.md -X use-cases\/documents\.md/, 'debian/rules leaves both uncompressed' );
like( $docs, qr{^docs/PURPOSE\.md$}m, 'the purpose ships beside the guide' );
like( $rules, qr/-X PURPOSE\.md/, 'uncompressed' );
like( $text, qr{/usr/share/doc/libodoo-oom-perl/PURPOSE\.md}, 'section 1 points at the purpose' );
like( $text, qr{/usr/share/doc/libodoo-oom-perl/use-cases/documents\.md}, 'the guide points at the shipped path of the use case' );
unlike( $text, qr{`docs/use-cases/documents\.md`}, 'and not at the repository path' );
# the sections of the documents story
like( $text, qr/\bkey=order_id,product_id\b/, 'lines are loaded by a composite key' );
like( $text, qr/`sale\.confirm`.*`account\.post`/s, 'the state operations are named' );
like( $text, qr/stored copy of a draft is the draft's/, 'the draft stored copy is said' );
like( $text, qr/actor = t4-2017/, 'the actor may carry the stamp' );
like( $text, qr/the lines, then the headers.*then the product, then the partner/s, 'the revert order for imported data' );
like( $text, qr/No stamp cleanup for imported data exists yet/, 'and the absence of a cleanup is said' );
like( $text, qr/names the credential files|credential files \(the key file/, 'doctor names the credential files by path' );
# the fifth try-out's corrected sentences (docs/specs/guide-6.md)
like( $text, qr/draft -> sale/, 'the transition line is shown' );
like( $text, qr/`stored_name`/, 'stored is an id and stored_name the name' );
unlike( $text, qr/written to their specification/, 'the state operations are no longer said to be unproved' );
like( $text, qr/`account\.draft`.*`sale\.cancel`.*`purchase\.cancel`/s, 'the line hold names the operations' );
like( $text, qr/expected end of a trial that confirmed anything/, 'the archived end state is said' );
like( $text, qr/`core\.archive`/, 'core.archive is named' );
like( $text, qr/`core\.read`/, 'core.read is named' );
like( $text, qr/`partly-applied`/, 'the run states are named' );
like( $text, qr/never make a record `changed-since`/, 'counters do not make a record stale' );
like( $text, qr/short expiry there is expected/, 'the tls.chain warning is explained' );
like( $text, qr/`duplicate-in-source`/, 'the same product twice is said' );
# the seventh try-out's wording (docs/specs/guide-8.md)
like( $text, qr/account\.report_invoice_with_payments.*account\.report_invoice\b.*not bound/s, 'the invoice report names by series are said' );
like( $text, qr/invoice reports store none/, 'the 18 and 19 invoice stores no copy' );
like( $text, qr/differ by model, so the hold names them/, 'the line hold states differ by model' );
like( $text, qr/profile\.mailing.*16 only/s, 'doctor on a series the mailing pack does not cover' );
like( $text, qr/subscribe it first and blacklist it after/, 'the blacklisted address order is said' );
like( $text, qr/`--actor` leaves out the closed `nothing` runs/, 'runs --actor leaves out nothing runs' );
like( $text, qr/it is not a run id/, 'the fingerprint is not a run id' );
like( $text, qr/group_mass_mailing_user/, 'a mailing operator config is made through core.user' );
# the eighth try-out's wording (docs/specs/guide-9.md)
like( $text, qr/^## 7\.3 A mailing operator$/m, 'the mailing operator has its section' );
like( $text, qr/\{"action":"create".*\{"action":"password"/s, 'the two user rows are shown' );
like( $text, qr/\{"action":"deactivate"/, 'the user is taken away with a deactivate row' );
like( $text, qr/`stock\.move` has no `name` on 19/, 'stock.move has no name on 19' );
like( $text, qr/^hold\/tag-not-allowed[ \t]/m, 'hold/tag-not-allowed is a row' );
like( $text, qr/the scratch directory may be shared/, 'scripts get stamped names' );
my $usage = join "\n", ( split /\n/, do { open my $fh, '<', 'docs/USAGE.md' or die $!; local $/; <$fh> } )[ 0 .. 9 ];
like( $usage, qr/AGENT-GUIDE\.md/, 'docs/USAGE.md points at it in its first ten lines' );
my $readme = do { open my $fh, '<', 'README.md' or die $!; local $/; <$fh> };
like( $readme, qr/AGENT-GUIDE\.md/, 'README.md points at it' );

done_testing;
