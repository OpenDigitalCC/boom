package Odoo::Pack::Credit::Statement;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use File::Basename ();
use JSON::PP ();
use MIME::Base64 ();
use Odoo::Error;
use Odoo::Ops::Pack;
use Odoo::Pack::Credit::Common qw(text id_of date ids boolean scope need company module_installed);
use Odoo::Pack::Credit::Send;

=head1 NAME

Odoo::Pack::Credit::Statement - credit.statement: send customers their statement as a PDF

=head1 DESCRIPTION

With OCA C<partner_statement> installed, Odoo renders the customer's outstanding statement (items open at the date, with
aging buckets) or activity statement (a date range) as a PDF: the report's own data are the options of the render, the
map the module's wizard builds from the customer and the date, and C<core.report> prints it. The PDF is attached to the
caller's C<mail.template> on C<res.partner> and sent through Odoo's composer (C<core.mail>). Without the module the pack
refuses and says so, unless the caller supplies the PDF (C<file>), which is attached as it is. The plan is the dry run:
each rendered mail with its attachment. See F<packs/credit/README.md>.

=cut

my $REPORT = { outstanding => 'partner_statement.action_print_outstanding_statement', activity => 'partner_statement.action_print_activity_statement' };

sub op_name ($class) { 'credit.statement' }
sub summary ($class) { 'Send customers their statement: partner_statement\'s outstanding or activity statement PDF, or a PDF the caller supplies, attached to a mail template' }
sub params ($class) {
    return {
        partner    => { type => 'int',  help => 'one customer (res.partner id)' },
        partners   => { type => 'list', help => 'customers (res.partner ids)' },
        template   => { type => 'str',  help => 'the mail: a mail.template made for res.partner, xml id or id' },
        kind       => { type => 'str',  default => 'outstanding', help => 'outstanding (items open at the date) or activity (a date range)' },
        as_at      => { type => 'str',  help => 'the statement date (the end of the range), YYYY-MM-DD (default today)' },
        date_start => { type => 'str',  help => 'kind activity: the start of the range, YYYY-MM-DD' },
        aging      => { type => 'str',  default => 'days', help => 'age the buckets by days or months' },
        buckets    => { type => 'bool', default => 1, help => 'show the aging buckets' },
        only_overdue => { type => 'bool', default => 0, help => 'list only the items due before the date' },
        file       => { type => 'path', help => 'a PDF the caller supplies, attached as it is instead of a rendered statement (needed when partner_statement is not installed)' },
        also       => { type => 'list', help => 'extra recipients (res.partner ids) beside the ones the template names' },
        rows       => { type => 'path', help => 'rows file (.jsonl, .json, .csv): partner, template, kind, as_at, date_start, file, also per customer; the parameters above are the defaults' },
        items      => { type => 'json', help => 'rows in a program: a list of maps as in a rows file' },
    };
}
sub buckets ($class) {
    return [
        { name => 'mail', meaning => 'the template is rendered for the customer and sent with the statement through Odoo\'s composer; the plan shows the mail' },
        { name => 'log',  meaning => 'a support line: the statement is logged in the customer\'s chatter once it is sent' },
    ];
}
sub holds ($class) {
    return [
        { name => 'unknown-record',   meaning => 'no customer has that id' },
        { name => 'unknown-template', meaning => 'no mail template has that id or xml id' },
        { name => 'template-model',   meaning => 'the template is made for another model than res.partner' },
        { name => 'unknown-partner',  meaning => 'an extra recipient is no res.partner' },
        { name => 'no-recipient',     meaning => 'the template names no recipient for the customer and no extra recipient was given' },
        { name => 'unknown-report',   meaning => 'no report has that name or xml id' },
        { name => 'invalid',          meaning => 'the row is malformed' },
    ];
}
sub read_scope ($class) { scope( Odoo::Pack::Credit::Send::scope_read(), { 'res.partner' => ['search_read'] } ) }
sub write_scope ($class) { Odoo::Pack::Credit::Send::scope_write() }

