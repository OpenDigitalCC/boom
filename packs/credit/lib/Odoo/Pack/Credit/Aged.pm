package Odoo::Pack::Credit::Aged;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Ops::Pack;
use Odoo::Pack::Credit::Common qw(text num id_of name_of round date ids bounds buckets bucket_terms open_items scope need currencies company);

=head1 NAME

Odoo::Pack::Credit::Aged - credit.aged: the open receivable balance of each customer in age buckets

=head1 DESCRIPTION

Per customer (or the ones named), the open receivable items of posted entries as at a date, in age buckets by days past
due, one row per customer with a line per currency, the credit limit and how far over it the balance is. The sums are
Odoo's: each bucket is one C<core.group> of the items by customer and currency (the bucket's due-date range in the
domain, C<amount_residual_currency:sum> in the item's own currency, C<amount_residual:sum> in the company's). A customer
is a page of C<limit> customers; C<more> says there are further ones. Nothing is decided: the caller chooses who to chase.
See F<packs/credit/README.md>.

=cut

sub op_name ($class) { 'credit.aged' }
sub summary ($class) { 'Open receivable balance per customer in age buckets by days past due, with the credit limit and how far over it' }
sub params ($class) {
    return {
        partners => { type => 'list', help => 'customers (res.partner ids); none: every customer with open items' },
        as_at    => { type => 'str',  help => 'the date ages are counted at, YYYY-MM-DD (default today)' },
        buckets  => { type => 'list', default => '30,60,90', help => 'upper bounds in days past due: 30,60,90 gives current, 1-30, 31-60, 61-90, over 90' },
        limit    => { type => 'int',  default => 100, help => 'customers in the answer (1-500)' },
        offset   => { type => 'int',  default => 0, help => 'customers to skip, in the order of their names' },
    };
}
sub read_scope ($class) {
    return scope(
        need( 'core.group', model => 'account.move.line' )->{read},
        need( 'core.read', model => 'res.partner' )->{read},
        { 'res.currency' => ['search_read'], 'res.users' => [ 'read', 'search_read' ], 'res.company' => [ 'read', 'search_read' ] },
    );
}
sub fields ($class) {
    return [
        { name => 'as_at',    meaning => 'the date the ages are counted at' },
        { name => 'currency', meaning => 'the company currency (balance, credit_limit and over_limit are in it)' },
        { name => 'buckets',  meaning => 'the buckets in order: label, from and to (days past due; from null for current, to null for the last)' },
        { name => 'count',    meaning => 'customers in this answer' },
        { name => 'more',     meaning => '1 when customers follow this page (offset by count)' },
        { name => 'rows',     meaning => 'one row per customer, by name' },
    ];
}

sub report ($self) {
    my $who = $self->op_name;
    my $as_at = date( $who, 'as_at', $self->param('as_at') );
    my @bounds = bounds( $who, $self->param('buckets') );
    my @buckets = buckets(@bounds);
    my @partners = ids( $who, 'partners', $self->param('partners') );
    my ( $limit, $offset ) = ( $self->param('limit'), $self->param('offset') // 0 );
    Odoo::Error->throw( kind => 'usage', message => "$who: limit is 1 to 500 customers and offset 0 or more" ) if $limit < 1 || $limit > 500 || $offset < 0;

    my @base = open_items( $as_at, @partners );
    my $co = company($self);
    my $page = Odoo::Ops::Pack->group( $self, model => 'account.move.line', domain => \@base, groupby => 'partner_id', fields => 'amount_residual:sum',
        orderby => 'partner_id', limit => $limit + 1, offset => $offset );
    my @rows = @{ $page->{rows} };
    my $more = @rows > $limit ? 1 : 0;
    splice @rows, $limit if $more;
    my @pids = map { id_of( $_->{partner_id} ) } @rows;
    my $answer = { as_at => $as_at, currency => $co->{currency}, count => scalar @pids, more => $more,
        buckets => [ map { +{ label => $_->{label}, from => $_->{from}, to => $_->{to} } } @buckets ], rows => [] };
    return $answer if !@pids;

    # one grouped read per bucket: the customer's items in its due-date range, by currency, summed by Odoo
    my ( %cur, %amount, %company );
    for my $b (@buckets) {
        my $g = Odoo::Ops::Pack->group( $self, model => 'account.move.line', domain => [ @base, [ 'partner_id', 'in', \@pids ], bucket_terms( $as_at, $b ) ],
            groupby => 'partner_id,currency_id', fields => 'amount_residual:sum,amount_residual_currency:sum', limit => 5000 );
        Odoo::Error->throw( kind => 'fault', message => "$who: more than 5000 customer and currency groups in one bucket", fix => 'ask for fewer customers (limit)' ) if $g->{limit_reached};
        for my $r ( @{ $g->{rows} } ) {
            my ( $p, $c ) = ( id_of( $r->{partner_id} ), id_of( $r->{currency_id} ) // 0 );
            $cur{$c} = 1;
            $amount{$p}{$c}{ $b->{label} } += num( $r->{amount_residual_currency} );
            $company{$p} += num( $r->{amount_residual} );
        }
    }
    my $names = currencies( $self, grep { $_ } keys %cur );

    my @f = qw(name credit credit_limit use_partner_credit_limit property_payment_term_id);
    push @f, 'days_sales_outstanding' if $self->client->server_series >= 18;
    my $pr = Odoo::Ops::Pack->page( $self, model => 'res.partner', ids => \@pids, fields => join( ',', @f ), limit => scalar @pids, archived => 1 );
    my %partner = map { $_->{id} => $_ } @{ $pr->{rows} };

    for my $p (@pids) {
        my $r = $partner{$p} // {};
        my ( $balance, $limit_amt ) = ( round( num( $r->{credit} ), $co->{places} ), round( num( $r->{credit_limit} ), $co->{places} ) );
        my @lines;
        for my $c ( sort { ( $names->{$a}{name} // '' ) cmp( $names->{$b}{name} // '' ) } keys %{ $amount{$p} } ) {
            my $places = $names->{$c}{places} // 2;
            my %amt = map { $_->{label} => round( $amount{$p}{$c}{ $_->{label} } // 0, $places ) } @buckets;
            my $total = 0;
            $total += $amt{$_} for keys %amt;
            push @lines, { currency => $names->{$c}{name} // '', currency_id => $c || undef, total => round( $total, $places ), amounts => \%amt };
        }
        push @{ $answer->{rows} }, {
            partner => 0 + $p, name => text( $r->{name} ), balance => $balance, open_total => round( $company{$p} // 0, $co->{places} ), credit_limit => $limit_amt,
            limit_used => ( $r->{use_partner_credit_limit} && !( ref $r->{use_partner_credit_limit} && !$r->{use_partner_credit_limit} ) ? 1 : 0 ),
            over_limit => ( $limit_amt > 0 && $balance > $limit_amt ? round( $balance - $limit_amt, $co->{places} ) : 0 ),
            payment_term => id_of( $r->{property_payment_term_id} ), payment_term_name => text( $r->{property_payment_term_id_name} ),
            ( $self->client->server_series >= 18 ? ( days_sales_outstanding => num( $r->{days_sales_outstanding} ) ) : () ),
            currencies => \@lines,
        };
    }
    return $answer;
}

1;
