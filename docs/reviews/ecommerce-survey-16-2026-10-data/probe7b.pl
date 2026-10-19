use feature qw(say signatures); no warnings "experimental::signatures"; our ($F,$T,$cfg);
require '/srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/shoplib.pl';
my $o = admin();
my %pid = map { $_->{default_code} => $_->{id} } @{ $o->model('product.product')->search_read([['default_code','like','SHP-']],['default_code']) };
my @f = qw(free_qty qty_available virtual_available outgoing_qty);
sub avail ($label,@codes) { for my $code (@codes) { my $r = $o->execute_kw('product.product','read',[[$pid{$code}],\@f],{context=>{warehouse=>2}})->[0]; say sprintf("  %-9s %-11s %s", $label, $code, join(' ', map { "$_=$r->{$_}" } @f)); } }
sub moves ($name) {
  for my $p (@{ $o->model('stock.picking')->search_read([['origin','=',$name]],[qw(name state move_type)]) }) {
    say "  picking $p->{name} state=$p->{state} move_type=$p->{move_type}";
    for my $m (@{ $o->model('stock.move')->search_read([['picking_id','=',$p->{id}]],[qw(product_id product_uom_qty reserved_availability state)]) }) { say "    move $m->{product_id}[1] demand=$m->{product_uom_qty} reserved=$m->{reserved_availability} state=$m->{state}"; }
    for my $l (@{ $o->model('stock.move.line')->search_read([['picking_id','=',$p->{id}]],[qw(product_id lot_id location_id reserved_uom_qty)]) }) { say "    line $l->{product_id}[1] lot=".($l->{lot_id}?$l->{lot_id}[1]:'-')." from=$l->{location_id}[1] reserved=$l->{reserved_uom_qty}"; }
  }
}
sub mk ($label,$partner,$lines) { my $r = attempt('core.make', model=>'sale.order', 'set.partner_id'=>$partner, 'lines.order_line'=>$lines); show("make $label", $r); my ($id) = @{ $r->{created}{'sale.order'} }; return $id }
sub conf ($label,$id) { my $r = attempt('sale.confirm', order=>"$id"); show("sale.confirm $label", $r); my $so=$o->model('sale.order')->read_one($id,[qw(name state picking_ids)]); say "  order $so->{name} state=$so->{state}"; moves($so->{name}); }
say "=== FEFO: confirm S00002 (Bramble: 3.5 kg almonds, 12.5 kg rice, 4 tea) ==="; avail('before',qw(SHP-ALM-KG SHP-RCE-KG SHP-TEA-U)); conf('S00002',2); avail('after',qw(SHP-ALM-KG SHP-RCE-KG SHP-TEA-U));
say "=== short stock: saffron 0.5 kg ordered, 0.25 on hand ==="; avail('before',qw(SHP-SAF-KG));
my $o3 = mk('Alice saffron 0.5', 7, [ {product_id=>$pid{'SHP-SAF-KG'}, product_uom_qty=>'0.500'} ]);
conf('order 3',$o3); avail('after',qw(SHP-SAF-KG));
say "=== a second order takes what the first needed: almonds 20 kg each, free now ==="; avail('before',qw(SHP-ALM-KG));
my $o4 = mk('Alice almonds 20', 7, [ {product_id=>$pid{'SHP-ALM-KG'}, product_uom_qty=>'20.000'} ]);
my $o5 = mk('Bramble almonds 20', 8, [ {product_id=>$pid{'SHP-ALM-KG'}, product_uom_qty=>'20.000'} ]);
conf('order 4 (first)',$o4); avail('after4',qw(SHP-ALM-KG)); conf('order 5 (second, stock gone)',$o5); avail('after5',qw(SHP-ALM-KG));
say "orders: $o3 $o4 $o5";
