#!/bin/bash
# Live proof of the mailing pack and the mailshot tool against one local
# series (the demo instance that tmp/ops-local<S>.conf points at, with the
# cluster's mail catcher). Usage: live-proof.sh [series] [test files...]
# A named instance (hr18) uses tmp/ops-<name>.conf. Default series 16, default tests t/83 and t/85. Every live gate the
# mailing and runner tests look for is set here, so the caller sets none.
# ODOO_OOM_LIVE_MAILOP_CONF names where the mailing tests write the config
# of the mailing-operator user they make (see below).
set -euo pipefail

repo=$(dirname -- "$(readlink -f -- "$0")")/..
cd -- "$repo"

series=16
conf_name=
if [[ ${1:-} =~ ^[0-9]+$ ]]; then
    series=$1
    shift
elif [[ ${1:-} =~ ^[a-z]+[0-9]+$ ]]; then
    # a named instance (hr18): its config is tmp/ops-<name>.conf and is a password credential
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
[[ -f $conf ]] || conf=/srv/projects/odoo/oom/tmp/$(basename -- "$conf")
if [[ ! -f $conf ]]; then
    echo "live-proof: no config $conf" >&2
    exit 2
fi
if [[ $# -eq 0 ]]; then
    set -- t/83-mailshot-tool-live.t t/85-mailing-live.t
fi

export ODOO_OOM_OPS_CONF=$conf
export ODOO_OOM_LIVE_MAILING=1
export ODOO_OOM_LIVE_RUNNER=1
export ODOO_OOM_LIVE_DOCUMENTS=1
export ODOO_OOM_LIVE_IMPORT=1
export ODOO_OOM_LIVE_ARCHIVE=1
export ODOO_OOM_LIVE_USER=1
export ODOO_OOM_LIVE_ACTIONS=1
export ODOO_OOM_LIVE_AUDIT=1
export ODOO_OOM_LIVE_ACCOUNTS=1
export ODOO_OOM_LIVE_SESSION=1
export ODOO_OOM_LIVE_KEYS=1
export ODOO_OOM_LIVE_DISCUSS=1
export ODOO_OOM_LIVE_PERF=1
export ODOO_OOM_LIVE_OOMD=1
export ODOO_OOM_LIVE_RUNS6=1
export ODOO_OOM_LIVE_FILE=1
export ODOO_OOM_LIVE_STOCK6=1
export ODOO_OOM_LIVE_DATACACHE=1
# (the user and accounts tests make a user and send Odoo's reset mail: the catcher takes it)
# the documents test needs a password-credential config beside the key one
session=$repo/tmp/ops-session$series.conf
[[ -n $conf_name ]] && session=$conf
[[ -f $session ]] || session=/srv/projects/odoo/oom/tmp/ops-session$series.conf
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
