#!/bin/bash
# Remove an agent's worktree and its build/<name> branch after the merge.
# Usage: worktree-rm.sh <name>
set -euo pipefail

repo=$(dirname -- "$(readlink -f -- "$0")")/..
cd -- "$repo"

name=${1:?usage: worktree-rm.sh <name>}
path=$repo/.claude/worktrees/$name
if [[ -d $path ]]; then
    git worktree remove -- "$path"
fi
if git rev-parse --verify --quiet "build/$name" > /dev/null; then
    git branch -d "build/$name"
fi
