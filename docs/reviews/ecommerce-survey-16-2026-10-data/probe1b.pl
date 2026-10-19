use feature qw(say signatures); no warnings "experimental::signatures"; our ($F,$T,$cfg);
require '/srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/shoplib.pl';
say "login: ", $cfg->get('login');
sub fieldwise ( $model, @fields ) {
    my ( @ok, @bad );
    for my $f (@fields) {
        my $r = attempt( 'core.read', model => $model, fields => $f, limit => 1 );
        if ( $r->{ok} ) { push @ok, $f }
        else { ( my $m = $r->{error} ) =~ s/\n.*//s; $m =~ s/This operation.*//; push @bad, "$f => $m" }
    }
    say "## $model readable: @ok";
    say "   refused: $_" for @bad;
}
fieldwise( 'product.template', qw(name list_price taxes_id alternative_product_ids accessory_product_ids uom_id website_published is_published qty_available virtual_available incoming_qty outgoing_qty available_threshold show_availability allow_out_of_stock_order out_of_stock_message weight tracking use_expiration_date description_sale categ_id product_variant_ids attribute_line_ids product_tag_ids sale_ok active detailed_type currency_id website_url website_ribbon_id standard_price barcode default_code optional_product_ids) );
fieldwise( 'product.product', qw(display_name lst_price list_price price free_qty qty_available virtual_available incoming_qty outgoing_qty default_code barcode product_template_attribute_value_ids combination_indices taxes_id standard_price volume weight packaging_ids) );
fieldwise( 'res.partner', qw(name ref type parent_id street city zip country_id email phone property_product_pricelist property_account_position_id credit_limit use_partner_credit_limit credit debit total_invoiced child_ids commercial_partner_id is_company vat property_payment_term_id customer_rank) );
fieldwise( 'delivery.carrier', qw(name delivery_type fixed_price free_over price_rule_ids is_published website_published product_id) );
fieldwise( 'stock.warehouse', qw(name code lot_stock_id) );
fieldwise( 'stock.lot', qw(name) );
fieldwise( 'uom.uom', qw(name rounding) );
fieldwise( 'account.tax', qw(name amount price_include) );
fieldwise( 'sale.order', qw(name state partner_id partner_invoice_id partner_shipping_id amount_total amount_untaxed amount_tax order_line carrier_id delivery_status invoice_status warehouse_id pricelist_id fiscal_position_id invoice_ids picking_ids partner_credit_warning payment_term_id) );
fieldwise( 'sale.order.line', qw(order_id product_id product_uom_qty price_unit price_subtotal price_total tax_id discount qty_delivered qty_invoiced is_delivery) );
fieldwise( 'account.move', qw(name state payment_state amount_total move_type partner_id invoice_date_due amount_residual) );
