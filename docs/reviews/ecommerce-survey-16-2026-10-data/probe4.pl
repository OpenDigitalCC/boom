use feature qw(say signatures); no warnings "experimental::signatures"; our ($F,$T,$cfg);
require '/srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/shoplib.pl';
my $o = admin();
my $pt = $o->model('product.tag')->fields; say "product.tag fields: ", join ' ', sort grep { !/^(create|write|__|display)/ } keys %$pt;
my $pr = $o->model('product.ribbon')->fields; say "product.ribbon fields: ", join ' ', sort grep { !/^(create|write|__|display)/ } keys %$pr;
my %base = ( detailed_type=>'product', sale_ok=>$T, website_published=>$T, taxes_id=>['Standard rate sales (20%, VAT included)'], uom_id=>'Units', uom_po_id=>'Units', tracking=>'none', list_price=>'9.50' );
show('products for the end-of-line probe', attempt('core.import', model=>'product.template', key=>['default_code'], on_match=>'overwrite', lookup=>{uom_id=>'name',uom_po_id=>'name',taxes_id=>'name'}, records=>[ map { { %base, default_code=>"SHP-EOL$_", name=>"End-of-line probe $_" } } 1..5 ]));
show('tag End of line', attempt('core.import', model=>'product.tag', key=>['name'], records=>[ { name=>'End of line' } ]));
my ($tag) = @{ $o->model('product.tag')->search([['name','=','End of line']]) };
show('tag EOL1 (core.import m2m by name)', attempt('core.import', model=>'product.template', key=>['default_code'], on_match=>'overwrite', lookup=>{product_tag_ids=>'name'}, records=>[ { default_code=>'SHP-EOL1', product_tag_ids=>['End of line'] } ]));
# EOL2: sale_ok off; EOL3: unpublished; EOL4: archived; EOL5 stays normal
my %t = map { $_->{default_code}=>$_->{id} } @{ $o->model('product.template')->search_read([['default_code','like','SHP-EOL']],['default_code']) };
show('EOL2 sale_ok=false', attempt('core.set', model=>'product.template', id=>$t{'SHP-EOL2'}, 'set.sale_ok'=>0));
show('EOL3 website_published=false', attempt('core.set', model=>'product.template', id=>$t{'SHP-EOL3'}, 'set.website_published'=>0));
show('EOL4 archived (core.archive)', attempt('core.archive', model=>'product.template', ids=>"$t{'SHP-EOL4'}"));
my $feat = sub ($label, $dom, %o) { my $r = attempt('core.read', model=>'product.template', fields=>'default_code,sale_ok,website_published,active,product_tag_ids', domain=>[['default_code','like','SHP-EOL'],@$dom], limit=>20, %o); say "$label => ", join(', ', map { $_->{default_code} } @{ $r->{report}{rows} }); };
$feat->('plain read, no filter (active only)', []);
$feat->('plain read, archived included', [], archived=>1);
$feat->('featured = published and sale_ok', [['website_published','=',1],['sale_ok','=',1]]);
$feat->('featured, and not tagged End of line', [['website_published','=',1],['sale_ok','=',1],['product_tag_ids','not in',[$tag]]]);
$feat->('tagged End of line', [['product_tag_ids','in',[$tag]]]);
# can an order still take each
my %pid = map { $_->{default_code}=>$_->{id} } @{ $o->model('product.product')->search_read([['default_code','like','SHP-EOL']],['default_code'], context=>{active_test=>$F}) };
for my $c (sort keys %pid) { my $r = attempt('core.make', model=>'sale.order', 'set.partner_id'=>7, 'lines.order_line'=>[{product_id=>$pid{$c}, product_uom_qty=>1}]); say "order line for $c => ", $r->{ok} ? 'made' : "REFUSED: $r->{error}"; }
