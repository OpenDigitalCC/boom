package Odoo::Pack::Credit::Followup;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Ops::Pack;
use Odoo::Pack::Credit::Common qw(text num id_of round date add_days ids boolean open_items scope need currencies company template plain subject_domain read_subject items);

=head1 NAME

Odoo::Pack::Credit::Followup - credit.followup: the review list of customers with overdue items

=head1 DESCRIPTION

The customers with items past due as at a date (at least C<min_days> days, and at least C<min_amount> overdue in all),
each with the overdue total, the oldest due date, the items, the notes and promises logged on the customer or on an
invoice, the activities scheduled, the customer's unapplied credit, and the last reminder or statement sent for the
templates named. The list is sorted as the caller asks and nothing is decided: who is chased, and when, is the caller's.
The last contact is read from the chatter: the lines C<credit.remind> and C<credit.statement> log, and the notes
C<credit.note> logs. See F<packs/credit/README.md>.

=cut

sub op_name ($class) { 'credit.followup' }
sub summary ($class) { 'Customers with overdue items as at a date: overdue total, oldest due date, items, notes and promises logged, activities, last reminder or statement sent' }
sub params ($class) {
    return {
        as_at      => { type => 'str',  help => 'the date overdue is judged at, YYYY-MM-DD (default today)' },
        min_days   => { type => 'int',  default => 1, help => 'an item counts when it is at least this many days past due (0: due today counts)' },
        min_amount => { type => 'str',  default => '0', help => 'a customer is listed when their overdue total, in the company currency, is at least this' },
        partners   => { type => 'list', help => 'only these customers (res.partner ids)' },
        templates  => { type => 'list', help => 'mail templates (xml id or id) whose last reminder or statement is reported; none: any the pack sent' },
        order      => { type => 'str',  default => 'oldest', help => 'oldest (oldest due date first), amount (largest overdue first) or name' },
        limit      => { type => 'int',  default => 50, help => 'customers in the answer (1-200)' },
        offset     => { type => 'int',  default => 0, help => 'customers to skip, in the order asked' },
        max_notes  => { type => 'int',  default => 5, help => 'notes and promises listed for each customer, newest first' },
        with_items => { type => 'bool', default => 1, help => 'list each customer\'s overdue items' },
    };
}
sub read_scope ($class) {
    return scope(
        need( 'core.read', model => 'account.move.line', total => 1 )->{read},
        need( 'core.read', model => 'account.move' )->{read},
        need( 'core.read', model => 'res.partner' )->{read},
        need( 'core.read', model => 'mail.message', total => 1 )->{read},
        need( 'core.read', model => 'mail.activity' )->{read},
        need( 'core.group', model => 'account.move.line' )->{read},
        { 'res.currency' => ['search_read'], 'res.users' => [ 'read', 'search_read' ], 'res.company' => [ 'read', 'search_read' ],
            'mail.template' => ['search_read'], 'ir.model.data' => ['search_read'] },
    );
}
sub fields ($class) {
    return [
        { name => 'as_at',    meaning => 'the date overdue is judged at' },
        { name => 'currency', meaning => 'the company currency (overdue_total and unapplied_credit are in it)' },
        { name => 'total',    meaning => 'customers that meet min_days and min_amount, over all pages' },
        { name => 'count',    meaning => 'customers in this answer' },
        { name => 'more',     meaning => '1 when customers follow this page' },
        { name => 'rows',     meaning => 'one row per customer, in the order asked' },
    ];
}

