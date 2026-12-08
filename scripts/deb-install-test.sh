#!/bin/sh
# Runs INSIDE a clean debian:trixie container with the worktree at /deb.
# Proves the Depends lists: the three debs install together, every module loads
# (the Odoo::Accounts stub warns once, which is expected), the three
# commands run, and the registry scan requires every pack.
set -e
V=$(sed -n '1s/^libodoo-oom-perl (\([^)]*\)).*/\1/p' /deb/debian/changelog)
apt-get update -qq
apt-get install -y -qq --no-install-recommends /deb/dist/libodoo-oom-perl_${V}_all.deb /deb/dist/odoo-oom-tools_${V}_all.deb /deb/dist/odoo-oom-packs_${V}_all.deb > /tmp/apt.log 2>&1 || { tail -20 /tmp/apt.log; exit 1; }
echo "installed: $(dpkg-query -W -f='${Package} ${Version}\n' libodoo-oom-perl odoo-oom-tools odoo-oom-packs | tr '\n' ';')"
n=0
for f in $(find /usr/share/perl5/Odoo -name '*.pm' | sort); do
    m=$(echo "$f" | sed 's|/usr/share/perl5/||; s|/|::|g; s|\.pm$||')
    perl -M"$m" -e 1 2>/tmp/warn.log || { echo "FAILED to load $m"; cat /tmp/warn.log; exit 1; }
    n=$((n+1))
