use feature qw(say signatures); no warnings "experimental::signatures"; our ($F,$T,$cfg);
require '/srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/shoplib.pl';
my $o = admin();
my %pid = map { $_->{default_code} => $_->{id} } @{ $o->model('product.product')->search_read([['default_code','like','SHP-']],['default_code']) };
my ($tmpl) = @{ $o->model('product.template')->search([['default_code','=','SHP-SAF-KG']]) };
show('saffron: out-of-stock orders not allowed', attempt('core.set', model=>'product.template', id=>$tmpl, 'set.allow_out_of_stock_order'=>0));
my $r = attempt('core.make', model=>'sale.order', 'set.partner_id'=>7, 'lines.order_line'=>[{product_id=>$pid{'SHP-SAF-KG'}, product_uom_qty=>'1.000'}]);
show('make order with saffron 1 kg (none free)', $r);
my ($id) = @{ $r->{created}{'sale.order'} // [] };
if ($id) { show("confirm order $id with allow_out_of_stock_order off", attempt('sale.confirm', order=>"$id")); say_json($o->model('sale.order')->read([$id],[qw(name state)])); }
show('saffron: put it back', attempt('core.set', model=>'product.template', id=>$tmpl, 'set.allow_out_of_stock_order'=>1));
