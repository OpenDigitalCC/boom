#!/usr/bin/perl
# cache-bench.pl - measurement harness for the caching-1 spec (docs/specs/caching-1.md).
#
# Replays two named read workloads (shop, warehouse) through Odoo::Ops::Context against a live
# instance, with and without a read-through cache held in a local file store shared by processes,
# and reports timings, RPC calls, bytes, hit rates and staleness. NOTHING HERE SHIPS: the cache
# is a prototype for an options paper (docs/reviews/caching-options-2026-10.md); it is not in
# lib/ and no package carries it.
#
# The cache is a modulino so t/ can test its arithmetic and rules without a server:
#   perl scripts/cache-bench.pl --conf <ops conf> --label NAME --out DIR [options]
#
# Options (defaults in brackets):
#   --methods   none,ttl,wd,sig,sigg,sigs  which keeping-true methods to run [all six]
#   --phases    serial,conc,stale,member,mixed   [all]
#   --workloads shop,warehouse     [both]
#   --ttl N     time to live of method ttl, seconds [15]
#   --iters N   counted serial iterations of the workload [12]
#   --warm-iters N / --warm-secs N  uncounted warm-up before the counted serial / concurrent run [8 / 4]
#   --report F  print the tables of a result file F (no instance needed)
#   --levels L  concurrent callers, comma list [1,4,16]
#   --secs N    seconds per concurrency level [6]
#   --stale-secs N  length of the staleness run [30]
#   --stamp S   stamp on records the harness added [ca1-1018]
package CacheBench;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use Digest::SHA ();
use File::Path qw(make_path remove_tree);
use Getopt::Long ();
use JSON::PP ();
use POSIX ();
use Time::HiRes ();
use Time::Local ();

my $JSON = JSON::PP->new->utf8->canonical->allow_nonref;

# ---------------------------------------------------------------------------------------------
# Counters. Wrapped around the shipped modules at run time, so lib/ is untouched.
# ---------------------------------------------------------------------------------------------
our ( $RPC, $BYTES ) = ( 0, 0 );

