use feature qw(say signatures); no warnings "experimental::signatures"; our ($F,$T,$cfg);
require '/srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/shoplib.pl';
my $o = admin();
sub t ($label, $code) { my $r = eval { $code->() }; if ($@) { my $m = ref $@ ? $@->message : "$@"; $m =~ s/\s+/ /g; say "## $label => ERROR ", substr($m,0,500) } else { say "## $label => ", JSON::PP->new->canonical->allow_nonref->encode($r) } }
my %pid = map { $_->{default_code} => $_->{id} } @{ $o->model('product.product')->search_read([['default_code','like','SHP-']],['default_code']) };
my %tid = map { $_->{default_code} => $_->{id} } @{ $o->model('product.template')->search_read([['default_code','like','SHP-']],['default_code']) };
for my $pl ([1,'public'],[2,'consumer'],[3,'business']) {
  for my $c (qw(ALM-KG RCE-KG TEA-U SAF-KG)) {
    for my $q (1,12) {
      t("product.product get_contextual_price pricelist=$pl->[1] SHP-$c qty $q", sub { $o->execute_kw('product.product','get_contextual_price',[[$pid{"SHP-$c"}]],{context=>{pricelist=>$pl->[0],quantity=>$q}}) });
    }
  }
}
t('template get_contextual_price (business, alm, 3 kg)', sub { $o->execute_kw('product.template','get_contextual_price',[[$tid{'SHP-ALM-KG'}]],{context=>{pricelist=>3,quantity=>3}}) });
t('decimal qty 2.345 rce business', sub { $o->execute_kw('product.product','get_contextual_price',[[$pid{'SHP-RCE-KG'}]],{context=>{pricelist=>3,quantity=>12.345}}) });
# tax handling: the included tax compute_all
t('tax compute_all incl 14.40', sub { $o->execute_kw('account.tax','compute_all',[[12],14.4,1,1.0]) });
t('tax compute_all incl 14.40 (positional currency GBP=144)', sub { $o->execute_kw('account.tax','compute_all',[[12],14.4,144,1.0]) });
t('tax compute_all with product id', sub { $o->execute_kw('account.tax','compute_all',[[12],14.4,144,1.0,$pid{'SHP-ALM-KG'},8]) });
t('fpos map_tax', sub { $o->execute_kw('account.fiscal.position','map_tax',[[1],[12]]) });
t('fpos map_tax return', sub { $o->execute_kw('account.fiscal.position','map_tax',[[1],[12]]) });
say_json($o->model('account.tax')->search_read([['name','like','Standard rate sales']],[qw(id name price_include)]));