sub plan ($self) {
    my $who = $self->op_name;
    my @rows = Odoo::Pack::Credit::Send::rows_of( $self, qw(template kind as_at date_start aging buckets only_overdue file also) );
    my $have = module_installed( $self, 'partner_statement' );
    if ( !$have && grep { !defined $_->{file} || $_->{file} eq '' } @rows ) {
        Odoo::Error->throw( kind => 'refused', code => 'needs-partner-statement',
            message => "$who: this instance has no installed partner_statement module, so Odoo cannot render a statement, and no file was supplied for every customer",
            fix => 'install OCA partner_statement (account-financial-reporting), or give file: a PDF the caller made' );
    }
    my $plan = $self->new_plan( input_count => 0 );
    my $co = $have ? company($self) : undef;
    my $n = 0;
    for my $row (@rows) {
        my $pid = $row->{partner};
        my $kind = $row->{kind} // 'outstanding';
        Odoo::Error->throw( kind => 'usage', message => "$who: kind is outstanding or activity, not '$kind'" ) if $kind !~ /\A(?:outstanding|activity)\z/;
        if ( !defined $pid || $pid !~ /\A[1-9]\d*\z/ ) { $n += Odoo::Pack::Credit::Send::mail_row( $self, $plan, $row, kind => 'statement' ); next }
        my ($p) = @{ $self->client->model('res.partner')->search_read( [ [ 'id', '=', $pid ] ], ['id'], limit => 1, context => { active_test => JSON::PP::false } ) };
        if ( !$p ) { $plan->add( bucket => 'unknown-record', action => 'hold', key => "partner:$pid", reason => "$who: no res.partner has id $pid" ); $n++; next }
        my $as_at = date( $who, 'as_at', $row->{as_at} );
        my ( $doc, $log );
        if ( defined $row->{file} && length $row->{file} ) {
            $doc = _file( $who, $row->{file} );
            $log = "A statement was sent with the template, the file " . $doc->{name} . " attached.";
        }
        else {
            my $start = $row->{date_start};
            Odoo::Error->throw( kind => 'usage', message => "$who: an activity statement needs date_start" ) if $kind eq 'activity' && ( !defined $start || $start eq '' );
            date( $who, 'date_start', $start ) if defined $start && $start ne '';
            Odoo::Error->throw( kind => 'usage', message => "$who: date_start is not before the statement date" ) if $kind eq 'activity' && $start gt $as_at;
            my $aging = $row->{aging} // 'days';
            Odoo::Error->throw( kind => 'usage', message => "$who: aging is days or months, not '$aging'" ) if $aging !~ /\A(?:days|months)\z/;
            my $T = JSON::PP::true;
            my $F = JSON::PP::false;
            my %options = (
                date_end => $as_at, company_id => 0 + $co->{id}, partner_ids => [ 0 + $pid ], show_aging_buckets => ( boolean( $row->{buckets} // 1 ) ? $T : $F ),
                show_only_overdue => ( boolean( $row->{only_overdue} ) ? $T : $F ), filter_non_due_partners => $F, filter_negative_balances => $F,
                account_type => 'asset_receivable', aging_type => $aging, excluded_accounts_ids => [],
                ( $kind eq 'activity' ? ( date_start => $start, is_activity => $T ) : ( is_outstanding => $T ) ),
            );
            my $rep = Odoo::Ops::Pack->read( $self, 'core.report', report => $REPORT->{$kind}, model => 'res.partner', ids => [ 0 + $pid ], inline => 1, options => \%options );
            my $d = $rep->{rows}[0];
            $doc = { name => $d->{name}, mimetype => $d->{mimetype}, content_base64 => $d->{content_base64} };
            $log = ucfirst($kind) . " statement as at $as_at" . ( $kind eq 'activity' ? " from $start" : '' ) . " (" . $d->{pages} . " page" . ( $d->{pages} == 1 ? '' : 's' ) . ") was sent with the template.";
        }
        $n += Odoo::Pack::Credit::Send::mail_row( $self, $plan, $row, kind => 'statement', documents => [$doc], log => $log );
    }
    $plan->set_input_count($n);
    return $plan;
}

# a PDF the caller made
sub _file ( $who, $path ) {
    Odoo::Error->throw( kind => 'usage', message => "$who: cannot read $path", fix => 'check the path exists and this user can read it' ) if !-f $path || !-r _;
    open my $fh, '<:raw', $path or Odoo::Error->throw( kind => 'usage', message => "$who: cannot read $path: $!" );
    my $bytes = do { local $/; <$fh> };
    close $fh;
    Odoo::Error->throw( kind => 'usage', message => "$who: $path is not a PDF (it does not start with %PDF-)" ) if $bytes !~ /\A%PDF-/;
    return { name => File::Basename::basename($path), mimetype => 'application/pdf', content_base64 => MIME::Base64::encode_base64( $bytes, '' ) };
}

1;
