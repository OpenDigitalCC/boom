use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use lib 'lib';

use Odoo::Ops::Mailing::Plaintext;

# The port of Odoo's html2plaintext (odoo/tools/mail.py) against Odoo's own output. For each fixture
# t/data/html2plaintext/NN-name.html the files NN-name.odoo16.txt and NN-name.odoo18.txt hold what Odoo 16 and
# Odoo 18 on the local cluster put in the text part of a mail whose body_html is the fixture (read back from the mail
# catcher by t/146-mail39-live.t's capture; the line ends and the one final newline the mail transport adds are taken
# off). The port must give the same text. One fixture is a known difference, see below.

my $dir = 't/data/html2plaintext';
sub slurp ($f) { open my $fh, '<:raw', $f or die "$f: $!"; local $/; my $c = <$fh>; utf8::decode($c); return $c }

# libxml2 differs between the Odoo image and this host for the malformed construct `<![CDATA[` in HTML (the image's
# parser drops it up to the first `>`, this host's keeps it as text); the port follows the host's libxml2.
my %known_difference = ( '24-cdata-section' => 'libxml2 version: <![CDATA[ in HTML is parsed differently by the Odoo image' );

my @fixtures = sort glob "$dir/*.html";
cmp_ok( scalar @fixtures, '>=', 20, 'the fixtures are there' );
for my $html (@fixtures) {
    ( my $name = $html ) =~ s{.*/(.*)\.html\z}{$1};
    my $in = slurp($html);
    my $out = Odoo::Ops::Mailing::Plaintext::html2plaintext($in);
    for my $series ( 16, 18 ) {
        my $file = "$dir/$name.odoo$series.txt";
        if ( !-e $file ) { fail("$name: no Odoo $series output"); next }
        my $want = slurp($file);
      TODO: {
            local $TODO = $known_difference{$name} if $known_difference{$name};
            is( $out, $want, "$name: the port gives Odoo ${series}'s text" );
        }
    }
}

# a few things the fixtures show, stated outright
{
    my ( $t, $urls ) = Odoo::Ops::Mailing::Plaintext::html2plaintext('<p>Hi <a href="http://x.example/a">there</a> <img src="http://x.example/i/pic.png"></p>');
    is( $t, "Hi there [1]  pic [2]\n\n\n[1] http://x.example/a\n[2] http://x.example/i/pic.png", 'links, then images, are numbered and listed after the text' );
    is_deeply( $urls, [ 'http://x.example/a', 'http://x.example/i/pic.png' ], 'and returned in order' );
    is( Odoo::Ops::Mailing::Plaintext::html2plaintext("  \n "), '', 'a blank body is empty' );
    is( Odoo::Ops::Mailing::Plaintext::html2plaintext('<a href="http://x.example/"><b>bold</b></a>'), "None [1]*bold*\n\n[1] http://x.example/", 'a link whose first child is an element reads "None [n]", as Odoo\'s does' );
    my $nb = Odoo::Ops::Mailing::Plaintext::html2plaintext('<p>a&nbsp;b</p>');
    is( $nb, "a\x{a0}b", 'a no-break space stays a no-break space, as in Odoo' );
}

# the verdicts
{
    my $urls = [ 'https://odoo.example/unsubscribe_from_list', 'https://odoo.example/view', 'https://example.com/unsubscribe_from_list', 'https://odoo.example/r/AbC', 'https://odoo.example/unsubscribe_from_list?x=1' ];
    my $rows = Odoo::Ops::Mailing::Plaintext::text_links( $urls, base_url => 'https://odoo.example/' );
    is_deeply( [ map { $_->{verdict} } @$rows ], [qw(unsubscribe-placeholder view-placeholder ok ok unsubscribe-placeholder)], 'verdicts, with the base URL (a link to another host is ok: Odoo does not swap it)' );
    is_deeply( [ map { $_->{n} } @$rows ], [ 1 .. 5 ], 'numbered as the text numbers them' );
    like( $rows->[0]{answers}, qr/^404 on 16; on 18 a redirect/, 'a placeholder, series unknown, names both answers' );
    my $r16 = Odoo::Ops::Mailing::Plaintext::text_links( $urls, base_url => 'https://odoo.example', series => 16 );
    my $r18 = Odoo::Ops::Mailing::Plaintext::text_links( $urls, base_url => 'https://odoo.example', series => 18 );
    is( $r16->[0]{answers}, '404', '16: the unsubscribe placeholder answers 404' );
    is( $r16->[1]{answers}, '404', '16: so does the view placeholder' );
    like( $r18->[0]{answers}, qr{^301 to /mailing/my, a page that needs a login}, '18: the unsubscribe placeholder redirects to a page that needs a login' );
    like( $r18->[1]{answers}, qr/^303 to the login page/, '18: the view placeholder redirects to the login page' );
    like( Odoo::Ops::Mailing::Plaintext::warning($r16), qr/^the text part's unsubscribe and view link will 404 /, '16: the line says will 404' );
    like( Odoo::Ops::Mailing::Plaintext::warning($r18), qr/^the text part's unsubscribe and view link will not work \(Odoo 18 redirects it to a login page\) /, '18: the line says what 18 does' );
    like( $rows->[0]{fault}, qr/001-mass-mailing-text-part-unsubscribe-404/, 'and cites the fault' );
    ok( !exists $rows->[2]{answers}, 'an ok link says nothing more' );
    my $bare = Odoo::Ops::Mailing::Plaintext::text_links( [ '/unsubscribe_from_list', 'http://h.example/view', 'http://h.example/viewer' ] );
    is_deeply( [ map { $_->{verdict} } @$bare ], [qw(unsubscribe-placeholder view-placeholder ok)], 'without a base URL the path alone decides' );
    like( Odoo::Ops::Mailing::Plaintext::warning($rows), qr/^the text part's unsubscribe and view link will not work \(404 on 16, a redirect to a login page on 18\) .*HTML part and the List-Unsubscribe header work; see Odoo fault 001/, 'one warning line names both' );
    is( Odoo::Ops::Mailing::Plaintext::warning( [ grep { $_->{verdict} eq 'ok' } @$rows ] ), undef, 'and none when every link is ok' );
    is( scalar @{ Odoo::Ops::Mailing::Plaintext::placeholders($rows) }, 3, 'placeholders picks the three' );
}

done_testing;
