#!/bin/bash
# Close the changelog's top entry (UNRELEASED -> trixie), set every module's
# $VERSION to that version, build the three debs into dist/ and prove them in a
# clean container, then write dist/sbom-<V>.json (scripts/sbom.sh). Commit afterwards by hand ("Package <V>").
# Usage: release.sh            (version from debian/changelog line 1)
set -euo pipefail

repo=$(dirname -- "$(readlink -f -- "$0")")/..
cd -- "$repo"

V=$(dpkg-parsechangelog -S Version)
head=$(head -1 debian/changelog)
case $head in
    "libodoo-oom-perl ($V) UNRELEASED; urgency="*)
        sed -i "1s/^libodoo-oom-perl ($V) UNRELEASED;/libodoo-oom-perl ($V) trixie;/" debian/changelog
        echo "changelog: closed $V to trixie"
        ;;
    "libodoo-oom-perl ($V) trixie; urgency="*)
        echo "changelog: $V already closed"
        ;;
    *)
        echo "release: unexpected changelog head: $head" >&2
        exit 2
        ;;
esac

n=0
while IFS= read -r f; do
    old=$(sed -n "s/^our \$VERSION = '\([^']*\)';$/\1/p" "$f")
    [[ -z $old ]] && continue
    if [[ $old != "$V" ]]; then
        sed -i "s/^our \$VERSION = '$old';$/our \$VERSION = '$V';/" "$f"
        n=$((n+1))
    fi
done < <(grep -rl "^our \$VERSION = '" lib)
echo "versions: $n module(s) set to $V"
remaining=$(grep -rl "^our \$VERSION = '" lib | xargs grep -L "^our \$VERSION = '$V';$" || true)
if [[ -n $remaining ]]; then
    echo "release: modules not at $V:" >&2
    echo "$remaining" >&2
    exit 1
fi

./scripts/build-deb.sh
./scripts/check-deb.sh
./scripts/sbom.sh
echo "release: $V built and checked; now write tmp/commit-msg.txt and run ./scripts/commit.sh"
