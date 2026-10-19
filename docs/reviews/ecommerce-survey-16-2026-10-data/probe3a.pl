use feature qw(say signatures); no warnings "experimental::signatures"; our ($F,$T,$cfg);
require '/srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/shoplib.pl';
my $o = admin();
my %pid = map { $_->{default_code} => $_->{id} } @{ $o->model('product.product')->search_read([['default_code','like','SHP-']],['default_code']) };
my %loc = map { $_->{complete_name} => $_->{id} } @{ $o->model('stock.location')->search_read([['complete_name','like','%/Stock%']],['complete_name']) };
say_json(\%loc);
# stock for the other warehouse so that the warehouse context discriminates
my $wh1 = $o->model('stock.warehouse')->search_read([['code','=','WH']],['lot_stock_id'])->[0]{lot_stock_id}[0];
my $have = $o->model('stock.quant')->search([['location_id','=',$wh1],['product_id','=',$pid{'SHP-ALM-KG'}]]);
if (!@$have) {
  my $lot = $o->model('stock.lot')->search([['name','=','SHP-AL-A']])->[0];
  show('stock in WH (other warehouse): 100 kg almonds', attempt('core.make', model=>'stock.quant', 'set.product_id'=>$pid{'SHP-ALM-KG'}, 'set.location_id'=>$wh1, 'set.lot_id'=>$lot, 'set.quantity'=>'100'));
}
my @f = qw(free_qty qty_available virtual_available incoming_qty outgoing_qty);
for my $c (['none',{}],['warehouse SHOP(2)',{warehouse=>2}],['warehouse WH(1)',{warehouse=>1}],['location SHOP/Stock',{location=>$loc{'SHOP/Stock'}}],['location SHOP/Stock/A1',{location=>$loc{'SHOP/Stock/A1'}}],['location SHOP/Stock/A2',{location=>$loc{'SHOP/Stock/A2'}}],['lot AL-B',{lot_id=>$o->model('stock.lot')->search([['name','=','SHP-AL-B']])->[0]}]) {
  for my $code (qw(SHP-ALM-KG SHP-RCE-KG SHP-SAF-KG SHP-TEA-U)) {
    my $r = $o->execute_kw('product.product','read',[[$pid{$code}],\@f],{context=>$c->[1]})->[0];
    say sprintf("%-24s %-11s %s", $c->[0], $code, join(' ', map { "$_=$r->{$_}" } @f));
  }
}
say "-- via OOM core.read (the only context it takes is pricelist/archived):";
show('core.read free_qty ...', attempt('core.read', model=>'product.product', fields=>'default_code,free_qty,qty_available,virtual_available', limit=>20, domain=>[['default_code','like','SHP-']]), sub ($r) { $r->{rows} });
say "-- template level (website_sale_stock fields):";
show('template availability fields', attempt('core.read', model=>'product.template', fields=>'default_code,qty_available,virtual_available,show_availability,available_threshold,allow_out_of_stock_order,out_of_stock_message', limit=>20, domain=>[['default_code','like','SHP-']]), sub ($r) { $r->{rows} });
