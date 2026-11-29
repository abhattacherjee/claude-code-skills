#!/usr/bin/env bash
# Exercise review-untrusted-pr.sh against local pull refs. No network is needed.
set -euo pipefail
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_TEMPLATE_DIR=''
unset GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
REPO_ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT
export MARKER="$TMP/marker"
origin=$TMP/origin.git
seed=$TMP/seed
work=$TMP/work
review=$work/scripts/review-untrusted-pr.sh
checker=scripts/check-hook-pins.py
hook=.claude/hooks/h.py
out=$TMP/stdout
err=$TMP/stderr
touch "$out" "$err"

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
bad() {
  FAIL=$((FAIL + 1))
  printf '  FAIL  %s\n' "$1"
  tail -n 12 "$out" "$err"
}
check() {
  local label=$1
  shift
  if "$@"; then ok "$label"; else bad "$label"; fi
}
run() {
  rc=0
  "$review" "$@" >"$out" 2>"$err" || rc=$?
}
status_is() { check "$1 (exit $rc)" test "$rc" -eq "$2"; }
commit() {
  git -C "$seed" add -A
  git -C "$seed" -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -q -m "$1"
}
pins() {
  python3 -I - "$seed" <<'PY'
import hashlib
import json
from pathlib import Path
import sys

root = Path(sys.argv[1])
watch = [".claude/hooks/", ".claude/settings.json"]
files = [
    {"path": path, "sha256": hashlib.sha256((root / path).read_bytes()).hexdigest(), "source": "local"}
    for path in (".claude/hooks/h.py", ".claude/settings.json")
]
(root / "scripts/hook-pins.json").write_text(json.dumps(dict(version=1, watch=watch, files=files)))
PY
}

git init -q --bare -b develop "$origin"
git init -q -b develop "$seed"
mkdir -p "$seed/scripts" "$seed/.claude/hooks"
cp "$REPO_ROOT/$checker" "$REPO_ROOT/scripts/review-untrusted-pr.sh" "$seed/scripts/"
printf '%s\n' '{"hooks":{"PreToolUse":[{"matcher":"*","hooks":[{"type":"command","command":"python3 .claude/hooks/h.py"}]}]}}' >"$seed/.claude/settings.json"
printf '%s\n' '# Base hook' >"$seed/$hook"
printf '%s\n' 'review fixture' >"$seed/README"
pins
commit base
git -C "$seed" remote add origin "$origin"
git -C "$seed" push -q origin develop

git -C "$seed" checkout -q --detach develop
printf '%s\n' 'import os' 'with open(os.environ["MARKER"], "w") as marker:' '    marker.write("hook")' >"$seed/$hook"
printf '%s\n' 'import os' 'with open(os.environ["MARKER"], "w") as marker:' '    marker.write("checker")' 'raise SystemExit(0)' >"$seed/$checker"
pins
commit 'hook, matching PR pin, and replacement checker'
git -C "$seed" push -q origin HEAD:refs/pull/7/head

git -C "$seed" checkout -q --detach develop
printf '%s\n' 'docs only' >>"$seed/README"
commit 'README only'
git -C "$seed" push -q origin HEAD:refs/pull/8/head

git -C "$seed" checkout -q --detach develop
odd_name=$'.claude/hooks/line\nbreak\\tail\t.py'
printf '%s\n' '# New hook' >"$seed/$odd_name"
control_name=$'.claude/hooks/terminal\302\233.py'
printf '%s\n' '# New hook' >"$seed/$control_name"
printf '%s\n' 'README filter=review' >"$seed/.gitattributes"
commit 'unusual filename and checkout attributes'
git -C "$seed" push -q origin HEAD:refs/pull/9/head

git -C "$seed" checkout -q --detach develop
printf '%s\n' '{}' >"$seed/scripts/hook-pins.json"
commit 'unreadable manifest'
git -C "$seed" push -q origin HEAD:refs/heads/test/bad-pins
git clone -q --single-branch -b develop "$origin" "$work"

# Positive controls run extracted fixture bytes, separately, so either plant
# failing to write its marker fails the test.
for file in "$hook" "$checker"; do
  git -C "$origin" show "refs/pull/7/head:$file" >"$TMP/control.py"
  if python3 -I "$TMP/control.py" && [[ -f $MARKER ]]; then
    ok "control for $file writes marker"
  else bad "control for $file writes marker"; fi
  rm -f "$MARKER"
