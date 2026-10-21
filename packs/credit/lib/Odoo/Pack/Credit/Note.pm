package Odoo::Pack::Credit::Note;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use JSON::PP ();
use Odoo::Error;
use Odoo::Ops::Pack;
use Odoo::Pack::Credit::Common qw(text num id_of round date html template note_subtype company);

=head1 NAME

Odoo::Pack::Credit::Note - credit.note: log a note, a call or a promise to pay, and schedule an activity

=head1 DESCRIPTION

An internal note in the chatter of a customer (or of one of their invoices), as the login: a note, a call made, or a
promise to pay with a date and an amount. The subject says which (C<Credit note>, C<Credit call>, C<Credit promise: 500.00
USD by 2026-11-01>), which is how C<credit.followup> reads it back. With C<activity_due> an activity is scheduled on the
customer as well. Nothing is sent. The note is a C<mail.message> created directly, as the CRM pack's note is, because
posting through the customer's C<message_post> needs a sender with an address. See F<packs/credit/README.md>.

=cut

sub op_name ($class) { 'credit.note' }
sub summary ($class) { 'Log a note, a call or a promise to pay on a customer (or one of their invoices) and optionally schedule an activity; credit.followup reads them back' }
sub params ($class) {
    return {
        partner          => { type => 'int', required => 1, help => 'the customer (res.partner id)' },
        note             => { type => 'str', help => 'the text of the note' },
        kind             => { type => 'str', default => 'note', help => 'note, call or promise' },
        promise_date     => { type => 'str', help => 'kind promise: the date the customer promised to pay, YYYY-MM-DD' },
        promise_amount   => { type => 'str', help => 'kind promise: the amount promised, a number' },
        promise_currency => { type => 'str', help => 'kind promise: the currency code (default the company\'s)' },
        invoice          => { type => 'int', help => 'log it on this invoice (account.move id) of the customer instead of on the customer' },
        activity_due     => { type => 'str', help => 'schedule an activity on the customer, due this date, YYYY-MM-DD' },
        activity_summary => { type => 'str', help => 'the activity\'s summary (default the first line of the note)' },
        activity_type    => { type => 'str', default => 'mail.mail_activity_data_todo', help => 'the activity type: an xml id or an id' },
        activity_user    => { type => 'int', help => 'the user (res.users id) the activity is for (default the login)' },
    };
}
sub buckets ($class) {
    return [
        { name => 'note',     meaning => 'the note is logged in the chatter' },
        { name => 'activity', meaning => 'the activity is scheduled on the customer' },
    ];
}
sub holds ($class) {
    return [
        { name => 'unknown-partner',   meaning => 'no customer has that id' },
        { name => 'unknown-invoice',   meaning => 'no invoice has that id, or it is not this customer\'s' },
        { name => 'empty',             meaning => 'there is no note and no activity to make' },
        { name => 'unknown-activity-type', meaning => 'no activity type has that xml id or id' },
    ];
}
sub read_scope ($class) {
    return {
        'res.partner' => [ 'search_read', 'read' ], 'account.move' => [ 'search_read', 'read' ], 'ir.model.data' => ['search_read'], 'ir.model' => ['search_read'],
        'mail.activity.type' => ['search_read'], 'res.users' => [ 'read', 'search_read' ], 'res.company' => [ 'read', 'search_read' ], 'res.currency' => ['search_read'],
    };
}
sub write_scope ($class) { { 'mail.message' => ['create'], 'mail.activity' => ['create'] } }

