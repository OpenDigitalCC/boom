package Odoo::Pack::CrmPage::Text;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

=head1 NAME

Odoo::Pack::CrmPage::Text - rows as a page draws them

=head1 DESCRIPTION

Helpers of the crm_page operations (not an operation). C<plain> turns the HTML
Odoo holds (a lead's description, a chatter body) into text, C<to_html> turns
text a person typed into HTML safe to send, and C<for_page> shapes the rows and
schema of a core read for a page: html as text, an empty text as the empty
string, a monetary field with its places.

=cut

# HTML from Odoo as plain text for display
sub plain ($html) {
    return '' if !defined $html || ref $html || $html eq '0' || $html eq '';
    my $t = "$html";
    $t =~ s{<br\s*/?>|</p>|</div>|</li>}{\n}gi;
    $t =~ s/<[^>]+>//g;
    $t =~ s/&nbsp;/ /g; $t =~ s/&lt;/</g; $t =~ s/&gt;/>/g; $t =~ s/&quot;/"/g; $t =~ s/&#39;/'/g; $t =~ s/&amp;/&/g;
    $t =~ s/[ \t]+\n/\n/g; $t =~ s/\n{3,}/\n\n/g; $t =~ s/^\s+|\s+\z//g;
    return $t;
}

# text a person typed, as safe HTML for Odoo (a note body)
sub to_html ($text) {
    my $t = $text // '';
    $t =~ s/&/&amp;/g; $t =~ s/</&lt;/g; $t =~ s/>/&gt;/g;
    $t =~ s/\r//g;
    return join '', map { '<p>' . ( s/\n/<br>/gr ) . '</p>' } grep { length } split /\n\s*\n/, $t;
}

# for_page(\@rows, \%fields): the rows and schema of a core read, changed in place and returned
sub for_page ($rows, $schema) {
    for my $k ( keys %$schema ) {
        my $d = $schema->{$k};
        my $t = $d->{type} // '';
        if ( $t eq 'html' ) {
            $d->{portable_type} = 'text';
            $_->{$k} = plain( $_->{$k} ) for @$rows;
        }
        elsif ( $t =~ /\A(?:char|text|date|datetime|selection)\z/ ) {
            $_->{$k} = '' for grep { !defined $_->{$k} || ( !ref $_->{$k} && $_->{$k} eq '0' && $t =~ /\A(?:char|text)\z/ ) } @$rows;
        }
        elsif ( ( $d->{portable_type} // '' ) eq 'decimal' && !defined $d->{places} ) {
            @$d{qw(digits places)} = ( 16, 2 );
        }
    }
    return ( $rows, $schema );
}

1;
