package Odoo::Pack::CrmPage::Create;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::CrmPage::Text;

=head1 NAME

Odoo::Pack::CrmPage::Create - crm-page.create: one new lead from plain fields

=head1 DESCRIPTION

One lead as a form collects it (an event lead form, a "new lead" page). It
lands as an opportunity, with a starting probability of 10, so it shows on the
pipeline. Plans one C<create>; the page's binding applies it. Held C<empty>
when nothing names the lead.

=cut

sub op_name ($class) { 'crm-page.create' }
sub summary ($class) { 'Create one CRM lead from plain fields' }
sub params ($class) {
    return {
        name        => { type => 'str', help => 'the lead title; default "<company or contact> - <source>"' },
        contact     => { type => 'str', help => 'the person' },
        company     => { type => 'str', help => 'their organisation' },
        email       => { type => 'str', help => 'email address' },
        phone       => { type => 'str', help => 'telephone' },
        website     => { type => 'str', help => 'web address' },
        notes       => { type => 'str', help => 'free text: what they are interested in' },
        source      => { type => 'str', help => 'where the lead came from, e.g. "Spring Expo 2026"' },
        kind        => { type => 'str', default => 'opportunity', help => 'lead or opportunity' },
    };
}
sub read_scope  ($class) { { 'crm.lead' => ['search_read'] } }
sub write_scope ($class) { { 'crm.lead' => ['create'] } }
sub buckets ($class) { [ { name => 'create', meaning => 'a lead is made' } ] }
sub holds   ($class) { [ { name => 'empty', meaning => 'nothing names the lead: no title, contact, company or email' } ] }

sub plan ($self) {
    my %p = map { $_ => ( $self->param($_) // '' ) =~ s/^\s+|\s+\z//gr } qw(name contact company email phone website notes source kind);
    my $plan = $self->new_plan( input_count => 1 );
    my $who  = $p{company} || $p{contact} || $p{email};
    if ( !length $p{name} && !length $who ) {
        $plan->add( bucket => 'empty', action => 'hold', key => 'form', reason => 'no title, contact, company or email' );
        return $plan;
    }
    my $title = length $p{name} ? $p{name} : join ' - ', grep { length } $who, $p{source};
    my %vals = (
        name => $title,
        type => ( $p{kind} eq 'lead' ? 'lead' : 'opportunity' ),
        # a stated starting probability: a lead left on Odoo's automated score is re-scored by its daily cron
        probability => 10,
        ( length $p{contact} ? ( contact_name => $p{contact} ) : () ),
        ( length $p{company} ? ( partner_name => $p{company} ) : () ),
        ( length $p{email}   ? ( email_from   => $p{email} )   : () ),
        ( length $p{phone}   ? ( phone        => $p{phone} )   : () ),
        ( length $p{website} ? ( website      => $p{website} ) : () ),
        ( length( $p{notes} . $p{source} )
            ? ( description => Odoo::Pack::CrmPage::Text::to_html( join "\n\n", grep { length } $p{notes}, ( length $p{source} ? "Source: $p{source}" : () ) ) )
            : () ),
    );
    $plan->add( bucket => 'create', action => 'create', model => 'crm.lead', key => 'form', vals => \%vals, ref => 'lead' );
    return $plan;
}

1;
