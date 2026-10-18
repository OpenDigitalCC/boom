#!/bin/bash
# Offline test suite from the repo root, whatever the caller's cwd.
# Extra arguments go to prove (e.g. a single test file, or -v).
# `--summary` as the first argument keeps the full output in tmp/test-log.txt
# and prints only the closing lines (the whole log when a test fails).
# `--pack <name>` (before or after --summary) runs that pack's own t/ with this
# harness and fake (packs/<name>/t); the whole suite runs every pack's offline tests too.
# A live config is ignored unless ODOO_OOM_TEST_CONF is set by the caller.
set -euo pipefail

repo=$(dirname -- "$(readlink -f -- "$0")")/..
cd -- "$repo"

summary=0
if [[ ${1:-} == --summary ]]; then
    summary=1
    shift
fi

if [[ ${1:-} == --pack ]]; then
    pack=${2:-}
    if [[ -z $pack || ! -d packs/$pack/t ]]; then
        echo "run-tests: no pack '$pack' under packs/ with a t/ directory" >&2
        exit 2
    fi
    shift 2
    set -- "packs/$pack/t/" "$@"
elif [[ $# -eq 0 ]]; then
    set -- t/ packs/*/t/
    # every plan the suite makes is noted here, for t/99-declared-buckets.t to
    # check against what each operation declares (only a whole-suite run)
    export OOM_PLAN_OBSERVE="$repo/tmp/observed-plans.jsonl"
    rm -f -- "$OOM_PLAN_OBSERVE"
fi
# an apply of a custom change makes only the calls it declared (Odoo::Ops::Guard)
export OOM_STRICT_CALLS=1
export ODOO_OOM_TEST_CONF=${ODOO_OOM_TEST_CONF:-/nonexistent}
# the offline suite remembers nothing in the user's own cache directory
export XDG_CACHE_HOME=${XDG_CACHE_HOME:-$repo/tmp/test-cache}
# the tests see only the packs they name: never the installed odoo-oom-packs
export ODOO_OOM_PACK_DIRS=${ODOO_OOM_PACK_DIRS:-/nonexistent}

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
