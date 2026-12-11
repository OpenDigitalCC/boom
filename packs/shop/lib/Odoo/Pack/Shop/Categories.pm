package Odoo::Pack::Shop::Categories;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use JSON::PP ();
use Odoo::Error;
use Odoo::Pack::Shop::Common;

=head1 NAME

Odoo::Pack::Shop::Categories - shop.categories: the website's product categories as a tree, with the products each holds

=head1 DESCRIPTION

The website's public product categories (C<product.public.category>) as Odoo's own shop shows them: C<id>, C<name>,
C<parent> (the parent's id or null), C<sequence> and C<depth> (0 for a top category), parents before their children and
siblings in Odoo's order (C<sequence>, then C<name>, then C<id>). A category of another website is not listed, nor
is one whose parent is not listed.

With C<counts> each row also holds C<products>: the published, saleable products of the category and of its children, as
C<shop.catalogue> would find them for this customer (the same domain; a product in two children counts once). Without it
C<products> is null. Also with C<counts> the report holds two numbers for the shop as a whole, so a page can show "All (n)" and the products that sit in no
category without reading C<shop.catalogue> a second time: C<products_all>, the published, saleable products of the website (the C<count> that
C<shop.catalogue> gives with no C<category>), and C<products_uncategorised>, those of them with no public category. Without C<counts> neither is
in the report.

Read as the person (a customer or the visitor login reads categories and products under Odoo's own rules); nothing here needs
the service credential beyond what every C<shop.*> operation needs to name the person. Nothing is kept. See
F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.categories' }
sub summary ($class) { 'The website\'s product categories as a tree, optionally with the number of products in each' }
sub acts_for ($class) { 1 }
sub params ($class) {
    return {
        website => { type => 'int', help => 'the website; default the first' },
        counts  => { type => 'bool', default => 0, help => 'count the published, saleable products of each category and its children (as shop.catalogue finds them)' },
        max_age => { type => 'int', help => 'seconds the categories and counts may be old: with data_cache = 1 they may come from the data cache; 0 or absent: live' },
    };
}
sub read_scope ($class) {
    Odoo::Pack::Shop::Common->scope( { 'product.public.category' => [ 'search_read', 'read_group' ], 'product.template' => [ 'search_read', 'read_group' ] } );
}
sub fields ($class) { [ { name => 'rows', meaning => 'one row per category, parents before their children' } ] }

sub report ($self) {
    my $C = 'Odoo::Pack::Shop::Common';
    $C->need($self);
    my $web = $C->website($self);
    my $cl  = $self->client;
    my $ma  = $C->max_age($self);
    my $all = $C->rows( $self, part => 'categories', model => 'product.public.category', domain => [ '|', [ 'website_id', '=', JSON::PP::false ], [ 'website_id', '=', $web->{id} ] ],
        fields => [qw(name parent_id sequence)], order => 'sequence, name, id', max_age => $ma, m2o => ['parent_id'] );
    my %kids;
    my %row = map { $_->{id} => $_ } @$all;
    for my $r (@$all) { push @{ $kids{ Odoo::Pack::Shop::Common::id_of( $r->{parent_id} ) // 0 } }, $r->{id} }
    # sibling order is Odoo's (the read is ordered); the walk puts a parent before its children and drops a category whose
    # parent is not listed (another website's), as Odoo's shop does
    my @out;
    my $walk;
    $walk = sub ( $id, $depth ) {
        my $r = $row{$id};
        push @out, { id => $id, name => Odoo::Pack::Shop::Common::text( $r->{name} ), parent => Odoo::Pack::Shop::Common::id_of( $r->{parent_id} ),
            sequence => 0 + ( $r->{sequence} // 0 ), depth => $depth, products => undef };
        $walk->( $_, $depth + 1 ) for @{ $kids{$id} // [] };
    };
    $walk->( $_, 0 ) for @{ $kids{0} // [] };
    my %total;
    if ( $self->param('counts') ) {
        # the catalogue's own domain, less the category: one read, rolled up the tree (child_of is the category and its children)
        my $rows = $C->rows( $self, part => 'categories', model => 'product.template', domain => [ $C->catalogue_domain($web) ], fields => ['public_categ_ids'], max_age => $ma );
        my %in;    # category => { template => 1 }, its own products
        for my $t (@$rows) { $in{$_}{ $t->{id} } = 1 for @{ $t->{public_categ_ids} // [] } }
        # the same set, whole: every template found is in the catalogue's count with no category, and those with no category are the rest
        %total = ( products_all => scalar @$rows, products_uncategorised => scalar grep { !@{ $_->{public_categ_ids} // [] } } @$rows );
        my $below;
        $below = sub ($id) {
            my %s = %{ $in{$id} // {} };
            for my $k ( @{ $kids{$id} // [] } ) { my $s = $below->($k); $s{$_} = 1 for keys %$s }
            return \%s;
        };
        for my $o (@out) { $o->{products} = scalar keys %{ $below->( $o->{id} ) } }
    }
    return { count => scalar(@out), website => { id => $web->{id}, name => $web->{name} }, rows => \@out, live => 1, %total, $C->cache_says( $self, no_stock => 1 ) };
}

1;
