#!/bin/bash
# Install the debs in dist/ into a clean debian:trixie container and smoke
# test them (every module loads, the registry scans, the three commands
# answer --help, the man pages exist, each package owns its own files).
# The container side is scripts/deb-install-test.sh; the tree is mounted
# read-only.
set -euo pipefail

repo=$(dirname -- "$(readlink -f -- "$0")")/..
repo=$(readlink -f -- "$repo")
exec docker run --rm -v "$repo":/deb:ro debian:trixie sh /deb/scripts/deb-install-test.sh
