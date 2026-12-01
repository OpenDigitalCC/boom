package Odoo::Pack::Shop::BasketFrom;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Shop::Common;

=head1 NAME

Odoo::Pack::Shop::BasketFrom - shop.basket_from: the browser's basket becomes the customer's quotation

=head1 DESCRIPTION

At sign-in the browser holds rows of variant and quantity and nothing else. This turns them into the signed-in customer's draft
quotation, adding to their basket when they have one (a variant the basket already holds has its quantity raised). The price of
each line is Odoo's, when the line is made. A row that cannot be ordered (no longer available, out of stock, more than is free, a
quantity off the unit's precision) is a hold that names it and says why, and the others are made. The customer follows the
quotation. See F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.basket_from' }
sub summary ($class) { 'Turn the browser\'s basket (variant and quantity rows) into the customer\'s draft quotation' }
sub acts_for ($class) { 1 }
sub params ($class) {
    return {
        # rows, not json: a page fills a rows parameter from its request (lazysite lets a request feed a declared rows
        # parameter with a max, never a json one), and the declaration says the shape to every caller
        lines   => { type => 'rows', required => 1, max => 50, row => { variant => 'int', quantity => 'str' },
            help => 'the browser basket: rows of variant (product.product id) and quantity (a number, as text or a number), at most 50' },
        website => { type => 'int', help => 'the website; default the first' },
    };
}
sub read_scope ($class) { Odoo::Pack::Shop::Common->scope( 'stock', 'basket' ) }
sub write_scope ($class) { { 'sale.order' => [ 'create', 'action_cancel' ], 'sale.order.line' => [ 'create', 'write' ] } }
sub buckets ($class) {
    return [
        { name => 'basket', meaning => 'the customer has no basket: a draft quotation is made for them' },
        { name => 'add', meaning => 'a line is made for the variant' },
        { name => 'increase', meaning => 'the basket already holds the variant: its quantity is raised by the quantity given' },
    ];
}
sub holds ($class) {
    return [ { name => 'unavailable', meaning => 'the variant cannot be ordered: the reason says whether it is no longer available, out of stock, more than is free, or a quantity off the unit\'s precision' } ];
}

sub rows ($class, $op, $raw) {
    Odoo::Error->throw( kind => 'usage', message => 'shop.basket_from: lines is a list of { "variant": id, "quantity": number }', fix => 'for example [{"variant":2,"quantity":1.25}]' )
        if ref $raw ne 'ARRAY' || !@$raw;
    Odoo::Error->throw( kind => 'usage', message => 'shop.basket_from: at most 50 lines' ) if @$raw > 50;
    my ( %q, @order );
    for my $r (@$raw) {
        Odoo::Error->throw( kind => 'usage', message => 'shop.basket_from: each line is { "variant": id, "quantity": number }' ) if ref $r ne 'HASH';
        my $v = $r->{variant};
        Odoo::Error->throw( kind => 'usage', message => 'shop.basket_from: variant must be a whole-number id, got \'' . ( $v // '' ) . '\'' ) if !defined $v || ref $v || $v !~ /\A[1-9][0-9]*\z/;
        my $n = Odoo::Pack::Shop::Common->quantity( $op, $r->{quantity}, 'quantity of variant ' . $v );
        Odoo::Error->throw( kind => 'usage', message => "shop.basket_from: quantity of variant $v must be more than 0" ) if $n <= 0;
        push @order, 0 + $v if !exists $q{$v};
        $q{$v} += $n;
    }
    return [ map { { variant => $_, quantity => $q{$_} } } @order ];
}

sub plan ($self) {
    my $C = 'Odoo::Pack::Shop::Common';
    $C->need($self);
    my $rows = $self->rows( $self, $self->param('lines') );
    my $o    = $C->basket($self);
    my %have;
    if ($o) {
        for my $l ( @{ $C->lines( $self, $o->{id} ) } ) { push @{ $have{ $l->{variant} } }, $l if !$l->{is_delivery} }
    }
    my $st   = $C->stock( $self, [ map { $_->{variant} } @$rows ], bands => 0 );
    my $plan = $self->new_plan;
    my @todo;
    for my $r (@$rows) {
        my $s = $st->{ $r->{variant} };
        my $held = $have{ $r->{variant} } ? $have{ $r->{variant} }[0]{quantity} : 0;
        my $why = !$s ? { code => 'no-longer-available', message => "variant $r->{variant} is not in the catalogue" } : $C->reason_of( $self, $s, $r->{quantity}, $held + $r->{quantity} );
        if ($why) {
            $plan->add( bucket => 'unavailable', action => 'hold', key => "variant:$r->{variant}", reason => "$why->{code}: $why->{message}" );
            next;
        }
        push @todo, [ $r, $s, $have{ $r->{variant} } ? $have{ $r->{variant} }[0] : undef ];
    }
    $C->add_basket( $self, $plan ) if @todo && !$o;
    my $order = $o ? $o->{id} : { '$ref' => 'basket' };
    for my $t (@todo) {
        my ( $r, $s, $line ) = @$t;
        if ($line) {
            my $to = $line->{quantity} + $r->{quantity};
            $plan->add( bucket => 'increase', action => 'write', model => 'sale.order.line', id => $line->{id}, key => "variant:$r->{variant}",
                vals => { product_uom_qty => $to }, before => { product_uom_qty => $line->{quantity} },
                line => "raise $s->{name} from $line->{quantity} to $to" );
        }
        else {
            $plan->add( bucket => 'add', action => 'create', model => 'sale.order.line', key => "variant:$r->{variant}",
                vals => { order_id => $order, product_id => $r->{variant}, product_uom_qty => $r->{quantity} },
                readback => [qw(order_id product_id product_uom_qty price_unit)],
                line => "add $r->{quantity} x $s->{name} at the price Odoo gives the customer" );
        }
    }
    return $plan;
}

sub apply_custom ($class, $client, $c) { Odoo::Pack::Shop::Common->apply_custom( $client, $c ) }
sub undo_custom ($class, $entry) { Odoo::Pack::Shop::Common->undo_custom($entry) }

1;