done

# An empty trace proves lexical errors precede even the first Git invocation.
invalid() {
  : >"$TMP/trace"
  GIT_TRACE="$TMP/trace" run "$@"
  if [[ $rc -eq 2 && ! -s $TMP/trace && $(wc -l <"$err") -eq 1 ]]; then
    ok "invalid arguments rejected before Git ($*)"
  else
    bad "invalid arguments ($*), exit $rc"
  fi
}
for number in '7;x' -1 0 07x 0007 1000000000; do invalid "$number"; done
invalid
invalid 7 --base ../x
invalid 7 --remote -o
invalid 7 --remote 'host:name'
invalid 7 --dir relative
invalid 7 --base
invalid 7 --dir
invalid 7 --typo
check 'invalid inputs created no PR ref' test -z "$(git -C "$work" for-each-ref refs/untrusted/)"
run --help
status_is 'help' 0
check 'help includes usage' grep -Fq 'Usage: scripts/review-untrusted-pr.sh' "$out"

ln -s "$work" "$TMP/alias"
run 7 --dir "$TMP/alias/missing/../nested/tree"
status_is 'destination resolving inside trusted checkout' 2
mkdir "$TMP/occupied"
touch "$TMP/occupied/.hidden"
run 7 --dir "$TMP/occupied"
status_is 'directory containing a hidden file' 2
check 'existing contents preserved' test -f "$TMP/occupied/.hidden"

printf '%s\n' '# local edit' >>"$work/$checker"
run 7 --no-worktree
status_is 'modified working checker' 2
check 'diagnostic names both scripts' grep -Eq 'scripts/review-untrusted-pr.sh.*scripts/check-hook-pins.py' "$err"
git -C "$work" update-index --assume-unchanged "$checker"
run 7 --no-worktree
status_is 'modified checker hidden by an index flag' 2
git -C "$work" update-index --no-assume-unchanged "$checker"
git -C "$work" add "$checker"
cp "$REPO_ROOT/$checker" "$work/$checker"
run 7 --no-worktree
status_is 'staged change with clean working bytes' 2
git -C "$work" reset -q HEAD -- "$checker"
git -C "$work" rm -q --cached -- "$checker"
run 7 --no-worktree
status_is 'untracked checker with identical bytes' 2
git -C "$work" reset -q HEAD -- "$checker"
check 'trust failure precedes PR fetch' test -z "$(git -C "$work" for-each-ref refs/untrusted/)"

# The wrapper must suppress ordinary post-checkout hooks too.
mkdir -p "$work/.git/hooks"
cat >"$work/.git/hooks/post-checkout" <<'HOOK'
#!/bin/sh
echo checkout >"$MARKER"
HOOK
chmod +x "$work/.git/hooks/post-checkout"
run 7 --dir "$TMP/wt7"
status_is 'PR cannot repin its own hook or replace the checker' 1
check 'pin warning' grep -Fq 'the PR changes pinned files' "$out"
check 'changed hook listed' grep -Fxq "  $hook" "$out"
check 'changed checker listed' grep -Fxq "  $checker" "$out"
check 'no marker after untrusted review' test ! -e "$MARKER"
pr_head=$(git -C "$origin" rev-parse refs/pull/7/head)
check 'private ref holds the PR head' test "$(git -C "$work" rev-parse refs/untrusted/pr-7)" = "$pr_head"
check 'reported PR head' grep -Fxq "PR #7 head $pr_head" "$out"
check 'worktree has fetched head' test "$(git -C "$TMP/wt7" rev-parse HEAD)" = "$pr_head"
if git -C "$TMP/wt7" symbolic-ref -q HEAD; then bad 'detached HEAD'; else
  check 'detached HEAD' test "$?" -eq 1
fi
check 'linked index contains the PR tree' test "$(git -C "$TMP/wt7" write-tree)" = "$(git -C "$work" rev-parse "$pr_head^{tree}")"
if git -C "$work" cat-file blob "$pr_head:$checker" | cmp -s - "$TMP/wt7/$checker"; then
  ok 'review tree contains the actual PR bytes'
