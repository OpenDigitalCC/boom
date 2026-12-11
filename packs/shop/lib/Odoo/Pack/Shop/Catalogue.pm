package Odoo::Pack::Shop::Catalogue;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Shop::Common;

=head1 NAME

Odoo::Pack::Shop::Catalogue - shop.catalogue: the published, saleable products, priced for the customer

=head1 DESCRIPTION

Published products that are for sale (C<is_published>, C<sale_ok>, not archived, of the website or of none), a page at a
time, with the price Odoo would charge the person the request is, the ribbon, the band and whether it can be ordered. The
catalogue records are read as the customer; the price, the stock and the levels through the service credential. For an
anonymous visitor the site calls it as a visitor login (a portal user whose partner has the public pricelist). See
F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.catalogue' }
sub summary ($class) { 'Published, saleable products for the customer: price, ribbon, band' }
sub acts_for ($class) { 1 }
sub params ($class) {
    return {
        category  => { type => 'int', help => 'a website category id; its children are included' },
        search    => { type => 'str', help => 'text found in the name, the code or the description' },
        page      => { type => 'int', default => 1, help => 'the page, from 1' },
        page_size => { type => 'int', default => 20, help => 'products to a page (1-100)' },
        quantity  => { type => 'str', default => '1', help => 'the quantity each price is for' },
        website   => { type => 'int', help => 'the website; default the first' },
        max_age   => { type => 'int', help => 'seconds the product, price and category data may be old: with data_cache = 1 they may come from the data cache; free_qty and what depends on it are always live; 0 or absent: live' },
    };
}
sub read_scope ($class) {
    Odoo::Pack::Shop::Common->scope( qw(stock price ribbons),
        { 'product.template' => [ 'search_read', 'search_count', 'read', 'read_group' ], 'product.public.category' => ['read'] } );
}
sub fields ($class) { [ { name => 'rows', meaning => 'one row per product template' } ] }

sub report ($self) {
    my $C = 'Odoo::Pack::Shop::Common';
    $C->need($self);
    my $qty = $self->param('quantity');
    Odoo::Error->throw( kind => 'usage', message => "shop.catalogue: quantity must be a positive number, got '$qty'" ) if $qty !~ /\A[0-9]+(?:\.[0-9]+)?\z/ || $qty <= 0;
    my $page = $self->param('page');
    my $size = $self->param('page_size');
    Odoo::Error->throw( kind => 'usage', message => 'shop.catalogue: page starts at 1' ) if $page < 1;
    Odoo::Error->throw( kind => 'usage', message => 'shop.catalogue: page_size is 1 to 100' ) if $size < 1 || $size > 100;
    my $web = $C->website($self);
    my @dom = $C->catalogue_domain($web);
    push @dom, [ 'public_categ_ids', 'child_of', $self->param('category') ] if defined $self->param('category');
    if ( length( my $q = $self->param('search') // '' ) ) {
        push @dom, '|', '|', [ 'name', 'ilike', $q ], [ 'default_code', 'ilike', $q ], [ 'description_sale', 'ilike', $q ];
    }
    my $ma    = $C->max_age($self);
    my $m     = $self->client->model('product.template');
    # the first page is read first: one that holds fewer rows than page_size is every row there is, so the total is its length and Odoo is not asked
    # to count. A full first page, and every later page, is counted as before (a short or empty later page does not say how many rows precede it).
    # With max_age the rows may come from the data cache (the person's own files); the count is always live.
    my @fields = qw(name default_code description_sale website_ribbon_id product_tag_ids public_categ_ids product_variant_ids);
    my $read   = sub { $C->rows( $self, part => 'products', model => 'product.template', domain => \@dom, fields => \@fields, order => 'website_sequence, id',
        limit => $size, offset => ( $page - 1 ) * $size, max_age => $ma, m2o => ['website_ribbon_id'] ) };
    my ( $total, $rows );
    if ( $page == 1 ) {
        $rows  = $read->();
        $total = @$rows < $size ? scalar(@$rows) : $m->count( \@dom );
    }
    else {
        $total = $m->count( \@dom );
        $rows  = $total ? $read->() : [];
    }
    my @all = map { @{ $_->{product_variant_ids} // [] } } @$rows;
    my $st  = $C->stock( $self, \@all, max_age => $ma );
    my $rb  = $C->ribbons( $self, $rows );
    my %catname = %{ $C->category_names( $self, [ map { @{ $_->{public_categ_ids} // [] } } @$rows ] ) };
    my @first = map { { product_id => $_->{product_variant_ids}[0], qty => $qty } } grep { @{ $_->{product_variant_ids} // [] } } @$rows;
    my $pr = $C->price( $self, $self->person->{partner_id}, \@first, max_age => $ma );
    my @out;
    my $i = 0;
    my %rank = ( none => 0, low => 1, available => 2, good => 3 );
    for my $t (@$rows) {
        my @v = @{ $t->{product_variant_ids} // [] };
        my @sv = grep { $_ } map { $st->{$_} } @v;
        my ($best) = sort { $rank{ $b->{band} } <=> $rank{ $a->{band} } || $a->{variant} <=> $b->{variant} } grep { $_->{orderable} } @sv;
        $best //= $sv[0];
        my $p = @v ? $pr->{lines}[ $i++ ] : undef;
        push @out, {
            template => $t->{id}, name => _t( $t->{name} ), code => _t( $t->{default_code} ), description => _t( $t->{description_sale} ),
            variant => $v[0], variants => scalar(@v),
            price => $p ? $p->{price_unit} : undef, price_subtotal => $p ? $p->{price_subtotal} : undef, price_total => $p ? $p->{price_total} : undef,
            tax_included => $p ? $p->{tax_included} : undef, quantity => 0 + $qty,
            ribbon => $rb->{ $t->{id} }, band => $best ? $best->{band} : 'none', orderable => $best ? $best->{orderable} : 0,
            reason => $best && $best->{reason} ? $best->{reason} : '',
            # the first variant's free stock in the website's warehouse, read live, whether or not the product shows it (shop-64)
            free_qty => @v && $st->{ $v[0] } ? $st->{ $v[0] }{free} : undef,
            categories => [ map { { id => $_, name => $catname{$_} // '' } } @{ $t->{public_categ_ids} // [] } ],
        };
    }
    return { count => $total, page => 0 + $page, page_size => 0 + $size, pages => $total ? int( ( $total + $size - 1 ) / $size ) : 0,
        rows => \@out, currency => $pr->{currency}, pricelist => $pr->{pricelist}, warehouse => { id => $web->{warehouse_id}, name => $web->{warehouse} }, live => 1,
        $C->cache_says($self) };
}

sub _t ($v) { Odoo::Pack::Shop::Common::text($v) }

1;
