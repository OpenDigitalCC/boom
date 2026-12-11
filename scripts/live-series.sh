#!/bin/bash
# The whole live suite against one local series. Usage: live-series.sh <series>
S=$1
O=/srv/projects/odoo/boom    # the configs live in the main checkout's tmp/
# run the checkout this script is in (a worktree's tests), not the main one
cd -- "$(dirname -- "$(readlink -f -- "$0")")/.." || exit 2
# the catcher of the live cluster (aidev-ctr-1), reached over https: the tests' HTTP::Tiny verifies the
# certificate against SSL_CERT_FILE (the cluster's CA); a caller's own values stand
export ODOO_OOM_MAILCATCHER=${ODOO_OOM_MAILCATCHER:-https://mail.aidev-ctr-1.aidev-lan.lab.hps}
export SSL_CERT_FILE=${SSL_CERT_FILE:-/srv/projects/odoo/hosting/tmp/ctr1-ca.pem}
export ODOO_OOM_MAILPIT=${ODOO_OOM_MAILPIT:-$ODOO_OOM_MAILCATCHER}
OPS="$O/tmp/ops-local$S.conf"
LIVE="$O/tmp/live-local$S.conf"
run() { printf "%s: " "$1"; shift; "$@" 2>&1 | grep -E "^Result|^Files|Failed test|^# " | head -6 | tr '\n' ' '; echo; }
echo "== series $S $(date -u +%FT%TZ)"
for pack in crm stock; do
  printf "core.check %s: " "$pack"
  perl -Ilib bin/oom-ops run core.check --conf "$OPS" --set pack=$pack 2>/dev/null \
    | perl -MJSON::PP -0ne 'my $j=eval{decode_json($_)}; print $j ? JSON::PP->new->canonical->encode($j->{profile}{validation}) . " profile-warnings=" . scalar(@{$j->{profile}{warnings}}) . " behaviour-warnings=" . scalar(grep { @{$_->{warnings}} } values %{$j->{behaviours}}) . "\n" : "ERROR\n"'
done
for t in t/99-integration.t t/98-integration-write.t t/97-integration-session.t t/95-usecases.t t/90-properties-live.t t/93-json2-live.t; do
  run "$t" env ODOO_OOM_TEST_CONF="$LIVE" prove -l "$t"
done
run t/92-partner-behaviour-live.t env ODOO_OOM_TEST_CONF="$LIVE" ODOO_OOM_OPS_CONF="$OPS" ODOO_OOM_LIVE_PARTNER=1 prove -l t/92-partner-behaviour-live.t
run t/91-comms-live.t env ODOO_OOM_OPS_CONF="$OPS" ODOO_OOM_TEST_CONF="$LIVE" ODOO_OOM_LIVE_COMMS=1 prove -l t/91-comms-live.t
run t/96-core-import-live.t env ODOO_OOM_OPS_CONF="$OPS" ODOO_OOM_LIVE_IMPORT=1 prove -l t/96-core-import-live.t
run t/89-migration-leftovers-live.t env ODOO_OOM_OPS_CONF="$OPS" ODOO_OOM_LIVE_IMPORT=1 prove -l t/89-migration-leftovers-live.t
run t/94-stock-live.t env ODOO_OOM_OPS_CONF="$OPS" ODOO_OOM_LIVE_STOCK=1 prove -l t/94-stock-live.t
run t/88-stock-dispatch-live.t env ODOO_OOM_OPS_CONF="$OPS" ODOO_OOM_LIVE_STOCK=1 prove -l t/88-stock-dispatch-live.t
run t/194-stock-55-live.t env ODOO_OOM_OPS_CONF="$OPS" ODOO_OOM_LIVE_STOCK55=1 prove -l t/194-stock-55-live.t
run t/196-stock-56-live.t env ODOO_OOM_OPS_CONF="$OPS" ODOO_OOM_LIVE_STOCK56=1 prove -l t/196-stock-56-live.t
run t/35-core-user-live.t env ODOO_OOM_OPS_CONF="$OPS" ODOO_OOM_LIVE_USER=1 prove -l t/35-core-user-live.t
run t/36-core-attach-live.t env ODOO_OOM_OPS_CONF="$OPS" ODOO_OOM_LIVE_ATTACH=1 prove -l t/36-core-attach-live.t
printf "doctor: "; perl -Ilib bin/oom-ops doctor --conf "$OPS" 2>&1 | tail -1
echo "== done $(date -u +%FT%TZ)"
