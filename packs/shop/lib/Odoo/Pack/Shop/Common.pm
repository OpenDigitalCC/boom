package Odoo::Pack::Shop::Common;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();
use Odoo::Error;
use Odoo::Ops::Pack;
use Odoo::Ops::OrderVersion;
use Odoo::Util ();

=head1 NAME

Odoo::Pack::Shop::Common - what the shop operations share (not an operation)

=head1 DESCRIPTION

Helpers of the C<shop.*> operations. Each takes the operation (C<$op>), which declares C<acts_for>, so the
reads that need rights a customer lacks (stock, taxes, delivery methods, a price) go through
C<< $op->service_client >> for the person the request proved, and the catalogue is read through
C<< $op->client >>, the customer's own. Nothing here names a customer by a parameter: the partner of a
basket is C<< $op->person->{partner_id} >>.

=head2 What is asked of Odoo, and not decided here

=over 4

=item * the price of a line is what Odoo's C<sale.order> C<onchange> answers for a new order of the customer's
partner with that line, in memory, nothing written (C<price>);

=item * free stock is C<free_qty> read with the context C<warehouse> (C<stock>);

=item * the low level is the product's C<available_threshold>, the good level the product's reorder rule
maximum for the shop's warehouse (C<stock>);

=item * the shop's warehouse is the website's C<warehouse_id> (C<website>).

=back

=cut

# what the shop stands on: the module, and a model or field it brings (fields_get is Odoo's own answer; the service login
# may not read ir.module.module, so the modules are not asked for by name)
my %STANDS_ON = (
    16 => [
        [ website_sale          => 'product.ribbon' ],
        [ website_sale_stock    => 'product.template', 'allow_out_of_stock_order' ],
        [ delivery              => 'choose.delivery.carrier' ],
        [ sale_stock            => 'sale.order', 'warehouse_id' ],
        [ website_sale_delivery => 'delivery.carrier', 'website_published' ],
    ],
    # 18.0 has no website_sale_delivery: the carrier's publishing (website.published.multi.mixin) is website_sale's own
    18 => [
        [ website_sale          => 'product.ribbon' ],
        [ website_sale_stock    => 'product.template', 'allow_out_of_stock_order' ],
        [ delivery              => 'choose.delivery.carrier' ],
        [ sale_stock            => 'sale.order', 'warehouse_id' ],
        [ website_sale          => 'delivery.carrier', 'is_published' ],
    ],
);
my %GATE;    # "url|db" => time the server was last seen to hold them

# Settings rows (the website, a pricelist, a currency, a tax) kept in this worker's memory for a short time, so a call does not ask Odoo again
# for what only a person editing the shop's settings changes. Memory only, never a file: nothing about a customer is kept (a row is a setting
# of the shop, read through the service login). The key names the server and the service login the row was read as, so two servers or two
# logins never share a row.
our $KEEP = 60;    # seconds a settings row is used again (docs/specs/shop-61.md); packs/shop/README says what a person editing the settings sees
my %KEPT;          # key => { at => time kept, value => the row }

=head2 forget

Drops every settings row kept in this process (see C<$KEEP>). The kept rows are used for 60 seconds and then asked again, so nothing needs this
in service; a test that builds a new server on the same address calls it.

=cut

sub forget ($class) { %KEPT = (); return 1 }

