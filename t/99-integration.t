use strict;
use warnings;
use Test::More;

# Live smoke test against a real Odoo server. Needs a config file -
# key=value lines: url, db, login, api_key_file (or api_key),
# transport (default xmlrpc), lang (optional: Odoo 18 refuses a code
# that is not installed). Point to it with
# ODOO_OOM_TEST_CONF, or create tmp/live-test.conf.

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
for my $req (qw(url db login)) {
    plan skip_all => "config missing $req" if !defined $conf{$req};
}

use Odoo::Client;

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

# --- session -----------------------------------------------------------------

my $version = $odoo->version;
ok( $version->{server_version}, "server version $version->{server_version}" );
like( $odoo->server_series, qr/^\d+$/,
    'series ' . $odoo->server_series . ' parsed' );

my $uid = $odoo->uid;
like( $uid, qr/^\d+$/, "authenticated, uid $uid" );

my $me = $odoo->whoami;
is( $me->{login}, $conf{login}, 'whoami login matches' );

# credential verification (read-only: it is just an authenticate call)
if ( my $kf = $conf{api_key_file} ) {
    open my $fh, '<', $kf or die "cannot read $kf: $!";
    my $secret = <$fh>;
    close $fh;
    chomp $secret;
    is( $odoo->verify_credentials( $conf{login}, $secret ),
        $uid, 'verify_credentials accepts a valid secret' );
}
is( $odoo->verify_credentials( $conf{login}, 'definitely-wrong' ),
    undef, 'verify_credentials refuses a bad secret without dying' );

# --- discovery ---------------------------------------------------------------

my $partner = $odoo->model('res.partner');
my @names   = $partner->field_names;
cmp_ok( scalar @names, '>', 20, 'res.partner has a real field list' );
ok( ( grep { $_ eq 'name' } @names ), 'name field present' );

my $d = $partner->describe('name');
is( $d->{type}, 'char', 'name is a char field' );

my $sel = $partner->selections('type');
ok( ( grep { $_->[0] eq 'contact' } @$sel ),
    'address type selection includes contact' );

my $rels = $partner->relations;
is( $rels->{parent_id}{relation}, 'res.partner', 'parent_id relation target' );

SKIP: {
    # ir.model records are often admin-only; discovery is best-effort.
    my $models = eval { $odoo->models( match => qr/^res\.partner$/ ) };
    if ( !$models && ref $@ && $@->is_fault && $@->message =~ /not allowed/i ) {
        skip "$conf{login} has no ir.model read access", 1;
    }
    is_deeply( $models, ['res.partner'], 'ir.model discovery finds res.partner' );
}

# --- read path ---------------------------------------------------------------

my $count = $partner->count( [] );
cmp_ok( $count, '>', 0, "partner count $count" );

my $ids = $partner->search( [], limit => 3, order => 'id asc' );
cmp_ok( scalar @$ids, '<=', 3, 'search respects limit' );

my $rows = $partner->search_read( [ [ 'id', 'in', $ids ] ],
    [ 'name', 'parent_id' ] );
is( scalar @$rows, scalar @$ids, 'search_read row count' );
ok( defined $rows->[0]{name}, 'rows carry requested fields' );

my $reread = $partner->read( [ reverse @$ids ], ['name'] );
is_deeply(
    [ map { $_->{id} } @$reread ],
    [ reverse @$ids ],
    'read preserves caller id order'
);

my $one = $partner->read_one( $ids->[0], ['name'] );
is( $one->{id}, $ids->[0], 'read_one' );

my $walked = $partner->all( [ [ 'id', 'in', $ids ] ], ['name'], page_size => 2 );
is( scalar @$walked, scalar @$ids, 'all() pages over the same rows' );

# --- record objects ----------------------------------------------------------

my $rec = $partner->browse( $ids->[0] );
is( $rec->id, $ids->[0], 'browse is free' );
ok( defined $rec->name, 'field accessor loads the row' );
my ($row0) = grep { $_->{id} == $ids->[0] } @$rows;
is( $rec->name, $row0->{name}, 'accessor agrees with search_read' );
# res.partner.date exists on 16 and is gone on 19: ask the schema first
if ( grep { $_ eq 'date' } $partner->field_names ) {
    ok( !defined $rec->dt('date') || $rec->dt('date'), 'dt inflates when a value is present' );
}
else {
    pass('series has no res.partner.date; skipped');
}
isa_ok( $rec->dt('create_date'), 'Time::Piece', 'create_date inflates' );

my $children = $rec->child_ids;
isa_ok( $children, 'Odoo::RecordSet', 'x2many traversal' );
is( $children->count, scalar @{ $rec->get('child_ids') },
    'set count matches raw ids' );

my $rs = $partner->browse($ids);
is( $rs->count, scalar @$ids, 'recordset from ids' );
is_deeply(
    [ map { $_->id } $rs->records ],
    $ids,
    'records prefetch keeps order'
);

my $found = $partner->find( [ [ 'id', '=', $ids->[0] ] ] );
is( $found->id, $ids->[0], 'find returns a loaded record' );

# name labels: native name_get on <=16, display_name fallback on 17+;
# either way the shape is [id, label] pairs
my $labels = $partner->name_get( [ $ids->[0] ] );
is( $labels->[0][0], $ids->[0], 'name_get pair id' );
ok( length $labels->[0][1], 'name_get pair label' );

my $defaults = $partner->defaults;
is( ref $defaults, 'HASH', 'defaults returns a hashref' );

# a model the schema knows but we never declared anywhere (one every
# database has, so the check holds without optional apps installed)
my $users = $odoo->model('res.users');
ok( $users->describe('company_id')->{relation},
    'res.users introspects without any declared class' );

done_testing;
