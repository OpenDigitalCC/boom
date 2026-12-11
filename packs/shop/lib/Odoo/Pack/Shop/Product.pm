package Odoo::Pack::Shop::Product;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Shop::Common;

=head1 NAME

Odoo::Pack::Shop::Product - shop.product: one product with its variants, prices and bands

=head1 DESCRIPTION

One product template for the customer: each variant with its attribute values, the price Odoo would charge the person for
the quantity asked, its band and whether it can be ordered; the ribbon; the alternatives and accessories that are still
published and for sale, each with its band. A template that is not there is C<count> 0. A template that is archived, not
published or not for sale is returned with C<orderable> 0 and the reason C<no-longer-available>, so a customer who reorders it
is told, and its alternatives are offered. See F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.product' }
sub summary ($class) { 'One product: variants, price for the customer, bands, alternatives and accessories' }
sub acts_for ($class) { 1 }
sub params ($class) {
    return {
        template => { type => 'int', required => 1, help => 'the product.template id' },
        quantity => { type => 'str', default => '1', help => 'the quantity each price is for' },
        website  => { type => 'int', help => 'the website; default the first' },
        max_age  => { type => 'int', help => 'seconds the product, price and category data may be old: with data_cache = 1 they may come from the data cache; free_qty and what depends on it are always live; 0 or absent: live' },
    };
}
sub read_scope ($class) {
    Odoo::Pack::Shop::Common->scope( qw(stock price ribbons),
        { 'product.template' => [ 'read', 'search_read', 'read_group' ], 'product.template.attribute.value' => [ 'read', 'search_read', 'read_group' ], 'product.public.category' => ['read'] } );
}
sub fields ($class) { [ { name => 'rows', meaning => 'the product as one row, with its variants, alternatives and accessories' } ] }

sub _t ($v) { Odoo::Pack::Shop::Common::text($v) }

