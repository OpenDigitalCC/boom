#!/bin/bash
# Offline test suite from the repo root, whatever the caller's cwd.
# Extra arguments go to prove (e.g. a single test file, or -v).
# A live config is ignored unless ODOO_OOM_TEST_CONF is set by the caller.
set -euo pipefail

repo=$(dirname -- "$(readlink -f -- "$0")")/..
cd -- "$repo"

if [[ $# -eq 0 ]]; then
    set -- t/
    # every plan the suite makes is noted here, for t/99-declared-buckets.t to
    # check against what each operation declares (only a whole-suite run)
    export OOM_PLAN_OBSERVE="$repo/tmp/observed-plans.jsonl"
    rm -f -- "$OOM_PLAN_OBSERVE"
fi
export ODOO_OOM_TEST_CONF=${ODOO_OOM_TEST_CONF:-/nonexistent}
exec prove -l "$@"
