#!/bin/bash
# Open a worktree for a spec-driven agent build: branch build/<name> from
# the current HEAD at .claude/worktrees/<name>. Prints the path to hand to
# the agent. Usage: worktree-add.sh <name>
set -euo pipefail

repo=$(readlink -f -- "$(dirname -- "$(readlink -f -- "$0")")/..")
cd -- "$repo"

name=${1:?usage: worktree-add.sh <name>}
path=$repo/.claude/worktrees/$name
if [[ -e $path ]]; then
    echo "worktree-add: $path exists" >&2
    exit 2
fi
mkdir -p -- "$repo/.claude/worktrees"
git worktree add -b "build/$name" "$path"
echo "worktree: $path"
echo "branch:   build/$name"
