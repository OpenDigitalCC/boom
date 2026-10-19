use feature qw(say signatures); no warnings "experimental::signatures"; our ($F,$T,$cfg);
require '/srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/shoplib.pl';
my $o = admin();
sub pk ($name) { for my $p (@{ $o->model('stock.picking')->search_read([['origin','=',$name]],[qw(name state)]) }) { say "  picking $p->{name} state=$p->{state}"; for my $m (@{ $o->model('stock.move')->search_read([['picking_id','=',$p->{id}]],[qw(product_id product_uom_qty reserved_availability state)]) }) { say "    move $m->{product_id}[1] demand=$m->{product_uom_qty} reserved=$m->{reserved_availability} state=$m->{state}" } } }
my ($saf) = @{ $o->model('product.product')->search([['default_code','=','SHP-SAF-KG']]) };
sub fq { my $r = $o->execute_kw('product.product','read',[[$saf],[qw(free_qty virtual_available outgoing_qty)]],{context=>{warehouse=>2}})->[0]; join ' ', map {"$_=$r->{$_}"} qw(free_qty virtual_available outgoing_qty) }
say "saffron before: ", fq(); pk('S00006');
show('sale.cancel S00006', attempt('sale.cancel', order=>'6')); pk('S00006'); say "saffron after: ", fq();
show('sale.cancel S00003 (partly reserved)', attempt('sale.cancel', order=>'3')); pk('S00003'); say "saffron after: ", fq();
