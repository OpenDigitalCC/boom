#!/bin/bash
# The development cluster (/srv/projects/odoo/hosting/odoo-cluster) from the
# OOM checkout, one verb per recurring request, so each is one command:
#
#   cluster.sh instances                      the instance lines of cluster.conf
#   cluster.sh hosts                          which instance names resolve here
#   cluster.sh modules <domain>               installed module names, one per line
#   cluster.sh has <domain> <module>...       yes/no per module
#   cluster.sh install <domain> <mod,...>     odoo-instance.sh module-install
#   cluster.sh instance-add <domain> <stack> <db> [mod,...]
#   cluster.sh admin-password <domain>        rotate the admin password (never printed)
#   cluster.sh restart <stack> <a|b>          slot restart (python changes)
#   cluster.sh custom <stack>                 what custom/<stack> holds
#   cluster.sh container <series>             the running container of a series
#   cluster.sh src <series> <path> [pattern]  cat (or grep -n) a file of the
#                                             Odoo source inside that container;
#                                             <path> is relative to the source root
#   cluster.sh find <series> <pattern>        file names matching under addons/
#
# Nothing here reaches the network; a clone of an OCA repository into
# custom/<stack> stays an inline git command.
set -euo pipefail

cluster=/srv/projects/odoo/hosting/odoo-cluster
odoo_instance=$cluster/bin/odoo-instance.sh
odoo_cluster=$cluster/bin/odoo-cluster.sh
src_root=/opt/odoo/custom/src/odoo

verb=${1:-}
shift || true

container_of() {
    local series=$1 slot
    slot=$(awk -v s="odoo$series" '$1=="instance" && $4==s {for(i=1;i<=NF;i++) if($i=="slot") print $(i+1); exit}' "$cluster/cluster.conf")
    [[ -n $slot ]] || slot=a
    echo "odoo-cluster-odoo${series}-${slot}-1"
}

module_names() {
    "$odoo_instance" module-list "$1" installed 2>/dev/null \
        | perl -ne 'print "$1\n" if /^\s*"name"\s*:\s*"([^"]+)"/'
}

case $verb in
    instances)
        awk '$1=="instance" || $1=="staging" || $1=="stack"' "$cluster/cluster.conf"
        ;;
    hosts)
        for h in localhost ai-dev ai-dev.local demo.localhost demo16.localhost demo17.localhost demo18.localhost; do
            if getent hosts "$h" > /dev/null; then echo "$h: resolves"; else echo "$h: no"; fi
        done
        ;;
    modules)
        [[ $# -eq 1 ]] || { echo "usage: cluster.sh modules <domain>" >&2; exit 2; }
        module_names "$1"
        ;;
    has)
        [[ $# -ge 2 ]] || { echo "usage: cluster.sh has <domain> <module>..." >&2; exit 2; }
        domain=$1; shift
        names=$(module_names "$domain")
        for m in "$@"; do
            if grep -qx -- "$m" <<< "$names"; then echo "$m: installed"; else echo "$m: not installed"; fi
        done
        ;;
    install)
        [[ $# -eq 2 ]] || { echo "usage: cluster.sh install <domain> <mod,...>" >&2; exit 2; }
        "$odoo_instance" module-install "$1" "$2" 2>&1 | tail -4
        ;;
    instance-add)
        # the cluster script traces its commands with a leading "+ ", and the
        # admin-password step's trace carries the generated password: drop
        # every trace line, keep the notes
        [[ $# -ge 3 ]] || { echo "usage: cluster.sh instance-add <domain> <stack> <db> [mod,...]" >&2; exit 2; }
        "$odoo_cluster" instance-add "$@" 2>&1 | grep -v -e '^+ ' -e '^| ' -e 'password' | tail -8
        ;;
    admin-password)
        [[ $# -eq 1 ]] || { echo "usage: cluster.sh admin-password <domain>" >&2; exit 2; }
        "$odoo_instance" admin-password "$1" > /dev/null 2>&1 || { echo "admin-password failed for $1" >&2; exit 1; }
        echo "rotated: the new admin password of $1 is in secrets/instances/$1/admin.password (never printed)"
        ;;
    restart)
        [[ $# -eq 2 ]] || { echo "usage: cluster.sh restart <stack> <a|b>" >&2; exit 2; }
        "$odoo_cluster" slot-restart "$1" "$2" 2>&1 | tail -3
        ;;
    custom)
        [[ $# -eq 1 ]] || { echo "usage: cluster.sh custom <stack>" >&2; exit 2; }
        ls -la "$cluster/custom/$1"
        ;;
    container)
        [[ $# -eq 1 ]] || { echo "usage: cluster.sh container <series>" >&2; exit 2; }
        container_of "$1"
        ;;
    src)
        [[ $# -ge 2 ]] || { echo "usage: cluster.sh src <series> <path> [pattern]" >&2; exit 2; }
        c=$(container_of "$1")
        if [[ $# -ge 3 ]]; then
            docker exec "$c" grep -n -- "$3" "$src_root/$2"
        else
            docker exec "$c" cat -- "$src_root/$2"
        fi
        ;;
    find)
        [[ $# -eq 2 ]] || { echo "usage: cluster.sh find <series> <pattern>" >&2; exit 2; }
        c=$(container_of "$1")
        docker exec "$c" find "$src_root/addons" -path "*$2*" -not -path "*/__pycache__/*" | sed "s|^$src_root/||"
        ;;
    *)
        sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
        exit 2
        ;;
esac
