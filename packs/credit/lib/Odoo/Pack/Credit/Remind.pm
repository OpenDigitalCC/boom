package Odoo::Pack::Credit::Remind;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use JSON::PP ();
use Odoo::Error;
use Odoo::Ops::Pack;
use Odoo::Pack::Credit::Common qw(text id_of date add_days ids boolean open_items scope need);
use Odoo::Pack::Credit::Send;

=head1 NAME

Odoo::Pack::Credit::Remind - credit.remind: send a reminder to customers with a template, the overdue invoices attached or not

=head1 DESCRIPTION

For each customer, the caller's own C<mail.template> on C<res.partner> is sent through Odoo's composer (C<core.mail>), as
the login, with the PDFs of the customer's overdue invoices attached when asked. The plan is the dry run: it shows each
rendered mail (subject, recipients, attachments, the text) and the line that will be logged in the customer's chatter,
where C<credit.followup> reads it as the last reminder. The pack never chooses who is reminded: the caller names the
customers, in a list or in rows. See F<packs/credit/README.md>.

=cut

sub op_name ($class) { 'credit.remind' }
sub summary ($class) { 'Send a reminder to customers with a mail template, the overdue invoices\' PDFs attached or not; each mail is previewed in the plan and logged in the chatter' }
sub params ($class) {
    return {
        partner        => { type => 'int',  help => 'one customer (res.partner id)' },
        partners       => { type => 'list', help => 'customers (res.partner ids)' },
        template       => { type => 'str',  help => 'the reminder: a mail.template made for res.partner, xml id or id' },
        attach         => { type => 'bool', default => 0, help => 'attach the PDFs of the customer\'s overdue invoices' },
        invoices       => { type => 'list', help => 'attach these invoices (account.move ids) instead of the overdue ones' },
        invoice_report => { type => 'str',  default => 'account.account_invoices', help => 'the report the invoices are printed with: report_name or xml id' },
        report_source  => { type => 'str',  default => 'auto', help => 'where the PDFs come from: render (needs a web session), attachment (the stored copy) or auto' },
        as_at          => { type => 'str',  help => 'overdue as at this date, YYYY-MM-DD (default today); picks the invoices to attach' },
        min_days       => { type => 'int',  default => 1, help => 'an invoice to attach is at least this many days past due' },
        also           => { type => 'list', help => 'extra recipients (res.partner ids) beside the ones the template names' },
        rows           => { type => 'path', help => 'rows file (.jsonl, .json, .csv): partner, template, attach, invoices, also, as_at, min_days per customer; the parameters above are the defaults' },
        items          => { type => 'json', help => 'rows in a program: a list of maps as in a rows file' },
    };
}
sub buckets ($class) {
    return [
        { name => 'mail', meaning => 'the template is rendered for the customer and sent through Odoo\'s composer; the plan shows the mail' },
        { name => 'log',  meaning => 'a support line: the reminder is logged in the customer\'s chatter once it is sent' },
    ];
}
sub holds ($class) {
    return [
        { name => 'unknown-record',    meaning => 'no customer has that id' },
        { name => 'unknown-template',  meaning => 'no mail template has that id or xml id' },
        { name => 'template-model',    meaning => 'the template is made for another model than res.partner' },
        { name => 'unknown-report',    meaning => 'no report has that name or xml id' },
        { name => 'unknown-partner',   meaning => 'an extra recipient is no res.partner' },
        { name => 'no-recipient',      meaning => 'the template names no recipient for the customer and no extra recipient was given' },
        { name => 'nothing-to-attach', meaning => 'attach was asked and the customer has no overdue invoice to attach' },
        { name => 'invalid',           meaning => 'the row is malformed' },
    ];
}
sub read_scope ($class) { Odoo::Pack::Credit::Send::scope_read() }
sub write_scope ($class) { Odoo::Pack::Credit::Send::scope_write() }

sub plan ($self) {
    my $who = $self->op_name;
    my $source = $self->param('report_source');
    Odoo::Error->throw( kind => 'usage', message => "$who: report_source is render, attachment or auto, not '$source'" ) if $source !~ /\A(?:render|attachment|auto)\z/;
    my @rows = Odoo::Pack::Credit::Send::rows_of( $self, qw(template attach invoices invoice_report report_source as_at min_days also) );
    my $plan = $self->new_plan( input_count => 0 );
    my $n = 0;
    for my $row (@rows) {
        my $as_at = date( $who, 'as_at', $row->{as_at} );
        my $pid = $row->{partner};
        my @reports;
        if ( boolean( $row->{attach} ) && defined $pid && $pid =~ /\A[1-9]\d*\z/ ) {
            my @inv = defined $row->{invoices} && length( ref $row->{invoices} ? join( ',', @{ $row->{invoices} } ) : $row->{invoices} ) ? ids( $who, 'invoices', $row->{invoices} ) : $self->_overdue_invoices( $pid, $as_at, $row->{min_days} // 1 );
            if ( !@inv ) {
                $plan->add( bucket => 'nothing-to-attach', action => 'hold', key => "partner:$pid", reason => "$who: res.partner $pid has no overdue invoice to attach as at $as_at" );
                $n++;
                next;
            }
            @reports = map { "$row->{invoice_report}:$_" } @inv;
            $row->{log} = 'A reminder was sent with the invoices ' . join( ', ', @inv ) . ' attached.';
        }
        $n += Odoo::Pack::Credit::Send::mail_row( $self, $plan, $row, kind => 'reminder', reports => \@reports, report_source => ( $row->{report_source} // $source ), log => $row->{log} );
    }
    $plan->set_input_count($n);
    return $plan;
}

# the customer's invoices that have an item past due as at a date (at least min_days)
sub _overdue_invoices ( $self, $pid, $as_at, $min_days ) {
    my $lines = $self->client->model('account.move.line')->search_read(
        [ open_items( $as_at, $pid ), [ 'amount_residual', '>', 0 ], [ 'date_maturity', '<=', add_days( $as_at, -$min_days ) ], [ 'move_id.move_type', '=', 'out_invoice' ] ],
        ['move_id'], order => 'date_maturity, id' );
    my %seen;
    return grep { !$seen{$_}++ } map { id_of( $_->{move_id} ) } @$lines;
}

1;
