package Odoo::Ops::Quiet;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use Exporter 'import';
use JSON::PP ();

our @EXPORT_OK = qw(quiet_context);

=head1 NAME

Odoo::Ops::Quiet - the one context OOM sends when a write is to be quiet

=head1 SYNOPSIS

    use Odoo::Ops::Quiet qw(quiet_context);
    $plan->add( ..., context => quiet_context() );

=head1 DESCRIPTION

C<quiet_context> returns a new hash of every flag OOM sends when the caller
wants no chatter and no mail from a create or a write:

=over

=item C<tracking_disable>, C<mail_notrack>

no tracking message for a changed field.

=item C<mail_create_nolog>

no "created" message.

=item C<mail_create_nosubscribe>

the acting user is not made a follower.

=item C<mail_auto_subscribe_no_notify>

no "You have been assigned to ..." mail to an assignee. Odoo 16, 17, 18 and 19
all read this key: C<mail.thread._message_auto_subscribe_notify> returns at once
when it is set, and on 17 to 19 so does C<project.task._task_message_auto_subscribe_notify>
(read in the OCB sources of the four series).

=back

Every site that builds a quiet context calls this sub, so the set cannot differ
between sites. A caller that needs more keys adds them to the hash it gets.

=cut

sub quiet_context () {
    my $t = JSON::PP::true;
    return {
        tracking_disable              => $t,
        mail_create_nolog             => $t,
        mail_notrack                  => $t,
        mail_create_nosubscribe       => $t,
        mail_auto_subscribe_no_notify => $t,
    };
}

1;
