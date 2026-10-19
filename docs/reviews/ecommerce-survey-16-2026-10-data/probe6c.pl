use feature qw(say signatures); no warnings "experimental::signatures"; our ($F,$T,$cfg,$SHARE);
require '/srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/shoplib.pl';
$SHARE = 1;
my $o = admin();
my %pid = map { $_->{default_code} => $_->{id} } @{ $o->model('product.product')->search_read([['default_code','like','SHP-']],['default_code']) };
my ($customer, $label, $order) = @ARGV; $order += 0; $customer += 0;
my @rows;
sub T ($what, $r) { push @rows, sprintf("%-46s %s  %.2fs", $what, ($r->{ok} ? 'ok ' : 'ERR'), $r->{took}); say $rows[-1]; say "    ", ($r->{error} // '') if !$r->{ok}; $r }
sub snap ($what) {
  my $m = $o->model('sale.order')->read_one($order,[qw(amount_untaxed amount_tax amount_total carrier_id pricelist_id)]);
  my $ls = $o->model('sale.order.line')->search_read([['order_id','=',$order]],[qw(id product_id product_uom_qty price_unit price_subtotal is_delivery)]);
  say "    $what: total=$m->{amount_total} (untaxed $m->{amount_untaxed}, tax $m->{amount_tax}) pricelist=$m->{pricelist_id}[1] lines: ", join('; ', map { "#$_->{id} ".($_->{is_delivery}?'DELIVERY':substr($_->{product_id}[1],0,22))." qty=$_->{product_uom_qty} unit=$_->{price_unit}" } @$ls);
}
say "== $label (order $order, partner $customer) ==";
my $r;
$r = T('line add: rice 5.000 kg (first call in process)', attempt('core.make', model=>'sale.order.line', 'set.order_id'=>$order, 'set.product_id'=>$pid{'SHP-RCE-KG'}, 'set.product_uom_qty'=>'5.000'));
my ($l1) = @{ $r->{created}{'sale.order.line'} };
$r = T('line add: almonds 1.250 kg', attempt('core.make', model=>'sale.order.line', 'set.order_id'=>$order, 'set.product_id'=>$pid{'SHP-ALM-KG'}, 'set.product_uom_qty'=>'1.250'));
my ($l2) = @{ $r->{created}{'sale.order.line'} };
$r = T('line add: tea tin 2', attempt('core.make', model=>'sale.order.line', 'set.order_id'=>$order, 'set.product_id'=>$pid{'SHP-TEA-U'}, 'set.product_uom_qty'=>2));
my ($l3) = @{ $r->{created}{'sale.order.line'} };
snap('after three adds');
$r = T('quantity change, decimal: rice 5 -> 2.345', attempt('core.set', model=>'sale.order.line', id=>$l1, 'set.product_uom_qty'=>'2.345'));
snap('after 2.345');
$r = T('quantity change across a price break: rice -> 12.000', attempt('core.set', model=>'sale.order.line', id=>$l1, 'set.product_uom_qty'=>'12.000'));
snap('after 12');
$r = T('delivery 1/3: wizard update_price (by weight)', attempt('core.wizard', model=>'choose.delivery.carrier', for=>'sale.order', records=>"$order", method=>'update_price', values=>{carrier_id=>3}));
my $wid = $r->{custom}[0]{returned}{wizard_id};
$r = T('delivery 2/3: read the wizard price', attempt('core.read', model=>'choose.delivery.carrier', ids=>"$wid", fields=>'delivery_price,display_price'));
my $price = $r->{report}{rows}[0]{delivery_price};
$r = T("delivery 3/3: wizard button_confirm ($price)", attempt('core.wizard', model=>'choose.delivery.carrier', for=>'sale.order', records=>"$order", method=>'button_confirm', values=>{carrier_id=>3, delivery_price=>$price}));
snap('after delivery');
$r = T('basket read: order, then its lines', attempt('core.read', model=>'sale.order.line', domain=>[['order_id','=',$order]], fields=>'product_id,product_uom_qty,price_unit,price_subtotal,price_total,is_delivery'));
$r = T('line remove: core.action unlink (almonds)', attempt('core.action', model=>'sale.order.line', record=>"$l2", method=>'unlink'));
snap('after remove');
for my $l (@{ $o->model('sale.order.line')->search([['order_id','=',$order]]) }) { T("empty the basket: unlink line $l", attempt('core.action', model=>'sale.order.line', record=>"$l", method=>'unlink')) }
snap('emptied');
