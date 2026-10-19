use feature qw(say signatures); no warnings "experimental::signatures"; our ($F,$T,$cfg);
require '/srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/shoplib.pl';
my $o = admin();
my %pid = map { $_->{default_code} => $_->{id} } @{ $o->model('product.product')->search_read([['default_code','like','SHP-']],['default_code']) };
my @f = qw(free_qty qty_available virtual_available outgoing_qty);
sub avail ($label) { for my $code (qw(SHP-ALM-KG SHP-RCE-KG SHP-TEA-U)) { my $r = $o->execute_kw('product.product','read',[[$pid{$code}],\@f],{context=>{warehouse=>2}})->[0]; say sprintf("  %-9s %-11s %s", $label, $code, join(' ', map { "$_=$r->{$_}" } @f)); } }
sub moves ($name) {
  for my $p (@{ $o->model('stock.picking')->search_read([['origin','=',$name]],[qw(name state picking_type_id location_id location_dest_id scheduled_date move_type)]) }) {
    say "  picking $p->{name} state=$p->{state} type=$p->{picking_type_id}[1] from=$p->{location_id}[1] to=$p->{location_dest_id}[1]";
    for my $m (@{ $o->model('stock.move')->search_read([['picking_id','=',$p->{id}]],[qw(product_id product_uom_qty reserved_availability state)]) }) {
      say "    move $m->{product_id}[1] demand=$m->{product_uom_qty} reserved=$m->{reserved_availability} state=$m->{state}";
    }
    for my $l (@{ $o->model('stock.move.line')->search_read([['picking_id','=',$p->{id}]],[qw(product_id lot_id location_id reserved_uom_qty qty_done)]) }) {
      say "    line $l->{product_id}[1] lot=".($l->{lot_id}?$l->{lot_id}[1]:'-')." from=$l->{location_id}[1] reserved=$l->{reserved_uom_qty}";
    }
  }
}
say "before:"; avail('before');
my $r1 = attempt('sale.confirm', order=>'1');
show('sale.confirm S00001 (Alice)', $r1);
say "after confirm S00001:"; avail('after1'); moves('S00001');
say_json($o->model('sale.order')->read([1],[qw(name state date_order delivery_status invoice_status picking_ids)]));
