package Odoo::Ops::Stock::Transfer;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();
use Odoo::Error;
use Odoo::Commands qw(x2m_create);
use Odoo::Ops::Journal;
use Odoo::Ops::Profile;
use Odoo::Ops::Stock::Pickings;
use Odoo::Ops::Stock::Cancel;
use parent 'Odoo::Ops::Operation';

=head1 NAME

Odoo::Ops::Stock::Transfer - one internal transfer, planned and applied the same way by every stock write

=head1 DESCRIPTION

C<stock.transfer> plans one internal transfer of one or more lines (product,
lot, quantity, source package, result package) from one location to another,
with a reason, and is also the code every stock write applies a transfer with.

A stock repair is a transfer: product and lot, from a location (and
package) to a location (and package), a quantity, a reason. The
stock operations plan transfers as C<custom> changes of kind
C<transfer> and this module applies them: create the picking and its
move, stage the move line with the done quantity (never let Odoo fill
it from a reservation - SA9), validate, refuse any wizard Odoo opens,
and read back the picking's state and the quants the transfer should
have changed.

Series: 16 creates the picking as an immediate transfer so confirming
reserves nothing (SA7) and stages C<qty_done>; 17 and later have no
immediate flag, stage C<quantity> with C<picked>, and the lines Odoo
reserved on confirmation are removed before ours are staged.

A transfer carries one line (C<product>, C<lot>, C<quantity>, C<package>,
C<result_package> on the change) or a list of them (C<lines>), all between the
same two locations. Lines of one product are one move; each line is one move
line. The steps are the same for any number of lines.

A validated picking cannot be un-validated; the undo of a transfer is
the opposite transfer, which the operation plans as its own change
when asked (C<reverse>).

C<stop> is C<validated> (the default: everything above) or C<reserved>. With
C<stop: reserved> the transfer is planned and approved as before, the picking
is created, and Odoo is asked to reserve it (C<action_confirm>, then
C<action_assign>); it is not validated. The answer is the picking id, name and
state and, per move, the quantity reserved against the quantity planned. A
move Odoo reserved short is reported as short: it is not an error, and OOM
decides nothing about it. A row that names a product and a quantity only is
reserved by Odoo's own choice. A row that names a package, a lot or both is
reserved as named: the plan reads the quants of the source location that match
(the package, the lot, the product when given, a positive quantity not already
reserved), and the apply creates a move line per quant with its lot, package
and result package, and does not call C<action_assign> for it. A row that names
a package and no product or quantity moves the whole package: every quant in
it, each at its full quantity, into the same package. The row is held, with a
named reason (C<no-match>, C<short-stock>, C<reserved-quant>, and C<needs-17> on Odoo 16, which reserves only through its own C<action_assign>), when the quants
cannot cover it; it never falls back to another lot or package, and the other
rows go on. The answer says, per line, which quant it took (C<lines>). The
revert of such a transfer cancels the picking
(L<Odoo::Ops::Stock::Cancel>) and is refused, naming the picking, if it has been done since. A reserved
picking is validated or cancelled by id with C<stock.validate> and C<stock.cancel>.

Every picking a transfer creates is in the apply result's C<created> (C<< { 'stock.picking' => [ids] } >>)
and in the change's own C<created> list in C<custom> (C<< { model, id, name, state } >>), for either C<stop>;
C<custom> still carries what it returned. A transfer whose rows are all held creates nothing.

C<origin> is optional text of at most 64 characters, the picking's C<origin>; a longer or blank one is refused at
plan time. Not given, the origin is the change key. The key is the change's own C<key> (plan and journal) and
C<origin> does not alter it; nothing reads the picking's C<origin> back to find a change.

=cut

my $EPS = 0.001;

# the models a validated transfer writes (the picking, its moves and
# lines, and the quants the validation moves): the invariants of each
# are checked around the apply
sub models_touched ($class, $c) { ( $c->{model}, qw(stock.move stock.move.line stock.quant) ) }

