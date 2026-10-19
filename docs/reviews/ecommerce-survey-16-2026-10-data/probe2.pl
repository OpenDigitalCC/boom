use feature qw(say signatures); no warnings "experimental::signatures"; our ($F,$T,$cfg);
require '/srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/shoplib.pl';
my $o = admin();
my %pid = map { $_->{default_code} => $_->{id} } @{ $o->model('product.product')->search_read([['default_code','like','SHP-']],['default_code']) };
say "== get_contextual_price through core.action (OOM) vs the draft line price Odoo makes ==";
for my $case ( [ 'consumer (Alice, pricelist 2)', 2, 7, [qw(SHP-TEA-U SHP-ALM-KG SHP-RCE-KG)], 1 ], [ 'business (Bramble, pricelist 3)', 3, 8, [qw(SHP-TEA-U SHP-ALM-KG SHP-RCE-KG)], 12 ] ) {
    my ($lab,$pl,$partner,$codes,$qty) = @$case;
    for my $c (@$codes) {
        my $q = $qty;
        my $r = attempt('core.action', model=>'product.product', record=>"$pid{$c}", method=>'get_contextual_price', context=>{pricelist=>$pl, quantity=>$q});
        my $said = $r->{ok} ? $r->{custom}[0]{returned}{says} : $r->{error};
        $said =~ s/^.*Odoo answered with //;
        # the price the order line gets for the same partner and quantity
        my $mk = attempt('core.make', model=>'sale.order', 'set.partner_id'=>$partner, 'lines.order_line'=>[{product_id=>$pid{$c}, product_uom_qty=>$q}]);
        my ($so) = @{ $mk->{created}{'sale.order'} // [] };
        my $ln = $so ? $o->model('sale.order.line')->search_read([['order_id','=',$so]],[qw(price_unit price_subtotal price_total tax_id)])->[0] : {};
        say sprintf("%-34s %-11s qty %-3s get_contextual_price=%-8s line price_unit=%-8s subtotal=%-8s total=%-8s taxes=%s  (draft order %s)", $lab, $c, $q, $said, $ln->{price_unit}, $ln->{price_subtotal}, $ln->{price_total}, JSON::PP->new->encode($ln->{tax_id}), $so);
    }
}
say "== what the pricelist parameter of core.read gives on 16 ==";
show('core.read product.product pricelist=3', attempt('core.read', model=>'product.product', fields=>'default_code,lst_price,list_price', pricelist=>3, domain=>[['default_code','in',['SHP-RCE-KG','SHP-TEA-U']]]), sub ($r) { $r->{rows} });
show('core.read product.product no pricelist', attempt('core.read', model=>'product.product', fields=>'default_code,lst_price,list_price', domain=>[['default_code','in',['SHP-RCE-KG','SHP-TEA-U']]]), sub ($r) { $r->{rows} });
