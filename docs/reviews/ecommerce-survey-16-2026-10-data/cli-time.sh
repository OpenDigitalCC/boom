#!/bin/bash
# wall clock of one line-quantity change through oom-ops, a new process for each of the plan and the apply
cd /srv/projects/odoo/oom/.claude/worktrees/sh1
conf=/srv/projects/odoo/oom/tmp/ops-shop16.conf
TIMEFORMAT='%R s'
one() {
    label=$1; qty=$2; cache=$3
    export XDG_CACHE_HOME=$cache
    echo "-- $label (qty $qty)"
    echo -n "plan:  "
    { time bin/oom-ops run core.set --conf $conf --set model=sale.order.line --set id=35 --set set.product_uom_qty=$qty > /srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/cli-plan.txt ; } 2>&1
    plan=$(sed -n 's/.*--plan //p' /srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/cli-plan.txt)
    echo -n "apply: "
    { time bin/oom-ops apply --conf $conf --plan "$plan" > /dev/null ; } 2>&1
}
fresh=$(mktemp -d /srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/cold-XXXX)
one "cold process, nothing remembered" 3.000 $fresh
one "new process, cache filled by the run before" 4.000 $fresh
one "new process, cache filled again" 5.000 $fresh
echo -n "read:  "
{ time bin/oom-ops run core.read --conf $conf --set model=sale.order.line --set ids=35 --set fields=product_uom_qty,price_unit > /dev/null ; } 2>&1
rm -rf "$fresh" /srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/cli-plan.txt