# the change a plan carries for one transfer
sub change ($op, %t) {
    my $p = $op->profile;
    my $lines = $t{lines};
    return {
        bucket  => $t{bucket}, action => 'custom', handler => $op->op_name, kind => 'transfer',
        model   => $p->model_name('picking'), key => $t{key},
        reason  => $t{reason},
        vals    => {
            product    => $t{product},  product_name => $t{product_name},
            lot        => $t{lot},      lot_name     => $t{lot_name},
            from       => $t{from},     from_name    => $t{from_name},
            to         => $t{to},       to_name      => $t{to_name},
            package    => $t{package},  package_name => $t{package_name},            # source package (undef: loose)
            result_package => $t{result_package}, result_package_name => $t{result_package_name},
            ( $lines ? ( lines => $lines ) : () ),
            quantity   => 0 + sprintf( '%.3f', $t{quantity} ),
            note       => $t{note},
            ( defined $t{origin} ? ( origin => $t{origin} ) : () ),    # the caller's label; the key is the change's own `key`, never read back from here
            expect     => $t{expect} // [],    # [ { quant => id, quantity => after } ]
            ( ( $t{stop} // '' ) eq 'reserved' ? ( stop => 'reserved' ) : () ),
        },
        ( ( $t{stop} // '' ) eq 'reserved' ? () : ( irreversible => 'a validated transfer is undone by the opposite transfer (oom-ops revert, or reverse=<journal>)' ) ),
        calls        => [ __PACKAGE__->calls( stop => $t{stop}, named => ( $lines && grep { $_->{named} } @$lines ) ? 1 : 0,
            unnamed => ( !$lines || grep { !$_->{named} } @$lines ) ? 1 : 0 ) ],
    };
}

=head2 calls

The (model, method) pairs a transfer is applied with, as C<[[model, method], ...]>
in physical model names (the stock models are the same on every series): what a C<custom> change of kind C<transfer> declares in
C<calls> so its operation's scope is checked when the plan is made.

=cut

sub calls ($class, %o) {
    return (
        ( ( $o{stop} // '' ) eq 'reserved' ? (
            ( map { [ 'stock.picking', $_ ] } qw(create action_confirm message_post read), ( $o{named} && !$o{unnamed} ? () : 'action_assign' ) ),
            [ 'stock.move', 'search_read' ],
            ( $o{named} ? ( map { [ 'stock.move.line', $_ ] } qw(search_read search create unlink) ) : [ 'stock.move.line', 'search_read' ] ),

            [ 'stock.location', 'read' ],
            [ 'stock.picking.type', 'search' ],
            [ 'product.product', 'read' ],
        ) : () ),
        ( ( $o{stop} // '' ) eq 'reserved' ? () : (
        ( map { [ 'stock.picking', $_ ] } qw(create action_confirm button_validate message_post read) ),
        [ 'stock.move', 'search_read' ],
        ( map { [ 'stock.move.line', $_ ] } qw(search create unlink) ),
        [ 'stock.quant', 'read' ],
        [ 'stock.location', 'read' ],
        [ 'stock.picking.type', 'search' ],
        [ 'product.product', 'read' ],
        ) ),
    );
}

=head2 undo_change($journal_entry)

The undo of one done transfer, as the C<undo_custom> of the operations
that plan transfers returns it: the opposite transfer as a C<custom>
change of the same handler (the destination back to the source, the
result package back to the source package), carrying C<undoes>, or
C<(undef, $reason)> for an entry that is no transfer.

Series caveat, said in the reason: Odoo 16 refuses a move that puts a
package in two places, so a package that the original transfer left in
two places (a partial take) cannot go back by a move there, and the
apply will refuse where Odoo does.

=cut

sub undo_change ($class, $e) {
    my $v = $e->{vals};
    return ( undef, "journal entry $e->{seq} is not a transfer: nothing to undo" )
        if ref $v ne 'HASH' || !$v->{from} || !$v->{to};
    # a transfer that stopped at reserved is undone by cancelling its picking; stock.cancel refuses it at apply
    # when the picking has been done since
    if ( ( $v->{stop} // '' ) eq 'reserved' ) {
        my $pid = $e->{id};
        return ( undef, "journal entry $e->{seq} did not record the picking it made: nothing to cancel" ) if !$pid;
        my $name = ref $e->{returned} eq 'HASH' ? $e->{returned}{name} : $e->{returned};
        return (
            {   %{ Odoo::Ops::Stock::Cancel->change( id => $pid, name => $name // "picking $pid", state => undef,
                    reason => 'cancel ' . ( $name // "picking $pid" ) . " (id $pid), the reserved transfer $e->{key}: what it reserved is let go; refused if it has been done since" ) },
                bucket => 'undo-reserve', key => 'reverse:' . ( $e->{key} // $e->{seq} ), undoes => $e->{seq},
            },
        );
    }
    my $pkg = $v->{package} || $v->{result_package} || ( $v->{lines} && grep { $_->{package} || $_->{result_package} } @{ $v->{lines} } );
    return (
        {   bucket => 'reverse', action => 'custom', handler => $e->{handler}, kind => 'transfer',
            model  => $e->{model}, key => 'reverse:' . ( $e->{key} // $e->{seq} ),
            reason => "undo $e->{key}: $v->{quantity} back from $v->{to_name} to $v->{from_name}"
                . ( $pkg ? '; package rule: Odoo 16 refuses a move that puts a package in two places, so on 16 this is refused where the original left the package split' : '' ),
            vals => {
                product => $v->{product}, product_name => $v->{product_name},
                lot     => $v->{lot},     lot_name     => $v->{lot_name},
                from    => $v->{to},      from_name    => $v->{to_name},
                to      => $v->{from},    to_name      => $v->{from_name},
                package => $v->{result_package}, package_name => $v->{result_package_name},
                result_package => $v->{package}, result_package_name => $v->{package_name},
                ( $v->{lines} ? ( lines => [ map { +{ %$_, package => $_->{result_package}, package_name => $_->{result_package_name},
                    result_package => $_->{package}, result_package_name => $_->{package_name} } } @{ $v->{lines} } ] ) : () ),
                quantity => $v->{quantity},
                note     => 'Reversal of ' . ( $e->{returned} // $e->{key} // "change $e->{seq}" ),
                expect   => [],
            },
            irreversible => 'a validated transfer is undone by the opposite transfer (oom-ops revert, or reverse=<journal>)',
            calls        => [ $class->calls ],
            undoes       => $e->{seq},
        },
    );
}

=head2 reverse_plan($op, $journal_path, $note_suffix)

The plan behind C<reverse=<journal>>: the C<undo_change> of every done
transfer of C<$op>'s handler in the journal, newest first. The same
code C<oom-ops revert> reaches through C<undo_custom>.

=cut

sub reverse_plan ($class, $op, $path, $suffix = undef) {
    my ( undef, $entries ) = Odoo::Ops::Journal->read($path);
    my @done = grep { ( $_->{action} // '' ) eq 'custom' && ( $_->{handler} // '' ) eq $op->op_name && ( $_->{outcome} // '' ) eq 'done'
        && ref $_->{vals} eq 'HASH' && $_->{vals}{from} } @$entries;
    my $plan = $op->new_plan( input_count => scalar @done );
    $plan->note( "reverse of $path: " . scalar(@done) . ' done transfers' );
    for my $e ( reverse @done ) {
        my ($undo) = $class->undo_change($e);
        $undo->{vals}{note} .= ": $suffix" if defined $suffix;
        $plan->add(%$undo);
    }
    return $plan;
}

# --- the operation ---------------------------------------------------------

sub op_name ($class) { 'stock.transfer' }
sub summary ($class) { 'Plan one internal transfer of one or more lines (product, lot, quantity, package) from one location to another' }
sub pack    ($class) { 'stock' }
sub buckets ($class) {
    return [ { name => 'transfer', meaning => 'one internal transfer of the lines given, between two internal locations' } ];
}

# stop=reserved, a row naming a package or lot, that the named stock cannot cover (docs/specs/stock-56.md)
sub holds ($class) {
    [
        { name => 'no-match',       meaning => 'no quant of the source location has that package, lot and product with stock; nothing else is reserved in its place' },
        { name => 'short-stock',    meaning => 'the unreserved quantity of the named lot or package is less than the row asks; the reason says how much is free' },
        { name => 'needs-17',       meaning => 'Odoo 16 reserves only through its own action_assign, which chooses the quant, so a named package or lot cannot be reserved there; 17 or later is needed' },
        { name => 'reserved-quant', meaning => 'what the row names is reserved already (or taken by an earlier row of this transfer); the reason names the quant' },
    ];
}

sub params ($class) {
    {   from   => { type => 'str', required => 1, help => 'complete name of the source location, e.g. WH/Stock/Bay A' },
        to     => { type => 'str', required => 1, help => 'complete name of the destination, e.g. WH/Stock/Bay B' },
        reason => { type => 'str', required => 1, help => 'why: goes on the transfer as its note' },
        origin => { type => 'str', help => "optional label (at most 64 characters) written to the picking's origin, for finding it in Odoo; without it the origin is the change key. It is not the idempotency key: the key is the change's own and origin does not alter it" },
        stop   => { type => 'str', default => 'validated', help => 'validated (the default) validates the transfer; reserved creates it, asks Odoo to reserve it and stops, for stock.validate or stock.cancel to finish by id' },
        lines  => { type => 'rows', required => 1, max => 50,
            row  => { product => 'str?', lot => 'str?', quantity => 'str?', package => 'str?', result_package => 'str?' },
            help => 'product is a default_code, lot a lot name, package and result_package package names, quantity a positive number; a package moved whole names it as both package and result_package. product and quantity are required, except with stop=reserved: a row naming a package or a lot there is reserved as named, and a row naming a package alone is that whole package' },
    };
}

sub read_scope ($class) {
    {   quant        => ['search_read'],
        location     => [qw(search_read read)],
        package      => ['search_read'],
        lot          => ['search_read'],
        picking_type => ['search'],
        'product.product' => [qw(search_read read)],
    };
}
sub write_scope ($class) {
    {   picking   => [qw(create read write)],
        move      => [qw(search_read create)],
        move_line => [qw(search create unlink)],
    };
}
# the apply also confirms, validates and posts on the picking
sub scope_for ($self, $phase) {
    my $s = $self->SUPER::scope_for($phase);
    if ( $phase eq 'apply' ) {
        my $pm = $self->physical_model('picking');
        $s->{$pm} = [ sort( @{ $s->{$pm} }, qw(action_confirm button_validate message_post) ) ];
        $s->{ $self->physical_model('quant') } = [ sort( @{ $s->{ $self->physical_model('quant') } // [] }, 'read' ) ];
        # a revert builds the scope with no parameters, and the revert of a reserved transfer is a cancel: both
        if ( ( $self->param('stop') // 'reserved' ) eq 'reserved' ) {
            $s->{$pm} = [ sort( @{ $s->{$pm} }, qw(action_assign action_cancel search_read) ) ];
            my $ml = $self->physical_model('move_line');
            $s->{$ml} = [ sort( @{ $s->{$ml} // [] }, 'search_read' ) ];
        }
    }
    return $s;
}

sub plan ($self) {
    my $p = $self->profile;
    my $v = $p->validate( $self->client );
    Odoo::Error->throw( kind => 'refused', code => 'profile', message => 'stock profile does not match this server: ' . join( '; ', @{ $v->{missing} } ) ) if !$v->{ok};
    my $f   = sub ($lm, $lf) { $p->field( $lm => $lf ) };
    my $stop = $self->param('stop') // 'validated';
    Odoo::Error->throw( kind => 'usage', message => "stock.transfer: stop is 'validated' or 'reserved', got '$stop'" ) if $stop !~ /\A(?:validated|reserved)\z/;
    my $origin = $self->param('origin');
    if ( defined $origin ) {
        Odoo::Error->throw( kind => 'usage', message => 'stock.transfer: origin is empty', fix => 'give a label of 1 to 64 characters, or leave origin out to use the change key' ) if $origin !~ /\S/;
        Odoo::Error->throw( kind => 'usage', message => 'stock.transfer: origin is ' . length($origin) . ' characters; the picking holds at most 64', fix => 'shorten origin to 64 characters or fewer; it is never cut' )
            if length($origin) > 64;
    }
    my %at;
    for my $which (qw(from to)) {
        my $rows = $self->model('location')->search_read( [ [ $f->( location => 'complete_name' ), '=', $self->param($which) ] ], [ 'id', $f->( location => 'usage' ) ], limit => 1 );
        Odoo::Error->throw( kind => 'usage', message => "stock.transfer: no location named '" . $self->param($which) . "'" ) if !@$rows;
        Odoo::Error->throw( kind => 'usage', message => "stock.transfer: '" . $self->param($which) . "' is not an internal location" )
            if $rows->[0]{ $f->( location => 'usage' ) } ne 'internal';
        $at{$which} = $rows->[0]{id};
    }
    Odoo::Error->throw( kind => 'usage', message => 'stock.transfer: from and to are the same location' ) if $at{from} == $at{to};

    Odoo::Error->throw( kind => 'usage', message => "stock.transfer: parameter 'lines' holds no rows" ) if !@{ $self->param('lines') };
    my ( @lines, %taken, @expect, $total, @held, %claimed, %named_product, %plain_product );
    my $n = 0;
    for my $r ( @{ $self->param('lines') } ) {
        $n++;

        if ( $stop eq 'reserved' && ( defined $r->{lot} || defined $r->{package} ) ) {
            my ( $got, $hold ) = $self->_named_row( $r, $n, \%at, \%claimed );
            if ($hold) { push @held, $hold }
            else {
                $named_product{ $_->{product} } = 1 for @$got;
                $total += $_->{quantity} for @$got;
                push @lines, @$got;
            }
            next;
        }
        for my $k (qw(product quantity)) {
            Odoo::Error->throw( kind => 'usage', message => "stock.transfer: parameter 'lines' row $n: key '$k' is required" ) if !defined $r->{$k};
        }
        my $q = $r->{quantity};
        Odoo::Error->throw( kind => 'usage', message => "stock.transfer: parameter 'lines' row $n: key 'quantity' must be a positive number" )
            if $q !~ /\A\d+(?:\.\d+)?\z/ || $q <= 0;
        my $pr = $self->client->model('product.product')->search_read( [ [ 'default_code', '=', $r->{product} ] ], [ 'id', 'display_name' ] );
        Odoo::Error->throw( kind => 'usage', message => "stock.transfer: lines row $n: no product with default_code '$r->{product}'" ) if @$pr != 1;
        my %l = ( product => $pr->[0]{id}, product_name => $pr->[0]{display_name}, quantity => 0 + $q );
        Odoo::Error->throw( kind => 'usage', message => "stock.transfer: lines row $n: stop=reserved names a result_package only with a lot or a package: a row that names none leaves the choice to Odoo's reservation",
            fix => 'name the package or lot to reserve, or leave result_package out' )
            if $stop eq 'reserved' && defined $r->{result_package};
        $plain_product{ $l{product} } = 1;
        if ( defined $r->{lot} ) {
            my $lots = $self->model('lot')->search_read( [ [ $f->( lot => 'name' ), '=', $r->{lot} ], [ $f->( lot => 'product' ), '=', $l{product} ] ], ['id'] );
            Odoo::Error->throw( kind => 'usage', message => "stock.transfer: lines row $n: no lot '$r->{lot}' of $r->{product}" ) if @$lots != 1;
            @l{qw(lot lot_name)} = ( $lots->[0]{id}, $r->{lot} );
        }
        for my $k (qw(package result_package)) {
            next if !defined $r->{$k};
            my $pk = $self->model('package')->search_read( [ [ $f->( package => 'name' ), '=', $r->{$k} ] ], ['id'] );
            Odoo::Error->throw( kind => 'usage', message => "stock.transfer: lines row $n: no package named '$r->{$k}'" ) if @$pk != 1;
            @l{ $k, "${k}_name" } = ( $pk->[0]{id}, $r->{$k} );
        }
        # the quant this line draws from, when it is one: its read-back is predicted
        my @d = ( [ $f->( quant => 'product' ), '=', $l{product} ], [ $f->( quant => 'location' ), '=', $at{from} ],
            [ $f->( quant => 'lot' ), '=', $l{lot} || JSON::PP::false ], [ $f->( quant => 'package' ), '=', $l{package} || JSON::PP::false ] );
        my $quants = $self->model('quant')->search_read( \@d, [ 'id', $f->( quant => 'quantity' ) ], limit => 2 );
        if ( @$quants == 1 ) {
            $taken{ $quants->[0]{id} } += $l{quantity};
            push @expect, [ $quants->[0]{id}, $quants->[0]{ $f->( quant => 'quantity' ) } ];
        }
        $total += $l{quantity};
        push @lines, \%l;
    }
    for my $p ( sort keys %plain_product ) {
        Odoo::Error->throw( kind => 'usage', message => "stock.transfer: product id $p is in a row that names a lot or package and in a row that names none: Odoo's own reservation would take the same stock",
            fix => 'name the lot or package in every row of that product, or move it in two transfers' ) if $named_product{$p};
    }
    my %seen;
    my @expect_rows = map { { quant => $_->[0], quantity => 0 + sprintf( '%.3f', $_->[1] - $taken{ $_->[0] } ) } } grep { !$seen{ $_->[0] }++ } @expect;

    my $plan = $self->new_plan( input_count => ( @lines ? 1 : 0 ) + @held );
    my $names = join ', ', map { "$_->{quantity} of $_->{product_name}" . ( $_->{lot_name} ? " $_->{lot_name}" : '' ) . ( $_->{package_name} ? " in $_->{package_name}" : '' ) } @lines;
    @lines and $plan->add( %{ change( $self,
        bucket => 'transfer', key => 'transfer:' . $self->param('from') . '>' . $self->param('to'),
        reason => "$names from " . $self->param('from') . ' to ' . $self->param('to'),
        from => $at{from}, from_name => $self->param('from'), to => $at{to}, to_name => $self->param('to'),
        lines => \@lines, quantity => $total, note => $self->param('reason'), expect => $stop eq 'reserved' ? [] : \@expect_rows, stop => $stop, origin => $origin,
    ) } );
    $plan->note( 'origin: ' . ( defined $origin ? $origin : 'transfer:' . $self->param('from') . '>' . $self->param('to') . ' (the change key)' ) ) if @lines;
    $plan->add(%$_) for @held;
    $plan->note( scalar(@lines) . ' line(s) from ' . $self->param('from') . ' to ' . $self->param('to') . '; reason: ' . $self->param('reason') . ( @held ? '; ' . scalar(@held) . ' row(s) held' : '' ) );
    $plan->note('stop=reserved: the picking is made and reserved by Odoo, and not validated; stock.validate or stock.cancel finishes it by id') if $stop eq 'reserved';
    return $plan;
}

# stop=reserved, a row that names a lot or a package: the quants of the source location that match, read now. Returns
# ( \@lines ) (one line per quant, each carrying the quant it takes) or ( undef, \%hold ). Never another lot or package.
sub _named_row ($self, $r, $n, $at, $claimed) {
    my $f  = sub ($lm, $lf) { $self->profile->field( $lm => $lf ) };
    my $me = "stock.transfer: lines row $n";
    Odoo::Error->throw( kind => 'usage', message => "$me: a row that names a lot needs the product too" ) if defined $r->{lot} && !defined $r->{product};
    my $whole = !defined $r->{quantity};
    Odoo::Error->throw( kind => 'usage', message => "$me: a row with no quantity moves a whole package: name the package, or give the quantity", fix => 'name a package, or the product and the quantity' )
        if $whole && !defined $r->{package};
    Odoo::Error->throw( kind => 'usage', message => "$me: a row with a quantity names the product too" ) if !$whole && !defined $r->{product};
    if ( !$whole ) {
        Odoo::Error->throw( kind => 'usage', message => "$me: key 'quantity' must be a positive number" ) if $r->{quantity} !~ /\A\d+(?:\.\d+)?\z/ || $r->{quantity} <= 0;
    }
    my ( $product, $pname );
    if ( defined $r->{product} ) {
        my $pr = $self->client->model('product.product')->search_read( [ [ 'default_code', '=', $r->{product} ] ], [ 'id', 'display_name' ] );
        Odoo::Error->throw( kind => 'usage', message => "$me: no product with default_code '$r->{product}'" ) if @$pr != 1;
        ( $product, $pname ) = ( $pr->[0]{id}, $pr->[0]{display_name} );
    }
    my @dom = ( [ $f->( quant => 'location' ), '=', $at->{from} ], [ $f->( quant => 'quantity' ), '>', 0 ] );
    push @dom, [ $f->( quant => 'product' ), '=', $product ] if $product;
    my ( $lot, $package, $result );
    if ( defined $r->{lot} ) {
        my $lots = $self->model('lot')->search_read( [ [ $f->( lot => 'name' ), '=', $r->{lot} ], [ $f->( lot => 'product' ), '=', $product ] ], ['id'] );
        Odoo::Error->throw( kind => 'usage', message => "$me: no lot '$r->{lot}' of $r->{product}" ) if @$lots != 1;
        $lot = $lots->[0]{id};
        push @dom, [ $f->( quant => 'lot' ), '=', $lot ];
    }
    for my $k (qw(package result_package)) {
        next if !defined $r->{$k};
        my $pk = $self->model('package')->search_read( [ [ $f->( package => 'name' ), '=', $r->{$k} ] ], ['id'] );
        Odoo::Error->throw( kind => 'usage', message => "$me: no package named '$r->{$k}'" ) if @$pk != 1;
        if   ( $k eq 'package' ) { $package = $pk->[0]{id}; push @dom, [ $f->( quant => 'package' ), '=', $package ] }
        else                     { $result  = $pk->[0]{id} }
    }
    my $label = join( ' ', grep { defined } ( $whole ? 'whole' : $r->{quantity}, $r->{product}, ( defined $r->{lot} ? "lot $r->{lot}" : () ), ( defined $r->{package} ? "in $r->{package}" : () ) ) );
    my $hold = sub ($code, $why) {
        return ( undef, { bucket => $code, code => $code, action => 'hold', key => "row:$n", reason => "row $n ($label) is held: $why; nothing else was reserved in its place" } );
    };
    # 16 reserves only through Odoo's own action_assign, which chooses the quant: a line made by hand reserves nothing there,
    # and the reservation fields are Odoo's to write, not a caller's. 17 and later reserve from the line's quantity.
    return $hold->( 'needs-17', "on Odoo 16 a package or lot cannot be reserved by name: 16 reserves only through Odoo's action_assign, which chooses the quant, and a move line made by hand reserves nothing there; this needs 17 or later (a row naming nothing is reserved by Odoo as usual)" )
        if !$self->_line_reserves( $self->profile );
    my $quants = $self->model('quant')->search_read( \@dom,
        [ 'id', $f->( quant => 'product' ), $f->( quant => 'lot' ), $f->( quant => 'package' ), $f->( quant => 'quantity' ), $f->( quant => 'reserved' ) ], order => 'id' );
    my $id = sub ($v) { ref $v eq 'ARRAY' ? $v->[0] : ( ref $v ? undef : $v ) };
    my $nm = sub ($v) { ref $v eq 'ARRAY' ? $v->[1] : $v };
    return $hold->( 'no-match', 'no quant in ' . $self->param('from') . ' has that package, lot and product with stock' ) if !@$quants;
    my @take;
    if ($whole) {
        # every quant of the package, at its full quantity: one that is reserved or claimed already stops the pallet
        for my $q (@$quants) {
            my $free = $q->{ $f->( quant => 'quantity' ) } - ( $q->{ $f->( quant => 'reserved' ) } // 0 ) - ( $claimed->{ $q->{id} } // 0 );
            return $hold->( 'reserved-quant', "quant $q->{id} of $r->{package} holds " . $q->{ $f->( quant => 'quantity' ) } . ' and is reserved already (' . ( $q->{ $f->( quant => 'quantity' ) } - $free ) . '), so the package cannot be reserved whole' )
                if $free + $EPS < $q->{ $f->( quant => 'quantity' ) };
            push @take, [ $q, $q->{ $f->( quant => 'quantity' ) } ];
        }
    }
    else {
        my ( $need, $free_total, $reserved_total ) = ( 0 + $r->{quantity}, 0, 0 );
        my $left = $need;
        for my $q (@$quants) {
            my $held = ( $q->{ $f->( quant => 'reserved' ) } // 0 ) + ( $claimed->{ $q->{id} } // 0 );
            my $free = $q->{ $f->( quant => 'quantity' ) } - $held;
            $reserved_total += $held;
            next if $free <= $EPS;
            $free_total += $free;
            next if $left <= $EPS;
            my $t = $free < $left ? $free : $left;
            push @take, [ $q, 0 + sprintf( '%.3f', $t ) ];
            $left -= $t;
        }
        return $hold->( 'reserved-quant', "the quants that match hold " . ( $free_total + $reserved_total ) . ", all reserved already ($reserved_total)" ) if $free_total <= $EPS;
        return $hold->( 'short-stock', "$free_total of the $need is unreserved" . ( $reserved_total > $EPS ? " ($reserved_total reserved already)" : '' ) ) if $free_total + $EPS < $need;
    }
    my @lines;
    for my $t (@take) {
        my ( $q, $qty ) = @$t;
        $claimed->{ $q->{id} } += $qty;
        my $pr  = $q->{ $f->( quant => 'product' ) };
        my $lt  = $id->( $q->{ $f->( quant => 'lot' ) } );
        my $pk  = $id->( $q->{ $f->( quant => 'package' ) } );
        my $pid = $id->($pr);
        my $res = $result // ( $whole ? $pk : undef );
        push @lines, {
            named => 1, quant => $q->{id}, product => $pid, product_name => $nm->($pr), quantity => 0 + sprintf( '%.3f', $qty ),
            ( $lt ? ( lot => $lt, lot_name => $nm->( $q->{ $f->( quant => 'lot' ) } ) ) : () ),
            ( $pk ? ( package => $pk, package_name => $nm->( $q->{ $f->( quant => 'package' ) } ) ) : () ),
            ( $res ? ( result_package => $res, result_package_name => ( $res == ( $pk // 0 ) ? $nm->( $q->{ $f->( quant => 'package' ) } ) : $r->{result_package} ) ) : () ),
        };
    }
    return ( \@lines );
}

sub undo_custom ($class, $entry) { return $class->undo_change($entry) }

sub apply_custom ($class, $client, $c) {
    Odoo::Error->throw( kind => 'usage', message => "stock.transfer cannot apply kind '$c->{kind}'" ) if ( $c->{kind} // '' ) ne 'transfer';
    my $profile = Odoo::Ops::Profile->load( pack => 'stock', series => $client->server_series );
    return $class->apply( $client, $c, $profile );
}

# --- apply -----------------------------------------------------------------

sub apply ($class, $client, $c, $profile) {
    my $v  = $c->{vals};
    my $p  = $profile;
    my $f  = sub ($lm, $lf) { $p->has_field( $lm => $lf ) ? $p->field( $lm => $lf ) : undef };
    my $picking = $client->model( $p->model_name('picking') );
    my $move    = $client->model( $p->model_name('move') );
    my $line    = $client->model( $p->model_name('move_line') );
    my $series  = $client->server_series;

    # one line as the change always carried it, or the list of them
    my @lines = $v->{lines} ? @{ $v->{lines} } : ( { map { $_ => $v->{$_} } qw(product lot package result_package quantity) } );
    Odoo::Error->throw( kind => 'usage', message => "transfer $c->{key} has no lines" ) if !@lines;
    my ( @products, %demand );
    for my $l (@lines) {
        push @products, $l->{product} if !exists $demand{ $l->{product} };
        $demand{ $l->{product} } += $l->{quantity};
    }

    my $type_id = _internal_type( $client, $p, $v->{from} );
    my %prod = map { $_->{id} => $_ } @{ $client->model('product.product')->read( \@products, [ 'uom_id', 'display_name' ] ) };
    for my $id (@products) {
        Odoo::Error->throw( kind => 'fault', message => "transfer $c->{key}: product $id was not found" ) if !$prod{$id};
    }
    my %pick = (
        $f->( picking => 'type' )        => $type_id,
        $f->( picking => 'source' )      => $v->{from},
        $f->( picking => 'destination' ) => $v->{to},
        $f->( picking => 'origin' )      => defined $v->{origin} ? $v->{origin} : substr( $c->{key} // 'oom', 0, 64 ),
        $f->( picking => 'moves' )       => [ map { x2m_create( {
            $f->( move => 'name' ) ? ( $f->( move => 'name' ) => $prod{$_}{display_name} ) : (),
            $f->( move => 'product' )     => $_,
            $f->( move => 'demand' )      => 0 + sprintf( '%.3f', $demand{$_} ),
            $f->( move => 'uom' )         => $prod{$_}{uom_id}[0],
            $f->( move => 'source' )      => $v->{from},
            $f->( move => 'destination' ) => $v->{to},
        } ) } @products ],
    );
    my $reserve_only = ( $v->{stop} // '' ) eq 'reserved';
    my %named_p = map { $_->{product} => 1 } grep { $_->{named} } @lines;
    # 16: an immediate transfer reserves nothing; a transfer that stops at reserved is not one
    $pick{ $f->( picking => 'immediate' ) } = JSON::PP::true if $f->( picking => 'immediate' ) && !$reserve_only;
    my $pid = $picking->create( \%pick );
    $picking->call( 'action_confirm', [ [$pid] ] );
    return $class->_reserved( $client, $p, $c, $pid, \@lines, \%named_p, \%prod ) if $reserve_only;
    # SA6: the move ids are looked up after confirming, never assumed
    my %mv;
    for my $m ( @{ $move->search_read( [ [ $f->( move => 'picking' ), '=', $pid ] ], [ 'id', $f->( move => 'product' ) ] ) } ) {
        my $pr = $m->{ $f->( move => 'product' ) };
        $mv{ ref $pr ? $pr->[0] : $pr } = $m->{id};
    }
    for my $id (@products) {
        Odoo::Error->throw( kind => 'fault', message => "transfer $pid has no move for product $id after confirmation" ) if !$mv{$id};
    }
    # 17+: confirmation may have reserved lines of Odoo's choosing; ours replace them
    my $old = $line->search( [ [ $f->( move_line => 'picking' ), '=', $pid ] ] );
    $line->unlink($old) if @$old;
    for my $l (@lines) {
        my %ml = (
            $f->( move_line => 'move' )        => $mv{ $l->{product} },
            $f->( move_line => 'picking' )     => $pid,
            $f->( move_line => 'product' )     => $l->{product},
            $f->( move_line => 'source' )      => $v->{from},
            $f->( move_line => 'destination' ) => $v->{to},
            ( $l->{lot}            ? ( $f->( move_line => 'lot' ) => $l->{lot} ) : () ),
            ( $l->{package}        ? ( $f->( move_line => 'package' ) => $l->{package} ) : () ),
            ( $l->{result_package} ? ( $f->( move_line => 'result_package' ) => $l->{result_package} ) : () ),
            $f->( move_line => 'done' ) => $l->{quantity},
        );
        $ml{ $f->( move_line => 'picked' ) } = JSON::PP::true if $f->( move_line => 'picked' );
        $ml{product_uom_id} = $prod{ $l->{product} }{uom_id}[0];
        $line->create( \%ml );
    }
    my $ret = $picking->call( 'button_validate', [ [$pid] ] );
    if ( ref $ret eq 'HASH' && $ret->{res_model} ) {
        Odoo::Error->throw( kind => 'fault', message => "validation opened $ret->{res_model} on transfer $pid; the plan allowed no wizard" );
    }
    if ( $v->{note} ) {
        eval { $picking->call( 'message_post', [$pid], body => $v->{note}, message_type => 'comment', subtype_xmlid => 'mail.mt_note' ) };
    }
    my $after = $picking->read_one( $pid, [ $f->( picking => 'name' ), $f->( picking => 'state' ) ] );
    my $ok = ( $after->{ $f->( picking => 'state' ) } // '' ) eq 'done';
    # the quants the plan predicted
    my $quant = $client->model( $p->model_name('quant') );
    my %got;
    for my $e ( @{ $v->{expect} } ) {
        my $q = $quant->read_one( $e->{quant}, [ $f->( quant => 'quantity' ) ] );
        my $now = $q ? $q->{ $f->( quant => 'quantity' ) } : 0;
        $got{ $e->{quant} } = $now;
        $ok = 0 if abs( $now - $e->{quantity} ) > $EPS;
    }
    return { id => $pid, after => ( $ok ? { %$after, quants => \%got } : undef ), returned => $after->{ $f->( picking => 'name' ) },
        $class->_made( $p, $pid, $after ) };
}

# stop: reserved. Odoo reserves (confirmation did, for a type that reserves at confirmation; action_assign does
# the rest); what it holds is reported against what was planned. A short move is a fact, never a failure.
sub _reserved ($class, $client, $p, $c, $pid, $lines = [], $named = {}, $prod = {}) {
    my $v       = $c->{vals};
    my $f       = sub ($lm, $lf) { $p->field( $lm => $lf ) };
    my $picking = $client->model( $p->model_name('picking') );
    my @named   = grep { $_->{named} } @$lines;
    $class->_reserve_named( $client, $p, $c, $pid, \@named, $named, $prod ) if @named;
    # what Odoo chooses is for the rows that name nothing; the named ones are reserved already
    $picking->call( 'action_assign', [ [$pid] ] ) if grep { !$_->{named} } @$lines;
    if ( $v->{note} ) {
        eval { $picking->call( 'message_post', [$pid], body => $v->{note}, message_type => 'comment', subtype_xmlid => 'mail.mt_note' ) };
    }
    my $after = $picking->read_one( $pid, [ $f->( picking => 'name' ), $f->( picking => 'state' ) ] );
    my $moves = Odoo::Ops::Stock::Pickings->moves( $client, $p, $pid );
    my %answer = (
        pickings => [ { id => $pid, name => $after->{ $f->( picking => 'name' ) }, state => $after->{ $f->( picking => 'state' ) }, moves => $moves } ],
        name     => $after->{ $f->( picking => 'name' ) },
        state    => $after->{ $f->( picking => 'state' ) },
        short    => ( grep { $_->{short} } @$moves ) ? JSON::PP::true : JSON::PP::false,
        moves    => $moves,
        ( @named ? ( lines => [ map { my %l = %$_; delete $l{named}; \%l } @named ] ) : () ),
    );
    # reserved or waiting for stock: either is an open picking the caller finishes; done, cancelled or draft is not what was asked
    my $ok = ( $answer{state} // '' ) =~ ( @named && !( grep { !$_->{named} } @$lines ) ? qr/\Aassigned\z/ : qr/\A(?:assigned|confirmed|waiting|partially_available)\z/ );
    return { id => $pid, after => ( $ok ? { name => $answer{name}, state => $answer{state}, moves => $moves } : undef ), returned => \%answer,
        $class->_made( $p, $pid, $after ) };
}

# The picking this transfer created, told where ids are told: `reported` puts its id in the result's created
# ({ model => [ids] }) and `created` is the change's own list, [ { model, id, name, state } ]. custom keeps what it
# returns, so no caller breaks.
sub _made ($class, $p, $pid, $after) {
    my $f = sub ($lm, $lf) { $p->field( $lm => $lf ) };
    return ( reported => 'create',
        created => [ { model => $p->model_name('picking'), id => $pid, name => $after->{ $f->( picking => 'name' ) }, state => $after->{ $f->( picking => 'state' ) } } ] );
}

# whether a move line made by hand with a quantity reserves its quant (17 and later: the quantity is the reservation, picked
# not yet set); on 16 the reservation is a separate number only Odoo's assignment sets
sub _line_reserves ($class, $p) { $p->has_field( move_line => 'picked' ) ? 1 : 0 }

# the named lines: whatever Odoo reserved at confirmation on those moves is let go, and one move line per quant is made with
# its lot, package and result package. No action_assign: Odoo would choose again. 16 holds the reservation in reserved_uom_qty
# and 17 and later in quantity (not picked: picked is the person's or stock.validate's to say).
sub _reserve_named ($class, $client, $p, $c, $pid, $named_lines, $named_products, $prod) {
    my $v    = $c->{vals};
    my $f    = sub ($lm, $lf) { $p->has_field( $lm => $lf ) ? $p->field( $lm => $lf ) : undef };
    my $move = $client->model( $p->model_name('move') );
    my $line = $client->model( $p->model_name('move_line') );
    my %mv;
    for my $m ( @{ $move->search_read( [ [ $f->( move => 'picking' ), '=', $pid ] ], [ 'id', $f->( move => 'product' ) ] ) } ) {
        my $pr = $m->{ $f->( move => 'product' ) };
        $mv{ ref $pr ? $pr->[0] : $pr } = $m->{id};
    }
    for my $id ( keys %$named_products ) {
        Odoo::Error->throw( kind => 'fault', message => "transfer $pid has no move for product $id after confirmation" ) if !$mv{$id};
    }
    my $old = $line->search( [ [ $f->( move_line => 'move' ), 'in', [ map { $mv{$_} } sort keys %$named_products ] ] ] );
    $line->unlink($old) if @$old;
    my $held = $f->( move_line => 'reserved' ) // $f->( move_line => 'done' );
    for my $l (@$named_lines) {
        my %ml = (
            $f->( move_line => 'move' )        => $mv{ $l->{product} },
            $f->( move_line => 'picking' )     => $pid,
            $f->( move_line => 'product' )     => $l->{product},
            $f->( move_line => 'source' )      => $v->{from},
            $f->( move_line => 'destination' ) => $v->{to},
            ( $l->{lot}            ? ( $f->( move_line => 'lot' ) => $l->{lot} ) : () ),
            ( $l->{package}        ? ( $f->( move_line => 'package' ) => $l->{package} ) : () ),
            ( $l->{result_package} ? ( $f->( move_line => 'result_package' ) => $l->{result_package} ) : () ),
            $held            => $l->{quantity},
            product_uom_id   => $prod->{ $l->{product} }{uom_id}[0],
        );
        $line->create( \%ml );
    }
    return;
}

# the internal picking type of the warehouse that holds a location
sub _internal_type ($client, $p, $location) {
    my $f  = sub ($lm, $lf) { $p->field( $lm => $lf ) };
    my $loc = $client->model( $p->model_name('location') )->read_one( $location, [ $f->( location => 'warehouse' ) ] );
    my $wh  = ref $loc->{ $f->( location => 'warehouse' ) } ? $loc->{ $f->( location => 'warehouse' ) }[0] : undef;
    # archived included: a one-step warehouse hides its internal type, and a
    # picking of a hidden type is still a valid transfer
    my @domain = ( [ $f->( picking_type => 'code' ), '=', 'internal' ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] );
    push @domain, [ $f->( picking_type => 'warehouse' ), '=', $wh ] if $wh;
    my $types = $client->model( $p->model_name('picking_type') )->search( \@domain, limit => 1, order => 'active desc, id' );
    Odoo::Error->throw( kind => 'fault', message => 'no internal picking type' . ( $wh ? " for warehouse $wh" : '' ) ) if !@$types;
    return $types->[0];
}

1;
