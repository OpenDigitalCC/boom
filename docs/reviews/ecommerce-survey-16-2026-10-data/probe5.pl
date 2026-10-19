use feature qw(say signatures); no warnings "experimental::signatures"; our ($F,$T,$cfg);
require '/srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/shoplib.pl';
my $o = admin();
for my $m (qw(product.template product.product)) {
  my $f = $o->model($m)->fields;
  say "$m: ", join('; ', map { "$_ ($f->{$_}{type} -> $f->{$_}{relation})" } grep { /alternative|accessory|optional/ } sort keys %$f);
}
show('template: alternatives, accessories for almonds and tea', attempt('core.read', model=>'product.template', fields=>'default_code,alternative_product_ids,accessory_product_ids,optional_product_ids', domain=>[['default_code','in',['SHP-ALM-KG','SHP-TEA-U','SHP-CSH-KG']]]), sub ($r) { $r->{rows} });
show('variant: the same fields on product.product', attempt('core.read', model=>'product.product', fields=>'default_code,alternative_product_ids,accessory_product_ids', domain=>[['default_code','in',['SHP-ALM-KG','SHP-TEA-U']]]), sub ($r) { $r->{rows} });
