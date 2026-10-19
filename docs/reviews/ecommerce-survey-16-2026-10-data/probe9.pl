use feature qw(say signatures); no warnings "experimental::signatures"; our ($F,$T,$cfg);
require '/srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/shoplib.pl';
my $o = admin();
sub inv ($id) { my $m = $o->model('account.move')->read_one($id,[qw(name state payment_state amount_total amount_residual amount_untaxed amount_tax partner_id invoice_origin journal_id fiscal_position_id invoice_line_ids)]); say_json($m); }
my $w = attempt('core.wizard', model=>'sale.advance.payment.inv', for=>'sale.order', records=>'1', method=>'create_invoices', values=>{advance_payment_method=>'delivered'});
show('invoice order S00001 through the wizard', $w); 
say_json($w->{custom});