sub _key ( $op, $what ) {
    my $cfg = $op->ctx->config;
    return join "\x1f", ( map { $cfg->get($_) // '' } qw(url db) ), ( $op->ctx->service_context->config->get('login') // '' ), @$what;
}

# the kept row, or undef when it is not kept (or its time is up)
sub _peek ( $op, $what ) {
    my $k   = $KEPT{ _key( $op, $what ) };
    my $now = $op->ctx->now;
    return $k && $now >= $k->{at} && $now - $k->{at} < $KEEP ? $k->{value} : undef;
}

sub _kept ( $op, $what, $fetch ) {
    my $key = _key( $op, $what );
    my $now = $op->ctx->now;
    my $k   = $KEPT{$key};
    return $k->{value} if $k && $now >= $k->{at} && $now - $k->{at} < $KEEP;
    my $value = $fetch->();
    return $value if !defined $value;
    delete $KEPT{$_} for grep { $now - $KEPT{$_}{at} >= $KEEP || $KEPT{$_}{at} > $now } keys %KEPT;
    $KEPT{$key} = { at => $now, value => $value };
    return $value;
}

# settings rows of one kind by id (a unit, a ribbon, a tag, a category name): those kept are used, the others are read together, by
# $fetch->(\@ids) answering the rows, and kept. A row Odoo does not answer is not kept (and is asked again).
sub _kept_rows ( $op, $kind, $ids, $fetch ) {
    my %seen;
    my @ids = grep { defined && !$seen{$_}++ } @$ids;
    my @ask = grep { !defined _peek( $op, [ $kind, $_ ] ) } @ids;
    if (@ask) {
        my %r = map { $_->{id} => $_ } @{ $fetch->( [ sort { $a <=> $b } @ask ] ) // [] };
        for my $id ( grep { $r{$_} } @ask ) { my $row = $r{$id}; _kept( $op, [ $kind, $id ], sub { $row } ) }
    }
    my %out;
    for my $id (@ids) { my $v = _peek( $op, [ $kind, $id ] ); $out{$id} = {%$v} if defined $v }
    return \%out;
}

# ---- max_age: what may come from the data cache, and what each answer says (docs/specs/shop-64.md) ----------------------------------------------

=head2 max_age($op)

The operation's C<max_age> (seconds), or 0. A value above 0 starts the record of what was cached, which C<cache_says> gives the report;
a negative one is C<usage>.

=cut

sub max_age ($class, $op) {
    my $ma = $op->param('max_age');
    return 0 if !defined $ma || !$ma;
    Odoo::Error->throw( kind => 'usage', message => $op->op_name . ": max_age must be 0 or more seconds, got '$ma'", fix => 'oom-ops describe ' . $op->op_name . ' lists the parameters' )
        if $ma !~ /\A[0-9]+\z/;
    $op->{shop_parts} //= {};
    return 0 + $ma;
}

sub _note_part ( $op, $part, $got ) {
    return if !$op->{shop_parts} || !defined $part;
    my $p = $op->{shop_parts}{$part} //= { n => 0, c => 0 };
    $p->{n}++;
    if ( $got->{cached} ) {
        $p->{c}++;
        $p->{age} = $got->{age} if !defined $p->{age} || ( $got->{age} // 0 ) > $p->{age};
    }
    return;
}

=head2 cache_says($op)

The keys an answer read with C<max_age> carries, in the words C<core.read> uses: C<cached> (1 when a part came from the data cache), C<age> (the
greatest) and C<checked> (C<signal>) when it did, and C<parts>: one entry for each part the operation read (C<products>, C<prices>,
C<categories>), each C<cached> 1 when every read of the part came from the cache, with its C<age> and C<checked>; and C<stock>, which is
C<< { cached: 0, live: "required" } >> (free_qty and what depends on it are always read live). Nothing without C<max_age>.

=cut

sub cache_says ($class, $op, %o) {
    my $p = $op->{shop_parts} or return ();
    my %parts;
    for my $name ( sort keys %$p ) {
        my $x = $p->{$name};
        next if !$x->{n};
        my $all = $x->{c} == $x->{n} ? 1 : 0;
        $parts{$name} = { cached => $all, ( $all ? ( age => $x->{age} // 0, checked => 'signal' ) : () ) };
    }
    $parts{stock} = { cached => 0, live => 'required' } if !$o{no_stock};
    my @c = grep { $_->{cached} } values %parts;
    my ($age) = sort { $b <=> $a } map { $_->{age} } @c;
    return ( cached => @c ? 1 : 0, ( @c ? ( age => $age, checked => 'signal' ) : () ), parts => \%parts );
}

=head2 rows($op, %read)

The rows of a read the operation may answer from the data cache: with C<max_age> above 0 it is C<core.read> through
C<Odoo::Ops::Pack-E<gt>read> (as the person) or C<service_read> (C<service =E<gt> 1>), with the C<max_age>, and its many2one fields
(C<m2o>) are given back as Odoo's C<[ id, name ]> so the rows have the shape of a plain C<search_read>; the part it belongs to (C<part>)
records whether it was cached. Without it the read is the plain C<search_read> it always was. C<model>, C<domain>, C<fields>,
C<order>, C<limit>, C<offset>, C<archived>. Never a quantity field: those are read live, apart.

=cut

sub rows ($class, $op, %r) {
    my $ma = $r{max_age} // 0;
    if ( !$ma ) {
        my $cl = $r{service} ? $op->service_client : $op->client;
        return $cl->model( $r{model} )->search_read( $r{domain}, $r{fields}, ( defined $r{order} ? ( order => $r{order} ) : () ),
            ( $r{limit} ? ( limit => $r{limit} ) : () ), ( $r{offset} ? ( offset => $r{offset} ) : () ),
            ( $r{archived} ? ( context => { active_test => JSON::PP::false } ) : () ) );
    }
    my %p = ( model => $r{model}, domain => $r{domain}, fields => join( ',', @{ $r{fields} } ), limit => $r{limit} || 100000, max_age => $ma,
        ( defined $r{order} ? ( order => $r{order} ) : () ), ( $r{offset} ? ( offset => $r{offset} ) : () ), ( $r{archived} ? ( archived => 1 ) : () ) );
    my $rep = $r{service} ? Odoo::Ops::Pack->service_read( $op, 'core.read', %p ) : Odoo::Ops::Pack->read( $op, 'core.read', %p );
    _note_part( $op, $r{part}, $rep );
    my @m2o = @{ $r{m2o} // [] };
    my @out;
    for my $row ( @{ $rep->{rows} // [] } ) {
        my %x = %$row;
        for my $f (@m2o) {
            my $name = delete $x{"${f}_name"};
            $x{$f} = defined $x{$f} ? [ $x{$f}, $name ] : JSON::PP::false if exists $x{$f};
        }
        push @out, \%x;
    }
    return \@out;
}

# What differs between the series the pack is proved on (docs/MAPPER-SPEC.md section 9, the shop18-48 rows). Everything else is the
# same call with the same fields.
#   stored      the fields that say a product is one Odoo keeps stock of: 16 has the template's detailed_type ('product'), 18 has type
#               'consu' with is_storable (detailed_type is gone)
#   warehouse   the context key that narrows free_qty to a warehouse: 16 'warehouse', 18 'warehouse_id' (18's product code reads no other)
#   ribbon      the fields of product.ribbon, whether it is read as the service login (18: internal users only), and whether a tag carries
#               one (16: product.tag.ribbon_id; 18: no)
#   move_qty    the quantity a stock.move.line holds once reserved: 16 reserved_qty, 18 quantity
#   notify_call the public call that posts a template's mail on an order: 16 message_post_with_template; 18 has no public one that takes a template id (message_post_with_source wants a record), so mail.template send_mail
#   line_demand the sale.order.line field that holds the demand in the product's unit: 16 product_qty; 18 has none (shop.confirm uses the moves)
my %SERIES = (
    16 => { stored => [qw(detailed_type)], notify_call => 'with_template', warehouse => 'warehouse', move_qty => 'reserved_qty', line_demand => 'product_qty', nested_spec => 0, tag_ribbon => 1, ribbon_service => 0,
        ribbon_fields => [qw(html bg_color text_color html_class)] },
    18 => { stored => [qw(type is_storable)], notify_call => 'send_mail', warehouse => 'warehouse_id', move_qty => 'quantity', line_demand => undef, nested_spec => 1, tag_ribbon => 0, ribbon_service => 1,
        ribbon_fields => [qw(name bg_color text_color position)] },
);

=head2 need($op, $client)

Refuses C<refused/not-applicable> unless the server is Odoo 16 or 18 and holds what the shop pack stands on (the models and fields
of C<website_sale>, C<website_sale_stock>, C<delivery>, C<sale_stock> and, on 16, C<website_sale_delivery>, asked of Odoo with
C<fields_get>). Asked once in five minutes. An operation that acts for a person asks with the service credential (the default); one that runs as the
service credential alone (C<service_only>: C<shop.abandoned>, C<shop.guest_match>, C<shop.confirm_paid>) passes its C<service_client>.

=cut

sub need ($class, $op, $client = undef) {
    my $series = $op->client->server_series;
    Odoo::Error->throw( kind => 'refused', code => 'not-applicable',
        message => $op->op_name . " is not applicable here: the shop pack is proved on Odoo 16 and 18 and this server is $series",
        fix => 'run the shop pack against an Odoo 16 or 18 server' ) if !$SERIES{$series};
    my $cfg = $op->ctx->config;
    my $key = join '|', map { $cfg->get($_) // '' } qw(url db);
    return 1 if ( $GATE{$key} // 0 ) > time - 300;
    my @lack;
    for my $c ( @{ $STANDS_ON{$series} } ) {
        my ( $module, $model, $field ) = @$c;
        my $f = eval { ( $client // $op->service_client )->model($model)->fields };
        push @lack, $module if !$f || ( defined $field && !$f->{$field} );
    }
    my %seen;
    @lack = grep { !$seen{$_}++ } @lack;
    Odoo::Error->throw( kind => 'refused', code => 'not-applicable',
        message => $op->op_name . ' is not applicable here: the module' . ( @lack > 1 ? 's ' : ' ' ) . join( ', ', @lack ) . ( @lack > 1 ? ' are' : ' is' ) . ' not installed',
        fix => 'install ' . join( ', ', @lack ) . ' on the Odoo server' ) if @lack;
    return $GATE{$key} = time;
}

=head2 series($op_or_client)

What differs on the server's series, as the table above holds it (C<stored>, C<warehouse>, C<move_qty>, C<tag_ribbon>,
C<ribbon_fields>). Takes an operation or a client; a series the pack is not proved on is C<refused/not-applicable>.

=cut

sub series ($class, $who) {
    my $client = $who->can('server_series') ? $who : $who->client;
    my $s = $client->server_series;
    return $SERIES{$s} // Odoo::Error->throw( kind => 'refused', code => 'not-applicable',
        message => "the shop pack is proved on Odoo 16 and 18 and this server is $s", fix => 'run the shop pack against an Odoo 16 or 18 server' );
}

# a many2one as read: [ id, name ], or false
sub id_of ($v) { return ref $v eq 'ARRAY' ? $v->[0] : ( ref $v || !$v ? undef : $v ) }
sub name_of ($v) { return ref $v eq 'ARRAY' ? $v->[1] : undef }

# Odoo's false for an empty text, date or selection is the empty string; for a many2one, undef
sub text ($v) { return ( ref $v || !defined $v || $v eq '0' || $v eq '' ) ? '' : "$v" }
sub flag ($v) { return ( ref $v ? ( $v ? 1 : 0 ) : ( $v ? 1 : 0 ) ) }
sub num ($v) { return defined $v && !ref $v ? 0 + $v : 0 }

=head2 scope(@groups_and_maps)

The read scope an operation declares: the models and methods the groups of helpers call (C<stock>, C<price>, C<ribbons>, C<basket>)
and the maps given, merged.

=cut

my %GROUP = (
    gate    => { website => ['search_read'] },
    # read_group: the data cache's signal of each model a read with max_age may answer from the cache (shop-64)
    stock   => { 'product.product' => [ 'read', 'search_read', 'read_group' ], 'product.template' => ['read'], 'stock.warehouse.orderpoint' => [ 'search_read', 'read_group' ], 'uom.uom' => ['read'] },
    price   => { 'sale.order' => ['onchange'], 'account.tax' => [ 'read', 'read_group' ], 'product.pricelist' => [ 'read', 'read_group' ], 'res.currency' => ['read'],
        'res.partner' => ['read_group'], 'account.fiscal.position' => ['read_group'], 'product.pricelist.item' => ['read_group'], 'product.template' => ['read_group'],
        'product.product' => ['read_group'] },
    ribbons => { 'product.tag' => ['read'], 'product.ribbon' => ['read'] },
    basket  => { 'sale.order' => [ 'read', 'search_read' ], 'sale.order.line' => ['search_read'] },
    # who the request is, for a guest's token (visitor): the user's share flag and the pricelist Odoo gives the person's partner
    visitor => { 'res.users' => [ 'read', 'search_read' ], 'sale.order' => ['onchange'] },
);

sub scope ($class, @args) {
    my %s;
    my $add = sub ($m) { for my $k ( keys %$m ) { $s{$k}{$_} = 1 for @{ $m->{$k} } } };
    $add->( $GROUP{gate} );
    for my $a (@args) {
        if ( ref $a eq 'HASH' ) { $add->($a) }
        else { $add->( $GROUP{$a} // Odoo::Error->throw( kind => 'usage', message => "shop scope group '$a' is not known" ) ) }
    }
    return { map { $_ => [ sort keys %{ $s{$_} } ] } keys %s };
}

=head2 website($op)

The shop's website and warehouse: C<< { id, name, warehouse_id, warehouse, pricelist_id } >>. The website is the
operation's C<website> parameter, else the first by sequence. The warehouse is the website's own
C<warehouse_id> (what C<website_sale_stock> reads); a website with none is C<refused/no-warehouse>. The row is kept in the worker's memory
for C<$KEEP> (60) seconds, as are the pricelist, currency and tax rows of C<price> and C<currency>: settings of the shop, never a customer's.

=cut

sub website ($class, $op) {
    return $op->{shop_website} if $op->{shop_website};
    my $id = $op->param('website');
    my $w = _kept( $op, [ 'website', $id // '' ], sub {
        my ($w) = @{ $op->service_client->model('website')->search_read( ( defined $id ? [ [ 'id', '=', $id ] ] : [] ),
                [qw(name warehouse_id pricelist_id salesteam_id)], order => 'sequence, id', limit => 1 ) };
        Odoo::Error->throw( kind => 'refused', code => 'no-website', message => defined $id ? "website $id is not there" : 'the server has no website',
            fix => 'make the website in Odoo (the website_sale module), or name one with the website parameter' ) if !$w;
        my $wh = id_of( $w->{warehouse_id} );
        Odoo::Error->throw( kind => 'refused', code => 'no-warehouse', message => "website $w->{name} has no warehouse",
            fix => 'set the website\'s warehouse in Odoo (Website settings, Shop, Warehouse): every availability is read for it' ) if !$wh;
        return { id => $w->{id}, name => $w->{name}, warehouse_id => $wh, warehouse => name_of( $w->{warehouse_id} ), pricelist_id => id_of( $w->{pricelist_id} ), team_id => id_of( $w->{salesteam_id} ) };
    } );
    return $op->{shop_website} = {%$w};
}

=head2 catalogue_domain($web)

The domain of the published, saleable products of the website (C<sale_ok>, C<is_published>, and no website or this one), as a
list. C<shop.catalogue> builds on it and C<shop.categories> counts with it, so the two cannot disagree; each adds its own
terms (a category, a search) after it.

=cut

sub catalogue_domain ($class, $web) {
    return ( [ 'sale_ok', '=', JSON::PP::true ], [ 'is_published', '=', JSON::PP::true ],
        '|', [ 'website_id', '=', JSON::PP::false ], [ 'website_id', '=', $web->{id} ] );
}

=head2 stock($op, \@variant_ids)

Per variant, read live (never kept): C<< { variant, template, name, code, tracked, free, low, good, band, orderable, reason,
allow_out_of_stock_order, out_of_stock_message, show_availability, uom, uom_rounding, sale_ok, published, active } >>.

=over 4

=item * C<free> is C<free_qty> with the context C<warehouse> of the shop;

=item * C<low> is the template's C<available_threshold>, C<good> the greatest C<product_max_qty> of the product's
reorder rules in the shop's warehouse (undef where it has none: such a product is never C<good>);

=item * C<band>: C<none> at or below 0, C<low> up to C<low>, C<good> at or above C<good>, else C<available>. A product
Odoo does not keep stock of (not C<detailed_type> C<product>) is C<available> and C<tracked> 0;

=item * with C<< bands =E<gt> 0 >> the reorder rules are not read: C<good> and C<band> are undef (the shop.line, shop.basket_from
and shop.confirm answers use neither);

=item * C<orderable> and C<reason>: C<no-longer-available> for an archived variant or template, or one not for sale
or not published; C<out-of-stock> for a stocked product with no free stock that does not allow out-of-stock orders.

=item * C<< rows =E<gt> \@rows >>: the variant rows C<variants> answered (with C<free_qty>), so a caller that read them already is not read again;
C<< max_age =E<gt> N >>: the variant rows and the reorder rules may come from the data cache, C<free_qty> never (C<variants>);

=item * C<uom> is the label Odoo gives the variant's C<uom_id>; C<uom_rounding> is read (a kept settings row) only with C<< bands =E<gt> 0 >>
or C<< rounding =E<gt> 1 >>, the calls that make or check an order line, else 0.01.

=back

=cut

# Common is not an operation. The operations that call it declare acts_for, and the pack lint reads this file for the calls it
# makes on their behalf (person, service_client, own), so it declares the same.
sub acts_for ($class) { 1 }

my $EPS = 1e-9;

sub band ($free, $low, $good, $tracked) {
    return 'available' if !$tracked;
    return 'none' if $free <= $EPS;
    return 'low'  if $free <= $low + $EPS;
    return 'good' if defined $good && $good > 0 && $free + $EPS >= $good;
    return 'available';
}

=head2 tracked($series, $row)

1 when Odoo keeps stock of the product the row is: 16 C<detailed_type> C<product>; 18 C<type> C<consu> with C<is_storable>.

=cut

sub tracked ($S, $v) {
    return ( $v->{detailed_type} // '' ) eq 'product' ? 1 : 0 if grep { $_ eq 'detailed_type' } @{ $S->{stored} };
    return ( ( $v->{type} // '' ) eq 'consu' && flag( $v->{is_storable} ) ) ? 1 : 0;
}

my @STOCK_FIELDS = qw(product_tmpl_id active display_name default_code sale_ok is_published available_threshold show_availability allow_out_of_stock_order
    out_of_stock_message uom_id);

=head2 variants($op, ids =E<gt> \@ids | domain =E<gt> \@domain, extra =E<gt> \@fields, max_age =E<gt> N)

The variant rows the stock read stands on, archived ones included, through the service credential, with C<free_qty> read with the website's
warehouse in the context (C<warehouse> on 16, C<warehouse_id> on 18.0): one C<read> of C<ids>, or one C<search_read> of C<domain> (C<shop.product>
reads its variants, its accessories and its alternatives' variants in that one call). With C<max_age> the other fields may come from the data
cache and C<free_qty> is read live, apart, for the rows found (it is on the never-cached list).

=cut

sub variants ($class, $op, %o) {
    my $web = $class->website($op);
    my $svc = $op->service_client;
    my $S   = $class->series($op);
    my @f   = ( @STOCK_FIELDS, @{ $S->{stored} }, @{ $o{extra} // [] } );
    my $ctx = { $S->{warehouse} => $web->{warehouse_id}, active_test => JSON::PP::false };
    my $m   = $svc->model('product.product');
    if ( !$o{max_age} ) {
        return $o{domain} ? $m->search_read( $o{domain}, [ @f, 'free_qty' ], context => $ctx ) : $m->read( $o{ids}, [ @f, 'free_qty' ], context => $ctx );
    }
    my $rows = $class->rows( $op, service => 1, part => 'products', model => 'product.product', domain => $o{domain} // [ [ 'id', 'in', $o{ids} ] ], fields => \@f,
        archived => 1, max_age => $o{max_age}, m2o => [qw(product_tmpl_id uom_id)] );
    return $rows if !@$rows;
    # the stock figure: never from the cache, one read of the rows found
    my %free = map { $_->{id} => $_->{free_qty} } @{ $m->read( [ map { $_->{id} } @$rows ], ['free_qty'], context => $ctx ) };
    $_->{free_qty} = $free{ $_->{id} } // 0 for @$rows;
    return $rows;
}

sub stock ($class, $op, $ids, %o) {
    my @ids = do { my %s; grep { !$s{$_}++ } @$ids };
    return {} if !@ids;
    my $bands = exists $o{bands} ? $o{bands} : 1;
    my $web = $class->website($op);
    my $svc = $op->service_client;
    my $S   = $class->series($op);
    # one read: the variant and, through the template it inherits from, the template's own fields (Odoo's product.product reaches
    # them by _inherits, as a variant's form shows them). A template is archived with its variants, so the variant's active is both.
    # A caller that read the rows already (shop.product's one read) hands them in.
    my %want = map { $_ => 1 } @ids;
    my $vars = $o{rows} ? [ grep { $want{ $_->{id} } } @{ $o{rows} } ] : $class->variants( $op, ids => \@ids, max_age => $o{max_age} );
    my %good;
    if ( $bands && @$vars ) {
        my $rules = $class->rows( $op, service => 1, part => 'products', model => 'stock.warehouse.orderpoint', max_age => $o{max_age}, m2o => ['product_id'],
            domain => [ [ 'product_id', 'in', [ map { $_->{id} } @$vars ] ], [ 'warehouse_id', '=', $web->{warehouse_id} ] ], fields => [qw(product_id product_max_qty)] );
        for my $r (@$rules) {
            my $p = id_of( $r->{product_id} );
            my $m = num( $r->{product_max_qty} );
            $good{$p} = $m if !defined $good{$p} || $m > $good{$p};
        }
    }
    # the unit's name is the variant's own uom_id label; its rounding, which only an order-making call needs (bands off), is a settings row kept by id
    my %uom;
    if ( !$bands || $o{rounding} ) {
        %uom = %{ _kept_rows( $op, 'uom', [ grep { defined } map { id_of( $_->{uom_id} ) } @$vars ],
            sub ($ask) { $svc->model('uom.uom')->read( $ask, [qw(name rounding)] ) } ) };
    }
    my %out;
    for my $v (@$vars) {
        my $t = $v;
        my $tracked = tracked( $S, $v );
        my $free = num( $v->{free_qty} );
        my $low  = num( $t->{available_threshold} );
        my $good = $good{ $v->{id} };
        my $active = flag( $v->{active} );
        my $allow  = flag( $t->{allow_out_of_stock_order} );
        my $band   = $bands ? band( $free, $low, $good, $tracked ) : undef;
        my ( $orderable, $reason ) = ( 1, undef );
        if ( !$active || !flag( $t->{sale_ok} ) || !flag( $t->{is_published} ) ) { ( $orderable, $reason ) = ( 0, 'no-longer-available' ) }
        elsif ( $tracked && !$allow && $free <= $EPS ) { ( $orderable, $reason ) = ( 0, 'out-of-stock' ) }
        my $u = $uom{ id_of( $t->{uom_id} ) // 0 } // {};
        $out{ $v->{id} } = {
            variant => $v->{id}, template => id_of( $v->{product_tmpl_id} ), name => text( $v->{display_name} ), code => text( $v->{default_code} ),
            tracked => $tracked, free => $free, low => $low, good => $good, band => $band, orderable => $orderable ? 1 : 0, reason => $reason,
            allow_out_of_stock_order => $allow, out_of_stock_message => text( $t->{out_of_stock_message} ), show_availability => flag( $t->{show_availability} ),
            uom => text( name_of( $t->{uom_id} ) // $u->{name} ), uom_rounding => num( $u->{rounding} ) || 0.01, sale_ok => flag( $t->{sale_ok} ), published => flag( $t->{is_published} ), active => $active ? 1 : 0,
        };
    }
    return \%out;
}

=head2 quantity_ok($stock, $quantity)

Whether C<$quantity> is a whole multiple of the unit of measure's rounding (3 kg of rice to the gram, a tin in whole units).

=cut

sub quantity_ok ($class, $s, $q) {
    my $r = $s->{uom_rounding} || 0.01;
    my $n = $q / $r;
    return abs( $n - sprintf( '%.0f', $n ) ) < 1e-6 ? 1 : 0;
}

=head2 refuse_unorderable($op, $stock, $quantity, $total)

The refusal of a quantity of a variant the shop does not sell, as an error:
C<refused/no-longer-available> (archived, not for sale, not published), C<refused/out-of-stock> (no free stock and out-of-stock
orders not allowed), C<refused/insufficient-stock> (C<$total>, the basket's whole quantity of it, is more than is free: the
message says how much is) and C<refused/quantity> (not a multiple of the unit's rounding).

=cut

sub refuse_unorderable ($class, $op, $s, $quantity, $total = $quantity) {
    my $name = $s->{name};
    Odoo::Error->throw( kind => 'refused', code => 'no-longer-available', message => "$name is no longer available",
        fix => 'offer the product\'s alternatives (shop.product); the customer may enquire' ) if $s->{reason} && $s->{reason} eq 'no-longer-available';
    Odoo::Error->throw( kind => 'refused', code => 'out-of-stock', message => "$name is out of stock",
        fix => 'offer the product\'s alternatives (shop.product); stock is read live, ask again later' ) if $s->{reason} && $s->{reason} eq 'out-of-stock';
    Odoo::Error->throw( kind => 'refused', code => 'quantity', message => "$name is sold in multiples of $s->{uom_rounding} $s->{uom}, not $quantity",
        fix => "ask for a quantity that is a multiple of $s->{uom_rounding}" ) if !$class->quantity_ok( $s, $quantity );
    Odoo::Error->throw( kind => 'refused', code => 'insufficient-stock', message => "$name: $total asked, " . _n( $s->{free} ) . ' free',
        fix => 'ask for no more than is free; stock is read live' ) if $s->{tracked} && !$s->{allow_out_of_stock_order} && $total > $s->{free} + $EPS;
    return 1;
}

sub _n ($x) { my $s = sprintf '%.6f', $x; $s =~ s/0+\z//; $s =~ s/\.\z//; return $s }

=head2 reason_of($stock, $quantity, $total)

As C<refuse_unorderable>, as a hash C<< { code, message } >> or undef (a row that cannot be ordered, named, in a plan's hold).

=cut

sub reason_of ($class, $op, $s, $quantity, $total = $quantity) {
    my $ok = eval { $class->refuse_unorderable( $op, $s, $quantity, $total ); 1 };
    return undef if $ok;
    my $e = $@;
    die $e if !( ref $e && $e->can('code') && ( $e->kind // '' ) eq 'refused' );
    return { code => $e->code, message => $e->message };
}

=head2 spec($series, \%flat)

The C<fields_spec> of Odoo's C<onchange> for the series. 16 takes it flat, a field to C<'1'> for a field to return and a dotted name for a
field of a line (C<'order_line.price_unit'>); 17 and later take it nested, each field a map and each x2many's own fields under C<fields>
(18.0: C<onchange> of C<web> reads C<field_spec.get('fields')>, so a flat spec faults with C<'str' object has no attribute 'get'>).

=cut

sub spec ($class, $S, $flat) {
    return $flat if !$S->{nested_spec};
    my %out;
    for my $k ( sort keys %$flat ) {
        my ( $top, $sub ) = split /\./, $k, 2;
        if ( defined $sub ) { $out{$top}{fields}{$sub} = {} } else { $out{$top} //= {} }
    }
    return \%out;
}

my $ORDER_SPEC_FLAT = {
    partner_id => '1', pricelist_id => '1', fiscal_position_id => '1', order_line => '1',
    'order_line.product_id' => '1', 'order_line.product_uom_qty' => '1', 'order_line.product_uom' => '', 'order_line.price_unit' => '',
    'order_line.tax_id' => '1', 'order_line.price_subtotal' => '', 'order_line.price_total' => '', 'order_line.discount' => '', 'order_line.name' => '',
};

=head2 price($op, $partner_id, \@rows)

Prices C<< [ { product_id, qty }, ... ] >> for the customer's partner as Odoo would charge them: Odoo's own C<onchange> of a
new C<sale.order> with those lines, in memory, nothing written, through the service credential. The answer is the line
the order would carry: C<< { lines => [ { price_unit, price_subtotal, price_total, discount, tax_included, taxes } ], pricelist, fiscal_position, currency } >>. For
a customer whose fiscal position swaps a tax-included tax for a tax-excluded one this is the price without tax, as the
order line is. It is the same number as the order line's C<price_unit> (proved on the seeded consumer and business customer).

=cut

my @HEAD_MODELS  = qw(res.partner product.pricelist account.fiscal.position);
my @PRICE_MODELS = qw(product.template product.product product.pricelist product.pricelist.item account.tax);

sub price_models ($class) { return ( @HEAD_MODELS, @PRICE_MODELS ) }

sub price ($class, $op, $partner, $rows, %o) {
    return { lines => [] } if !@$rows;
    my $svc = $op->service_client;
    my $S   = $class->series($op);
    my $ORDER_SPEC = $class->spec( $S, $ORDER_SPEC_FLAT );
    my $ma  = $o{max_age} // 0;
    # with max_age the two answers are kept in the service credential's data cache for this person's login and the pricelist only
    # (shop-64): the key names the login, the partner and, for the lines, the pricelist and fiscal position Odoo gave
    my $login = $ma ? $op->person->{login} // '' : '';
    my $kept = sub ( $key, $models, $fetch ) {
        return $fetch->() if !$ma;
        my $got = Odoo::Ops::Pack->service_keep( $op, key => $key, models => $models, max_age => $ma, fetch => $fetch );
        _note_part( $op, 'prices', $got );
        return $got->{value};
    };
    # the order of this customer as Odoo opens it: its pricelist and fiscal position come from the partner, and the lines
    # are priced under them, so they are asked first (Odoo's onchange of the partner) and given with the lines
    my $head = $kept->( [ 'shop-head', $login, $partner ], \@HEAD_MODELS, sub {
        my $open = $svc->execute_kw( 'sale.order', 'onchange', [ [], { partner_id => $partner }, [], $ORDER_SPEC ], {} );
        my %h = ( partner_id => $partner );
        for my $k (qw(pricelist_id fiscal_position_id company_id)) {
            my $x = ref $open eq 'HASH' ? id_of( $open->{value}{$k} ) : undef;
            $h{$k} = $x if $x;
        }
        return \%h;
    } );
    my %head = %$head;
    my @cmd = map { [ 0, 0, { product_id => $_->{product_id}, product_uom_qty => $_->{qty} } ] } @$rows;
    my @lkey = ( 'shop-lines', $login, ( map { ( $_, $head{$_} ) } sort keys %head ), ( map { "$_->{product_id}:$_->{qty}" } @$rows ) );
    my $v = $kept->( \@lkey, \@PRICE_MODELS, sub {
        my $r = $svc->execute_kw( 'sale.order', 'onchange', [ [], { %head, order_line => \@cmd }, [], $ORDER_SPEC ], {} );
        return ref $r eq 'HASH' ? $r->{value} : undef;
    } );
    my @got = grep { ref $_ eq 'ARRAY' && $_->[0] == 0 && ref $_->[2] eq 'HASH' } @{ $v->{order_line} // [] };
    Odoo::Error->throw( kind => 'fault', message => 'Odoo priced ' . scalar(@got) . ' of ' . scalar(@$rows) . ' lines for the customer',
        fix => 'ask again; if it persists the products cannot be priced for this customer in Odoo' ) if @got != @$rows;
    my %taxid;
    for my $g (@got) { for my $c ( @{ $g->[2]{tax_id} // [] } ) { $taxid{ $c->[1] } = 1 if $c->[0] == 4 } }
    my %incl;
    if (%taxid) {
        # a tax's price_include is a setting of the shop's taxes: kept by id, only the ids not kept are read (together)
        my @ask = grep { !defined _peek( $op, [ 'tax', $_ ] ) } sort { $a <=> $b } keys %taxid;
        if (@ask) {
            my %read = map { $_->{id} => flag( $_->{price_include} ) } @{ $svc->model('account.tax')->read( \@ask, ['price_include'] ) };
            _kept( $op, [ 'tax', $_ ], sub { $read{$_} } ) for grep { defined $read{$_} } @ask;
        }
        $incl{$_} = _peek( $op, [ 'tax', $_ ] ) // 0 for keys %taxid;
    }
    my @lines;
    for my $i ( 0 .. $#got ) {
        my $l = $got[$i][2];
        Odoo::Error->throw( kind => 'fault', message => "Odoo priced another product than line " . ( $i + 1 ) . ' asked' )
            if id_of( $l->{product_id} ) != $rows->[$i]{product_id};
        my @tax = map { $_->[1] } grep { $_->[0] == 4 } @{ $l->{tax_id} // [] };
        push @lines, { price_unit => num( $l->{price_unit} ), price_subtotal => num( $l->{price_subtotal} ), price_total => num( $l->{price_total} ),
            discount => num( $l->{discount} ), taxes => \@tax, tax_included => ( grep { $incl{$_} } @tax ) ? 1 : 0 };
    }
    my $plid = id_of( $v->{pricelist_id} );
    my ( $cur, $plname );
    if ($plid) {
        my $pl = _kept( $op, [ 'pricelist', $plid ], sub { ( @{ $svc->model('product.pricelist')->read( [$plid], [qw(name currency_id)] ) } )[0] } );
        # 16's onchange answers a many2one as [ id, name ]; 18's answers the id alone (MAPPER-SPEC section 9), so the name is the pricelist's own
        $plname = $pl ? text( $pl->{name} ) : undef;
        $cur = $class->currency( $op, id_of( $pl->{currency_id} ) ) if $pl && id_of( $pl->{currency_id} );
    }
    return { lines => \@lines, pricelist => $plid ? { id => $plid, name => name_of( $v->{pricelist_id} ) // $plname } : undef,
        fiscal_position => id_of( $v->{fiscal_position_id} ), currency => $cur };
}

=head2 ribbons($op, \@templates)

The ribbon of each template row (C<website_ribbon_id>, else the ribbon of its first tag that has one), as
C<< { template_id => { id, text, bg_color, text_color, class, position } } >>.

=cut

sub ribbons ($class, $op, $tmpls) {
    my $cl = $op->client;
    my %want;
    my %tags;
    for my $t (@$tmpls) { $tags{$_} = 1 for @{ $t->{product_tag_ids} // [] } }
    my %tagribbon;
    my $S = $class->series($op);
    if ( %tags && $S->{tag_ribbon} ) {
        # a tag's ribbon is a setting of the shop: kept by id (shop-64)
        my $kept = _kept_rows( $op, 'tag', [ keys %tags ], sub ($ask) { [ map { +{ id => $_->{id}, ribbon => id_of( $_->{ribbon_id} ) // 0 } } @{ $cl->model('product.tag')->read( $ask, [qw(ribbon_id)] ) } ] } );
        $tagribbon{$_} = $kept->{$_}{ribbon} || undef for keys %$kept;
    }
    my %pick;
    for my $t (@$tmpls) {
        my $own = id_of( $t->{website_ribbon_id} );
        $own //= ( map { $tagribbon{$_} } grep { $tagribbon{$_} } sort { $a <=> $b } @{ $t->{product_tag_ids} // [] } )[0];
        next if !$own;
        $pick{ $t->{id} } = $own;
        $want{$own} = 1;
    }
    return {} if !%want;
    # 18.0 gives product.ribbon read to internal users only (website_sale's access csv; 16 gave it to everyone), so a portal customer is refused
    # it: the ribbon, which is shop text and no one's data, is read through the service credential
    my $rcl = $S->{ribbon_service} ? $op->service_client : $cl;
    # a ribbon's text and colours are shop text: kept by id (shop-64); which ribbon a product carries is read with the product
    my %rb = %{ _kept_rows( $op, 'ribbon', [ keys %want ], sub ($ask) { $rcl->model('product.ribbon')->read( $ask, $S->{ribbon_fields} ) } ) };
    # 16: the text is html and the CSS class html_class, there is no position; 18: the text is name, there is no class, the position (left or
    # right) is what Odoo's shop derives its class from. What a series cannot give is null, never made up.
    my $sixteen = $S->{tag_ribbon};
    return { map { $_ => do { my $r = $rb{ $pick{$_} };
        $r ? { id => $r->{id}, text => text( $sixteen ? $r->{html} : $r->{name} ), bg_color => text( $r->{bg_color} ), text_color => text( $r->{text_color} ),
            class => $sixteen ? text( $r->{html_class} ) : undef, position => $sixteen ? undef : text( $r->{position} ) } : () } } keys %pick };
}

=head2 category_names($op, \@ids)

The names of the public categories C<@ids>, C<< { id => name } >>, read through the service credential; a category's name is a setting of the
shop, kept by id for C<$KEEP> seconds like the ribbons (shop-64).

=cut

sub category_names ($class, $op, $ids) {
    my $kept = _kept_rows( $op, 'category', $ids, sub ($ask) { $op->service_client->model('product.public.category')->read( $ask, ['name'] ) } );
    return { map { $_ => $kept->{$_}{name} } keys %$kept };
}

=head2 basket($op)

The person's current basket as a row of C<sale.order>, or undef: their newest draft quotation of the shop's website for
their own partner. The domain names the partner of the verified person, so no other customer's order can be named.

=cut

my @ORDER_FIELDS = qw(name state partner_id partner_invoice_id partner_shipping_id pricelist_id fiscal_position_id website_id warehouse_id carrier_id
    amount_untaxed amount_tax amount_total amount_delivery currency_id partner_credit_warning order_line write_date);

sub order_fields { @ORDER_FIELDS }

sub basket ($class, $op) {
    my $web = $class->website($op);
    my ($o) = @{ $op->service_client->model('sale.order')->search_read(
        [ [ 'partner_id', '=', $op->person->{partner_id} ], [ 'state', '=', 'draft' ], [ 'website_id', '=', $web->{id} ] ],
        \@ORDER_FIELDS, order => 'id desc', limit => 1 ) };
    return $o;
}

=head2 visitor($op)

1 when the request runs as a visitor login: a portal user (C<share>) whose partner carries the pricelist Odoo gives the website's public
one (Odoo's own C<onchange> of a new order for that partner answers it, as C<price> does; the website's pricelist is the website's
C<pricelist_id>). A signed-in customer with a private pricelist, and a staff login, are not. Asked once for each operation.

=cut

sub visitor ($class, $op) {
    return $op->{shop_visitor} if defined $op->{shop_visitor};
    my $p   = $op->person;
    my $svc = $op->service_client;
    my ($u) = @{ $svc->model('res.users')->read( [ $p->{uid} ], ['share'] ) };
    return $op->{shop_visitor} = 0 if !$u || !flag( $u->{share} );
    my $pl     = $class->partner_pricelist( $op, $p->{partner_id} );
    my $public = $class->public_pricelist($op);
    return $op->{shop_visitor} = ( defined $pl && defined $public && $pl == $public ) ? 1 : 0;
}

=head2 partner_pricelist($op, $partner)

The pricelist Odoo's own C<onchange> of a new order gives for C<$partner>, or undef.

=cut

sub partner_pricelist ($class, $op, $partner) {
    my $svc = $op->service_client;
    my $S   = $class->series($op);
    my $r   = $svc->execute_kw( 'sale.order', 'onchange', [ [], { partner_id => $partner }, [], $class->spec( $S, { partner_id => '1', pricelist_id => '1' } ) ], {} );
    return ref $r eq 'HASH' ? id_of( $r->{value}{pricelist_id} ) : undef;
}

=head2 public_pricelist($op)

The pricelist a public visitor of the site is priced at: the one Odoo's C<onchange> of a new order gives for the partner of the public user
(login C<public>). It is not the website's C<pricelist_id>, which on Odoo 18.0 is the site's default selectable list (the lab's consumer list)
and not the list the public user holds. A new account and a guest are made with it. Asked once for each operation; undef when there is no public user.

=cut

sub public_pricelist ($class, $op) {
    return $op->{shop_public_pl} if exists $op->{shop_public_pl};
    my ($u) = @{ $op->service_client->model('res.users')->search_read( [ [ 'login', '=', 'public' ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ], ['partner_id'], limit => 1 ) };
    return $op->{shop_public_pl} = $u ? $class->partner_pricelist( $op, id_of( $u->{partner_id} ) ) : undef;
}

=head2 not_yours($model, $id)

The refusal C<own> gives for a record that is not the person's, in its words (C<refused/not-yours>): it says nothing of whose it is,
or whether it is there.

=cut

sub not_yours ($class, $model, $id) {
    Odoo::Error->throw( kind => 'refused', code => 'not-yours', message => "$model $id is not yours", fix => 'name only records that belong to the signed-in person' );
}

=head2 site($client, $id)

The website C<$id>, else the first by sequence, as C<< { id, name } >> for an operation that runs as the service login and keeps no row;
C<refused/no-website> when there is none.

=cut

sub site ($class, $client, $id) {
    my ($w) = @{ $client->model('website')->search_read( ( defined $id ? [ [ 'id', '=', $id ] ] : [] ), ['name'], order => 'sequence, id', limit => 1 ) };
    Odoo::Error->throw( kind => 'refused', code => 'no-website', message => defined $id ? "website $id is not there" : 'the server has no website',
        fix => 'make the website in Odoo (the website_sale module), or name one with the website parameter' ) if !$w;
    return { id => $w->{id}, name => text( $w->{name} ) };
}

=head2 guest_order($op, $order, $token)

The draft order a guest holds by its C<access_token>, for a request as the visitor login only: it stands in for C<own> in that one call.
The token is compared in constant time with the order's own (C<Odoo::Util::const_eq>); a request that is not the visitor login, an
order that is not there, an order that holds no token and a wrong token are one answer, C<refused/not-yours>, in C<own>'s words. An
empty token or no order is C<usage>. The token is never read into the row returned, so it cannot reach a report or a plan.

=cut

sub guest_order ($class, $op, $id, $token) {
    my $name = $op->op_name;
    Odoo::Error->throw( kind => 'usage', message => "$name: access_token must not be empty", fix => 'give the token the guest\'s basket was made with, or none' ) if !length $token;
    Odoo::Error->throw( kind => 'usage', message => "$name: access_token goes with order and names which order it is the token of", fix => 'give order with access_token' )
        if !defined $id;
    my $visitor = $class->visitor($op);
    my ($o) = $visitor ? @{ $op->service_client->model('sale.order')->read( [$id], [ @ORDER_FIELDS, 'access_token' ] ) } : ();
    my $have = $o ? text( delete $o->{access_token} ) : '';
    # compared even when there is nothing to compare with, so the time does not say whether the order is there
    my $same = Odoo::Util::const_eq( $token, $have ) ? 1 : 0;
    $class->not_yours( $op->physical_model('sale.order'), $id ) if !$visitor || !$o || !length $have || !$same;
    Odoo::Error->throw( kind => 'refused', code => 'not-a-basket', message => "sale.order $id is " . ( $o->{state} eq 'draft' ? 'not a draft quotation' : "$o->{state}, not a draft quotation" ),
        fix => 'a basket is a draft quotation' ) if $o->{state} ne 'draft';
    return $o;
}

=head2 plan_args($op)

The arguments for C<new_plan> that keep the operation's C<access_token> out of the plan: every other parameter is kept as given.

=cut

sub plan_args ($class, $op) {
    my %p = %{ $op->all_params };
    delete $p{access_token};
    return ( params => \%p );
}

=head2 grant_portal($client, $partner, $email)

Gives the partner a portal user the way Odoo's portal does and sends Odoo's own invitation mail (C<core.user>, kind portal): a
C<portal.wizard> for the partner, its line's email set, C<action_grant_access> on the line. Odoo makes the user, signs it up and mails
the partner. A partner that already has a user (active or not) is left as it is. Answers the user's id.

=cut

sub grant_portal ($class, $client, $partner, $email) {
    my $users = $client->model('res.users');
    my $any   = [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ];
    my $have  = $users->search( [ [ 'partner_id', '=', $partner ], $any ], limit => 1 );
    return $have->[0] if @$have;
    my $wid   = $client->model('portal.wizard')->create( { partner_ids => [ [ 6, 0, [$partner] ] ] } );
    my $lines = $client->model('portal.wizard.user');
    my $found = $lines->search_read( [ [ 'wizard_id', '=', $wid ], [ 'partner_id', '=', $partner ] ], ['email'] );
    Odoo::Error->throw( kind => 'fault', message => "the portal wizard made no line for partner $partner" ) if @$found != 1;
    $lines->write( $found->[0]{id}, { email => $email } ) if lc( text( $found->[0]{email} ) ) ne lc $email;
    $lines->call( 'action_grant_access', [ [ $found->[0]{id} ] ] );
    my $made = $users->search( [ [ 'partner_id', '=', $partner ], $any ], limit => 1 );
    Odoo::Error->throw( kind => 'fault', message => "the portal wizard granted access but no user exists for partner $partner" ) if !@$made;
    return $made->[0];
}

=head2 account_of($client, $email)

The user whose login is the address (as given, or in lower case), active or archived, or undef: C<< { id, login, active } >>.

=cut

sub account_of ($class, $client, $email) {
    my %try = map { $_ => 1 } $email, lc $email;
    my ($u) = @{ $client->model('res.users')->search_read( [ [ 'login', 'in', [ sort keys %try ] ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ], [qw(login active share partner_id)], limit => 1 ) };
    return $u;
}

=head2 invite_again($client, $account)

Odoo's own invitation mail to a portal user again, through the portal wizard's C<action_invite_again> (a link to set a password). The service login cannot
run C<res.users> C<action_reset_password>: it writes the partner's signup token, a field only Access Rights may write; the wizard does it as Odoo.

=cut

sub invite_again ($class, $client, $account) {
    my $partner = $account->{partner_id}[0];
    my $wid   = $client->model('portal.wizard')->create( { partner_ids => [ [ 6, 0, [$partner] ] ] } );
    my $lines = $client->model('portal.wizard.user');
    my $found = $lines->search_read( [ [ 'wizard_id', '=', $wid ], [ 'partner_id', '=', $partner ] ], ['email'] );
    Odoo::Error->throw( kind => 'fault', message => "the portal wizard made no line for partner $partner" ) if @$found != 1;
    $lines->call( 'action_invite_again', [ [ $found->[0]{id} ] ] );
    return 1;
}

=head2 valid_hours($client)

How long a mailed sign-up or reset link lives, in hours: the shorter of Odoo's two settings,
C<auth_signup.reset_password.validity.hours> and C<auth_signup.signup.validity.hours>, read through C<ir.config_parameter>
C<get_param> as the service login. That login holds no Settings rights, so Odoo refuses the read and the series' defaults are taken
(4 and 144, so 4); a login that may read them gets the site's own. The same whatever the address.

=cut

our $LAST_NOTIFY_ERROR;    # why the last send_confirmation was refused, for a test or a log
my %VALIDITY_DEFAULT = ( 'auth_signup.reset_password.validity.hours' => 4, 'auth_signup.signup.validity.hours' => 144 );

sub valid_hours ($class, $client) {
    my @h;
    for my $k ( sort keys %VALIDITY_DEFAULT ) {
        my $v = eval { $client->model('ir.config_parameter')->call( 'get_param', [$k] ) };
        push @h, ( defined $v && !ref $v && $v =~ /\A\s*(\d+(?:\.\d+)?)\s*\z/ && $1 > 0 ) ? 0 + $1 : $VALIDITY_DEFAULT{$k};
    }
    my ($min) = sort { $a <=> $b } @h;
    return $min;
}

=head2 send_confirmation($client, $order)

Odoo's own order confirmation mail for a confirmed order, to the order's partner, the way Odoo's shop sends it: the template Odoo
picks for a confirmed order (C<action_quotation_send>'s C<default_template_id>: the site's default confirmation template, else
C<sale.mail_template_sale_confirmation>), posted on the order with the layout and the force-send context of Odoo's
C<_send_order_notification_mail> (that method is private, so it cannot be called remotely). The call is the series' public one:
C<message_post_with_template> on 16, C<mail.template> C<send_mail> on 18.0 (C<message_post_with_source> takes a record, which a remote call cannot give). Answers true when Odoo accepted the call, false when
there is no template to send or Odoo refused (the order stays confirmed either way).

=cut

sub send_confirmation ($class, $client, $order) {
    my $m = $client->model('sale.order');
    my $tid = eval {
        my $act = $m->call( 'action_quotation_send', [ [$order] ] );
        my $c   = ref $act eq 'HASH' && ref $act->{context} eq 'HASH' ? $act->{context} : {};
        id_of( $c->{default_template_id} );
    };
    return 0 if !$tid;
    my %kw = ( email_layout_xmlid => 'mail.mail_notification_layout_with_responsible_signature' );
    my $ok = eval {
        if ( $class->series($client)->{notify_call} eq 'with_template' ) { $m->call( 'message_post_with_template', [ [$order], $tid ], email_layout_xmlid => $kw{email_layout_xmlid}, context => { force_send => JSON::PP::true } ) }
        else { $client->model('mail.template')->call( 'send_mail', [ [$tid], $order ], %kw, force_send => JSON::PP::true ) }
        1;
    };
    $LAST_NOTIFY_ERROR = $ok ? undef : "$@";
    return $ok ? 1 : 0;
}

=head2 target($op, $order_param)

The order a basket write acts on: the one named (C<own> must say it is the person's, and it must be a draft quotation:
C<refused/not-a-basket> otherwise) or the person's current basket. Undef when no order is named and there is no basket.

=cut

sub target ($class, $op, $id, $token = undef) {
    return $class->guest_order( $op, $id, $token ) if defined $token;
    return $class->basket($op) if !defined $id;
    # the rows are read once, in the call that proves the order the person's
    my ($oid) = $op->own( model => 'sale.order', ids => [$id], field => 'partner_id', fields => \@ORDER_FIELDS );
    my $o = $op->{own_rows}{ $op->physical_model('sale.order') }{$oid} // $op->service_client->model('sale.order')->read( [$oid], \@ORDER_FIELDS )->[0];
    Odoo::Error->throw( kind => 'refused', code => 'not-a-basket', message => "sale.order $oid is " . ( $o->{state} eq 'draft' ? 'not a draft quotation' : "$o->{state}, not a draft quotation" ),
        fix => 'a basket is a draft quotation; shop.basket names the current one' ) if !$o || $o->{state} ne 'draft';
    return $o;
}

my @LINE_FIELDS = qw(product_id name product_uom_qty product_uom price_unit price_subtotal price_total discount is_delivery display_type sequence);

sub line_fields { @LINE_FIELDS }

=head2 lines($op, $order_id)

The lines of an order as read through the service credential: C<< { id, variant, name, quantity, uom, price_unit, price_subtotal, price_total, discount, is_delivery } >>.

=cut

sub lines ($class, $op, $order_id, %o) {
    my $rows = $op->service_client->model('sale.order.line')->search_read( [ [ 'order_id', '=', $order_id ] ], \@LINE_FIELDS, order => 'sequence, id' );
    return [ map { +{
        id => $_->{id}, variant => id_of( $_->{product_id} ), name => text( $_->{name} ), quantity => num( $_->{product_uom_qty} ), uom => name_of( $_->{product_uom} ) // '',
        price_unit => num( $_->{price_unit} ), price_subtotal => num( $_->{price_subtotal} ), price_total => num( $_->{price_total} ),
        discount => num( $_->{discount} ), is_delivery => flag( $_->{is_delivery} ),
    } } grep { !text( $_->{display_type} ) } @$rows ];
}

=head2 version($op, $order)

The quotation's C<version>, C<v1:> and a hash, the very value C<pay.payable> gives for the same order: the order row (as C<basket> and C<target> read it)
and every one of its lines (sections, notes and the delivery line too), read through the service credential, handed to L<Odoo::Ops::OrderVersion>, the one
definition the pay pack also calls. Nothing is copied.

=cut

sub version ($class, $op, $o) {
    my $ids = $o->{order_line} // [];
    my $rows = @$ids ? $op->service_client->model('sale.order.line')->search_read( [ [ 'order_id', '=', $o->{id} ] ], [ Odoo::Ops::OrderVersion->line_fields ], order => 'id' ) : [];
    return Odoo::Ops::OrderVersion->version( $o, $rows );
}

=head2 currency($op, $id)

The currency as C<< { code, symbol, position, places } >>, read through the service credential.

=cut

sub currency ($class, $op, $id) {
    return undef if !$id;
    my $c = _kept( $op, [ 'currency', $id ], sub {
        my ($c) = @{ $op->service_client->model('res.currency')->read( [$id], [qw(name symbol position decimal_places)] ) };
        return $c ? { code => $c->{name}, symbol => text( $c->{symbol} ), position => text( $c->{position} ), places => $c->{decimal_places} + 0 } : undef;
    } );
    return $c ? {%$c} : undef;
}

=head2 address($op, $id)

A partner as an address: C<< { id, name, type, street, street2, city, zip, country, phone } >>, through the service credential. Only
for an id an order of the person holds, or one C<own> said is theirs.

=cut

sub address ($class, $op, $id) {
    return undef if !$id;
    my ($p) = @{ $op->service_client->model('res.partner')->read( [$id], [qw(name type street street2 city zip country_id phone)] ) };
    return undef if !$p;
    return { id => $p->{id}, name => text( $p->{name} ), type => text( $p->{type} ), street => text( $p->{street} ), street2 => text( $p->{street2} ), city => text( $p->{city} ),
        zip => text( $p->{zip} ), country => name_of( $p->{country_id} ) // '', phone => text( $p->{phone} ) };
}

=head2 address_types, own_address($op, @ids), own_addresses($op, \@ids)

The one rule for "the customer's own address": the types an address can be (C<invoice>, C<delivery>, C<other>: what C<shop.address>
adds and C<shop.addresses> lists), and C<own_address>, the check C<shop.address> makes on an address it is given (a partner whose
commercial partner is the person's partner or their commercial partner: C<refused/not-yours> otherwise). C<own_addresses> is the
same check for a list that may hold a partner the rule refuses: it answers the ids the rule accepts and leaves the others out.

=cut

sub address_types ($class) { return qw(invoice delivery other) }

sub own_address ($class, $op, @ids) { return $op->own( model => 'res.partner', ids => \@ids, field => 'commercial_partner_id' ) }

sub own_addresses ($class, $op, $ids) {
    return () if !@$ids;
    my @ok = eval { $class->own_address( $op, @$ids ) };
    return @ok if !$@;
    my $e = $@;
    die $e if !( ref $e && $e->can('code') && ( $e->kind // '' ) eq 'refused' && ( $e->code // '' ) eq 'not-yours' );
    # one of them is not the person's: ask for each, so the rule itself says which
    return grep { defined } map { my $one = eval { $class->own_address( $op, $_ ) }; $@ ? () : $one } @$ids;
}

=head2 add_basket($op, $plan)

Adds to C<$plan> the change that makes the person's basket (a support change, C<ref> C<basket>): a draft C<sale.order> of the
website for their own partner, in the shop's warehouse and the website's sales team, which the customer follows (so they see it in
Odoo's portal too). Odoo fills the pricelist, the fiscal position and the addresses from the partner. Later changes name it as
C<< { '$ref' => 'basket' } >>.

It is a C<custom> change of the operation (C<kind> C<basket>, carried out by C<apply_basket>), not a plain create, because the
shop login holds Sales User and Odoo does not let that group delete a quotation: the revert of the change is a cancel
(C<undo_basket>), never a delete.

=cut

sub add_basket ($class, $op, $plan) {
    my $web = $class->website($op);
    my $p   = $op->person;
    $plan->add( bucket => 'basket', action => 'custom', kind => 'basket', handler => $op->op_name, model => 'sale.order', key => 'basket', ref => 'basket', support => 1,
        vals => { partner_id => $p->{partner_id}, website_id => $web->{id}, warehouse_id => $web->{warehouse_id}, ( $web->{team_id} ? ( team_id => $web->{team_id} ) : () ),
            message_partner_ids => [ [ 4, $p->{partner_id} ] ] },
        calls => [ [ 'sale.order', 'create' ], [ 'sale.order', 'read' ] ],
        line => "make the basket of $p->{login} on $web->{name}, in $web->{warehouse}; the customer follows it" );
    return;
}

=head2 apply_basket($client, $change)

What C<add_basket>'s change does when applied: the quotation is created and read back (C<partner_id>, C<state>, C<website_id>). Answers
C<< { id, after, reported =E<gt> 'create' } >>, so the result lists the order among the records made.

=cut

sub apply_basket ($class, $client, $c) {
    my $m  = $client->model('sale.order');
    # the order's portal token, made as Odoo's _portal_ensure_token does (a random UUID), here at apply so that it is in no plan, journal or note
    my $id = $m->create( { %{ $c->{vals} }, access_token => $class->new_token } );
    my $row = $m->read_one( $id, [qw(partner_id state website_id)] )
        // Odoo::Error->throw( kind => 'fault', message => "read-back found no record $id on sale.order" );
    return { id => $id, after => $row, reported => 'create' };
}

=head2 new_token

A fresh order access token: a random version 4 UUID from /dev/urandom, the form Odoo's C<_portal_ensure_token> makes.

=cut

sub new_token ($class) {
    open my $r, '<:raw', '/dev/urandom' or Odoo::Error->throw( kind => 'config', message => "cannot read /dev/urandom: $!" );
    read( $r, my $b, 16 ) == 16 or Odoo::Error->throw( kind => 'config', message => 'short read from /dev/urandom' );
    close $r;
    substr( $b, 6, 1 ) = chr( ( ord( substr $b, 6, 1 ) & 0x0f ) | 0x40 );
    substr( $b, 8, 1 ) = chr( ( ord( substr $b, 8, 1 ) & 0x3f ) | 0x80 );
    return join '-', unpack 'H8 H4 H4 H4 H12', $b;
}

=head2 undo_basket($journal_entry)

The revert of a basket the operation made: the change that cancels it (Odoo's C<action_cancel>, with the context that stops Odoo
asking for confirmation), as C<undo_custom> returns it. The quotation is not deleted: the shop login cannot, and the line says so.
It is applied only while the order is still a draft.

=cut

sub undo_basket ($class, $entry) {
    return ( undef, "cannot undo kind '" . ( $entry->{kind} // '' ) . "'" ) if ( $entry->{kind} // '' ) ne 'basket' || !$entry->{id};
    return {
        action => 'custom', handler => $entry->{handler}, kind => 'cancel-basket', bucket => 'undo-basket',
        model => 'sale.order', id => $entry->{id}, key => "undo:sale.order $entry->{id}",
        before => { state => 'draft' }, vals => { order => $entry->{id} },
        calls => [ [ 'sale.order', 'action_cancel' ], [ 'sale.order', 'read' ] ],
        line => "cancel the basket sale.order $entry->{id} (draft -> cancel); a quotation is cancelled, never deleted",
        reason => "sale.order $entry->{id} is cancelled, not deleted: the shop login holds Sales User, which Odoo does not allow to delete a quotation. The order stays in Odoo as cancelled",
    };
}

=head2 apply_cancel_basket($client, $change)

Cancels the basket with Odoo's C<action_cancel> (context C<disable_cancel_warning>) and reads the state back; an order that is not
cancelled afterwards is a failed change (C<fault>).

=cut

sub apply_cancel_basket ($class, $client, $c) {
    my $id = $c->{id};
    my $m  = $client->model('sale.order');
    $m->call( 'action_cancel', [ [$id] ], context => { disable_cancel_warning => JSON::PP::true } );
    my ($o) = @{ $m->read( [$id], [qw(state)] ) };
    Odoo::Error->throw( kind => 'fault', message => "sale.order $id is " . ( $o ? $o->{state} : 'gone' ) . ' after Odoo\'s cancel, not cancelled',
        fix => 'cancel the order in Odoo' ) if !$o || $o->{state} ne 'cancel';
    return { id => $id, after => { state => $o->{state} }, returned => { order => $id, state => $o->{state}, cancelled => 1 } };
}

=head2 apply_custom($class, $client, $change) and undo_custom($class, $entry)

The two a basket-making operation (C<shop.line>, C<shop.basket_from>) hands to the runner for its C<basket> change and the cancel that
undoes it, by C<kind>.

=cut

sub apply_custom ($class, $client, $c) {
    return $class->apply_basket( $client, $c ) if ( $c->{kind} // '' ) eq 'basket';
    return $class->apply_cancel_basket( $client, $c ) if ( $c->{kind} // '' ) eq 'cancel-basket';
    Odoo::Error->throw( kind => 'usage', message => "shop: cannot apply a change of kind '" . ( $c->{kind} // '' ) . "'" );
}

sub undo_custom ($class, $entry) { return $class->undo_basket($entry) }

=head2 quantity($op, $text, $what)

A quantity from a parameter: a number, as text; C<usage> otherwise.

=cut

sub quantity ($class, $op, $q, $what = 'quantity') {
    Odoo::Error->throw( kind => 'usage', message => $op->op_name . ": $what must be a number, got '" . ( $q // '' ) . "'", fix => 'give a decimal number such as 2 or 1.250' )
        if !defined $q || ref $q || $q !~ /\A[0-9]+(?:\.[0-9]+)?\z/;
    return 0 + $q;
}

my $WIZ_SPEC_FLAT = { order_id => '1', carrier_id => '1', available_carrier_ids => '1', delivery_price => '', delivery_type => '', delivery_message => '', invoicing_message => '', partner_id => '', company_id => '', currency_id => '' };

=head2 delivery_price($client, $order_id, $carrier_id)

What Odoo's delivery wizard (C<choose.delivery.carrier>) would read for the carrier on the order: its own C<onchange> of a new
wizard, which the form of Odoo's wizard runs when a carrier is chosen. Nothing is written. Answers C<< { price, type, message } >>.

=cut

sub delivery_price ($class, $client, $order, $carrier) {
    my $r = $client->execute_kw( 'choose.delivery.carrier', 'onchange', [ [], { order_id => $order, carrier_id => $carrier }, ['carrier_id'], $class->spec( $class->series($client), $WIZ_SPEC_FLAT) ], { context => { default_order_id => $order } } );
    my $v = ref $r eq 'HASH' ? $r->{value} : {};
    return { price => num( $v->{delivery_price} ), type => text( $v->{delivery_type} ), message => text( $v->{delivery_message} ) };
}

=head2 carriers($op, $order_id)

The delivery methods Odoo offers for the order, published ones only (as Odoo's website lists them), each with the price its wizard reads:
C<< [ { carrier, name, type, price, message, selected } ] >>.

=cut

sub carriers ($class, $op, $order) {
    my $svc = $op->service_client;
    my $r = $svc->execute_kw( 'choose.delivery.carrier', 'onchange', [ [], { order_id => $order }, [], $class->spec( $class->series($op), $WIZ_SPEC_FLAT ) ], { context => { default_order_id => $order } } );
    my @ids = map { $_->[1] } grep { ref $_ eq 'ARRAY' && $_->[0] == 4 } @{ ( ref $r eq 'HASH' ? $r->{value}{available_carrier_ids} : undef ) // [] };
    return [] if !@ids;
    my $rows = $svc->model('delivery.carrier')->read( \@ids, [qw(name delivery_type is_published)] );
    my ($o) = @{ $svc->model('sale.order')->read( [$order], ['carrier_id'] ) };
    my $sel = id_of( $o->{carrier_id} ) // 0;
    my @out;
    for my $c ( grep { flag( $_->{is_published} ) } @$rows ) {
        my $p = $class->delivery_price( $svc, $order, $c->{id} );
        push @out, { carrier => $c->{id}, name => text( $c->{name} ), type => text( $c->{delivery_type} ), price => $p->{price}, message => $p->{message}, selected => $sel == $c->{id} ? 1 : 0 };
    }
    return \@out;
}

1;
