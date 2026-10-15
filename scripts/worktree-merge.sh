#!/bin/bash
# Merge an agent's build/<name> branch into the current branch with a merge
# commit. A clean merge also removes the worktree and the branch. When the
# only conflicts are in the append-only files (changelog, test results,
# mapper spec, use cases, matrix) they are resolved by keeping both sides,
# staged, and the merge is left for a hand commit after a look; anything
# else is left as git reports it. Usage: worktree-merge.sh <name>
set -euo pipefail

repo=$(dirname -- "$(readlink -f -- "$0")")/..
cd -- "$repo"

if [[ ${1:-} == --finish ]]; then
    # commit a merge resolved by keep-both, then drop the worktree and branch
    name=${2:?usage: worktree-merge.sh --finish <name>}
    git commit -q --no-edit
    git log --oneline -1
    exec ./scripts/worktree-rm.sh "$name"
fi

name=${1:?usage: worktree-merge.sh <name>}
branch=build/$name

if [[ -n $(git status --short --untracked-files=no) ]]; then
    echo "worktree-merge: the tree has uncommitted changes; commit or stash first" >&2
    exit 2
fi
git rev-parse --verify --quiet "$branch" > /dev/null || { echo "worktree-merge: no branch $branch" >&2; exit 2; }

if git merge --no-ff --no-edit "$branch"; then
    git log --oneline -1
    ./scripts/worktree-rm.sh "$name"
    exit 0
fi

conflicted=$(git diff --name-only --diff-filter=U)
others=()
keep=()
while IFS= read -r f; do
    case $f in
        debian/changelog|docs/TEST-RESULTS.md|docs/MAPPER-SPEC.md|docs/use-cases/*.md|matrix.yaml) keep+=("$f") ;;
        *) others+=("$f") ;;
    esac
done <<< "$conflicted"

if [[ ${#others[@]} -gt 0 ]]; then
    echo "worktree-merge: conflicts needing a hand:" >&2
    printf '  %s\n' "${others[@]}" >&2
    [[ ${#keep[@]} -gt 0 ]] && { echo "append-only files not yet resolved (run ./scripts/keep-both.pl on them):" >&2; printf '  %s\n' "${keep[@]}" >&2; }
    exit 1
fi

./scripts/keep-both.pl "${keep[@]}"
for f in "${keep[@]}"; do
    [[ $f == debian/changelog ]] && ./scripts/changelog-fix.pl debian/changelog
done
git add -- "${keep[@]}"
heads=$(grep -c '^libodoo-oom-perl (' debian/changelog || true)
trailers=$(grep -c '^ -- ' debian/changelog || true)
if [[ $heads -ne $trailers ]]; then
    echo "changelog: $heads entries but $trailers trailers; look before committing"
fi
echo "resolved by keep-both; look (git diff --cached), then: ./scripts/worktree-merge.sh --finish $name"
