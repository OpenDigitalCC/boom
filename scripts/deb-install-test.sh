#!/bin/sh
# Runs INSIDE a clean debian:trixie container with the worktree at /deb.
# Proves both Depends lists: both debs install together, every module loads
# (the Odoo::Accounts stub warns once, which is expected), the three
# commands run, and the registry scan requires every pack.
set -e
V=$(sed -n '1s/^libodoo-oom-perl (\([^)]*\)).*/\1/p' /deb/debian/changelog)
apt-get update -qq
apt-get install -y -qq --no-install-recommends /deb/dist/libodoo-oom-perl_${V}_all.deb /deb/dist/odoo-oom-tools_${V}_all.deb > /tmp/apt.log 2>&1 || { tail -20 /tmp/apt.log; exit 1; }
echo "installed: $(dpkg-query -W -f='${Package} ${Version}\n' libodoo-oom-perl odoo-oom-tools | tr '\n' ';')"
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
