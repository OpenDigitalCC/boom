use feature qw(say signatures); no warnings "experimental::signatures"; our ($F,$T,$cfg);
require '/srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/shoplib.pl';
my $o = admin();
my $w = attempt('core.wizard', model=>'sale.advance.payment.inv', for=>'sale.order', records=>'2', method=>'create_invoices', values=>{advance_payment_method=>'delivered'});
show('invoice S00002 (Bramble)', $w, sub ($r) { $r });
my $inv = $w->{custom}[0]{returned}{created}[0]{id};
show("account.post $inv", attempt('account.post', move=>"$inv"));
say_json($o->model('account.move')->read([$inv],[qw(name state payment_state amount_total amount_untaxed amount_tax fiscal_position_id partner_id invoice_date_due invoice_payment_term_id)]));
say_json($o->model('res.partner')->search_read([['ref','=','SHP-B001']],[qw(name credit credit_limit)]));
say_json($o->model('sale.order')->search_read([['id','=',7]],[qw(name state partner_credit_warning)]));
# a new draft now shows the credit used
my $r = attempt('core.make', model=>'sale.order', 'set.partner_id'=>8);
my ($id) = @{ $r->{created}{'sale.order'} };
say_json($o->model('sale.order')->read([$id],[qw(name state amount_total partner_credit_warning)]));
say "draft id $id";
