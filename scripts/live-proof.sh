#!/bin/bash
# Live proof of the mailing pack and the mailshot tool against one local
# series (the demo instance that tmp/ops-local<S>.conf points at, with the
# cluster's mail catcher). Usage: live-proof.sh [series] [test files...]
# A named instance (oomhr18) uses tmp/ops-<name>-key.conf (an API key of a stamped test login) for the files that
# need a key, and tmp/ops-<name>.conf (a password) as the session config, as ops-session<series>.conf is for the
# numbered series. Default series 16, default tests t/83 and t/85. Every live gate the
# mailing and runner tests look for is set here, so the caller sets none.
# ODOO_OOM_LIVE_MAILOP_CONF names where the mailing tests write the config
# of the mailing-operator user they make (see below).
set -euo pipefail

repo=$(dirname -- "$(readlink -f -- "$0")")/..
cd -- "$repo"
# the catcher of the live cluster (aidev-ctr-1), reached over https: the tests' HTTP::Tiny verifies the
# certificate against SSL_CERT_FILE (the cluster's CA); a caller's own values stand
export ODOO_OOM_MAILCATCHER=${ODOO_OOM_MAILCATCHER:-https://mail.aidev-ctr-1.aidev-lan.lab.hps}
export SSL_CERT_FILE=${SSL_CERT_FILE:-/srv/projects/odoo/hosting/tmp/ctr1-ca.pem}
export ODOO_OOM_MAILPIT=${ODOO_OOM_MAILPIT:-$ODOO_OOM_MAILCATCHER}

series=16
conf_name=
if [[ ${1:-} =~ ^[0-9]+$ ]]; then
    series=$1
    shift
elif [[ ${1:-} =~ ^[a-z]+[0-9]+$ ]]; then
    # a named instance (oomhr18): tmp/ops-<name>.conf is a password credential, tmp/ops-<name>-key.conf the key one
    conf_name=$1
    series=${1##*[a-z]}
    shift
fi
if [[ -n $conf_name ]]; then
    conf=$repo/tmp/ops-$conf_name.conf
else
    conf=$repo/tmp/ops-local$series.conf
fi
# a worktree has no tmp/: the main checkout's config then (docs/specs/README.md)
[[ -f $conf ]] || conf=/srv/projects/odoo/boom/tmp/$(basename -- "$conf")
if [[ ! -f $conf ]]; then
    echo "live-proof: no config $conf" >&2
    exit 2
fi
# the password config stays the session config; the key config, when there is one, is the ops config
password_conf=$conf
if [[ -n $conf_name ]]; then
    keyconf=$repo/tmp/ops-$conf_name-key.conf
    [[ -f $keyconf ]] || keyconf=/srv/projects/odoo/boom/tmp/ops-$conf_name-key.conf
    # LIVE_AS_ADMIN=1 keeps the password (administrator) config for files that need more than the test login holds
    [[ -f $keyconf && ${LIVE_AS_ADMIN:-0} != 1 ]] && conf=$keyconf
fi
if [[ $# -eq 0 ]]; then
    set -- t/83-mailshot-tool-live.t t/85-mailing-live.t
fi

export ODOO_OOM_OPS_CONF=$conf
# t/90 and t/93 read this live config (a key login); a named instance has none, so they skip
live=$repo/tmp/live-local$series.conf
[[ -f $live ]] || live=/srv/projects/odoo/boom/tmp/live-local$series.conf
export ODOO_OOM_TEST_CONF=/nonexistent
[[ -z $conf_name && -f $live ]] && ODOO_OOM_TEST_CONF=$live
# a custom change declares its calls and an apply makes only those (Odoo::Ops::Guard)
export OOM_STRICT_CALLS=1
export ODOO_OOM_LIVE_MAILING=1
export ODOO_OOM_LIVE_RUNNER=1
export ODOO_OOM_LIVE_DOCUMENTS=1
export ODOO_OOM_LIVE_IMPORT=1
export ODOO_OOM_LIVE_ARCHIVE=1
export ODOO_OOM_LIVE_USER=1
export ODOO_OOM_LIVE_ACTIONS=1
export ODOO_OOM_LIVE_QUALITY=1
export ODOO_OOM_LIVE_FIELDPOLICY=1
export ODOO_OOM_LIVE_MARSHAL47=1
export ODOO_OOM_LIVE_AUDIT=1
export ODOO_OOM_LIVE_ACCOUNTS=1
export ODOO_OOM_LIVE_SESSION=1
export ODOO_OOM_LIVE_KEYS=1
export ODOO_OOM_LIVE_DISCUSS=1
export ODOO_OOM_LIVE_CHATTER=1
export ODOO_OOM_LIVE_NOTE=1
export ODOO_OOM_LIVE_PERF=1
export ODOO_OOM_LIVE_OOMD=1
export ODOO_OOM_LIVE_RUNS6=1
export ODOO_OOM_LIVE_FILE=1
export ODOO_OOM_LIVE_STOCK6=1
export ODOO_OOM_LIVE_STOCK55=1
export ODOO_OOM_LIVE_STOCK56=1
export ODOO_OOM_LIVE_STOCK57=1
export ODOO_OOM_LIVE_STOCK65=1
export ODOO_OOM_LIVE_STOCK68=1
export ODOO_OOM_LIVE_RUNAPPLY=1
export ODOO_OOM_LIVE_DATACACHE=1
export ODOO_OOM_LIVE_ATTACH=1
export ODOO_OOM_LIVE_LATENCY=1
export ODOO_OOM_LIVE_LAB36=1
export ODOO_OOM_LIVE_HELPDESK=1
export ODOO_OOM_LIVE_ACCT40=1
export ODOO_OOM_LIVE_CREDIT=1
export ODOO_OOM_LIVE_QUIET43=1
# the directory of the helpdesk portal and service configs (ops-hd<series>-a1, -a2, -b1, -svc)
export ODOO_OOM_HD_DIR
ODOO_OOM_HD_DIR=$(dirname -- "$conf")
# (the user and accounts tests make a user and send Odoo's reset mail: the catcher takes it)
# the documents test needs a password-credential config beside the key one
session=$repo/tmp/ops-session$series.conf
[[ -n $conf_name ]] && session=$password_conf
[[ -f $session ]] || session=/srv/projects/odoo/boom/tmp/ops-session$series.conf
if [[ -f $session ]]; then
    export ODOO_OOM_LIVE_REPORT=1
    export ODOO_OOM_LIVE_REPORT_CONF=$session
fi

# the mailing tests make a user with the mass-mailing group only and write a
# password-credential config copy for it at this path (the main checkout's
# tmp/, beside the ops config; never committed, removed by the test)
export ODOO_OOM_LIVE_MAILOP_CONF
ODOO_OOM_LIVE_MAILOP_CONF=$(dirname -- "$conf")/ops-mailop$series.conf

log=$repo/tmp/live-proof-${conf_name:-$series}.log
echo "== live proof on ${conf_name:-$series}: $*"
if prove -Ilib -It/lib "$@" > "$log" 2>&1; then
    tail -4 -- "$log"
else
    status=$?
    cat -- "$log"
    exit "$status"
fi