sub install_counters () {
    require Odoo::Ops::Guard;
    require Odoo::Transport::JSONRPC;
    no warnings 'redefine';
    my $call = \&Odoo::Ops::Guard::call;
    *Odoo::Ops::Guard::call = sub {
        $RPC++ if $_[1] eq 'object';
        goto &$call;
    };
    my $dec = \&Odoo::Transport::JSONRPC::decode_response;
    *Odoo::Transport::JSONRPC::decode_response = sub {
        $BYTES += length( $_[1] // '' );
        goto &$dec;
    };
    return;
}

# ---------------------------------------------------------------------------------------------
# Statistics
# ---------------------------------------------------------------------------------------------
package CacheBench::Stats;

# median of a list (mean of the two middle values for an even count); undef for none
sub median (@v) {
    return undef if !@v;
    my @s = sort { $a <=> $b } @v;
    my $n = @s;
    return $n % 2 ? $s[ ( $n - 1 ) / 2 ] : ( $s[ $n / 2 - 1 ] + $s[ $n / 2 ] ) / 2;
}

# nearest-rank percentile (p in 1..100); undef for none
sub percentile ( $p, @v ) {
    return undef if !@v;
    my @s = sort { $a <=> $b } @v;
    my $k = POSIX::ceil( $p / 100 * @s ) - 1;
    $k = 0 if $k < 0;
    return $s[$k];
}

sub mean (@v) {
    return undef if !@v;
    my $t = 0;
    $t += $_ for @v;
    return $t / @v;
}

sub summarise (@ms) {
    return { n => scalar(@ms), median_ms => median(@ms), p95_ms => percentile( 95, @ms ), mean_ms => mean(@ms) };
}

# ---------------------------------------------------------------------------------------------
# The prototype cache
# ---------------------------------------------------------------------------------------------
package CacheBench::Cache;

use Digest::SHA ();
use File::Path qw(make_path);
use Time::HiRes ();

# method: none | ttl | wd | sig | sigg | sigs
#   sigs is sig with the signal itself kept in the shared store for signal_ttl seconds (default 2),
#   so every process in that window reuses one check: staleness is bounded by signal_ttl.
#   sigg is sig with the signal taken on a model the caller names (via =>), once per request, for
#   every read of the page: fewer calls, at the price of trusting that model to move when the
#   others do. A blind spot by construction; measured to show what the saving is worth.
# rpc:    sub($model, $method, \@args, \%kwargs) -> result (the caller's own connection)
# login:  the login the rpc runs as; part of every key, so no answer crosses logins
# dir:    the file store, shared by every process that is given the same dir
# now:    coderef, seconds (injectable)
# settle: seconds; Odoo reports write_date to the second, so an entry whose newest write_date
#         is within `settle` seconds of the fill may hide a second write in the same second and
#         is not trusted (wd, sig) until it is refilled
sub new ( $class, %a ) {
    my $self = bless {
        method => $a{method} // 'none',
        rpc    => $a{rpc},
        login  => $a{login} // die("cache needs the login it runs as\n"),
        dir    => $a{dir},
        ttl    => $a{ttl} // 10,
        now    => $a{now} // sub { Time::HiRes::time() },
        settle => $a{settle} // 2,
        signal_ttl => $a{signal_ttl} // 2,
        sigs   => {},
        stats  => { lookups => 0, hits => 0, refilled => 0, live => 0, checks => 0 },
    }, $class;
    die "unknown method $self->{method}\n" if $self->{method} !~ /\A(?:none|ttl|wd|sig|sigg|sigs|data)\z/;
    die "the file store needs a dir\n" if $self->{method} ne 'none' && !defined $self->{dir};
    return $self;
}

my %SIGNAL = map { $_ => 1 } qw(sig sigg sigs);

sub reset_stats ($self) { $self->{stats} = { lookups => 0, hits => 0, refilled => 0, live => 0, checks => 0 }; return }
sub method ($self) { $self->{method} }
sub stats  ($self) { $self->{stats} }

# one request ends and the next begins: the change signal is read again
sub begin_request ($self) { $self->{sigs} = {}; return }

sub _key ( $self, $model, $domain, $fields, $o ) {
    return Digest::SHA::sha1_hex(
        $JSON->encode( [ $self->{login}, $model, $domain, $fields, $o->{order} // '', $o->{limit} // 0 ] ) );
}

# the store is split by login, so listing or purging one login's entries never touches another's
sub _path ( $self, $key ) {
    my $d = "$self->{dir}/" . substr( Digest::SHA::sha1_hex( $self->{login} ), 0, 12 );
    make_path($d) if !-d $d;
    return "$d/$key.json";
}

sub _load ( $self, $path ) {
    open my $fh, '<:raw', $path or return undef;
    local $/;
    my $raw = <$fh>;
    close $fh;
    my $e = eval { $JSON->decode($raw) };
    return ref $e eq 'HASH' ? $e : undef;
}

# atomic: a reader in another process sees the old file or the new one, never half of one
sub _store ( $self, $path, $entry ) {
    my $tmp = "$path.$$.tmp";
    open my $fh, '>:raw', $tmp or die "cache write $tmp: $!\n";
    print {$fh} $JSON->encode($entry);
    close $fh;
    rename $tmp, $path or die "cache rename: $!\n";
    return;
}

sub _utc ($s) {
    return undef if !defined $s || $s !~ /\A(\d{4})-(\d\d)-(\d\d) (\d\d):(\d\d):(\d\d)/;
    return Time::Local::timegm( $6, $5, $4, $3, $2 - 1, $1 );
}

sub _fetch ( $self, $model, $domain, $fields, $o ) {
    return $self->{rpc}->( $model, 'search_read', [$domain], { fields => $fields, ( $o->{order} ? ( order => $o->{order} ) : () ), ( $o->{limit} ? ( limit => $o->{limit} ) : () ) } );
}

# The newest write_date and the number of rows of the model, archived ones included, so an
# archive, an unarchive, a create or an unlink all move it. Read once per request per model.
sub signal ( $self, $model ) {
    return $self->{sigs}{$model} //= do {
        my $sp = $self->{method} eq 'sigs' ? $self->_path( 'signal-' . Digest::SHA::sha1_hex($model) ) : undef;
        my $kept = $sp ? $self->_load($sp) : undef;
        if ( $kept && $self->{now}->() - $kept->{at} < $self->{signal_ttl} ) {
            $kept->{sig};
        }
        else {
            $self->{stats}{checks}++;
            my $r = $self->{rpc}->( $model, 'read_group', [ [], ['write_date:max'], [] ], { context => { active_test => \0 } } );
            my $row = $r->[0] // {};
            my $sig = join '|', $row->{write_date} // '', $row->{__count} // 0;
            $self->_store( $sp, { at => $self->{now}->(), sig => $sig } ) if $sp;
            $sig;
        }
    };
}

# A cacheable named read. Returns { rows, cached (1/0), age (seconds, undef when not cached),
# method }. A cached answer says so and how old the stored rows are.
sub read ( $self, $model, $domain, $fields, %o ) {
    my $m = $self->{method};
    my $s = $self->{stats};
    $s->{lookups}++;
    return { rows => $self->_fetch( $model, $domain, $fields, \%o ), cached => 0, age => undef, method => $m } if $m eq 'none';
    if ( $m eq 'data' ) {
        # the shipped cache (lib/Odoo/Cache/Data.pm), with max_age = the signal window the prototype's sigs used
        $self->{data} //= do { require Odoo::Cache::Data; Odoo::Cache::Data->new( dir => $self->{dir}, url => 'bench', db => 'bench', login => $self->{login}, rpc => $self->{rpc}, now => sub { time } ) };
        my $g = $self->{data}->read( model => $model, domain => $domain, fields => $fields, order => $o{order}, limit => $o{limit},
            max_age => $self->{signal_ttl}, fetch => sub { $self->_fetch( $model, $domain, $fields, \%o ) } );
        $g->{cached} ? $s->{hits}++ : $s->{refilled}++;
        return { rows => $g->{rows}, cached => $g->{cached}, age => $g->{age}, method => $m };
    }

    my $path  = $self->_path( $self->_key( $model, $domain, $fields, \%o ) );
    my $entry = $self->_load($path);
    my $now   = $self->{now}->();

    if ($entry) {
        if ( $m eq 'ttl' && $now - $entry->{stored} < $self->{ttl} ) {
            $s->{hits}++;
            return { rows => $entry->{rows}, cached => 1, age => $now - $entry->{stored}, method => $m };
        }
        if ( $SIGNAL{$m} ) {
            my $sig = $self->signal( $m eq 'sigg' ? ( $o{via} // $model ) : $model );
            if ( $entry->{sig} eq $sig && $self->_settled($entry) ) {
                $s->{hits}++;
                return { rows => $entry->{rows}, cached => 1, age => $now - $entry->{stored}, method => $m };
            }
        }
        if ( $m eq 'wd' ) {
            $s->{checks}++;
            my $cur = $self->_fetch( $model, $domain, ['write_date'], \%o );
            my %have = map { $_->{id} => $entry->{wd}{ $_->{id} } } @$cur;
            my @changed = grep { !defined $have{ $_->{id} } || $have{ $_->{id} } ne $_->{write_date} } @$cur;
            if ( $self->_settled($entry) && !@changed ) {
                my %row = map { $_->{id} => $_ } @{ $entry->{rows} };
                my @rows = map { $row{ $_->{id} } } @$cur;
                $s->{hits}++;
                return { rows => \@rows, cached => 1, age => $now - $entry->{stored}, method => $m };
            }
            if ( $self->_settled($entry) ) {
                # re-read only what changed or is new; rows that left the domain are dropped
                my $fresh = $self->{rpc}->( $model, 'read', [ [ map { $_->{id} } @changed ], $fields ], {} );
                my %row = ( ( map { $_->{id} => $_ } @{ $entry->{rows} } ), ( map { $_->{id} => $_ } @$fresh ) );
                my @rows = map { $row{ $_->{id} } } @$cur;
                my $wd = { map { $_->{id} => $_->{write_date} } @$cur };
                $self->_store( $path, { stored => $now, rows => \@rows, wd => $wd, newest => $self->_newest( [ values %$wd ] ) } );
                $s->{refilled}++;
                return { rows => \@rows, cached => 0, age => undef, method => $m, reused => @rows - @changed };
            }
        }
    }

    # miss: fill. The signal is read before the rows, so a write between the two makes the next
    # request refill (a spurious refill) and can never leave stale rows under a new signal.
    my $sig = $SIGNAL{$m} ? $self->signal( $m eq 'sigg' ? ( $o{via} // $model ) : $model ) : undef;
    my $wd0 = $m eq 'wd' ? $self->_fetch( $model, $domain, ['write_date'], \%o ) : undef;
    my $rows = $self->_fetch( $model, $domain, $fields, \%o );
    my $new = { stored => $self->{now}->(), rows => $rows };
    if ( $SIGNAL{$m} ) {
        $new->{sig} = $sig;
        ( my $nw = $sig ) =~ s/\|.*//;
        $new->{newest} = $nw;
    }
    if ( $m eq 'wd' ) {
        # write_dates are read before the rows: a write between the two leaves the rows newer
        # than their recorded write_dates, so the next check refreshes them (never stale)
        $new->{wd}     = { map { $_->{id} => $_->{write_date} } @$wd0 };
        $new->{newest} = $self->_newest( [ values %{ $new->{wd} } ] );
    }
    $self->_store( $path, $new );
    $s->{refilled}++;
    return { rows => $rows, cached => 0, age => undef, method => $m };
}

sub _newest ( $self, $dates ) {
    my ($max) = sort { $b cmp $a } grep { defined } @$dates;
    return $max;
}

# trusted only when its newest write_date is older than the settle window at fill time
sub _settled ( $self, $entry ) {
    return 1 if !defined $entry->{newest} || $entry->{newest} eq '';
    my $w = _utc( $entry->{newest} ) // return 0;
    return ( $entry->{stored} - $w ) >= $self->{settle} ? 1 : 0;
}

# A read of live data (stock, reservations, order state): never stored, never served from store,
# in every method.
sub live ( $self, $model, $domain, $fields, %o ) {
    $self->{stats}{live}++;
    return { rows => $self->_fetch( $model, $domain, $fields, \%o ), cached => 0, age => undef, method => 'live' };
}

# ---------------------------------------------------------------------------------------------
# Workloads: pages of named reads. A read does its calls through the cache object, naming each
# part cacheable (read) or live. $env holds what the instance has (ids, names to look up).
# ---------------------------------------------------------------------------------------------
package CacheBench::Workloads;

sub pick ( $list, $skew = 2 ) { return $list->[ int( @$list * rand()**$skew ) ] }

sub shop () {
    return {
        name  => 'shop',
        pages => [
            { name => 'category',  reads => [qw(product_list taxes)] },
            { name => 'product',   reads => [qw(product_detail stock_availability)] },
            { name => 'checkout',  reads => [qw(countries_states taxes)] },
        ],
        reads => {
            product_list => sub ( $c, $env ) {
                my $cat = pick( $env->{categories} );
                $c->read( 'product.template', [ [ 'categ_id', '=', $cat ], [ 'sale_ok', '=', 1 ] ],
                    [qw(name list_price currency_id categ_id taxes_id uom_id default_code description_sale)], order => 'name', limit => 60 );
            },
            product_detail => sub ( $c, $env ) {
                my $t = pick( $env->{templates}, 3 );
                my $r = $c->read( 'product.template', [ [ 'id', '=', $t ] ],
                    [qw(name list_price description_sale categ_id attribute_line_ids optional_product_ids product_variant_ids taxes_id uom_id)] );
                $c->read( 'product.template.attribute.line', [ [ 'product_tmpl_id', '=', $t ] ], [qw(attribute_id value_ids)], via => 'product.template' );
                $c->read( 'product.product', [ [ 'product_tmpl_id', '=', $t ] ], [qw(display_name lst_price default_code product_template_variant_value_ids)], via => 'product.template' );
                $c->read( 'product.template.attribute.value', [ [ 'product_tmpl_id', '=', $t ] ], [qw(name attribute_id price_extra)], via => 'product.template' );
                my $opt = $r->{rows}[0] ? $r->{rows}[0]{optional_product_ids} : [];
                $c->read( 'product.template', [ [ 'id', 'in', $opt ] ], [qw(name list_price)], via => 'product.template' ) if @{ $opt || [] };
            },
            countries_states => sub ( $c, $env ) {
                $c->read( 'res.country', [], [qw(name code state_required phone_code)], order => 'name' );
                $c->read( 'res.country.state', [ [ 'country_id', '=', pick( $env->{country_ids}, 1 ) ] ], [qw(name code)], order => 'name' );
            },
            taxes => sub ( $c, $env ) {
                $c->read( 'account.tax', [ [ 'type_tax_use', '=', 'sale' ] ], [qw(name amount amount_type price_include tax_group_id)] );
            },
            stock_availability => sub ( $c, $env ) {
                $c->live( 'product.product', [ [ 'id', 'in', [ pick( $env->{stock_variants}, 1 ) ] ] ], [qw(display_name qty_available virtual_available free_qty)] );
            },
        },
    };
}

sub warehouse () {
    return {
        name  => 'warehouse',
        pages => [
            { name => 'lot_scan',     reads => [qw(lot_by_name)] },
            { name => 'package_scan', reads => [qw(package_contents)] },
            { name => 'picking',      reads => [qw(picking_detail internal_locations)] },
        ],
        reads => {
            lot_by_name => sub ( $c, $env ) {
                my $r = $c->read( 'stock.lot', [ [ 'name', '=', pick( $env->{lot_names}, 1 ) ] ], [qw(name product_id ref note company_id)] );
                my $id = $r->{rows}[0] ? $r->{rows}[0]{id} : 0;
                $c->live( 'stock.quant', [ [ 'lot_id', '=', $id ] ], [qw(product_id location_id quantity reserved_quantity package_id)] );
            },
            package_contents => sub ( $c, $env ) {
                my $r = $c->read( 'stock.quant.package', [ [ 'name', '=', pick( $env->{package_names}, 1 ) ] ], [qw(name package_type_id company_id)] );
                my $id = $r->{rows}[0] ? $r->{rows}[0]{id} : 0;
                $c->live( 'stock.quant', [ [ 'package_id', '=', $id ] ], [qw(product_id lot_id location_id quantity reserved_quantity)] );
            },
            internal_locations => sub ( $c, $env ) {
                $c->read( 'stock.location', [ [ 'usage', '=', 'internal' ] ], [qw(complete_name barcode usage location_id)] );
            },
            picking_detail => sub ( $c, $env ) {
                my $p = $c->live( 'stock.picking', [ [ 'name', '=', pick( $env->{picking_names}, 1 ) ] ],
                    [qw(name state partner_id location_id location_dest_id scheduled_date picking_type_id)] );
                my $id = $p->{rows}[0] ? $p->{rows}[0]{id} : 0;
                $c->live( 'stock.move', [ [ 'picking_id', '=', $id ] ], [qw(product_id product_uom_qty quantity state)] );
                $c->live( 'stock.move.line', [ [ 'picking_id', '=', $id ] ], [qw(product_id lot_id quantity package_id result_package_id location_id location_dest_id)] );
            },
        },
    };
}

sub by_name ($name) {
    return $name eq 'shop' ? shop() : $name eq 'warehouse' ? warehouse() : die "no workload $name\n";
}

# every model and method the workloads and the writer use; the guard refuses anything else
sub scope () {
    my %m;
    $m{$_} = [qw(search_read read read_group)] for
        qw(product.template product.product product.template.attribute.line product.template.attribute.value
        res.country res.country.state account.tax stock.lot stock.quant stock.quant.package stock.location
        stock.picking stock.move stock.move.line product.category);
    push @{ $m{'product.template'} }, qw(write create unlink search search_count);
    return \%m;
}

# ---------------------------------------------------------------------------------------------
# Runner (needs a live instance)
# ---------------------------------------------------------------------------------------------
package CacheBench::Run;

use Time::HiRes ();
use File::Path qw(make_path remove_tree);

sub open_ctx ($conf) {
    require Odoo::Ops::Config;
    require Odoo::Ops::Context;
    my $ctx = Odoo::Ops::Context->new( config => Odoo::Ops::Config->load($conf) );
    $ctx->client->uid;    # authenticate once, outside every timing
    return $ctx;
}

# a Cache over a fresh connection, calls made inside the scope the workloads need
sub cache_for ( $ctx, $method, $dir, %o ) {
    my $c = $ctx->client;
    my $rpc = sub ( $model, $m, $args, $kw ) {
        return $ctx->guard->with_scope( CacheBench::Workloads::scope(), 'ca1.cache-bench', sub { $c->execute_kw( $model, $m, $args, $kw ) } );
    };
    return CacheBench::Cache->new( method => $method, rpc => $rpc, login => $c->login, dir => $dir, ttl => $o{ttl} );
}

# ids and names that exist on the instance, found once by the parent
sub discover ( $ctx, $stamp ) {
    my $c = $ctx->client;
    my $rpc = sub ( $m, $mm, $a, $k = {} ) { $ctx->guard->with_scope( CacheBench::Workloads::scope(), 'ca1.discover', sub { $c->execute_kw( $m, $mm, $a, $k ) } ) };
    my $cat = $rpc->( 'product.category', 'search_read', [ [ [ 'name', '=', "$stamp Shop" ] ] ], { fields => ['name'] } );
    die "no $stamp Shop category: run the seed first\n" if !@$cat;
    my $big = $rpc->( 'product.template', 'read_group', [ [], ['categ_id'], ['categ_id'] ], {} );
    my @others = grep { $_ != $cat->[0]{id} } map { $_->{categ_id}[0] } grep { $_->{categ_id} } @$big;
    my $tm = $rpc->( 'product.template', 'search_read', [ [ [ 'name', '=like', "$stamp %" ] ] ], { fields => ['name'], order => 'id' } );
    my ($shirt) = grep { $_->{name} =~ /Shirt/ } @$tm;
    my @t = ( $shirt->{id}, map { $_->{id} } grep { $_->{name} !~ /Shirt/ } @$tm );
    my $ctry = $rpc->( 'res.country', 'search_read', [ [ [ 'code', 'in', [qw(US GB FR DE ES)] ] ] ], { fields => ['code'] } );
    my %cc = map { $_->{code} => $_->{id} } @$ctry;
    my $q = $rpc->( 'stock.quant', 'search_read', [ [ [ 'location_id.usage', '=', 'internal' ] ] ], { fields => ['product_id'] } );
    my %seen;
    my @sv = grep { !$seen{$_}++ } map { $_->{product_id}[0] } @$q;
    my $lots = $rpc->( 'stock.lot', 'search_read', [ [] ], { fields => ['name'] } );
    my $pk   = $rpc->( 'stock.quant.package', 'search_read', [ [] ], { fields => ['name'] } );
    my $pi   = $rpc->( 'stock.picking', 'search_read', [ [] ], { fields => ['name'] } );
    return {
        categories     => [ $cat->[0]{id}, @others[ 0 .. ( $#others > 0 ? 0 : $#others ) ] ],
        templates      => \@t,
        country_ids    => [ map { $cc{$_} } grep { $cc{$_} } qw(US GB FR DE ES) ],
        stock_variants => \@sv,
        lot_names      => [ map { $_->{name} } @$lots ],
        package_names  => [ map { $_->{name} } @$pk ],
        picking_names  => [ map { $_->{name} } @$pi ],
        stamped_item   => do { my ($i) = grep { $_->{name} =~ /item 40\z/ } @$tm; $i->{id} },
        stamped_cat    => $cat->[0]{id},
    };
}

# one pass over every page of the workload; records per-read timings into $rec
sub one_iteration ( $cache, $wl, $env, $rec ) {
    for my $page ( @{ $wl->{pages} } ) {
        $cache->begin_request;
        for my $rn ( @{ $page->{reads} } ) {
            my ( $r0, $b0 ) = ( $CacheBench::RPC, $CacheBench::BYTES );
            my $t0 = Time::HiRes::time();
            $wl->{reads}{$rn}->( $cache, $env );
            my $ms = ( Time::HiRes::time() - $t0 ) * 1000;
            my $e = $rec->{$rn} //= { ms => [], rpc => [], bytes => [] };
            push @{ $e->{ms} },    $ms;
            push @{ $e->{rpc} },   $CacheBench::RPC - $r0;
            push @{ $e->{bytes} }, $CacheBench::BYTES - $b0;
        }
    }
    return;
}

sub summarise_rec ($rec) {
    my %o;
    for my $rn ( keys %$rec ) {
        my $e = $rec->{$rn};
        $o{$rn} = {
            %{ CacheBench::Stats::summarise( @{ $e->{ms} } ) },
            rpc_mean   => CacheBench::Stats::mean( @{ $e->{rpc} } ),
            bytes_mean => CacheBench::Stats::mean( @{ $e->{bytes} } ),
        };
    }
    return \%o;
}

sub fresh_dir ($base, $tag) {
    my $d = "$base/$tag";
    remove_tree($d) if -d $d;
    make_path($d);
    return $d;
}

sub serial ( $ctx, $env, $wlname, $method, %o ) {
    my $dir = fresh_dir( $o{cachebase}, "serial-$wlname-$method" );
    my $cache = cache_for( $ctx, $method, $dir, ttl => $o{ttl} );
    my $wl = CacheBench::Workloads::by_name($wlname);
    my ( %rec, @iter );
    # a shop's cache is warm: passes before the count fill it, uncounted (none has nothing to warm)
    one_iteration( $cache, $wl, $env, {} ) for 1 .. ( $method eq 'none' ? 0 : $o{warm_iters} // 0 );
    $cache->reset_stats;
    ( $CacheBench::RPC, $CacheBench::BYTES ) = ( 0, 0 );
    for ( 1 .. $o{iters} ) {
        my $t0 = Time::HiRes::time();
        one_iteration( $cache, $wl, $env, \%rec );
        push @iter, ( Time::HiRes::time() - $t0 ) * 1000;
    }
    return {
        iteration => CacheBench::Stats::summarise(@iter),
        reads     => summarise_rec( \%rec ),
        rpc_per_iteration   => $CacheBench::RPC / $o{iters},
        bytes_per_iteration => $CacheBench::BYTES / $o{iters},
        cache => $cache->stats,
    };
}

# fork $n callers for $secs; each returns its counts and latencies on a pipe
sub fork_callers ( $n, $secs, $body ) {
    my @kids;
    for my $i ( 1 .. $n ) {
        pipe( my $r, my $w ) or die "pipe: $!";
        my $pid = fork() // die "fork: $!";
        if ( !$pid ) {
            close $r;
            srand( 1000 + $i );
            my $out = eval { $body->( $i, Time::HiRes::time() + $secs ) };
            $out = { error => "$@" } if !$out;
            print {$w} $JSON->encode($out);
            close $w;
            POSIX::_exit(0);
        }
        close $w;
        push @kids, [ $pid, $r ];
    }
    my @res;
    for my $k (@kids) {
        my $fh = $k->[1];
        local $/;
        my $raw = <$fh>;
        close $fh;
        waitpid $k->[0], 0;
        push @res, eval { $JSON->decode( $raw // '{}' ) } // { error => 'no result' };
    }
    return \@res;
}

sub concurrent ( $conf, $env, $wlname, $method, $n, %o ) {
    my $dir = fresh_dir( $o{cachebase}, "conc-$wlname-$method-$n" );
    my $t0  = Time::HiRes::time();
    my $res = fork_callers(
        $n, $o{secs},
        sub ( $i, $deadline ) {
            my $ctx   = open_ctx($conf);
            my $cache = cache_for( $ctx, $method, $dir, ttl => $o{ttl} );
            my $wl    = CacheBench::Workloads::by_name($wlname);
            my ( %rec, @iter );
            # the warm-up fills the cache and is not counted; the callers then run on together
            my $warm_until = Time::HiRes::time() + ( $method eq 'none' ? 0 : $o{warm_secs} // 0 );
            one_iteration( $cache, $wl, $env, {} ) while Time::HiRes::time() < $warm_until;
            $cache->reset_stats;
            ( $CacheBench::RPC, $CacheBench::BYTES ) = ( 0, 0 );
            my $start = Time::HiRes::time();
            $deadline = $start + $o{secs};
            while ( Time::HiRes::time() < $deadline ) {
                my $t = Time::HiRes::time();
                one_iteration( $cache, $wl, $env, \%rec );
                push @iter, ( Time::HiRes::time() - $t ) * 1000;
            }
            return { iter_ms => \@iter, elapsed => Time::HiRes::time() - $start, rpc => $CacheBench::RPC, bytes => $CacheBench::BYTES, cache => $cache->stats };
        }
    );
    return aggregate( $res, $n );
}

sub aggregate ( $res, $n ) {
    my @err = grep { $_->{error} } @$res;
    return { error => $err[0]{error} } if @err;
    my @ms = map { @{ $_->{iter_ms} } } @$res;
    my $elapsed = CacheBench::Stats::mean( map { $_->{elapsed} } @$res );
    my %st;
    for my $r (@$res) { $st{$_} += $r->{cache}{$_} for keys %{ $r->{cache} } }
    my $iters = @ms;
    return {
        callers   => $n,
        iterations => $iters,
        rate_per_s => $iters / $elapsed,
        iteration  => CacheBench::Stats::summarise(@ms),
        rpc_per_iteration   => $iters ? ( eval { my $t = 0; $t += $_->{rpc} for @$res; $t } ) / $iters : undef,
        bytes_per_iteration => $iters ? ( eval { my $t = 0; $t += $_->{bytes} for @$res; $t } ) / $iters : undef,
        cache      => \%st,
        hit_rate   => $st{lookups} ? $st{hits} / $st{lookups} : undef,
    };
}

# Shop readers while a writer changes prices: reads compete with writes as in a shop.
sub mixed ( $conf, $env, $method, %o ) {
    my $dir = fresh_dir( $o{cachebase}, "mixed-$method" );
    my $readers = $o{mixed_readers} // 4;
    my $res = fork_callers(
        $readers + 1, $o{secs},
        sub ( $i, $deadline ) {
            my $ctx = open_ctx($conf);
            if ( $i == $readers + 1 ) {
                my $c = $ctx->client;
                my ( $n, @lat ) = (0);
                while ( Time::HiRes::time() < $deadline ) {
                    my $t = Time::HiRes::time();
                    $ctx->guard->with_scope( CacheBench::Workloads::scope(), 'ca1.writer', sub {
                        $c->execute_kw( 'product.template', 'write', [ [ $env->{stamped_item} ], { list_price => 1000 + ( ++$n % 997 ) } ] );
                    } );
                    push @lat, ( Time::HiRes::time() - $t ) * 1000;
                    Time::HiRes::sleep(0.25);
                }
                return { writer => 1, writes => $n, write_ms => \@lat };
            }
            my $cache = cache_for( $ctx, $method, $dir, ttl => $o{ttl} );
            my $wl    = CacheBench::Workloads::by_name('shop');
            my ( %rec, @iter );
            ( $CacheBench::RPC, $CacheBench::BYTES ) = ( 0, 0 );
            my $start = Time::HiRes::time();
            while ( Time::HiRes::time() < $deadline ) {
                my $t = Time::HiRes::time();
                one_iteration( $cache, $wl, $env, \%rec );
                push @iter, ( Time::HiRes::time() - $t ) * 1000;
            }
            return { iter_ms => \@iter, elapsed => Time::HiRes::time() - $start, rpc => $CacheBench::RPC, bytes => $CacheBench::BYTES, cache => $cache->stats };
        }
    );
    my ($w) = grep { $_->{writer} } @$res;
    my $agg = aggregate( [ grep { !$_->{writer} } @$res ], $readers );
    $agg->{writes} = $w->{writes};
    $agg->{write_median_ms} = CacheBench::Stats::median( @{ $w->{write_ms} || [] } );
    return $agg;
}

# Staleness: one writer raises the price of one stamped item on a schedule; one reader per method
# (each with its own store) asks for the category list through its cache every 0.2 s, all at once
# so every method meets the same writes. An answer is stale when its price is older than the last
# write that had finished when the read began; its age is the time since the first write it missed
# finished.
sub staleness ( $conf, $env, $methods, %o ) {
    my $item = $env->{stamped_item};
    my @m    = @$methods;
    my %dir  = map { $_ => fresh_dir( $o{cachebase}, "stale-$_" ) } @m;
    my $res = fork_callers(
        1 + @m, $o{stale_secs},
        sub ( $i, $deadline ) {
            my $ctx = open_ctx($conf);
            my $c   = $ctx->client;
            if ( $i == 1 ) {
                my ( $v, @log ) = (5000);
                while ( Time::HiRes::time() < $deadline - 1 ) {
                    $v++;
                    $ctx->guard->with_scope( CacheBench::Workloads::scope(), 'ca1.writer', sub {
                        $c->execute_kw( 'product.template', 'write', [ [$item], { list_price => $v } ] );
                    } );
                    push @log, [ $v, Time::HiRes::time() ];
                    Time::HiRes::sleep(1.5);
                }
                return { writer => 1, log => \@log };
            }
            my $method = $m[ $i - 2 ];
            my $cache  = cache_for( $ctx, $method, $dir{$method}, ttl => $o{ttl} );
            my @seen;
            while ( Time::HiRes::time() < $deadline ) {
                $cache->begin_request;
                my $t0 = Time::HiRes::time();
                my $r  = $cache->read( 'product.template', [ [ 'categ_id', '=', $env->{stamped_cat} ], [ 'sale_ok', '=', 1 ] ],
                    [qw(name list_price currency_id categ_id taxes_id uom_id default_code description_sale)], order => 'name', limit => 60 );
                my ($row) = grep { $_->{id} == $item } @{ $r->{rows} };
                push @seen, [ $t0, $row ? $row->{list_price} : undef, $r->{cached}, $r->{age} ];
                Time::HiRes::sleep(0.2);
            }
            return { reader => 1, method => $method, seen => \@seen, stats => $cache->stats };
        }
    );
    my ($w) = grep { $_->{writer} } @$res;
    return { error => 'staleness writer failed' } if !$w;
    my %out;
    for my $r ( grep { $_->{reader} } @$res ) {
        $out{ $r->{method} } = score_staleness( $w->{log}, $r->{seen}, $r->{stats} );
    }
    return \%out;
}

# pure arithmetic, tested offline. writes: [[value, finished_at]...] ascending;
# seen: [[started_at, value_seen, cached, age]...]
sub score_staleness ( $writes, $seen, $stats = {} ) {
    my ( $n, $stale, @ages, @cached_ages ) = (0, 0);
    for my $s (@$seen) {
        my ( $t0, $v, $cached, $age ) = @$s;
        next if !defined $v;
        # the last write finished before this read began
        my ($last) = grep { $_->[1] < $t0 } reverse @$writes;
        next if !$last;
        $n++;
        push @cached_ages, $age if $cached && defined $age;
        next if $v >= $last->[0];
        $stale++;
        # the first write after the value the reader saw
        my ($missed) = grep { $_->[0] > $v && $_->[1] < $t0 } @$writes;
        push @ages, $t0 - $missed->[1];
    }
    return {
        reads_scored  => $n,
        stale_answers => $stale,
        stale_ratio   => $n ? $stale / $n : undef,
        stale_age_median_s => CacheBench::Stats::median(@ages),
        stale_age_max_s    => ( ( sort { $b <=> $a } @ages )[0] // undef ),
        cached_age_max_s   => ( ( sort { $b <=> $a } @cached_ages )[0] // undef ),
        hit_rate => $stats->{lookups} ? $stats->{hits} / $stats->{lookups} : undef,
    };
}

# Membership: after the list is warm, archive one item, create one, unlink one; does the very
# next read show it? yes = the answer moved at once.
sub membership ( $ctx, $env, $method, $stamp, %o ) {
    my $dir = fresh_dir( $o{cachebase}, "member-$method" );
    my $c   = $ctx->client;
    my $cache = cache_for( $ctx, $method, $dir, ttl => $o{ttl} );
    my $w = sub ( $m, $a ) { $ctx->guard->with_scope( CacheBench::Workloads::scope(), 'ca1.member', sub { $c->execute_kw( 'product.template', $m, $a, {} ) } ) };
    my $list = sub {
        $cache->begin_request;
        my $r = $cache->read( 'product.template', [ [ 'categ_id', '=', $env->{stamped_cat} ], [ 'sale_ok', '=', 1 ] ], [qw(name list_price)], order => 'name', limit => 200 );
        return { map { $_->{id} => 1 } @{ $r->{rows} } };
    };
    my %out;
    $list->();
    Time::HiRes::sleep(2.2);    # past the settle window so the entry is trusted
    $list->();
    my $victim = $env->{templates}[-1];
    $w->( 'write', [ [$victim], { active => \0 } ] );
    $out{archive_seen_at_once} = $list->()->{$victim} ? 0 : 1;
    $w->( 'write', [ [$victim], { active => \1 } ] );
    Time::HiRes::sleep(2.2);
    $list->();
    my $new = $w->( 'create', [ { name => "$stamp member", list_price => 1, categ_id => $env->{stamped_cat}, sale_ok => \1 } ] );
    $out{create_seen_at_once} = $list->()->{$new} ? 1 : 0;
    Time::HiRes::sleep(2.2);
    $list->();
    $w->( 'unlink', [ [$new] ] );
    $out{unlink_seen_at_once} = $list->()->{$new} ? 0 : 1;
    return \%out;
}

# ---------------------------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------------------------
package CacheBench;

sub main (@argv) {
    local @ARGV = @argv;
    my %o = ( methods => 'none,ttl,wd,sig,sigg,sigs', phases => 'serial,conc,stale,member,mixed', workloads => 'shop,warehouse',
        ttl => 15, iters => 12, 'warm-secs' => 4, 'warm-iters' => 8, levels => '1,4,16', secs => 6, 'stale-secs' => 30, stamp => 'ca1-1018', out => undef, label => 'run' );
    Getopt::Long::GetOptions( \%o, 'conf=s', 'label=s', 'out=s', 'methods=s', 'phases=s', 'workloads=s', 'ttl=i', 'iters=i', 'warm-secs=i', 'warm-iters=i', 'report=s', 'levels=s', 'secs=i', 'stale-secs=i', 'stamp=s' )
        or die "bad options\n";
    return report($o{report}) if $o{report};
    die "--conf and --out are needed\n" if !$o{conf} || !$o{out};
    install_counters();
    make_path( $o{out} );
    my $cachebase = "$o{out}/store-$$";
    my %ph = map { $_ => 1 } split /,/, $o{phases};
    my @methods = split /,/, $o{methods};
    my @wls     = split /,/, $o{workloads};
    my @levels  = split /,/, $o{levels};
    my %run = ( cachebase => $cachebase, ttl => $o{ttl}, iters => $o{iters}, warm_iters => $o{'warm-iters'}, warm_secs => $o{'warm-secs'}, secs => $o{secs}, stale_secs => $o{'stale-secs'} );
    my $ctx = CacheBench::Run::open_ctx( $o{conf} );
    my $env = CacheBench::Run::discover( $ctx, $o{stamp} );
    my %out = ( label => $o{label}, started => scalar( gmtime() ) . ' UTC', options => { %o, conf => 'ops-local18' } );
    my $say = sub (@m) { print STDERR @m, "\n" };

    for my $wl (@wls) {
        for my $m (@methods) {
            if ( $ph{serial} ) {
                $say->("serial $wl $m");
                $out{serial}{$wl}{$m} = CacheBench::Run::serial( $ctx, $env, $wl, $m, %run );
            }
            if ( $ph{conc} ) {
                for my $n (@levels) {
                    $say->("conc $wl $m x$n");
                    $out{conc}{$wl}{$m}{$n} = CacheBench::Run::concurrent( $o{conf}, $env, $wl, $m, $n, %run );
                }
            }
        }
    }
    for my $m (@methods) {
        if ( $ph{mixed} ) { $say->("mixed $m"); $out{mixed}{$m} = CacheBench::Run::mixed( $o{conf}, $env, $m, %run ) }
        if ( $ph{member} && $m ne 'none' ) { $say->("member $m"); $out{member}{$m} = CacheBench::Run::membership( $ctx, $env, $m, $o{stamp}, %run ) }
    }
    if ( $ph{stale} ) {
        $say->('stale (all methods at once)');
        $out{stale} = CacheBench::Run::staleness( $o{conf}, $env, [ grep { $_ ne 'none' } @methods ], %run );
    }
    $out{finished} = scalar( gmtime() ) . ' UTC';
    remove_tree($cachebase);
    my $file = "$o{out}/$o{label}.json";
    open my $fh, '>', $file or die "$file: $!\n";
    print {$fh} JSON::PP->new->utf8->canonical->pretty->encode( \%out );
    close $fh;
    print "wrote $file\n";
    return 0;
}

# Tables of a result file, in the shape the options paper quotes.
sub report ($file) {
    open my $fh, '<', $file or die "$file: $!\n";
    local $/;
    my $d = JSON::PP->new->decode(<$fh>);
    close $fh;
    my $f = sub ( $v, $fmt = '%.0f' ) { defined $v ? sprintf( $fmt, $v ) : '-' };
    my %has;
    $has{$_}++ for map { keys %{ $d->{serial}{$_} } } keys %{ $d->{serial} || {} };
    $has{$_}++ for map { keys %{ $d->{conc}{$_} } } keys %{ $d->{conc} || {} };
    $has{$_}++ for keys %{ $d->{mixed} || {} }, keys %{ $d->{stale} || {} }, keys %{ $d->{member} || {} };
    my @order = grep { $has{$_} } qw(none ttl wd sig sigg sigs data);
    print "# $d->{label}: $d->{started} .. $d->{finished}\n\n";
    for my $wl ( sort keys %{ $d->{serial} || {} } ) {
        print "## $wl, one caller (warm cache), per workload pass\n\n| method | median ms | p95 ms | RPC/pass | bytes/pass | hit rate |\n|---|---|---|---|---|---|\n";
        for my $m (@order) {
            my $s = $d->{serial}{$wl}{$m} or next;
            printf "| %s | %s | %s | %s | %s | %s |\n", $m, $f->( $s->{iteration}{median_ms} ), $f->( $s->{iteration}{p95_ms} ), $f->( $s->{rpc_per_iteration}, '%.1f' ),
                $f->( $s->{bytes_per_iteration} ), $s->{cache}{lookups} ? $f->( 100 * $s->{cache}{hits} / $s->{cache}{lookups} ) . '%' : '-';
        }
        print "\n## $wl, per read (median ms / p95 ms / RPC / bytes), by method\n\n| read | " . join( ' | ', @order ) . " |\n|---|" . '---|' x @order . "\n";
        my %reads = map { $_ => 1 } map { keys %{ $d->{serial}{$wl}{$_}{reads} || {} } } @order;
        for my $r ( sort keys %reads ) {
            print "| $r | " . join( ' | ', map { my $x = $d->{serial}{$wl}{$_}{reads}{$r}; $x ? join( ' / ', $f->( $x->{median_ms} ), $f->( $x->{p95_ms} ), $f->( $x->{rpc_mean}, '%.1f' ), $f->( $x->{bytes_mean} ) ) : '-' } @order ) . " |\n";
        }
        print "\n";
    }
    for my $wl ( sort keys %{ $d->{conc} || {} } ) {
        print "## $wl, concurrent callers: passes per second (p95 pass ms; hit rate)\n\n| method | " . join( ' | ', map { "x$_" } sort { $a <=> $b } keys %{ $d->{conc}{$wl}{ $order[0] } } ) . " |\n|---|---|---|---|\n";
        for my $m (@order) {
            my $row = $d->{conc}{$wl}{$m} or next;
            print "| $m | " . join( ' | ', map { my $x = $row->{$_}; $x->{error} ? 'error' : sprintf( '%.2f (%s; %s)', $x->{rate_per_s}, $f->( $x->{iteration}{p95_ms} ), defined $x->{hit_rate} ? $f->( 100 * $x->{hit_rate} ) . '%' : '-' ) } sort { $a <=> $b } keys %$row ) . " |\n";
        }
        print "\n";
    }
    if ( $d->{mixed} ) {
        print "## shop readers with a writer: passes per second (p95 pass ms; hit rate; writer median ms)\n\n| method | rate | p95 | hit | writes | write ms |\n|---|---|---|---|---|---|\n";
        for my $m (@order) {
            my $x = $d->{mixed}{$m} or next;
            printf "| %s | %.2f | %s | %s | %s | %s |\n", $m, $x->{rate_per_s} // 0, $f->( $x->{iteration}{p95_ms} ), defined $x->{hit_rate} ? $f->( 100 * $x->{hit_rate} ) . '%' : '-', $x->{writes} // '-', $f->( $x->{write_median_ms} );
        }
        print "\n";
    }
    if ( $d->{stale} ) {
        print "## staleness (writer every 1.5 s, reader every 0.2 s)\n\n| method | reads scored | stale answers | stale ratio | median stale age s | max stale age s | max cached age s | hit rate |\n|---|---|---|---|---|---|---|---|\n";
        for my $m (@order) {
            my $x = $d->{stale}{$m} or next;
            printf "| %s | %s | %s | %s | %s | %s | %s | %s |\n", $m, $x->{reads_scored} // '-', $x->{stale_answers} // '-', $f->( defined $x->{stale_ratio} ? 100 * $x->{stale_ratio} : undef ) . '%',
                $f->( $x->{stale_age_median_s}, '%.1f' ), $f->( $x->{stale_age_max_s}, '%.1f' ), $f->( $x->{cached_age_max_s}, '%.1f' ), defined $x->{hit_rate} ? $f->( 100 * $x->{hit_rate} ) . '%' : '-';
        }
        print "\n";
    }
    if ( $d->{member} ) {
        print "## membership changes seen by the very next read (1 = yes)\n\n| method | archive | create | unlink |\n|---|---|---|---|\n";
        for my $m (@order) {
            my $x = $d->{member}{$m} or next;
            print "| $m | $x->{archive_seen_at_once} | $x->{create_seen_at_once} | $x->{unlink_seen_at_once} |\n";
        }
        print "\n";
    }
    return 0;
}

exit( main(@ARGV) ) unless caller;

1;
