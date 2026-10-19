#!/bin/bash
# make a line, then take it back with revert (the other way to remove a line OOM has)
cd /srv/projects/odoo/oom/.claude/worktrees/sh1
conf=/srv/projects/odoo/oom/tmp/ops-shop16.conf
bin/oom-ops run core.make --conf $conf --set model=sale.order.line --set set.order_id=8 --set set.product_id=6 --set set.product_uom_qty=1 > tmp/rv-plan.txt
plan=$(sed -n 's/.*--plan //p' tmp/rv-plan.txt)
bin/oom-ops apply --conf $conf --plan "$plan" > tmp/rv-apply.txt
grep -E "created|made|journal" tmp/rv-apply.txt | head -5
journal=$(sed -n 's/^journal: //p' tmp/rv-apply.txt)
bin/oom-ops revert --conf $conf --journal "$journal" 2>&1 | tail -8
