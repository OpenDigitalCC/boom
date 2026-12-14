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
# The guide keeps to 993 lines (docs/specs/guide-11.md; 990 until shop-59 tabled two codes, 992 until core-67 tabled idem-phase): it states OOM as it stands and holds no record of how it got here.
cmp_ok( scalar(@lines), '<', 993, 'under 993 lines' );
like( $text, qr/\A---\ntitle: ".+"\nsubtitle: ".+"\nbrand: plain\n---\n/, 'the house front matter' );
unlike( $text, qr/\x{2014}/, 'no em-dashes' );

# sections, in the order the specification gives
my @h = $text =~ /^# (\d+)\. /mg;
is_deeply( \@h, [ 1 .. 10 ], 'ten numbered sections in order' );
like( $text, qr/^\| `run-tests\.sh/m, 'section 10 tables the repository scripts' );
for my $s ( glob 'scripts/*' ) {
    my ($n) = $s =~ m{([^/]+)\z};
    next if $n =~ /^(?:deb-install-test\.sh|keep-both\.pl|changelog-fix\.pl)\z/;    # called by check-deb.sh and worktree-merge.sh
    next if $n =~ /^(?:build-registry-index\.pl|perf-cold\.pl|perf-oomd\.pl|bench-inprocess\.pl)\z/;    # the index builder (run by debian/rules) and the timing scripts (docs/TEST-RESULTS.md says how to run bench-inprocess.pl)
    next if $n =~ /^cache-(?:bench\.pl|bench-fields\.pl|window\.sh)\z/;    # caching-1 measurement prototype: not shipped, not a repository script to document
    next if $n =~ /^shop(?:16)?-seed\.pl\z/;    # the seed of the shop instances shop16 and shop18 (docs/specs/shop18-48.md; shop16-seed.pl calls shop-seed.pl) (docs/reviews/ecommerce-survey-16-2026-10.md): a survey aid, not a repository script to document
    next if $n eq 'test-leftovers.sh';    # read-only report of live-test leftovers (documented in docs/OPS.md; the guide is at its line cap)
    next if $n eq 'sbom.sh';    # the CycloneDX bill of materials release.sh writes into dist/ (documented in docs/OPS.md; the guide is at its line cap)
    next if $n eq 'container-limits.sh';    # the cluster test-limit wrapper: a development aid, not a repository script to document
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
    my $h = $tool eq 'oom-ops' && $sub eq 'runs' && ( $rest[0] // '' ) eq 'close'
        ? ( run_out( 'oom-ops', 'runs', 'close', '--help' ) )[0]
        : help_of( $tool, $sub );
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
    # the holds of stock.transfer stop=reserved naming a package or lot (docs/specs/stock-56.md), tabled in one row
    for my $c (qw(no-match short-stock reserved-quant needs-17)) {
        like( $table, qr/^hold\/no-match, hold\/short-stock, hold\/reserved-quant, hold\/needs-17[ \t].*\bstock\.transfer\b/m, "hold/$c is in the stock-56 row" );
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
like( $rules, qr/dh_compress -X AGENT-GUIDE\.md -X use-cases\/documents\.md -X use-cases\/hr\.md/, 'debian/rules leaves the guide and both use cases uncompressed' );
like( $inst, qr{^docs/use-cases/hr\.md\s+usr/share/doc/libodoo-oom-perl/use-cases/?$}m, 'debian/libodoo-oom-perl.install ships the HR use case under use-cases/' );
like( $text, qr{/usr/share/doc/libodoo-oom-perl/use-cases/hr\.md}, 'the guide points at the shipped path of the HR use case' );
unlike( $text, qr{`docs/use-cases/hr\.md`}, 'and not at the repository path' );
like( $docs, qr{^docs/PURPOSE\.md$}m, 'the purpose ships beside the guide' );
like( $rules, qr/-X PURPOSE\.md/, 'uncompressed' );
like( $text, qr{/usr/share/doc/libodoo-oom-perl/PURPOSE\.md}, 'section 1 points at the purpose' );
like( $text, qr{/usr/share/doc/libodoo-oom-perl/use-cases/documents\.md}, 'the guide points at the shipped path of the use case' );
unlike( $text, qr{`docs/use-cases/documents\.md`}, 'and not at the repository path' );
# the sections of the documents story
like( $text, qr/\bkey=order_id,product_id\b/, 'lines are loaded by a composite key' );
like( $text, qr/`sale\.confirm`.*`account\.post`/s, 'the state operations are named' );
like( $text, qr/stored copy of a draft is the draft's/, 'the draft stored copy is said' );
like( $text, qr/actor = g10-1016/, 'the actor may carry the stamp' );
like( $text, qr/the lines, then the headers.*then the product, then the partner/s, 'the revert order for imported data' );
like( $text, qr/`oom-mailshot cleanup` finds mailing data only/, 'and the reach of the cleanup is said' );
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
like( $text, qr/invoice reports carry none/, 'the 18 and 19 invoice reports have no attachment expression' );
like( $text, qr/differ by model/, 'the line states differ by model' );
like( $text, qr/profile\.mailing.*not covered on 19/s, 'doctor on a series the mailing pack does not cover' );
like( $text, qr/subscribe it first and blacklist it after/, 'the blacklisted address order is said' );
like( $text, qr/A run in state `nothing` .* or `closed` is listed only with/, 'runs lists nothing and closed runs only on request' );
like( $text, qr/it is not a run id/, 'the fingerprint is not a run id' );
like( $text, qr/group_mass_mailing_user/, 'a mailing operator config is made through core.user' );
# the eighth try-out's wording (docs/specs/guide-9.md)
like( $text, qr/^## 7\.3 A mailing operator$/m, 'the mailing operator has its section' );
like( $text, qr/\{"action":"create".*\{"action":"password"/s, 'the two user rows are shown' );
like( $text, qr/\{"action":"deactivate"/, 'the user is taken away with a deactivate row' );
like( $text, qr/`stock\.move` has no `name` on 19/, 'stock.move has no name on 19' );
like( $text, qr/^hold\/tag-not-allowed[ \t]/m, 'hold/tag-not-allowed is a row' );
like( $text, qr/the scratch directory may be shared/, 'scripts get stamped names' );
# the ninth try-out's sentences and the ruled behaviour (docs/specs/guide-10.md)
like( $text, qr/`runs close --run <id>/, 'runs close is described' );
like( $text, qr/^refused\/closed[ \t]/m, 'refused/closed is a row' );
like( $text, qr/message_main_attachment_id/, 'the main attachment of a vendor bill is set through core.import' );
like( $text, qr/`core\.attach` attaches a file and does not make it the main attachment/, 'core.attach does not set the main attachment' );
like( $text, qr/keyed by `move_id,name` \(or `order_id,name`\)/, 'a repeated product is keyed by name' );
like( $text, qr/`core\.import` on `res\.partner\.category`/, 'an administrator makes a partner tag with core.import' );
like( $text, qr/A held row makes no contact/, 'a held row makes no contact' );
like( $text, qr/[Aa] script reads the run's state and the\s+mailing's counters/, 'a script reads the counters after a send --now that is not verified' );
like( $text, qr/its trace may still carry a `mail_id`/, 'a cancelled trace may carry a mail_id' );
like( $text, qr/Filter it by `subject=`/, 'a shared instance is read with a filter' );
like( $text, qr/The user's partner stays active/, 'the partner of a deactivated user stays' );
like( $text, qr/A key written twice takes its later line/, 'the later line of a config wins' );
like( $text, qr/state operations the pack has/, 'a revert plan names the state operations as a note' );

# the HR guide (docs/specs/guide-11.md): the module-shaped OOM, Odoo's actions, the facts of section 4, the revert of an action
like( $text, qr/^## 4\.1 Odoo's actions$/m, 'Odoo\'s actions have their section' );
like( $text, qr/`core\.action` calls one such method on records and `core\.wizard` does what a button's wizard does/, 'both operations are described' );
like( $text, qr/OOM's operations follow the modules the server has/, 'section 1 says the operations follow the modules' );
like( $text, qr/An empty value reads as `null`/, 'an empty value reads as null' );
like( $text, qr/held `ambiguous`, naming the field, the value and the ids/, 'the ambiguous hold is said' );
like( $text, qr/`employee_id,request_date_from`, an attendance `employee_id,check_in`/, 'date keys are said' );
like( $text, qr/`true`, `false`, `1`, `0`, `yes` and `no`/, 'a JSON boolean is said' );
like( $text, qr/`undo-action`/, 'the revert of an action is said' );
for my $c (qw(unlisted-action unlisted-wizard not-applicable)) {
    like( $text, qr/^refused\/\Q$c\E[ \t]/m, "refused/$c is a row" );
}

# the HR use case: its sections, and every command it shows names an operation or a subcommand that exists
{
    my $doc = do { open my $fh, '<:encoding(UTF-8)', 'docs/use-cases/hr.md' or die $!; local $/; <$fh> };
    like( $doc, qr/\A---\ntitle: ".+"\nsubtitle: ".+"\nbrand: plain\n---\n/, 'hr.md has the house front matter' );
    unlike( $doc, qr/\x{2014}/, 'hr.md has no em-dashes' );
    my @areas = $doc =~ /^# (Employees|Time off|Attendance|Timesheets|Expenses|Recruitment|Contracts|Payroll|Appraisals|Skills|Courses|Knowledge)$/mg;
    is_deeply( \@areas, [ 'Employees', 'Time off', 'Attendance', 'Timesheets', 'Expenses', 'Recruitment', 'Contracts', 'Payroll', 'Appraisals', 'Skills', 'Courses', 'Knowledge' ], 'hr.md takes the areas in order' );
    like( $doc, qr/^# Badges and the rest$/m, 'hr.md has the badges' );
    my ( $in, $buf, $n ) = ( 0, undef, 0 );
    for my $l ( split /\n/, $doc ) {
        if ( !$in && $l =~ /^```bash\s*$/ ) { $in = 1; next }
        if ( $in && $l =~ /^```\s*$/ ) { $in = 0; next }
        next if !$in;
        my ( $tool, $sub, @rest ) = split ' ', $l;
        $n++;
        is( $tool, 'oom-ops', "hr.md: '$l' runs oom-ops" ) or next;
        ok( $ops_cmd{$sub}, "hr.md: oom-ops $sub is a subcommand" ) or next;
        if ( $sub eq 'run' ) {
            ok( $op{ $rest[0] }, "hr.md: run '$rest[0]' is an operation in the registry" ) or next;
            my $p = $reg->class_for( $rest[0] )->params;
            my $s = join ' ', @rest;
            while ( $s =~ /--set\s+([\w.-]+)=/g ) { ok( exists $p->{$1}, "hr.md: $rest[0] takes --set $1" ) }
        }
        my $h = help_of( 'oom-ops', $sub );
        for my $flag ( grep { /^--[a-z]/ } @rest ) {
            $flag =~ s/=.*//;
            like( $h, qr/\Q$flag\E\b/, "hr.md: oom-ops $sub takes $flag" );
        }
    }
    cmp_ok( $n, '>', 30, "hr.md shows its commands ($n)" );
}

# no shipped document tells the history of OOM's behaviour (docs/specs/guide-10.md): history is in debian/changelog
{
    my @shipped = ( 'README.md', 'docs/USAGE.md', 'docs/OPS.md', 'docs/AGENT-GUIDE.md', 'docs/PURPOSE.md', 'docs/MAPPER-SPEC.md', 'docs/TEST-PLAN.md',
        'docs/use-cases/mailshot.md', 'docs/use-cases/documents.md', 'docs/use-cases/hr.md' );
    my %history = (
        'no longer'                 => qr/\bno longer\b/i,
        'used to'                   => qr/\bused to\b/i,
        'from 0.NN'                 => qr/\bfrom 0\.\d\d\b/i,
        'since 0.NN'                => qr/\bsince 0\.\d+/i,
        '(0.NN)'                    => qr/\(0\.\d\d\)/,
        'Done in 0.NN'              => qr/\bDone in 0\./,
        'a try-out as the source'   => qr/\b(?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth) try-out\b/i,
        'stores_copy'               => qr/\bstores_copy\b/,
        'force_for'                 => qr/\bforce_for\b/,
        'HELD_WAY'                  => qr/\bHELD_WAY\b/,
        'withdraw --planned-by'     => qr/\bwithdraw\b[^\n]*--planned-by/,
        'the first-bound note'      => qr/first-bound|bound row[^\n]*offers first/,
    );
    for my $doc (@shipped) {
        open my $fh, '<:encoding(UTF-8)', $doc or do { fail("cannot read $doc"); next };
        my $body = do { local $/; <$fh> };
        my @hit = map { my $re = $history{$_}; $body =~ $re ? $_ : () } sort keys %history;
        is_deeply( \@hit, [], "$doc tells no history" ) or diag( "$doc: " . join( ', ', @hit ) );
    }
    # the check finds what it is for
    my $probe = 'The pack no longer holds this; from 0.21 it says so; stores_copy.';
    my @found = grep { $probe =~ $history{$_} } sort keys %history;
    is_deeply( \@found, [ 'from 0.NN', 'no longer', 'stores_copy' ], 'the history check finds the words it names' );
}

my $usage = join "\n", ( split /\n/, do { open my $fh, '<', 'docs/USAGE.md' or die $!; local $/; <$fh> } )[ 0 .. 9 ];
like( $usage, qr/AGENT-GUIDE\.md/, 'docs/USAGE.md points at it in its first ten lines' );
my $readme = do { open my $fh, '<', 'README.md' or die $!; local $/; <$fh> };
like( $readme, qr/AGENT-GUIDE\.md/, 'README.md points at it' );

done_testing;
