#!/bin/bash
# Build the three binary packages from the tree at the version the changelog
# names, move them into dist/, lint the shared .changes, clean the build
# leftovers, and keep only that version in dist/.
set -euo pipefail

repo=$(dirname -- "$(readlink -f -- "$0")")/..
cd -- "$repo"

V=$(dpkg-parsechangelog -S Version)
dpkg-buildpackage -us -uc -b > tmp/build.log 2>&1 || { tail -30 tmp/build.log; exit 1; }
tail -2 tmp/build.log
mv ../libodoo-oom-perl_"$V"_* ../odoo-oom-tools_"$V"_* ../odoo-oom-packs_"$V"_* dist/
ls -la dist/libodoo-oom-perl_"$V"_all.deb dist/odoo-oom-tools_"$V"_all.deb dist/odoo-oom-packs_"$V"_all.deb
lintian dist/libodoo-oom-perl_"$V"_amd64.changes && echo "lintian: clean"
debian/rules clean > /dev/null 2>&1 || true
git status --short | grep -v '^??' || echo "tree: clean after build"
# keep only the version just built
find dist -maxdepth 1 -type f ! -name "*_${V}_*" -delete
