use feature qw(say signatures); no warnings "experimental::signatures"; our ($F,$T,$cfg);
require '/srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/shoplib.pl';
for my $i (1..2) { for my $pl (3, 2) {
  my $r = attempt('core.read', model=>'product.product', fields=>'default_code,lst_price', pricelist=>$pl, max_age=>60, domain=>[['default_code','=','SHP-RCE-KG']]);
  say "pricelist=$pl max_age=60 call $i: ok=$r->{ok} cached=", $r->{report}{cached}, " age=", $r->{report}{age} // '-', " live=", $r->{report}{live} // '-', " rows=", JSON::PP->new->encode($r->{report}{rows}), " (", sprintf('%.2fs',$r->{took}), ")";
} }
my $s = attempt('core.read', model=>'product.product', fields=>'default_code,free_qty', max_age=>60, domain=>[['default_code','=','SHP-RCE-KG']]);
say "free_qty with max_age=60: cached=", $s->{report}{cached}, " live=", $s->{report}{live} // '-';