sub report ($self) {
    my $C = 'Odoo::Pack::Shop::Common';
    $C->need($self);
    my $qty = $self->param('quantity');
    Odoo::Error->throw( kind => 'usage', message => "shop.product: quantity must be a positive number, got '$qty'" ) if $qty !~ /\A[0-9]+(?:\.[0-9]+)?\z/ || $qty <= 0;
    my $web = $C->website($self);
    my $ma  = $C->max_age($self);
    my $tid = $self->param('template');
    my @f = qw(name default_code description_sale sale_ok is_published active website_ribbon_id product_tag_ids public_categ_ids product_variant_ids
        alternative_product_ids accessory_product_ids uom_id);
    my ( $t, $hidden );
    if ($ma) {
        # through the data cache a hidden product is no row (a search finds what the rule lets the customer see), not a refusal
        ($t) = @{ $C->rows( $self, part => 'products', model => 'product.template', domain => [ [ 'id', '=', $tid ] ], fields => \@f, archived => 1, limit => 1,
            max_age => $ma, m2o => [qw(website_ribbon_id uom_id)] ) };
        $hidden = !$t;
    }
    else {
        ($t) = eval { @{ $self->client->model('product.template')->read( [$tid], \@f, context => { active_test => JSON::PP::false } ) // [] } };
        if ( my $e = $@ ) {
            die $e if !( ref $e && $e->can('is_access_denied') && $e->is_access_denied );
            $hidden = 1;
        }
    }
    if ($hidden) {
        # Odoo's record rule hides a product that is not published from the customer. The customer who reorders it is told it is
        # no longer available, and its alternatives are offered: only its name and its alternatives are read for them
        ($t) = @{ $self->service_client->model('product.template')->read( [$tid], [qw(name default_code alternative_product_ids)], context => { active_test => JSON::PP::false } ) // [] };
        $t = { %$t, sale_ok => 0, is_published => 0, active => 0, product_variant_ids => [], accessory_product_ids => [], product_tag_ids => [], hidden => 1 } if $t;
    }
    return { count => 0, rows => [], live => 1, $C->cache_says( $self, no_stock => 1 ) } if !$t;
    my @vids = @{ $t->{product_variant_ids} // [] };
    my @alt  = @{ $t->{alternative_product_ids} // [] };
    my @acc  = @{ $t->{accessory_product_ids} // [] };
    # one read of the variants (an archived variant is no longer in product_variant_ids: the template says so with an empty list), the
    # accessories (variants) and every variant of the alternatives, with the stock fields: the three product.product reads of 1.11.0 (shop-64)
    my @or = ( @vids || @acc ? ( [ 'id', 'in', [ @vids, @acc ] ] ) : () );
    push @or, [ 'product_tmpl_id', 'in', \@alt ] if @alt;
    unshift @or, ('|') x ( @or - 1 ) if @or > 1;
    my $pv = @or ? $C->variants( $self, domain => \@or, extra => ['product_template_attribute_value_ids'], max_age => $ma ) : [];
    my %pv = map { $_->{id} => $_ } @$pv;
    my $vars = [ grep { defined } map { $pv{$_} } @vids ];
    my $accv = [ grep { defined } map { $pv{$_} } @acc ];
    my %ptav = map { $_ => 1 } map { @{ $_->{product_template_attribute_value_ids} // [] } } @$vars;
    my %attr = %ptav ? map { $_->{id} => $_ } @{ $C->rows( $self, service => 1, part => 'products', model => 'product.template.attribute.value',
        domain => [ [ 'id', 'in', [ sort { $a <=> $b } keys %ptav ] ] ], fields => [qw(name attribute_id)], max_age => $ma, m2o => ['attribute_id'] ) } : ();
    # alternatives (templates) and the accessories' templates in one read, as the customer: only what is still published and for sale is offered
    my %accts = map { Odoo::Pack::Shop::Common::id_of( $_->{product_tmpl_id} ) => 1 } @$accv;
    my @tids  = do { my %s; grep { defined && !$s{$_}++ } @alt, sort { $a <=> $b } keys %accts };
    my $tr = @tids ? $C->rows( $self, part => 'products', model => 'product.template', domain => [ [ 'id', 'in', \@tids ] ], fields => [qw(name sale_ok is_published active product_variant_ids)],
        max_age => $ma ) : [];
    my %tr = map { $_->{id} => $_ } @$tr;
    my %isalt = map { $_ => 1 } @alt;
    my $altr = [ grep { $isalt{ $_->{id} } } @$tr ];    # in Odoo's order, as the read of the alternatives alone gave them
    my %acct = %tr;
    my $st = $C->stock( $self, [ @vids, ( map { $_->{product_variant_ids}[0] } grep { @{ $_->{product_variant_ids} // [] } } @$altr ), @acc ], rows => $pv, max_age => $ma );
    my $pr = $C->price( $self, $self->person->{partner_id}, [ map { { product_id => $_, qty => $qty } } @vids ], max_age => $ma );
    my $rb = $C->ribbons( $self, [$t] );
    my @variants;
    for my $i ( 0 .. $#$vars ) {
        my $v = $vars->[$i];
        my $s = $st->{ $v->{id} };
        my $p = $pr->{lines}[$i];
        push @variants, {
            variant => $v->{id}, name => _t( $v->{display_name} ), code => _t( $v->{default_code} ),
            attributes => [ map { { attribute => Odoo::Pack::Shop::Common::name_of( $attr{$_}{attribute_id} ), value => _t( $attr{$_}{name} ) } } grep { $attr{$_} } @{ $v->{product_template_attribute_value_ids} // [] } ],
            price => $p->{price_unit}, price_subtotal => $p->{price_subtotal}, price_total => $p->{price_total}, tax_included => $p->{tax_included}, quantity => 0 + $qty,
            band => $s->{band}, orderable => $s->{orderable}, reason => $s->{reason} // '', free_qty => ( $s->{show_availability} ? $s->{free} : undef ),
            message => $s->{out_of_stock_message}, uom => $s->{uom},
        };
    }
    my $live = sub ($row) { $row->{sale_ok} && $row->{is_published} && $row->{active} };
    my @alts = map { my $v = $_->{product_variant_ids}[0]; +{ template => $_->{id}, variant => $v, name => _t( $_->{name} ), band => $st->{$v}{band}, orderable => $st->{$v}{orderable} } }
        grep { $live->($_) && @{ $_->{product_variant_ids} // [] } } @$altr;
    my @accs = map { +{ variant => $_->{id}, template => Odoo::Pack::Shop::Common::id_of( $_->{product_tmpl_id} ), name => _t( $_->{display_name} ), band => $st->{ $_->{id} }{band}, orderable => $st->{ $_->{id} }{orderable} } }
        grep { my $r = $acct{ Odoo::Pack::Shop::Common::id_of( $_->{product_tmpl_id} ) }; $r && $live->($r) } @$accv;
    my $can = grep { $_->{orderable} } @variants;
    my $reason = $can ? '' : ( ( $live->($t) ) ? ( @variants ? 'out-of-stock' : 'no-longer-available' ) : 'no-longer-available' );
    return { count => 1, live => 1, currency => $pr->{currency}, pricelist => $pr->{pricelist}, warehouse => { id => $web->{warehouse_id}, name => $web->{warehouse} },
        rows => [ {
            template => $t->{id}, name => _t( $t->{name} ), code => _t( $t->{default_code} ), description => _t( $t->{description_sale} ),
            orderable => $can ? 1 : 0, reason => $reason, ribbon => $rb->{ $t->{id} }, variants => \@variants, alternatives => \@alts, accessories => \@accs,
        } ], $C->cache_says($self) };
}

1;
