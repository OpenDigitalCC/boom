use feature qw(say signatures); no warnings "experimental::signatures"; our ($F,$T,$cfg);
require '/srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/shoplib.pl';
say "login: ", $cfg->get('login');
my $brief = sub ($rep) { my $rows = $rep->{rows} // []; { count => $rep->{count}, first => $rows->[0] } };
my @reads = (
    [ 'product.template', 'name,list_price,taxes_id,alternative_product_ids,accessory_product_ids,uom_id,website_published,qty_available,available_threshold,show_availability' ],
    [ 'product.product', 'display_name,lst_price,free_qty,qty_available,virtual_available,product_template_attribute_value_ids' ],
    [ 'product.attribute', 'name,value_ids' ],
    [ 'product.attribute.value', 'name,attribute_id' ],
    [ 'product.template.attribute.line', 'product_tmpl_id,attribute_id,value_ids' ],
    [ 'product.template.attribute.value', 'name,price_extra' ],
    [ 'product.pricelist', 'name,currency_id,item_ids' ],
    [ 'product.pricelist.item', 'pricelist_id,product_tmpl_id,min_quantity,compute_price,fixed_price,percent_price' ],
    [ 'account.tax', 'name,amount,price_include' ],
    [ 'account.fiscal.position', 'name' ],
    [ 'delivery.carrier', 'name,delivery_type,fixed_price,price_rule_ids' ],
    [ 'delivery.price.rule', 'carrier_id,variable,max_value,list_base_price' ],
    [ 'product.tag', 'name' ],
    [ 'product.category', 'name' ],
    [ 'uom.uom', 'name,rounding' ],
    [ 'stock.warehouse', 'name,code' ],
    [ 'stock.quant', 'product_id,quantity' ],
    [ 'stock.lot', 'name,expiration_date' ],
    [ 'stock.location', 'name' ],
    [ 'res.partner', 'name,ref,type,parent_id,property_product_pricelist,property_account_position_id,credit_limit' ],
    [ 'res.users', 'login' ],
    [ 'res.company', 'name' ],
    [ 'sale.order', 'name,state,partner_id,amount_total' ],
    [ 'sale.order.line', 'order_id,product_id,product_uom_qty' ],
    [ 'account.move', 'name,state,payment_state,amount_total' ],
    [ 'account.payment', 'name,state' ],
    [ 'stock.picking', 'name,state' ],
    [ 'ir.config_parameter', 'key' ],
);
for my $r (@reads) { show( "read $r->[0]", attempt( 'core.read', model => $r->[0], fields => $r->[1], limit => 50 ), $brief ) }