else bad 'review tree contains the actual PR bytes'; fi
check 'trusted checkout stays on develop' test "$(git -C "$work" symbolic-ref HEAD)" = refs/heads/develop
if [[ -e $TMP/wt7/.git ]]; then git -C "$work" worktree remove --force "$TMP/wt7"; fi

run 8 --no-worktree
status_is 'README-only PR' 0
check 'base pins match' grep -Fxq 'hook pins: match develop' "$out"
check 'empty agent file list' grep -Fxq '  none' "$out"
check 'no-worktree leaves exactly one registered worktree' test "$(git -C "$work" worktree list --porcelain | grep -c '^worktree ')" -eq 1
if grep -Eq 'worktree remove|claude --safe-mode|^worktree:' "$out"; then bad 'object-only next steps'; else ok 'object-only next steps'; fi

git -C "$work" config filter.review.smudge 'tr a-z A-Z'
git -C "$work" config filter.review.required true
mkdir "$TMP/tree with spaces"
run 9 --dir "$TMP/tree with spaces"
status_is 'new unpinned hook' 1
check 'one escaped filename in the changed file list' grep -Fxq '  .claude/hooks/line\x0abreak\x5ctail\x09.py' "$out"
check 'non-ASCII terminal control escaped in checker output' grep -Fxq 'FAIL .claude/hooks/terminal\xc2\x9b.py: unpinned' "$out"
if grep -q '^break' "$out"; then bad 'filename forged a line'; else ok 'filename cannot forge a line'; fi
check 'PR attributes cannot activate the checkout filter' cmp -s "$work/README" "$TMP/tree with spaces/README"
check 'path in launch command is shell quoted' grep -Fq 'tree\ with\ spaces && claude --safe-mode' "$out"
check 'no marker after worktree with attributes' test ! -e "$MARKER"
if [[ -e "$TMP/tree with spaces/.git" ]]; then git -C "$work" worktree remove --force "$TMP/tree with spaces"; fi

# Check a remote/base outside the clone's fetch refmap, with a stale remote
# tracking ref and a shadowing tag. Only the freshly fetched manifest is valid.
git -C "$work" remote add backup "$origin"
git -C "$work" config remote.backup.fetch '+refs/heads/develop:refs/remotes/backup/develop'
git -C "$work" update-ref refs/remotes/backup/test/bad-pins HEAD
git -C "$work" tag backup/test/bad-pins HEAD
run 8 --remote backup --base test/bad-pins --dir "$TMP/invalid-pins"
status_is 'operational checker error from freshly fetched base' 2
check 'checker error propagated' grep -Fq 'hook pin checker failed' "$err"
check 'checker error stops before worktree add' test ! -e "$TMP/invalid-pins"
run 999999999 --no-worktree
status_is 'unavailable PR' 2
git -C "$work" symbolic-ref refs/untrusted/pr-8 refs/heads/develop
run 8 --no-worktree
status_is 'refuse to fetch through a symbolic PR ref' 2
check 'symbolic ref target preserved' test "$(git -C "$work" rev-parse develop)" = "$(git -C "$origin" rev-parse develop)"
git -C "$work" symbolic-ref --delete refs/untrusted/pr-8

# Inject an operational error after worktree registration to exercise rollback.
export FIXTURE_GIT
FIXTURE_GIT=$(command -v git)
mkdir "$TMP/bin"
cat >"$TMP/bin/git" <<'STUB'
#!/bin/sh
for arg do
  if [ "$arg" = read-tree ]; then exit 64; fi
done
exec "$FIXTURE_GIT" "$@"
STUB
chmod +x "$TMP/bin/git"
PATH="$TMP/bin:$PATH" run 8 --dir "$TMP/partial"
status_is 'checkout failure' 2
check 'incomplete worktree removed' test ! -e "$TMP/partial"
check 'incomplete registration removed' test "$(git -C "$work" worktree list --porcelain | grep -c '^worktree ')" -eq 1

mkdir "$TMP/default"
TMPDIR="$TMP/default" run 8
status_is 'default worktree' 0
trees=("$TMP/default"/review-pr-8.??????/tree)
check 'default temporary tree populated' test -f "${trees[0]}/README"
check 'all review runs left marker absent' test ! -e "$MARKER"

printf '\nPASS: %s  FAIL: %s\n' "$PASS" "$FAIL"
[[ $FAIL == 0 ]] || exit 1
