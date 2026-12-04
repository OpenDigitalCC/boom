package Odoo::Pack::Shop::Signup;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Digest::SHA ();
use JSON::PP ();
use Odoo::Error;
use Odoo::Pack::Shop::Common;

=head1 NAME

Odoo::Pack::Shop::Signup - shop.signup: a visitor makes an account by a link Odoo mails to their address

=head1 DESCRIPTION

The visitor gives a name and an email address. Odoo makes a portal customer for them the way it makes a b2c customer: a new
partner (never a child of another, no fiscal position of its own, the public pricelist) and, through the portal wizard
C<core.user> uses, a portal user whose login is the address; the wizard sends Odoo's own invitation mail. An address that already
has an account gets Odoo's own invitation mail again (the portal wizard's C<action_invite_again>: a link to set a password) and no new account. The service login may not run C<res.users> C<action_reset_password> (it writes the partner's signup token, which only Access Rights may), so the reset is the wizard's re-invite; an internal user (not a portal one) is sent nothing. Both answer the same: the plan is one
change whatever the address is, and its result says only that a link was sent, so the answer never says whether the address was
known. At most one mail is sent to an address in 10 minutes; a second request inside that time gets the same answer and sends nothing.
The bound is kept in the cache directory (one small file named by a digest of the instance and the address) and in the process's
memory, never in Odoo. The answer also carries C<valid_hours>, the shorter of Odoo's two link validities (the same whatever the address). The new partner carries the website (C<website_id>), so Odoo builds the mailed link from the website's domain. See F<packs/shop/README> for why the portal wizard serves and what the mailed link opens.

=cut

sub op_name ($class) { 'shop.signup' }
sub summary ($class) { 'A visitor makes an account: Odoo mails a link to the address given (an address with an account gets a reset link)' }
sub acts_for ($class) { 1 }
sub params ($class) {
    return {
        name       => { type => 'str', required => 1, help => 'the visitor\'s name' },
        email      => { type => 'str', required => 1, help => 'the address Odoo mails the link to; it is the login' },
        return_url => { type => 'str', required => 1, help => 'the shop page the mailed link is meant to open: its host must be the website\'s own domain (or the site\'s configured base)' },
        website    => { type => 'int', help => 'the website; default the first' },
    };
}
sub read_scope ($class) {
    Odoo::Pack::Shop::Common->scope( { website => [ 'read', 'search_read' ], 'res.users' => [ 'search', 'search_read', 'read' ], 'portal.wizard.user' => ['search_read'], 'sale.order' => ['onchange'], 'ir.config_parameter' => ['get_param'] } );
}
sub write_scope ($class) {
    return { 'res.partner' => ['create'], 'portal.wizard' => ['create'], 'portal.wizard.user' => [ 'write', 'action_grant_access', 'action_invite_again' ] };
}
sub buckets ($class) {
    return [ { name => 'signup', meaning => 'Odoo mails a link to the address: an invitation for a new account, a reset link for one that exists (the plan does not say which)' } ];
}

# the one bound: an address is mailed at most once in this many seconds
my $WINDOW = 600;
my %LAST;    # the process's own memory of it, for a config that keeps no cache directory

sub _name ($v) {
    $v = '' if !defined $v || ref $v;
    $v =~ s/\A\s+|\s+\z//g;
    $v =~ s/\s+/ /g;
    return $v;
}

sub _email ($v) {
    $v = '' if !defined $v || ref $v;
    $v =~ s/\A\s+|\s+\z//g;
    return $v;
}

# the host of an http(s) URL, lower case; undef for anything that is not a plain one (no spaces, no userinfo, no backslash)
sub _host ($url) {
    return undef if !defined $url || ref $url || $url =~ /[\s\x00-\x1f\\]/;
    my ($auth) = $url =~ m{\Ahttps?://([^/?#]*)(?:[/?#]|\z)}i or return undef;
    return undef if $auth eq '' || $auth =~ /\@/;
    my ($h) = lc($auth) =~ m{\A([a-z0-9][a-z0-9.-]*|\[[0-9a-f:]+\])(?::\d+)?\z} or return undef;
    return $h;
}

sub plan ($self) {
    my $C = 'Odoo::Pack::Shop::Common';
    $C->need($self);
    my $name  = _name( $self->param('name') );
    my $email = _email( $self->param('email') );
    Odoo::Error->throw( kind => 'usage', message => 'shop.signup: name is missing or not a name', fix => 'give the visitor\'s name, up to 128 characters' )
        if !length $name || length $name > 128 || $name =~ /[\x00-\x1f\x7f<>]/;
    Odoo::Error->throw( kind => 'usage', message => 'shop.signup: email is missing or not an email address', fix => 'give one address, such as someone@example.com' )
        if length $email > 254 || $email !~ /\A[^@\s<>",;:\\()\[\]]+\@[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+\z/;
    my $web = $C->website($self);
    # the link is meant for a page of the shop itself: the website's own domain, else (a lab site, which has none) the base the config names
    my ($w) = @{ $self->service_client->model('website')->read( [ $web->{id} ], ['domain'] ) };
    my $dom = $w ? Odoo::Pack::Shop::Common::text( $w->{domain} ) : '';
    my $want = _host( length $dom ? ( $dom =~ m{\Ahttps?://}i ? $dom : "https://$dom" ) : $self->ctx->config->get('url') );
    my $got  = _host( $self->param('return_url') );
    Odoo::Error->throw( kind => 'refused', code => 'return-url', message => 'shop.signup: return_url is not a page of this shop',
        fix => 'give a page on the website\'s own domain' ) if !defined $got || !defined $want || $got ne $want;
    my $plan = $self->new_plan;
    $plan->add( bucket => 'signup', action => 'custom', kind => 'signup', handler => 'shop.signup', model => 'res.partner', key => 'signup',
        vals => { name => $name, email => $email, website_id => $web->{id}, pricelist_id => Odoo::Pack::Shop::Common->public_pricelist($self) },
        calls => [ [ 'res.users', 'search_read' ], [ 'res.users', 'search' ], [ 'res.partner', 'create' ], [ 'portal.wizard', 'create' ],
            [ 'portal.wizard.user', 'search_read' ], [ 'portal.wizard.user', 'write' ], [ 'portal.wizard.user', 'action_grant_access' ], [ 'portal.wizard.user', 'action_invite_again' ], [ 'res.users', 'read' ], [ 'ir.config_parameter', 'get_param' ] ],
        line => "send the link Odoo mails to $email to make or open the account of $name (an invitation for a new address, a reset for one that has an account; at most one mail an address in 10 minutes)" );
    return $plan;
}

# What the answer is whatever happened: Odoo mailed a link, or the address was mailed a moment ago. valid_hours is how long the link
# lives: the shorter of Odoo's two settings, the same for a new address (signup) and a known one (reset).
sub _answer ($client) {
    return { accepted => JSON::PP::true, says => 'we have sent a link to that address', valid_hours => Odoo::Pack::Shop::Common->valid_hours($client) };
}

sub _file ($ctx, $email) {
    my $cfg = $ctx->config;
    return 'shop-signup-' . substr( Digest::SHA::sha256_hex( join "\0", map { $cfg->get($_) // '' } qw(url db) ), 0, 8 ) . '-' . substr( Digest::SHA::sha256_hex( lc $email ), 0, 24 ) . '.json';
}

# true when the address may be mailed now, and the time is kept; false inside the window
sub _may_mail ($ctx, $email) {
    my $now   = $ctx->now;
    my $file  = _file( $ctx, $email );
    my $cache = eval { $ctx->cache };
    my $at    = $LAST{$file};
    if ($cache) {
        my $k = eval { $cache->recall($file) };
        $at = $k->{at} if ref $k eq 'HASH' && defined $k->{at} && $k->{at} =~ /\A\d+\z/ && ( !defined $at || $k->{at} > $at );
    }
    return 0 if defined $at && $now >= $at && $now - $at < $WINDOW;
    $LAST{$file} = $now;
    delete $LAST{$_} for grep { $LAST{$_} < $now - $WINDOW } keys %LAST;
    eval { $cache->keep( $file, { at => $now } ) } if $cache;
    return 1;
}

sub wants_ctx ($class) { 1 }

sub apply_custom ($class, $client, $c, $ctx = undef) {
    my $v = $c->{vals};
    my $answer = _answer($client);
    return { after => undef, returned => $answer } if $ctx && !_may_mail( $ctx, $v->{email} );
    my $C = 'Odoo::Pack::Shop::Common';
    my $acct = $C->account_of( $client, $v->{email} );
    if ($acct) {
        # an address with an account: Odoo's own reset mail, no new account (an archived account is left alone, as Odoo's own reset leaves it)
        # (a site with no outgoing mail makes Odoo's call fail, which a new address's invitation does not: the failure is not allowed to tell the two apart)
        eval { $C->invite_again( $client, $acct ); 1 } if $acct->{active} && $acct->{share};
        return { after => undef, returned => $answer };
    }
    # a consumer, as Odoo's b2c signup makes one: a partner of its own (no parent), the public pricelist (the public user's), no fiscal position
    # the website is on the partner: Odoo builds a mailed link from the partner's website domain, else web.base.url
    my $pid = $client->model('res.partner')->create( { name => $v->{name}, email => $v->{email}, type => 'contact', is_company => JSON::PP::false,
        ( $v->{website_id} ? ( website_id => $v->{website_id} ) : () ),
        ( $v->{pricelist_id} ? ( property_product_pricelist => $v->{pricelist_id} ) : () ) } );
    $C->grant_portal( $client, $pid, $v->{email} );
    return { after => undef, returned => $answer };
}

1;