sub report ($self) {
    my $who = $self->op_name;
    my $as_at = date( $who, 'as_at', $self->param('as_at') );
    my ( $min_days, $limit, $offset, $max_notes ) = map { $self->param($_) } qw(min_days limit offset max_notes);
    Odoo::Error->throw( kind => 'usage', message => "$who: min_days is 0 or more, limit 1 to 200, offset 0 or more" ) if $min_days < 0 || $limit < 1 || $limit > 200 || $offset < 0 || $max_notes < 0;
    my $min_amount = $self->param('min_amount');
    Odoo::Error->throw( kind => 'usage', message => "$who: min_amount is a number, got '$min_amount'" ) if $min_amount !~ /\A\d+(?:\.\d+)?\z/;
    my $order = $self->param('order');
    Odoo::Error->throw( kind => 'usage', message => "$who: order is oldest, amount or name, not '$order'" ) if $order !~ /\A(?:oldest|amount|name)\z/;
    my @partners = ids( $who, 'partners', $self->param('partners') );
    my $co = company($self);

    # the templates named: their ids, to pick the last reminder or statement of each
    my %named;
    for my $ref ( @{ $self->param('templates') // [] } ) {
        my $t = template( $self, $ref ) or Odoo::Error->throw( kind => 'refused', code => 'unknown-template', message => "$who: no mail template '$ref'", fix => 'give a template by xml id or id' );
        $named{ $t->{id} } = $t;
    }

    # every overdue item of the customers asked for, in pages
    my @dom = ( open_items( $as_at, @partners ), [ 'amount_residual', '>', 0 ], [ 'date_maturity', '<=', add_days( $as_at, -$min_days ) ] );
    my ( @lines, $off );
    $off = 0;
    while (1) {
        my $pg = Odoo::Ops::Pack->page( $self, model => 'account.move.line', domain => \@dom, fields => $Odoo::Pack::Credit::Common::LINE_FIELDS,
            order => 'partner_id, date_maturity, id', limit => 500, offset => $off, total => 1 );
        push @lines, @{ $pg->{rows} };
        $off += $pg->{count};
        last if !$pg->{count} || $off >= $pg->{total};
    }
    my ( %by, @pids );
    for my $l (@lines) {
        my $p = id_of( $l->{partner_id} ) or next;
        push @pids, $p if !$by{$p};
        my $e = $by{$p} //= { lines => [], total => 0, oldest => '' };
        push @{ $e->{lines} }, $l;
        $e->{total} += num( $l->{amount_residual} );
        my $d = Odoo::Pack::Credit::Common::day( $l->{date_maturity} );
        $e->{oldest} = $d if $d ne '' && ( $e->{oldest} eq '' || $d lt $e->{oldest} );
    }
    $_->{total} = round( $_->{total}, $co->{places} ) for values %by;
    my @cand = grep { $by{$_}{total} >= $min_amount } @pids;

    my %pname;
    my $read_partners = sub (@want) {
        return if !@want;
        my $pr = Odoo::Ops::Pack->page( $self, model => 'res.partner', ids => \@want, fields => 'name,email,credit,credit_limit', limit => scalar @want, archived => 1 );
        $pname{ $_->{id} } = $_ for @{ $pr->{rows} };
    };
    if ( $order eq 'name' ) {
        for my $i ( 0 .. int( $#cand / 500 ) ) { $read_partners->( @cand[ $i * 500 .. ( $i * 500 + 499 < $#cand ? $i * 500 + 499 : $#cand ) ] ) }
        @cand = sort { lc( text( $pname{$a}{name} ) ) cmp lc( text( $pname{$b}{name} ) ) || $a <=> $b } @cand;
    }
    elsif ( $order eq 'amount' ) { @cand = sort { $by{$b}{total} <=> $by{$a}{total} || $a <=> $b } @cand }
    else                         { @cand = sort { $by{$a}{oldest} cmp $by{$b}{oldest} || $a <=> $b } @cand }
    my $total = scalar @cand;
    my @page = $offset < @cand ? @cand[ $offset .. ( $offset + $limit - 1 < $#cand ? $offset + $limit - 1 : $#cand ) ] : ();
    my $answer = { as_at => $as_at, currency => $co->{currency}, total => $total, count => scalar @page, more => ( $offset + @page < $total ? 1 : 0 ), rows => [] };
    return $answer if !@page;
    $read_partners->( grep { !$pname{$_} } @page );

    # the items, as the customer's entries show them
    my @page_lines = map { @{ $by{$_}{lines} } } @page;
    my $its = $self->param('with_items') ? items( $self, \@page_lines, $as_at ) : [];
    my %items_by_partner;
    if ( $self->param('with_items') ) {
        my %owner = map { $_->{id} => id_of( $_->{partner_id} ) } @page_lines;
        push @{ $items_by_partner{ $owner{ $_->{line} } } }, $_ for @$its;
    }
    my %move_owner = map { id_of( $_->{move_id} ) => id_of( $_->{partner_id} ) } @page_lines;

    # the customer's unapplied credit: open items with a credit residual, whatever their age
    my $cr = Odoo::Ops::Pack->group( $self, model => 'account.move.line', domain => [ open_items( $as_at, @page ), [ 'amount_residual', '<', 0 ] ],
        groupby => 'partner_id', fields => 'amount_residual:sum', limit => 500 );
    my %credit = map { id_of( $_->{partner_id} ) => round( -num( $_->{amount_residual} ), $co->{places} ) } @{ $cr->{rows} };

    # the chatter: lines the pack wrote on the customer and on their invoices
    my %msgs;
    my $read_msgs = sub ( $model, @res ) {
        return if !@res;
        my $off2 = 0;
        while ( $off2 < 2000 ) {
            my $pg = Odoo::Ops::Pack->page( $self, model => 'mail.message', domain => [ [ 'model', '=', $model ], [ 'res_id', 'in', [@res] ], [ 'message_type', '=', 'comment' ], subject_domain() ],
                fields => 'res_id,date,subject,body,author_id', order => 'id desc', limit => 500, offset => $off2, total => 1 );
            for my $m ( @{ $pg->{rows} } ) {
                my $k = read_subject( $m->{subject} ) or next;
                my $owner = $model eq 'res.partner' ? $m->{res_id} : $move_owner{ $m->{res_id} };
                push @{ $msgs{$owner} }, { %$k, message => 0 + $m->{id}, date => text( $m->{date} ), by => id_of( $m->{author_id} ), by_name => text( $m->{author_id_name} ),
                    text => Odoo::Pack::Credit::Common::plain( $m->{body} ), on => $model, record => 0 + $m->{res_id} };
            }
            $off2 += $pg->{count};
            last if !$pg->{count} || $off2 >= $pg->{total};
        }
    };
    $read_msgs->( 'res.partner', @page );
    $read_msgs->( 'account.move', sort { $a <=> $b } keys %move_owner );
    my $acts = Odoo::Ops::Pack->page( $self, model => 'mail.activity', domain => [ [ 'res_model', '=', 'res.partner' ], [ 'res_id', 'in', \@page ] ],
        fields => 'res_id,summary,note,date_deadline,user_id,activity_type_id', order => 'date_deadline, id', limit => 500 );
    my %acts;
    push @{ $acts{ $_->{res_id} } }, { activity => 0 + $_->{id}, summary => text( $_->{summary} ), note => Odoo::Pack::Credit::Common::plain( $_->{note} ), due => Odoo::Pack::Credit::Common::day( $_->{date_deadline} ),
        user => id_of( $_->{user_id} ), user_name => text( $_->{user_id_name} ), type => text( $_->{activity_type_id_name} ) } for @{ $acts->{rows} };

    for my $p (@page) {
        my $e = $by{$p};
        my $r = $pname{$p} // {};
        my @m = sort { $b->{message} <=> $a->{message} } @{ $msgs{$p} // [] };
        my @sent = grep { $_->{kind} =~ /\A(?:reminder|statement)\z/ && ( !%named || $named{ $_->{template} } ) } @m;
        my %seen;
        my @per_template = grep { !$seen{ $_->{template} }++ } @sent;
        my @notes = grep { $_->{kind} !~ /\A(?:reminder|statement)\z/ } @m;
        splice @notes, $max_notes if @notes > $max_notes;
        my %by_cur;
        for my $l ( @{ $e->{lines} } ) { $by_cur{ id_of( $l->{currency_id} ) // 0 } += num( $l->{amount_residual_currency} ) }
        my $cn = currencies( $self, grep { $_ } keys %by_cur );
        push @{ $answer->{rows} }, {
            partner => 0 + $p, name => text( $r->{name} ), email => text( $r->{email} ), balance => round( num( $r->{credit} ), $co->{places} ),
            overdue_total => $e->{total}, oldest_due => $e->{oldest}, days_past_due => Odoo::Pack::Credit::Common::days_between( $e->{oldest}, $as_at ),
            overdue_count => scalar @{ $e->{lines} }, unapplied_credit => $credit{$p} // 0,
            currencies => [ map { +{ currency => $cn->{$_}{name} // '', overdue => round( $by_cur{$_}, $cn->{$_}{places} // 2 ) } } sort { ( $cn->{$a}{name} // '' ) cmp( $cn->{$b}{name} // '' ) } keys %by_cur ],
            last_sent => $sent[0] ? { map { $_ => $sent[0]{$_} } qw(kind date template template_name by by_name message) } : undef,
            sent => [ map { my $s = $_; +{ map { $_ => $s->{$_} } qw(kind date template template_name by by_name message) } } @per_template ],
            notes => [ map { +{ %$_ } } @notes ], activities => $acts{$p} // [],
            ( $self->param('with_items') ? ( items => $items_by_partner{$p} // [] ) : () ),
        };
    }
    return $answer;
}

1;
