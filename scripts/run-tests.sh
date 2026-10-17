#!/bin/bash
# Offline test suite from the repo root, whatever the caller's cwd.
# Extra arguments go to prove (e.g. a single test file, or -v).
# `--summary` as the first argument keeps the full output in tmp/test-log.txt
# and prints only the closing lines (the whole log when a test fails).
# A live config is ignored unless ODOO_OOM_TEST_CONF is set by the caller.
set -euo pipefail

repo=$(dirname -- "$(readlink -f -- "$0")")/..
cd -- "$repo"

summary=0
if [[ ${1:-} == --summary ]]; then
    summary=1
    shift
fi

if [[ $# -eq 0 ]]; then
    set -- t/
    # every plan the suite makes is noted here, for t/99-declared-buckets.t to
    # check against what each operation declares (only a whole-suite run)
    export OOM_PLAN_OBSERVE="$repo/tmp/observed-plans.jsonl"
    rm -f -- "$OOM_PLAN_OBSERVE"
fi
export ODOO_OOM_TEST_CONF=${ODOO_OOM_TEST_CONF:-/nonexistent}
# the offline suite remembers nothing in the user's own cache directory
export XDG_CACHE_HOME=${XDG_CACHE_HOME:-$repo/tmp/test-cache}

if [[ $summary -eq 0 ]]; then
    exec prove -l "$@"
fi

log=$repo/tmp/test-log.txt
if prove -l "$@" > "$log" 2>&1; then
    tail -4 -- "$log"
else
    status=$?
    cat -- "$log"
    exit "$status"
fi
