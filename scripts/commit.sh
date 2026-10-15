#!/bin/bash
# Commit with the message in tmp/commit-msg.txt (written first with the
# Write tool). Paths given are staged; with none, everything tracked and
# untracked under the repo is. Prints the commit and what is left unstaged.
# Usage: commit.sh [path...]
set -euo pipefail

repo=$(readlink -f -- "$(dirname -- "$(readlink -f -- "$0")")/..")
cd -- "$repo"

msg=$repo/tmp/commit-msg.txt
if [[ ! -s $msg ]]; then
    echo "commit: write the message to tmp/commit-msg.txt first" >&2
    exit 2
fi
if [[ $# -eq 0 ]]; then
    git add -A
else
    git add -- "$@"
fi
if git diff --cached --quiet; then
    echo "commit: nothing staged" >&2
    exit 1
fi
git commit -q -F "$msg"
git log --oneline -1
git status --short