done
echo "modules loaded: $n"
perl -MOdoo::Ops -e 'print "Odoo::Ops VERSION $Odoo::Ops::VERSION\n"'
perl -MOdoo::Ops::Registry -e 'my $r = Odoo::Ops::Registry->new; print "registry: ", scalar(my @n = $r->names), " operations\n"'
perl -MOdoo::Tools::Mailshot -MOdoo::Tools::Accounts -e 'print "tools: Mailshot $Odoo::Tools::Mailshot::VERSION, Accounts $Odoo::Tools::Accounts::VERSION\n"'
perl -MOdoo::Accounts -e 'print "stub: ", Odoo::Accounts->can("provision") ? "ok" : "MISSING", "\n"' 2>&1 | tr '\n' ' '; echo
oom-ops --help > /dev/null || { echo "oom-ops --help failed"; exit 1; }
oom-accounts --help > /dev/null 2>&1 || { echo "oom-accounts --help failed"; exit 1; }
oom-mailshot --help > /dev/null || { echo "oom-mailshot --help failed"; exit 1; }
oom-mailshot send --help > /dev/null || { echo "oom-mailshot send --help failed"; exit 1; }
echo "oom-ops, oom-accounts, oom-mailshot --help: ok"
test -f /usr/share/man/man1/oom-mailshot.1.gz && test -f /usr/share/man/man1/oom-accounts.1.gz && echo "man pages: ok"
# the files each package owns: the tools' modules are not in the library package
dpkg -L libodoo-oom-perl | grep -E 'Odoo/Tools|Odoo/Accounts.pm|oom-accounts|oom-mailshot' && { echo "library package owns a tools file"; exit 1; }
dpkg -L odoo-oom-tools | grep -q 'usr/bin/oom-mailshot' && echo "ownership: ok"
ls /usr/share/odoo-oom/profiles/crm/
# the packs: owned by odoo-oom-packs alone, without their tests, found with no configuration, listed by oom-ops
dpkg -L odoo-oom-packs | grep -q 'usr/share/odoo-oom/packs/crm_page/pack.yaml' || { echo "odoo-oom-packs lacks crm_page"; exit 1; }
dpkg -L odoo-oom-packs | grep -q '/crm_page/t/' && { echo "odoo-oom-packs ships a pack's tests"; exit 1; }
dpkg -L odoo-oom-packs | grep -q 'usr/share/odoo-oom/packs/shop/pack.yaml' || { echo "odoo-oom-packs lacks shop"; exit 1; }
dpkg -L odoo-oom-packs | grep -q '/shop/t/' && { echo "odoo-oom-packs ships a pack's tests"; exit 1; }
dpkg -L odoo-oom-packs | grep -q 'usr/share/odoo-oom/packs/shop/README.md' || { echo "odoo-oom-packs lacks the shop README"; exit 1; }
dpkg -L libodoo-oom-perl | grep -q 'odoo-oom/packs' && { echo "library package owns a pack file"; exit 1; }
echo "ownership of the packs: ok"
oom-ops list | grep '^crm_page\.' | sed 's/ .*//' | tr '\n' ' '; echo
oom-ops describe crm_page.lead > /dev/null || { echo "oom-ops describe crm_page.lead failed"; exit 1; }
oom-ops describe shop.line > /dev/null || { echo "oom-ops describe shop.line failed"; exit 1; }
echo "packs: crm_page and shop listed and described from the installed default directory"
# oomd: its help and man page, the unit template shipped and not enabled, then a daemon started, asked for its health and
# stopped (the instance behind it is not needed for that: the config only has to load)
oomd --help > /dev/null || { echo "oomd --help failed"; exit 1; }
test -f /usr/share/man/man1/oomd.1.gz || { echo "oomd man page missing"; exit 1; }
dpkg -L odoo-oom-tools | grep -q 'usr/lib/systemd/user/oomd@.service' || { echo "odoo-oom-tools lacks the oomd@.service template"; exit 1; }
ls /etc/systemd/user/*.wants/oomd@* > /dev/null 2>&1 && { echo "an oomd unit is enabled"; exit 1; }
mkdir -p /tmp/oomd-smoke/run /tmp/oomd-smoke/runs
chmod 700 /tmp/oomd-smoke/run
echo k > /tmp/oomd-smoke/key
chmod 600 /tmp/oomd-smoke/key
printf 'url = https://odoo.invalid\ndb = d\nlogin = u\napi_key_file = /tmp/oomd-smoke/key\nruns_dir = /tmp/oomd-smoke/runs\nworkers = 2\n' > /tmp/oomd-smoke/oomd.conf
export XDG_RUNTIME_DIR=/tmp/oomd-smoke/run XDG_STATE_HOME=/tmp/oomd-smoke/state XDG_CACHE_HOME=/tmp/oomd-smoke/cache
oomd --name smoke --config /tmp/oomd-smoke/oomd.conf --foreground > /tmp/oomd-smoke/ready.txt 2>&1 &
pid=$!
# up to 30 s: a worker warms before READY (warm = 1, the default since 0.61) and, with this unreachable Odoo, says READY
# once warm_timeout (20 s) is spent; a failed warm-up must never stop the daemon (perf-61)
i=0
while [ $i -lt 300 ] && ! grep -q '^oomd smoke ready ' /tmp/oomd-smoke/ready.txt 2>/dev/null; do sleep 0.1; i=$((i+1)); done
grep -q '^oomd smoke ready ' /tmp/oomd-smoke/ready.txt || { echo "oomd did not become ready"; cat /tmp/oomd-smoke/ready.txt; exit 1; }
oomd --check --name smoke || { echo "oomd --check failed"; exit 1; }
oomd --check --socket /tmp/oomd-smoke/run/oomd/smoke.sock || { echo "oomd --check --socket failed"; exit 1; }
test "$(cat /usr/share/odoo-oom/VERSION)" = "$(perl -MOdoo::Ops::Version -e 'print $Odoo::Ops::Version::VERSION')" || { echo "/usr/share/odoo-oom/VERSION differs from Odoo::Ops::Version"; exit 1; }
perl -MOdoo::Ops::Client::Daemon -e 'for (qw(Odoo/Ops/Service.pm Odoo/Ops/Registry.pm Odoo/Client.pm Odoo/Ops/Context.pm)) { die "the client loaded $_\n" if $INC{$_} }' || exit 1
oomd status | grep -q '^smoke pid=' || { echo "oomd status does not list the daemon"; exit 1; }
kill -TERM $pid
wait $pid || { echo "oomd did not exit 0 on SIGTERM"; exit 1; }
test ! -S /tmp/oomd-smoke/run/oomd/smoke.sock || { echo "oomd left its socket"; exit 1; }
echo "oomd: started, health answered, stopped on SIGTERM with the socket removed; unit template shipped and not enabled"
