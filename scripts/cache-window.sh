#!/bin/bash
# One constrained measurement window for the caching-1 spec (docs/specs/caching-1.md).
#
#   scripts/cache-window.sh LABEL CPUS BLKIO_WEIGHT_OR_DASH [cache-bench.pl options...]
#
# Limits the local 18's Odoo container (odoo-cluster-odoo18-a-1, shared by oomhr18 and demo18) for the
# duration of one cache-bench.pl run, then puts the original limits back. The original limits are
# read with `docker inspect` first and written to tmp/results/windows.log; the restore is in a trap
# so it runs if the run dies. The database container and every other container are never touched
# and nothing is restarted. The container name is fixed here on purpose.
#
# CPUS is the --cpus value for the window ("-" leaves the CPU limit alone); BLKIO_WEIGHT_OR_DASH is
# --blkio-weight (10..1000) or "-" to leave I/O alone. Everything after is passed to cache-bench.pl
# with --conf and --out already set. Not for the packages.
set -u

container=odoo-cluster-odoo18-a-1
repo=$(dirname -- "$(readlink -f -- "$0")")/..
conf=/srv/projects/odoo/boom/tmp/ops-local18.conf
outdir=$repo/tmp/results
log=$outdir/windows.log

label=${1:?label}
cpus=${2:?cpus or -}
blkio=${3:?blkio weight or -}
shift 3

# docker update reads a zero as "unchanged", so a block-I/O weight, once set, cannot be taken
# back to unset without recreating the container. Refused unless the owner has agreed.
if [ "$blkio" != "-" ] && [ "${CACHE_WINDOW_ALLOW_BLKIO:-}" != 1 ]; then
    echo "refused: a blkio weight cannot be unset with docker update; set CACHE_WINDOW_ALLOW_BLKIO=1 to accept that" >&2
    exit 2
fi

mkdir -p -- "$outdir"

fmt='cpus_nano={{.HostConfig.NanoCpus}} cpu_quota={{.HostConfig.CpuQuota}} cpu_period={{.HostConfig.CpuPeriod}} cpu_shares={{.HostConfig.CpuShares}} blkio_weight={{.HostConfig.BlkioWeight}} memory={{.HostConfig.Memory}} memory_swap={{.HostConfig.MemorySwap}}'

orig_nano=$(docker inspect --format '{{.HostConfig.NanoCpus}}' "$container") || exit 1
orig_blkio=$(docker inspect --format '{{.HostConfig.BlkioWeight}}' "$container") || exit 1
orig_line=$(docker inspect --format "$fmt" "$container")
orig_cpus=$(awk -v n="$orig_nano" 'BEGIN { printf "%.3f", n / 1000000000 }')

say() { printf '%s\n' "$*" | tee -a -- "$log"; }

restored=0
applied=0
restore() {
    [ "$restored" = 1 ] && return
    restored=1
    if [ "$applied" = 1 ]; then
        docker update --cpus "$orig_cpus" --blkio-weight "$orig_blkio" "$container" >/dev/null 2>&1 \
            || docker update --cpus "$orig_cpus" "$container" >/dev/null 2>&1
    fi
    now_line=$(docker inspect --format "$fmt" "$container")
    say "[$label] restore at $(date -u +%FT%TZ): $now_line"
    if [ "$now_line" = "$orig_line" ]; then
        say "[$label] RESTORED: limits equal the originals"
    else
        say "[$label] MISMATCH: originals were: $orig_line"
    fi
}
trap restore EXIT INT TERM HUP

say "[$label] container $container originals: $orig_line"
say "[$label] window start $(date -u +%FT%TZ): cpus=$cpus blkio_weight=$blkio"

args=()
[ "$cpus" != "-" ] && args+=(--cpus "$cpus")
[ "$blkio" != "-" ] && args+=(--blkio-weight "$blkio")
if [ ${#args[@]} -gt 0 ]; then
    applied=1
    docker update "${args[@]}" "$container" >/dev/null 2>&1 \
        || say "[$label] docker update refused: ${args[*]}"
fi
say "[$label] in force: $(docker inspect --format "$fmt" "$container")"
say "[$label] cgroup: $(docker exec "$container" sh -c 'cat /sys/fs/cgroup/cpu.max 2>&1; cat /sys/fs/cgroup/io.weight 2>&1; cat /sys/fs/cgroup/io.bfq.weight 2>&1' | tr '\n' ' ')"
say "[$label] load before: $(docker stats --no-stream --format 'cpu={{.CPUPerc}} mem={{.MemUsage}}' "$container")"

perl "$repo/scripts/cache-bench.pl" --conf "$conf" --out "$outdir" --label "$label" "$@"
rc=$?

say "[$label] load after: $(docker stats --no-stream --format 'cpu={{.CPUPerc}} mem={{.MemUsage}}' "$container")"
say "[$label] window end $(date -u +%FT%TZ) (bench exit $rc)"
restore
exit $rc
