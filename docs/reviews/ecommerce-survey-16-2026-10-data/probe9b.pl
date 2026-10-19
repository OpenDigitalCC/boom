use feature qw(say signatures); no warnings "experimental::signatures"; our ($F,$T,$cfg);
require '/srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/shoplib.pl';
my $o = admin();
sub inv ($id) { my $m = $o->model('account.move')->read_one($id,[qw(name state payment_state amount_total amount_residual amount_untaxed amount_tax invoice_origin journal_id invoice_line_ids)]); say_json($m); }
inv(1);
show('account.post INV 1', attempt('account.post', move=>'1')); inv(1);
my $bank = $o->model('account.journal')->search([['type','=','bank']])->[0];
my $pay = attempt('core.wizard', model=>'account.payment.register', for=>'account.move', records=>'1', method=>'action_create_payments', values=>{journal_id=>$bank});
show('register payment (bank journal, defaults)', $pay);
inv(1);
say_json($o->model('account.payment')->search_read([],[qw(name state amount journal_id payment_method_line_id partner_id reconciled_invoice_ids is_reconciled is_matched move_id payment_type outstanding_account_id)]));
say_json($o->model('account.move.line')->search_read([['move_id','in',[1,$o->model('account.payment')->search_read([],['move_id'])->[0]{move_id}[0]]]],[qw(move_id account_id debit credit reconciled amount_residual matching_number)]));
say_json($o->model('account.partial.reconcile')->search_read([],[qw(debit_move_id credit_move_id amount)]));
