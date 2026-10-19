#!/bin/bash
# one daemon for shop16 (own runtime, state and cache dirs under tmp/), a few timed changes through it, then stop it
cd /srv/projects/odoo/oom/.claude/worktrees/sh1
base=/srv/projects/odoo/oom/.claude/worktrees/sh1/tmp/oomd-shop
rm -rf $base
mkdir -p $base/run $base/state $base/cache
chmod 700 $base $base/run $base/state $base/cache
export XDG_RUNTIME_DIR=$base/run XDG_STATE_HOME=$base/state XDG_CACHE_HOME=$base/cache
conf=/srv/projects/odoo/oom/tmp/ops-shop16.conf
bin/oomd --name shop16s1 --config $conf
bin/oomd status
TIMEFORMAT='%R s'
for qty in 6.000 7.000 8.000 9.000; do
    echo "-- via oomd, qty $qty"
    echo -n "plan:  "
    { time bin/oom-ops --daemon shop16s1 run core.set --conf $conf --set model=sale.order.line --set id=35 --set set.product_uom_qty=$qty > $base/plan.txt ; } 2>&1
    plan=$(sed -n 's/.*--plan //p' $base/plan.txt)
    echo -n "apply: "
    { time bin/oom-ops --daemon shop16s1 apply --conf $conf --plan "$plan" > /dev/null ; } 2>&1
done
echo -n "read via oomd: "
{ time bin/oom-ops --daemon shop16s1 run core.read --conf $conf --set model=sale.order.line --set ids=35 --set fields=product_uom_qty > /dev/null ; } 2>&1
bin/oomd --check --name shop16s1; echo "check exit $?"