sub plan ($self) {
    my $who = $self->op_name;
    my $pid = $self->param('partner');
    my $kind = $self->param('kind');
    Odoo::Error->throw( kind => 'usage', message => "$who: kind is note, call or promise, not '$kind'" ) if $kind !~ /\A(?:note|call|promise)\z/;
    my $note = $self->param('note') // '';
    my $plan = $self->new_plan( input_count => 1 );
    my ( $subject, $text ) = ( 'Credit ' . $kind, $note );
    if ( $kind eq 'promise' ) {
        my $when = $self->param('promise_date');
        my $amt = $self->param('promise_amount');
        Odoo::Error->throw( kind => 'usage', message => "$who: a promise names promise_date and promise_amount" ) if !defined $when || !defined $amt;
        date( $who, 'promise_date', $when );
        Odoo::Error->throw( kind => 'usage', message => "$who: promise_amount is a positive number, got '$amt'" ) if $amt !~ /\A\d+(?:\.\d+)?\z/ || $amt == 0;
        my $cur = $self->param('promise_currency') // company($self)->{currency};
        Odoo::Error->throw( kind => 'usage', message => "$who: promise_currency is a currency code such as USD" ) if $cur !~ /\A\S+\z/;
        $subject = sprintf 'Credit promise: %.2f %s by %s', $amt, $cur, $when;
        $text = "Promise to pay " . sprintf( '%.2f', $amt ) . " $cur by $when." . ( length $note ? "\n\n$note" : '' );
    }
    my $due = $self->param('activity_due');
    date( $who, 'activity_due', $due ) if defined $due;
    my $c = $self->client;
    my ($partner) = @{ $c->model('res.partner')->search_read( [ [ 'id', '=', $pid ] ], ['id'], limit => 1, context => { active_test => JSON::PP::false } ) };
    if ( !$partner ) { $plan->add( bucket => 'unknown-partner', action => 'hold', key => "partner:$pid", reason => "$who: no res.partner has id $pid" ); return $plan }
    if ( $text !~ /\S/ && !defined $due ) { $plan->add( bucket => 'empty', action => 'hold', key => "partner:$pid", reason => "$who: there is no note and no activity to make" ); return $plan }

    my ( $model, $res ) = ( 'res.partner', $pid );
    if ( defined( my $inv = $self->param('invoice') ) ) {
        my ($m) = @{ $c->model('account.move')->search_read( [ [ 'id', '=', $inv ] ], [ 'id', 'commercial_partner_id', 'partner_id' ], limit => 1 ) };
        my $mine = $m && grep { defined && $_ == $pid } id_of( $m->{commercial_partner_id} ), id_of( $m->{partner_id} );
        if ( !$mine ) {
            $plan->add( bucket => 'unknown-invoice', action => 'hold', key => "partner:$pid", reason => "$who: no invoice $inv belongs to res.partner $pid" );
            return $plan;
        }
        ( $model, $res ) = ( 'account.move', $inv );
    }
    my $n = 0;
    if ( $text =~ /\S/ ) {
        $n++;
        $plan->add( bucket => 'note', action => 'create', model => 'mail.message', key => "$model:$res:note",
            vals => { model => $model, res_id => $res, message_type => 'comment', subtype_id => note_subtype($self), is_internal => JSON::PP::true, subject => $subject, body => html($text) },
            readback => [qw(model res_id subject)], reason => "log '$subject' in the chatter of $model $res" );
    }
    if ( defined $due ) {
        my $type = $self->param('activity_type');
        my $t = _activity_type( $c, $type );
        if ( !$t ) { $plan->add( bucket => 'unknown-activity-type', action => 'hold', key => "partner:$pid:activity", reason => "$who: no activity type '$type'" ); $n++; $plan->set_input_count($n); return $plan }
        my ($rm) = @{ $c->model('ir.model')->search_read( [ [ 'model', '=', 'res.partner' ] ], ['id'], limit => 1 ) };
        my $summary = $self->param('activity_summary') // ( $text =~ /\A([^\n]+)/ ? $1 : "Credit follow-up" );
        $n++;
        $plan->add( bucket => 'activity', action => 'create', model => 'mail.activity', key => "res.partner:$pid:activity",
            vals => { res_model_id => $rm->{id}, res_id => $pid, activity_type_id => $t, summary => substr( $summary, 0, 200 ), note => html($note), date_deadline => $due,
                user_id => $self->param('activity_user') // $c->uid },
            readback => [qw(res_id date_deadline summary)], reason => "schedule '$summary' for $due on res.partner $pid" );
    }
    $plan->set_input_count($n);
    return $plan;
}

sub _activity_type ( $c, $ref ) {
    my $m = $c->model('mail.activity.type');
    if ( $ref =~ /\A\d+\z/ ) { my ($t) = @{ $m->search_read( [ [ 'id', '=', 0 + $ref ] ], ['id'], limit => 1 ) }; return $t ? $t->{id} : undef }
    return undef if $ref !~ /\A(\w+)\.([\w.]+)\z/;
    my $d = $c->model('ir.model.data')->search_read( [ [ 'module', '=', $1 ], [ 'name', '=', $2 ], [ 'model', '=', 'mail.activity.type' ] ], ['res_id'] );
    return @$d ? $d->[0]{res_id} : undef;
}

1;
