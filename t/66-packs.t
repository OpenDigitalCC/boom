use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use Time::HiRes ();
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use File::Spec;
use JSON::PP ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Ops;
use Odoo::Ops::Config;
use Odoo::Ops::Matrix;
use Odoo::Ops::Pack;
use Odoo::Ops::Registry;
use Odoo::Ops::Core::Doctor;

# packs-1: a pack is a directory with a pack.yaml and its operations; the registry loads it from
# pack_dirs, refuses a bad one by name, loads it lazily, and a lint keeps it on the public contract.

my $tmp = tempdir( CLEANUP => 1 );
my $cache = "$tmp/cache";
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub msg_of ($e) { ref $e && $e->can('message') ? $e->message : "$e" }

sub put ( $path, $text ) {
    make_path( File::Spec->catdir( ( File::Spec->splitpath($path) )[1] ) );
    open my $fh, '>', $path or die "$path: $!";
    print {$fh} $text;
    close $fh;
}
sub camel ($n) { join '', map { ucfirst } split /_/, $n }

# a pack of one operation (name.hello) under $root
sub make_pack ( $root, $name, %o ) {
    my $c = camel($name);
    put( "$root/$name/pack.yaml", join '', map { "$_: $o{y}{$_}\n" } sort keys %{ $o{y} } ) if $o{y};
    put( "$root/$name/pack.yaml", <<"YAML") if !$o{y};
name: $name
version: ${\ ( $o{version} // '1.0.0' ) }
oom_min: "${\ ( $o{oom_min} // '0.30' ) }"
namespace: Odoo::Pack::$c
series: [16, 18]
summary: a test pack
YAML
    put( "$root/$name/lib/Odoo/Pack/$c/Hello.pm", <<"PM") if !$o{no_op};
package Odoo::Pack::$c\::Hello;
use strict; use warnings;
use parent 'Odoo::Ops::Operation';
sub op_name { '${\ ( $o{op} // "$name.hello" ) }' }
sub summary { 'says hello' }
sub params { {} }
sub report { { hello => '$name' } }
1;
PM
    return "$root/$name";
}

# ---- the manifest -------------------------------------------------------------------------
{
    my $root = "$tmp/m";
    my $ok = Odoo::Ops::Pack->manifest( make_pack( $root, 'good_pack' ) );
    is_deeply( [ @$ok{qw(name version oom_min namespace)} ], [ 'good_pack', '1.0.0', '0.30', 'Odoo::Pack::GoodPack' ], 'a good manifest' );
    is_deeply( $ok->{series}, [ 16, 18 ], 'the series is a list' );

    my @bad = (
        [ 'the name is not the directory', 'bad_1', { name => 'other', version => '1.0.0', oom_min => '0.30', namespace => 'Odoo::Pack::Other', series => '[16]', summary => 'x' }, qr/name 'other' is not the directory name 'bad_1'/ ],
        [ 'a version that is not dotted', 'bad_2', { name => 'bad_2', version => 'one', oom_min => '0.30', namespace => 'Odoo::Pack::Bad2', series => '[16]', summary => 'x' }, qr/version 'one' is not dotted numbers/ ],
        [ 'a namespace that is not the name', 'bad_3', { name => 'bad_3', version => '1.0', oom_min => '0.30', namespace => 'LzLab::Crm', series => '[16]', summary => 'x' }, qr/namespace must be Odoo::Pack::Bad3, not 'LzLab::Crm'/ ],
        [ 'series that is not a list', 'bad_4', { name => 'bad_4', version => '1.0', oom_min => '0.30', namespace => 'Odoo::Pack::Bad4', series => '16', summary => 'x' }, qr/series must be a list/ ],
        [ 'a missing key', 'bad_5', { name => 'bad_5', version => '1.0', oom_min => '0.30', namespace => 'Odoo::Pack::Bad5', series => '[16]' }, qr/pack\.yaml has no summary/ ],
    );
    for my $case (@bad) {
        my ( $why, $name, $y, $re ) = @$case;
        my $e = caught { Odoo::Ops::Pack->manifest( make_pack( $root, $name, y => $y, no_op => 1 ) ) };
        ok( $e && $e->kind eq 'config', "$why: a config error" );
        like( msg_of($e), qr/\Apack \Q$name\E: /, "$why: names the pack" );
        like( msg_of($e), $re, "$why: and the line" );
    }
    my $e = caught { Odoo::Ops::Pack->manifest( make_pack( $root, 'future', oom_min => '99.0' ) ) };
    is( msg_of($e), "pack future needs OOM 99.0, this is $Odoo::Ops::VERSION", 'an oom_min newer than the running OOM is refused by name' );
    ok( !caught { Odoo::Ops::Pack->manifest( make_pack( $root, 'same', oom_min => $Odoo::Ops::VERSION ) ) }, 'the running version itself is enough' );
    ok( !caught { Odoo::Ops::Pack->manifest( make_pack( $root, 'older', oom_min => '0.9' ) ) }, 'dotted numbers compare by component: 0.9 is older than 0.30' );
    is( Odoo::Ops::Pack->version_cmp( '0.30', '0.4' ), 1, '0.30 is newer than 0.4' );
    like( msg_of( caught { Odoo::Ops::Pack->manifest("$root/nothing-here") } ), qr/pack nothing-here: .*pack\.yaml is missing/, 'a directory with no pack.yaml' );
}

# ---- loading, and what is refused ------------------------------------------------------------
{
    my $root = "$tmp/a";
    make_pack( $root, 'alpha' );
    make_pack( $root, 'beta', version => '2.1.0' );
    my $reg = Odoo::Ops::Registry->new( pack_dirs => [$root], cache_dir => $cache );
    my %n = map { $_ => 1 } $reg->names;
    ok( $n{'alpha.hello'} && $n{'beta.hello'}, 'each pack\'s operations are indexed as <pack>.<op>' );
    ok( $n{'core.get'}, 'core is still there' );
    is_deeply( [ sort keys %{ { $reg->packs } } ], [qw(alpha beta)], 'the loaded packs' );
    is( $reg->pack_of('beta.hello'), 'beta', 'an operation knows its pack' );
    is( $reg->pack_of('core.get'), undef, 'a core operation has none' );
    my %p = $reg->packs;
    is( $p{beta}{version}, '2.1.0', 'with its version' );

    # lazy: with the scan kept, no pack module is loaded and no pack lib is on @INC until its operation is asked for
    put( "$tmp/lazy.pl", <<'PL' );
use strict; use warnings;
use lib 'lib';
use Odoo::Ops::Registry;
my ( $root, $cache ) = @ARGV;
my $r = Odoo::Ops::Registry->new( pack_dirs => [$root], cache_dir => $cache );
my $lib = sub { my $p = shift; scalar grep { !ref && $_ eq "$root/$p/lib" } @INC };
my @say = ( $INC{'Odoo/Pack/Alpha/Hello.pm'} ? 1 : 0, $lib->('alpha'), $lib->('beta') );
my $cls = $r->class_for('alpha.hello');
push @say, $cls, $INC{'Odoo/Pack/Alpha/Hello.pm'} ? 1 : 0, $lib->('alpha'), $lib->('beta'), $INC{'Odoo/Pack/Beta/Hello.pm'} ? 1 : 0;
print join( ' ', @say ), "\n";
PL
    my $run = sub { open my $ph, '-|', $^X, "$tmp/lazy.pl", $root, $cache or die; local $/; my $o = <$ph>; close $ph; $o =~ s/\s+\z//; $o };
    $run->();    # keeps the scan
    is( $run->(), '0 0 0 Odoo::Pack::Alpha::Hello 1 1 0 0', 'asking for alpha.hello loads that module and puts that lib on @INC, and nothing of beta' );

    # pack = limits which packs load
    my $only = Odoo::Ops::Registry->new( pack_dirs => [$root], pack => ['beta'], cache_dir => $cache );
    is_deeply( [ sort keys %{ { $only->packs } } ], ['beta'], 'pack limits the packs that load' );
    my $none = Odoo::Ops::Registry->new( pack_dirs => [$root], pack => ['nosuch'], cache_dir => $cache );
    like( ( $none->refused )[0]{reason}, qr/pack nosuch is named in pack but no pack_dirs entry holds it/, 'a named pack no directory holds is refused' );
    like( msg_of( caught { $none->class_for('nosuch.x') } ), qr/pack nosuch is named in pack/, 'and asking for its operation says why' );
}

# ---- refusals: the registry says which pack and why ----------------------------------------------
{
    my $root = "$tmp/r";
    make_pack( $root, 'fine' );
    make_pack( $root, 'toonew', oom_min => '99.0' );
    make_pack( $root, 'wrongop', op => 'other.hello' );
    make_pack( $root, 'mangled', y => { name => 'mangled', version => 'x' } );
    my $reg = Odoo::Ops::Registry->new( pack_dirs => [$root], cache_dir => $cache );
    is_deeply( [ sort keys %{ { $reg->packs } } ], ['fine'], 'only the good pack loads' );
    my %why = map { $_->{name} => $_->{reason} } $reg->refused;
    is( $why{toonew}, "pack toonew needs OOM 99.0, this is $Odoo::Ops::VERSION", 'oom_min' );
    like( $why{wrongop}, qr/operation 'other\.hello' is not named wrongop\.<op>/, 'an operation outside the pack\'s name' );
    like( $why{mangled}, qr/pack mangled: pack\.yaml has no oom_min/, 'a bad pack.yaml' );
    like( msg_of( caught { $reg->class_for('toonew.hello') } ), qr/pack toonew needs OOM 99\.0/, 'asking for a refused pack\'s operation gives the reason' );
    ok( $reg->class_for('fine.hello'), 'the good pack is unaffected' );
    ok( $reg->class_for('core.get'), 'and so is core' );
    like( msg_of( caught { $reg->class_for('nope.thing') } ), qr/no operation 'nope\.thing'/, 'an unknown name is still unknown' );

    # a name two directories share
    my ( $d1, $d2 ) = ( "$tmp/c1", "$tmp/c2" );
    make_pack( $d1, 'twin' );
    make_pack( $d2, 'twin' );
    my $two = Odoo::Ops::Registry->new( pack_dirs => [ $d1, $d2 ], cache_dir => $cache );
    ok( !exists { $two->packs }->{twin}, 'a pack name two directories share loads from neither' );
    my @t = grep { $_->{name} eq 'twin' } $two->refused;
    is( scalar @t, 2, 'both are refused' );
    like( $t[0]{reason}, qr/pack twin is in both \Q$d1\E\/twin and \Q$d2\E\/twin/, 'naming both' );

    # a behaviour file for a model core lists
    my $core = make_pack( "$tmp/b", 'greedy' );
    put( "$core/behaviours/hr.leave/18.yaml", "model: hr.leave\nseries: 18\n" );
    my $gr = Odoo::Ops::Registry->new( pack_dirs => ["$tmp/b"], cache_dir => $cache );
    like( ( $gr->refused )[0]{reason}, qr/pack greedy: core lists hr\.leave; a pack may not replace it/, 'a pack\'s behaviour file for a model core lists is refused' );
    my $core_p = make_pack( "$tmp/b2", 'greedy2' );
    put( "$core_p/profiles/crm/18.yaml", "pack: crm\n" );
    like( ( Odoo::Ops::Registry->new( pack_dirs => ["$tmp/b2"], cache_dir => $cache )->refused )[0]{reason}, qr/pack greedy2: core has a crm profile/, 'and a profile core has' );
}

# ---- a pack adds models: its behaviours and profiles are search roots after core's ----------------
{
    my $root = "$tmp/s";
    my $dir  = make_pack( $root, 'extra' );
    put( "$dir/behaviours/x.widget/18.yaml", <<'Y' );
model: x.widget
series: 18
effects:
  - on: create
    effect: widget-made
    evidence: "the pack's own test"
Y
    put( "$dir/profiles/extra/18.yaml", "pack: extra\nseries: 18\nmodels: {}\n" );
    require Odoo::Ops::Behaviour;
    require Odoo::Ops::Profile;
    ok( !Odoo::Ops::Behaviour->load( model => 'x.widget', series => 18 )->known, 'before the pack loads, nothing is known of its model' );
    my $reg = Odoo::Ops::Registry->new( pack_dirs => [$root], cache_dir => $cache );
    is_deeply( [ Odoo::Ops::Pack->roots('behaviours') ], ["$root/extra/behaviours"], 'the pack\'s behaviours/ is a root' );
    is_deeply( [ Odoo::Ops::Pack->roots('profiles') ], ["$root/extra/profiles"], 'and its profiles/' );
    my $b = Odoo::Ops::Behaviour->load( model => 'x.widget', series => 18 );
    ok( $b->known, 'its behaviour file for a model core does not list is read' );
    is( Odoo::Ops::Behaviour->load( model => 'crm.lead', series => 18 )->known, 1, 'core\'s are read as before' );
    my @d = Odoo::Ops::Behaviour->default_dirs;
    is( $d[-1], "$root/extra/behaviours", 'the pack\'s root comes after core\'s' );
    Odoo::Ops::Registry->new( pack_dirs => [], cache_dir => $cache );
    is_deeply( [ Odoo::Ops::Pack->roots('behaviours') ], [], 'with no pack loaded there are no pack roots' );
}

# ---- the kept index: modes, contents, and what changes it --------------------------------------------
{
    my $root = "$tmp/k";
    my $kc   = "$tmp/kc";
    make_pack( $root, 'kept' );
    Odoo::Ops::Registry->new( pack_dirs => [$root], cache_dir => $kc );
    my $file = "$kc/pack-index.json";
    ok( -f $file, 'the scan of a pack is kept in the cache directory' );
    is( sprintf( '%04o', ( stat $file )[2] & 07777 ), '0600', 'mode 0600' );
    is( sprintf( '%04o', ( stat $kc )[2] & 07777 ), '0700', 'in a 0700 directory' );
    my $kept = JSON::PP->new->decode( do { open my $fh, '<', $file or die; local $/; <$fh> } );
    my ($k) = values %$kept;
    is_deeply( $k->{ops}, { 'kept.hello' => 'Odoo::Pack::Kept::Hello' }, 'it holds the operation index' );
    like( $k->{signature}, qr/\A1\.0\.0;pack\.yaml:/, 'and the version and the files\' signature' );
    unlike( do { open my $fh, '<', $file or die; local $/; <$fh> }, qr/api_key|password|secret/i, 'no secret in it' );

    # a new module file: seen on the next start
    put( "$root/kept/lib/Odoo/Pack/Kept/Second.pm", <<'PM' );
package Odoo::Pack::Kept::Second;
use strict; use warnings;
use parent 'Odoo::Ops::Operation';
sub op_name { 'kept.second' }
sub summary { 'second' }
sub params { {} }
sub report { {} }
1;
PM
    my $reg = Odoo::Ops::Registry->new( pack_dirs => [$root], cache_dir => $kc );
    ok( ( grep { $_ eq 'kept.second' } $reg->names ), 'a module added to the pack is seen on the next start' );
    # a version bump: the pack is rescanned (the new version is on the manifest)
    put( "$root/kept/pack.yaml", do { open my $fh, '<', "$root/kept/pack.yaml" or die; local $/; my $t = <$fh>; $t =~ s/1\.0\.0/1.1.0/; $t } );
    $reg = Odoo::Ops::Registry->new( pack_dirs => [$root], cache_dir => $kc );
    my %p = $reg->packs;
    is( $p{kept}{version}, '1.1.0', 'a new version is seen on the next start' );
    $kept = JSON::PP->new->decode( do { open my $fh, '<', $file or die; local $/; <$fh> } );
    like( ( values %$kept )[0]{signature}, qr/\A1\.1\.0;/, 'and the kept index follows it' );

    # a rewrite of the same size inside one tick of the filesystem clock has the same size and time: the
    # content tells it apart (this was the intermittent failure of the two tests above)
    {
        my $yaml = "$root/kept/pack.yaml";
        my @was  = ( Time::HiRes::stat($yaml) )[ 8, 9 ];
        my $text = do { open my $fh, '<', $yaml or die; local $/; <$fh> };
        ( my $next = $text ) =~ s/1\.1\.0/1.2.0/;
        put( $yaml, $next );
        Time::HiRes::utime( $was[0], $was[1], $yaml ) or die;
        my $again = Odoo::Ops::Registry->new( pack_dirs => [$root], cache_dir => $kc );
        my %q = $again->packs;
        is( $q{kept}{version}, '1.2.0', 'a rewrite of the same size and time is seen' );
        like( ( values %{ JSON::PP->new->decode( do { open my $fh, '<', $file or die; local $/; <$fh> } ) } )[0]{signature}, qr/\A1\.2\.0;/, 'and the kept index follows it' );
    }

    # a cache that cannot be written is a cache that is empty
    ok( Odoo::Ops::Registry->new( pack_dirs => [$root], cache_dir => '/proc/nope/never' )->class_for('kept.hello'), 'an unwritable cache directory costs nothing but the scan' );
}

# ---- config: pack_dirs and pack --------------------------------------------------------------------------
{
    my %base = ( url => 'https://odoo.example', db => 'd', login => 'l' );
    my $c = Odoo::Ops::Config->new( %base, pack_dirs => '/a:/b', pack => 'one, two' );
    is_deeply( [ $c->pack_dirs ], [ '/a', '/b' ], 'pack_dirs is a colon list' );
    is_deeply( [ $c->pack_only ], [ 'one', 'two' ], 'pack is a comma list' );
    {
        local $ENV{ODOO_OOM_PACK_DIRS} = '/env/x';
        is_deeply( [ Odoo::Ops::Config->new(%base)->pack_dirs ], ['/env/x'], 'ODOO_OOM_PACK_DIRS when the config names none' );
        is_deeply( [ $c->pack_dirs ], [ '/a', '/b' ], 'the config wins' );
    }
    like( msg_of( caught { Odoo::Ops::Config->new( %base, pack_dirs => ' : ' ) } ), qr/pack_dirs must be a colon list/, 'an empty pack_dirs is refused' );
    like( msg_of( caught { Odoo::Ops::Config->new( %base, pack => 'Bad Name' ) } ), qr/pack must be a comma list of pack names/, 'a bad pack is refused' );
    my $path = "$tmp/pk.conf";
    put( $path, "url = https://odoo.example\ndb = d\nlogin = l\npack_dirs = $tmp/a\npack = alpha\n" );
    my $loaded = Odoo::Ops::Config->load($path);
    my $reg = Odoo::Ops::Registry->new( config => $loaded, cache_dir => $cache );
    is_deeply( [ sort keys %{ { $reg->packs } } ], ['alpha'], 'a loaded config\'s pack_dirs and pack drive the registry' );
    Odoo::Ops::Registry->use_config($loaded);
    is_deeply( [ sort keys %{ { Odoo::Ops::Registry->new( cache_dir => $cache )->packs } } ], ['alpha'], 'use_config makes it the default for the process' );
    Odoo::Ops::Registry->use_config(undef);
}

# ---- doctor, list, matrix ------------------------------------------------------------------------------
{
    my $root = "$tmp/d";
    make_pack( $root, 'seen' );
    make_pack( $root, 'toonew', oom_min => '99.0' );
    my %base = ( url => 'https://odoo.example', db => 'd', login => 'l' );
    my $doc = bless {}, 'Odoo::Ops::Core::Doctor';
    my %line = map { $_->{name} => $_ } $doc->_pack_dir_checks( Odoo::Ops::Config->new( %base, pack_dirs => $root ) );
    is( $line{'pack.seen'}{status}, 'ok', 'doctor: a loaded pack is ok' );
    like( $line{'pack.seen'}{detail}, qr/version 1\.0\.0, needs OOM 0\.30, series 16 18, operations seen\.hello/, 'with its version, oom_min, series and operations' );
    is( $line{'pack.toonew'}{status}, 'warn', 'a refused pack is a warning' );
    like( $line{'pack.toonew'}{detail}, qr/refused: pack toonew needs OOM 99\.0, this is \Q$Odoo::Ops::VERSION\E/, 'with the reason' );
    my %named = map { $_->{name} => $_ } $doc->_pack_dir_checks( Odoo::Ops::Config->new( %base, pack_dirs => $root, pack => 'toonew' ) );
    is( $named{'pack.toonew'}{status}, 'fail', 'and a failure when the config\'s pack names it' );
    is_deeply( [ $doc->_pack_dir_checks( Odoo::Ops::Config->new( %base, pack_dirs => "$tmp/empty-dir" ) ) ], [], 'nothing is said when no pack is configured' );

    my $out = do {
        local $ENV{ODOO_OOM_PACK_DIRS} = $root;
        local $ENV{XDG_CACHE_HOME} = "$tmp/xdg";
        open my $ph, '-|', $^X, '-Ilib', 'bin/oom-ops', 'list' or die;
        local $/;
        <$ph>;
    };
    like( $out, qr/^seen\.hello\s+read\s+says hello \(pack seen 1\.0\.0\)$/m, 'oom-ops list shows a pack operation with its pack and version' );
    like( $out, qr/^pack refused: pack toonew needs OOM 99\.0, this is \Q$Odoo::Ops::VERSION\E$/m, 'and a refused pack with its reason' );
    $out = do {
        local $ENV{ODOO_OOM_PACK_DIRS} = $root;
        local $ENV{XDG_CACHE_HOME} = "$tmp/xdg";
        open my $ph, '-|', $^X, '-Ilib', 'bin/oom-ops', 'describe', 'seen.hello' or die;
        local $/;
        <$ph>;
    };
    like( $out, qr/"oom_pack"\s*:\s*\{\s*"name"\s*:\s*"seen",\s*"version"\s*:\s*"1\.0\.0"\s*\}/, 'oom-ops describe names the pack and its version' );

    my $m   = Odoo::Ops::Matrix->load( dirs => ['.'] );
    my $reg = Odoo::Ops::Registry->new( pack_dirs => [$root], cache_dir => $cache );
    $m->with_packs($reg);
    my ($row) = $m->select( pack => 'seen' );
    is( $row->{name}, 'seen.hello', 'matrix: a pack operation is a row, found by its pack' );
    is( $m->cell( 'seen.hello', 16 )->{grade}, 'not-probed', 'never graded by the core matrix' );
    like( $m->cell( 'seen.hello', 16 )->{evidence}, qr/pack seen 1\.0\.0 declares series 16/, 'with the pack and version in the evidence of a declared series' );
    ok( !defined $m->cell( 'seen.hello', 17 )->{evidence}, 'and none where the pack declares nothing' );
}

# ---- the lint -----------------------------------------------------------------------------------------------
{
    my @packs = grep { -f "$_/pack.yaml" } glob 'packs/*';
    cmp_ok( scalar @packs, '>=', 1, 'the repository ships a pack' );
    is_deeply( [ map { Odoo::Ops::Pack->lint_pack($_) } @packs ], [], 'every shipped pack calls only the public contract' );

    my $root = "$tmp/l";
    my $dir  = make_pack( $root, 'lintme' );
    my $pm   = "$dir/lib/Odoo/Pack/Lintme/Hello.pm";
    is_deeply( [ Odoo::Ops::Pack->lint_pack($dir) ], [], 'a clean pack passes' );

    my $body = do { open my $fh, '<', $pm or die; local $/; <$fh> };
    my $try = sub ( $extra, $label ) {
        put( $pm, $body =~ s/\n1;\n/\n$extra\n1;\n/r );
        return Odoo::Ops::Pack->lint_pack($dir);
    };
    my @v = $try->( 'use Odoo::Ops::Runner;', 'use' );
    is( scalar @v, 1, 'a use of a core module outside the contract fails the lint' );
    like( $v[0], qr/Hello\.pm:\d+: uses Odoo::Ops::Runner, which is not in the pack contract/, 'naming file, line and module' );
    @v = $try->( 'require Odoo::Ops::Registry;', 'require' );
    like( $v[0] // '', qr/uses Odoo::Ops::Registry/, 'a require too' );
    @v = $try->( 'sub x { Odoo::Ops::Context->new }', 'qualified' );
    like( $v[0] // '', qr/uses Odoo::Ops::Context/, 'and a fully qualified name with no use' );
    @v = $try->( 'sub y { Odoo::Ops::Operation::_private(1) }', 'private' );
    like( join( "\n", @v ), qr/calls Odoo::Ops::Operation::_private, a private sub of core/, 'a call into a private sub of an allowed module' );
    @v = $try->( 'sub z { Odoo::Ops::Plan->_seal }', 'private arrow' );
    like( join( "\n", @v ), qr/calls Odoo::Ops::Plan::_seal, a private sub of core/, 'a private method by arrow' );
    @v = $try->( 'sub w { shift->SUPER::_hidden }', 'super' );
    like( join( "\n", @v ), qr/calls SUPER::_hidden/, 'and SUPER:: of a private sub' );
    @v = $try->( "# Odoo::Ops::Runner is not used here\n=pod\n\nOdoo::Ops::Registry in the POD\n\n=cut\nsub ok { Odoo::Ops::json() }\nuse Odoo::Error; use Odoo::Ops; use Odoo::Ops::Plan; use Odoo::Ops::Pack;\nsub v { Odoo::Pack::Lintme::Other->new }", 'allowed' );
    is_deeply( \@v, [], 'comments and POD are not code; the contract\'s modules, Odoo::Ops helpers and the pack\'s own namespace are allowed' );
    @v = $try->( "sub t { my \$x = 'ok'; # a trailing comment\n  Odoo::Ops::Runner->apply }", 'after a comment' );
    like( $v[0] // '', qr/uses Odoo::Ops::Runner/, 'a comment on the line before does not hide the next' );
    put( $pm, $body );
    is_deeply( [ Odoo::Ops::Pack->lint_pack($dir) ], [], 'put back, it passes again' );
}

# ---- the name rule (packs-2) --------------------------------------------------------------------------------
{
    my $root = "$tmp/nr";
    for my $good (qw(crm_page a a1 a_b_2)) {
        ok( !caught { Odoo::Ops::Pack->manifest( make_pack( $root, $good ) ) }, "pack name '$good' is accepted" );
    }
    for my $case ( [ 'crm-page', 'crm_page' ], [ 'Crm', 'crm' ], [ 'Crm-Page', 'crm_page' ], [ '1pack', '1pack' ], [ '_pack', '_pack' ] ) {
        my ( $name, $fix ) = @$case;
        ( my $c = $name ) =~ s/\W//g;
        my $dir = "$root/$name";
        put( "$dir/pack.yaml", "name: $name\nversion: 1.0.0\noom_min: \"0.30\"\nnamespace: Odoo::Pack::X\nseries: [16]\nsummary: x\n" );
        my $e = caught { Odoo::Ops::Pack->manifest($dir) };
        is( msg_of($e), "pack $name: a pack name is lower case letters, digits and _, starting with a letter (rename it $fix)", "pack name '$name' is refused, naming the pack, the rule and the fix" );
    }
    # refused at load, not thrown: the other packs load
    my $lr = "$tmp/nr2";
    make_pack( $lr, 'fine_one' );
    put( "$lr/crm-page/pack.yaml", "name: crm-page\nversion: 1.0.0\noom_min: \"0.30\"\nnamespace: Odoo::Pack::CrmPage\nseries: [16]\nsummary: x\n" );
    my $reg = Odoo::Ops::Registry->new( pack_dirs => [$lr], cache_dir => $cache );
    is_deeply( [ sort keys %{ { $reg->packs } } ], ['fine_one'], 'a pack with a hyphen is not loaded and the others are' );
    like( ( $reg->refused )[0]{reason}, qr/\Apack crm-page: a pack name is lower case letters, digits and _, starting with a letter \(rename it crm_page\)\z/, 'it is refused with the rule and the fix' );
    like( msg_of( caught { $reg->class_for('crm-page.lead') } ), qr/rename it crm_page/, 'and asking for its operation says why' );
}

# ---- the operation name rule (the lint) ---------------------------------------------------------------------
{
    my $dir = make_pack( "$tmp/on", 'names' );
    my $pm  = "$dir/lib/Odoo/Pack/Names/Hello.pm";
    my $body = do { open my $fh, '<', $pm or die; local $/; <$fh> };
    for my $case (
        [ 'a good name',               'names.hello_2',   0 ],
        [ 'a hyphen in a segment',     'names.hello-two', 1 ],
        [ 'a capital',                 'names.Hello',     1 ],
        [ 'a leading digit',           'names.2hello',    1 ],
        [ 'an empty segment',          'names..hello',    1 ],
        [ 'a trailing dot',            'names.',          1 ],
        [ 'a segment after the op',    'names.a.b',       0 ],
        [ 'another pack\'s name',      'other.hello',     1 ],
    ) {
        my ( $label, $op, $bad ) = @$case;
        put( $pm, $body =~ s/names\.hello/$op/r );
        my @v = Odoo::Ops::Pack->lint_pack($dir);
        is( scalar @v, $bad, "lint: $label" );
        like( $v[0], qr/Hello\.pm:\d+: operation name '\Q$op\E'/, "lint: $label, naming the operation" ) if $bad;
    }
    put( $pm, $body );
    is_deeply( [ Odoo::Ops::Pack->lint_pack($dir) ], [], 'put back, it passes' );
}

# core's own operation names fit the rule, so a core name never breaks a binding
{
    my @names = Odoo::Ops::Registry->new( pack_dirs => [], cache_dir => $cache )->names;
    cmp_ok( scalar @names, '>', 50, 'core operations are listed' );
    my @misfits = grep { $_ !~ /\A[a-z][a-z0-9_]*(?:\.[a-z][a-z0-9_]*)*\z/ } @names;
    # stock.link-stranded predates the rule and is journalled by that name; renaming it is the owner's call
    # (in the packs-2 report). This list shrinks to empty when it is renamed.
    is_deeply( \@misfits, ['stock.link-stranded'], 'every core operation name is [a-z][a-z0-9_]* per dotted segment, but the one known name' );
}

# ---- run-tests.sh --pack ----------------------------------------------------------------------------------
{
    my $out = `./scripts/run-tests.sh --pack no-such-pack 2>&1`;
    isnt( $?, 0, 'run-tests.sh --pack names a pack that must exist' );
    like( $out, qr/no pack 'no-such-pack' under packs\//, 'and says so' );
}

done_testing;
