#!/bin/bash
# Odoo cluster container limits for testing: one verb per request, so a test
# never needs an inline docker command. The owner allows changing the Odoo
# containers' CPU and block-I/O limits for testing (2026-10-18). Only
# odoo-cluster-odooNN-<slot>-1 containers are accepted: the shared database,
# the proxy and every other container are refused. Nothing is restarted.
#
#   container-limits.sh show <container>
#   container-limits.sh save <container>            record the current limits
#   container-limits.sh set <container> <cpus> [blkio-weight]
#   container-limits.sh restore <container>         back to what save recorded
#
# Saved limits live in tmp/container-limits/<container>.env (git-ignored).
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
store=$repo/tmp/container-limits

usage() { sed -n '2,13p' "$0" >&2; exit 2; }

verb=${1:-}
name=${2:-}
[[ -n $verb && -n $name ]] || usage
[[ $name =~ ^odoo-cluster-odoo[0-9]+-[ab]-1$ ]] || { echo "refused: $name is not an Odoo slot container" >&2; exit 2; }
docker inspect "$name" > /dev/null 2>&1 || { echo "no such container: $name" >&2; exit 1; }

show() {
    docker inspect -f 'cpus={{.HostConfig.NanoCpus}} blkio_weight={{.HostConfig.BlkioWeight}} memory={{.HostConfig.Memory}}' "$name"
}

case $verb in
    show)
        show
        ;;
    save)
        mkdir -p "$store"
        show > "$store/$name.env"
        echo "saved: $(cat "$store/$name.env")"
        ;;
    set)
        cpus=${3:-}
        weight=${4:-}
        [[ $cpus =~ ^[0-9]+(\.[0-9]+)?$ ]] || { echo "cpus must be a number, e.g. 1.0" >&2; exit 2; }
        [[ -f $store/$name.env ]] || { echo "save $name first, so restore has its originals" >&2; exit 2; }
        args=(--cpus "$cpus")
        if [[ -n $weight ]]; then
            [[ $weight =~ ^[0-9]+$ ]] && (( weight >= 10 && weight <= 1000 )) || { echo "blkio weight is 10 to 1000" >&2; exit 2; }
            args+=(--blkio-weight "$weight")
        fi
        docker update "${args[@]}" "$name" > /dev/null
        echo "set: $(show)"
        ;;
    restore)
        [[ -f $store/$name.env ]] || { echo "nothing saved for $name" >&2; exit 1; }
        saved=$(cat "$store/$name.env")
        nano=${saved#cpus=}; nano=${nano%% *}
        weight=${saved#*blkio_weight=}; weight=${weight%% *}
        cpus=$(awk -v n="$nano" 'BEGIN { if (n == 0) print "0"; else printf "%.3f", n / 1000000000 }')
        args=(--cpus "$cpus")
        # docker reads a blkio weight of 0 as "leave unchanged", so a saved 0 cannot be put back this way
        (( weight > 0 )) && args+=(--blkio-weight "$weight")
        docker update "${args[@]}" "$name" > /dev/null
        echo "restored: $(show)"
        (( weight == 0 )) && echo "note: the saved blkio weight was 0 (unset); docker cannot unset it once set" >&2
        exit 0
        ;;
    *)
        usage
        ;;
esac
