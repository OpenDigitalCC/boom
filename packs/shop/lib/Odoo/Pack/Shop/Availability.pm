package Odoo::Pack::Shop::Availability;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Shop::Common;

=head1 NAME

Odoo::Pack::Shop::Availability - shop.availability: the band of each variant, read live

=head1 DESCRIPTION

For a list of variants: C<band> (C<good>, C<available>, C<low>, C<none>) from C<free_qty> in the shop's
warehouse against the product's C<available_threshold> (low) and the greatest reorder rule maximum of the product in
that warehouse (good), and whether the variant can be ordered. Read from Odoo at the moment of the call and
never kept. See F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.availability' }
sub summary ($class) { 'The availability band of each variant, read live from the shop\'s warehouse' }
sub acts_for ($class) { 1 }
sub params ($class) {
    return {
        # str, not list: a page fills a plain parameter from its request (lazysite feeds no list parameter)
        variants => { type => 'str', required => 1, help => 'product.product ids, comma separated (at most 200)' },
        website  => { type => 'int', help => 'the website; default the first' },
    };
}
sub read_scope ($class) { Odoo::Pack::Shop::Common->scope('stock') }
sub fields ($class) { [ { name => 'rows', meaning => 'one row per variant: band, orderable, reason, levels' } ] }

sub report ($self) {
    Odoo::Pack::Shop::Common->need($self);
    my @ids = map { /\A[1-9][0-9]*\z/ ? 0 + $_ : Odoo::Error->throw( kind => 'usage', message => "shop.availability: variants must be whole-number ids, got '$_'" ) } grep { length } split /\s*,\s*/, ( $self->param('variants') // '' );
    Odoo::Error->throw( kind => 'usage', message => 'shop.availability: at most 200 variants at a time' ) if @ids > 200;
    my $web = Odoo::Pack::Shop::Common->website($self);
    my $st  = Odoo::Pack::Shop::Common->stock( $self, \@ids );
    my @rows;
    for my $id (@ids) {
        my $s = $st->{$id};
        if ( !$s ) { push @rows, { variant => $id, found => 0, band => 'none', orderable => 0, reason => 'no-longer-available' }; next }
        push @rows, {
            variant => $id, found => 1, template => $s->{template}, name => $s->{name}, band => $s->{band}, orderable => $s->{orderable},
            reason => $s->{reason} // '', tracked => $s->{tracked}, low_level => $s->{low}, good_level => $s->{good},
            free_qty => ( $s->{show_availability} ? $s->{free} : undef ), allow_out_of_stock_order => $s->{allow_out_of_stock_order},
            message => $s->{out_of_stock_message},
        };
    }
    return { count => scalar @rows, rows => \@rows, warehouse => { id => $web->{warehouse_id}, name => $web->{warehouse} }, live => 1 };
}

1;
