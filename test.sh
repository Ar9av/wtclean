#!/usr/bin/env bash
# Builds a throwaway repo with one worktree per case, runs wtclean --apply, asserts outcomes.
set -euo pipefail
WT="$(cd "$(dirname "$0")" && pwd)/git_wtclean.py"
T=$(cd "$(mktemp -d)" && pwd -P); trap 'kill $SLEEPER 2>/dev/null; rm -rf "$T"' EXIT
cd "$T"; export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
git init -q --bare origin.git; git clone -q origin.git main 2>/dev/null; cd main
echo .env > .gitignore; git add .gitignore; git commit -q -m init; git push -q origin HEAD:main; git remote set-head origin main
c() { git -C "$1" commit -q --allow-empty -m "$2"; }

git worktree add -q ../merged -b merged;    c ../merged m; git merge -q --ff-only merged; git push -q origin HEAD:main
git worktree add -q ../squashed -b squashed; echo s > ../squashed/s.txt; git -C ../squashed add s.txt; c ../squashed s
git merge -q --squash squashed; git commit -q -m "squash s"; git push -q origin HEAD:main   # squash merge: tip not in main's history
git worktree add -q ../dirty -b dirty;      echo x > ../dirty/f
git worktree add -q ../unmerged -b unmerged; c ../unmerged u
git worktree add -q ../gone-dir -b gone-dir; rm -rf ../gone-dir
git worktree add -q --detach ../detached;   c ../detached d
git worktree add -q ../locked -b locked;    git worktree lock ../locked
git worktree add -q ../fresh -b fresh                                  # touched just now
git worktree add -q ../secret -b secret;   echo k > ../secret/.env     # ignored, not in main
git worktree add -q ../busy -b busy;       (cd ../busy && exec sleep 60) & SLEEPER=$!; sleep 0.3

out=$("$WT" --json --idle 0 --stale 0 . | python3 -c '
import json,sys; print(" ".join(r["path"].rsplit("/",1)[1] + "=" + r["action"] for r in json.load(sys.stdin)))')
echo "$out"
for want in squashed=remove secret=keep busy=keep merged=remove dirty=keep unmerged=remove gone-dir=prune detached=keep locked=keep; do
  [[ " $out " == *" $want "* ]] || { echo "FAIL: expected $want"; exit 1; }
done
"$WT" --idle 24 --json . | grep -q '"active' || { echo "FAIL: fresh worktree should be active"; exit 1; }

"$WT" --apply --idle 0 --stale 0 . >/dev/null
[ ! -d ../merged ] && [ ! -d ../squashed ] && [ ! -d ../unmerged ] && [ -f ../dirty/f ] && [ -d ../detached ] && [ -d ../locked ] && [ -f ../secret/.env ] && [ -d ../busy ] || { echo "FAIL: apply"; exit 1; }
git rev-parse -q --verify refs/heads/merged >/dev/null && { echo "FAIL: merged branch should be deleted"; exit 1; }
git rev-parse -q --verify refs/heads/unmerged >/dev/null || { echo "FAIL: unmerged branch must survive"; exit 1; }
git worktree list | grep -q gone-dir && { echo "FAIL: gone-dir not pruned"; exit 1; }
# --branches: ff-merged, squash-merged, unmerged (+ remote copies)
git checkout -q main 2>/dev/null || git checkout -q -
git checkout -q -b sq; echo sq > sq.txt; git add sq.txt; git commit -q -m sq; git push -q origin sq
git checkout -q main; git merge -q --squash sq; git commit -q -m "squash sq"; git push -q origin HEAD:main
git checkout -q -b um; c . um; echo um > um.txt; git add um.txt; git commit -q -m um; git push -q origin um; git checkout -q main
git branch -q ffm merged 2>/dev/null || true
"$WT" --branches --remote --idle 0 --json . | python3 -c '
import json,sys; d={r["branch"]:r["action"] for r in json.load(sys.stdin) if "kind" in r}
assert d.get("sq")=="remove" and d.get("origin/sq")=="remove", d
assert d.get("um")=="keep" and d.get("origin/um")=="keep", d' || { echo "FAIL: branches dry run"; exit 1; }
"$WT" --branches --remote --idle 0 --apply . >/dev/null
git rev-parse -q --verify refs/heads/sq >/dev/null && { echo "FAIL: squashed branch survives"; exit 1; }
git ls-remote --exit-code origin sq >/dev/null 2>&1 && { echo "FAIL: remote sq survives"; exit 1; }
git rev-parse -q --verify refs/heads/um >/dev/null && git ls-remote --exit-code origin um >/dev/null || { echo "FAIL: unmerged um must survive"; exit 1; }
# orphan: worktree folder whose metadata is gone is reported, never deleted
mkdir "$T/orphan"; echo "gitdir: $T/main/.git/worktrees/orphan" > "$T/orphan/.git"
"$WT" --scan "$T" --json | python3 -c '
import json,sys; d={r["path"].rsplit("/",1)[1]:r["action"] for r in json.load(sys.stdin)}
assert d.get("orphan")=="orphan", d' || { echo "FAIL: orphan not reported"; exit 1; }
"$WT" --scan "$T" --apply >/dev/null; [ -d "$T/orphan" ] || { echo "FAIL: orphan must never be deleted"; exit 1; }
echo PASS
