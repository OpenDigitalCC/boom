#!/bin/bash
# The release proof in one command: the offline suite, then on the local
# cluster series 16 and 18 (live-series.sh, live-proof.sh over every live
# test and the crm_page one, the credit and recon pack tests), oomhr18 (OOM's own
# Odoo 18 with the HR and payroll modules: the key login, then t/60 as
# administrator; the HR stages run on this instance and on no other project's), shop16, shop18 and the pay pack on shop18 (pay.record and pay.settle). Usage: release-proof.sh
# Each step logs to tmp/proof-<version>-<step>.log (the version is the first
# line of debian/changelog); one line per step gives its exit. The last line
# is "release-proof: PASS" or "release-proof: FAIL" with the failing files by
# name. The live configs are the main checkout's tmp/ (a worktree has none);
# nothing here leaves the local cluster.
set -uo pipefail

repo=$(cd -- "$(dirname -- "$(readlink -f -- "$0")")/.." && pwd)
cd -- "$repo" || exit 2
# the catcher of the live cluster (aidev-ctr-1), reached over https: the tests' HTTP::Tiny verifies the
# certificate against SSL_CERT_FILE (the cluster's CA); a caller's own values stand
export ODOO_OOM_MAILCATCHER=${ODOO_OOM_MAILCATCHER:-https://mail.aidev-ctr-1.aidev-lan.lab.hps}
export SSL_CERT_FILE=${SSL_CERT_FILE:-/srv/projects/odoo/hosting/tmp/ctr1-ca.pem}
export ODOO_OOM_MAILPIT=${ODOO_OOM_MAILPIT:-$ODOO_OOM_MAILCATCHER}
cfgdir=/srv/projects/odoo/boom/tmp
mkdir -p tmp

read -r first < debian/changelog
version=${first#*\(}
version=${version%%\)*}
prefix=$repo/tmp/proof-$version

mapfile -t live_tests < <(ls t/*live*.t)
failed=()

# The files a prove summary names as failed, one per line.
failed_files() {
    perl -ne 'print "$1\n" if /^(\S+\.t)\s+\(Wstat/' -- "$1"
}

# step <name> <log> <command...>: run it into <log>, print one line, record failures.
step() {
    local name=$1 log=$2
    shift 2
    "$@" > "$log" 2>&1
    local rc=$?
    local bad=0
    [[ $rc -ne 0 ]] && bad=1
    # live-series.sh reports in its log, not in its exit
    if [[ $name == series* ]] && grep -qE 'Result: FAIL|Failed test' -- "$log"; then
        bad=1
    fi
    echo "release-proof: $name: exit $rc ($log)"
    if [[ $bad -eq 1 ]]; then
        local files
        files=$(failed_files "$log")
        if [[ -n $files ]]; then
            failed+=("$name: ${files//$'\n'/ }")
        else
            failed+=("$name")
        fi
    fi
}

echo "release-proof: version $version"
step offline "$prefix-offline.log" ./scripts/run-tests.sh --summary

for s in 16 18; do
    step "series $s" "$prefix-series$s.log" ./scripts/live-series.sh "$s"
    step "proof $s" "$prefix-proof$s.log" ./scripts/live-proof.sh "$s" "${live_tests[@]}" packs/crm_page/t/20-crm_page-live.t
    ODOO_OOM_LIVE_CREDIT=1 ODOO_OOM_LIVE_REPORT_CONF=$cfgdir/ops-session$s.conf \
        step "credit $s" "$prefix-credit$s.log" prove -Ilib -It/lib packs/credit/t/20-credit-live.t
    ODOO_OOM_LIVE_RECON=1 ODOO_OOM_OPS_CONF=$cfgdir/ops-local$s.conf \
        step "recon $s" "$prefix-recon$s.log" prove -Ilib -It/lib packs/recon/t/20-recon-live.t
done

step "proof oomhr18" "$prefix-proofoomhr18.log" ./scripts/live-proof.sh oomhr18 "${live_tests[@]}"
LIVE_AS_ADMIN=1 step "oomhr18 t/60 as admin" "$prefix-oomhr18-t60-admin.log" ./scripts/live-proof.sh oomhr18 t/60-hr-coverage-live.t

ODOO_OOM_LIVE_SHOP=1 ODOO_OOM_LIVE_SHOP_LATENCY=1 ODOO_OOM_OPS_CONF=$cfgdir/ops-shop16.conf ODOO_OOM_SHOP_DIR=$cfgdir \
    step shop16 "$prefix-shop16.log" prove -Ilib -It/lib packs/shop/t/20-shop-live.t packs/shop/t/30-shop-latency-live.t
ODOO_OOM_LIVE_SHOP=1 ODOO_OOM_LIVE_SHOP_LATENCY=1 ODOO_OOM_SHOP_NAME=shop18 ODOO_OOM_OPS_CONF=$cfgdir/ops-shop18.conf ODOO_OOM_SHOP_DIR=$cfgdir/shop18-secrets \
    step shop18 "$prefix-shop18.log" prove -Ilib -It/lib packs/shop/t/20-shop-live.t packs/shop/t/30-shop-latency-live.t
ODOO_OOM_LIVE_PAY=1 ODOO_OOM_OPS_CONF=$cfgdir/ops-shop18.conf ODOO_OOM_PAY_DIR=$cfgdir/shop18-secrets \
    ODOO_OOM_SHOP_NAME=shop18 ODOO_OOM_SHOP_DIR=$cfgdir/shop18-secrets \
    step pay18 "$prefix-pay18.log" prove -Ilib -It/lib packs/pay/t/20-pay-live.t packs/pay/t/21-pay-settle-live.t

if [[ ${#failed[@]} -eq 0 ]]; then
    echo "release-proof: PASS"
    exit 0
fi
echo "release-proof: FAIL"
printf 'release-proof: failed: %s\n' "${failed[@]}"
exit 1
