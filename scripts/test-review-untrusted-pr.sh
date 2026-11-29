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
trust_error="expected clean, tracked copies of scripts/review-untrusted-pr.sh and $checker identical to origin/develop"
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
refused() {
  status_is "$1" 2
  check "$1 diagnostic" grep -Fxq -e "review-untrusted-pr: $2" "$err"
}
commit() {
  git -C "$seed" add -A
  commit_index "$1"
}
commit_index() {
  git -C "$seed" -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -q -m "$1"
}
pins() {
  python3 -I - "$seed" <<'PY'
import hashlib
import json
from pathlib import Path
import sys

root = Path(sys.argv[1])
watch = [".claude/hooks/", ".claude/settings.json", ".claude/settings.local.json"]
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
printf '%s\n' 'review this pr' >"$seed/README"
commit 'unusual filename and checkout attributes'
git -C "$seed" push -q origin HEAD:refs/pull/9/head

git -C "$seed" checkout -q --detach develop
blob=$(git -C "$seed" rev-parse HEAD:README)
for path in .Claude/settings.local.json $'.claude/hooks/raw\xff.py'; do
  git -C "$seed" -c core.ignorecase=false -c core.precomposeunicode=false update-index --add --cacheinfo 100644 "$blob" "$path"
done
commit_index 'case variant and invalid UTF-8 filename'
git -C "$seed" push -q origin HEAD:refs/pull/10/head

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
: >"$TMP/trace"
GIT_TRACE="$TMP/trace" run 8 --no-worktree
status_is 'valid arguments with Git tracing' 0
check 'valid invocation traces Git' test -s "$TMP/trace"
git -C "$work" update-ref -d refs/untrusted/pr-8
invalid() {
  local message=$1 label
  shift
  printf -v label ' %q' "$@"
  : >"$TMP/trace"
  GIT_TRACE="$TMP/trace" run "$@"
  if [[ $rc -eq 2 && ! -s $TMP/trace && $(wc -l <"$err") -eq 1 ]] &&
      grep -Fxq -e "review-untrusted-pr: $message" "$err"; then
    ok "invalid arguments rejected before Git ($label)"
  else
    bad "invalid arguments ($label), expected $message before Git, exit $rc"
  fi
}
number_error='expected a PR number from 1 to 999999999'
for number in '7;x' -1 0 07x 0007 1000000000 $'7\n'; do invalid "$number_error" "$number"; done
invalid "$number_error"
for base in ../x -x /x a//b x.lock; do invalid 'invalid --base name' 7 --base "$base"; done
invalid 'invalid --remote name' 7 --remote -o
invalid 'invalid --remote name' 7 --remote 'host:name'
invalid '--dir requires an absolute path' 7 --dir relative
invalid 'invalid --base name' 7 --base
invalid '--dir requires an absolute path' 7 --dir
invalid 'unknown argument (see --help)' 7 --typo
check 'invalid inputs created no PR ref' test -z "$(git -C "$work" for-each-ref refs/untrusted/)"
run --help
status_is 'help' 0
check 'help includes usage' grep -Fq 'Usage: scripts/review-untrusted-pr.sh' "$out"

ln -s "$work" "$TMP/alias"
run 7 --dir "$TMP/alias/missing/../nested/tree"
refused 'destination resolving inside trusted checkout' '--dir is inside the trusted repository'
git -C "$work" worktree add -q --detach "$TMP/linked" develop
common=$(git -C "$TMP/linked" rev-parse --path-format=absolute --git-common-dir)
review="$TMP/linked/scripts/review-untrusted-pr.sh" run 7 --dir "$common/x"
refused 'destination inside linked checkout common Git directory' '--dir is inside the trusted repository'
git -C "$work" worktree remove "$TMP/linked"
mkdir "$TMP/occupied"
touch "$TMP/occupied/.hidden"
run 7 --dir "$TMP/occupied"
refused 'directory containing a hidden file' '--dir must be a new or empty directory'
check 'existing contents preserved' test -f "$TMP/occupied/.hidden"

printf '%s\n' '# local edit' >>"$work/$checker"
run 7 --no-worktree
refused 'modified working checker' "$trust_error"
git -C "$work" update-index --assume-unchanged "$checker"
run 7 --no-worktree
refused 'modified checker hidden by an index flag' "$trust_error"
git -C "$work" update-index --no-assume-unchanged "$checker"
git -C "$work" add "$checker"
cp "$REPO_ROOT/$checker" "$work/$checker"
run 7 --no-worktree
refused 'staged change with clean working bytes' "$trust_error"
git -C "$work" reset -q HEAD -- "$checker"
git -C "$work" rm -q --cached -- "$checker"
run 7 --no-worktree
refused 'untracked checker with identical bytes' "$trust_error"
git -C "$work" reset -q HEAD -- "$checker"
printf '%s\n' '# local edit' >>"$review"
run 7 --no-worktree
refused 'modified working reviewer' "$trust_error"
git -C "$work" checkout -- scripts/review-untrusted-pr.sh
printf '%s\n' '# committed local edit' >>"$work/$checker"
git -C "$work" -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -qm 'local checker' -- "$checker"
check 'committed checker fixture has a clean tree' test -z "$(git -C "$work" status --porcelain)"
run 7 --no-worktree
refused 'clean locally committed checker ahead of base' "$trust_error"
git -C "$work" reset -q --hard origin/develop
mv "$work/$checker" "$TMP/identical-checker"
ln -s "$TMP/identical-checker" "$work/$checker"
run 7 --no-worktree
refused 'symlink to identical checker' "$trust_error"
rm "$work/$checker"
mv "$TMP/identical-checker" "$work/$checker"
chmod -x "$work/$checker"
run 7 --no-worktree
refused 'mode-only change to checker' "$trust_error"
chmod +x "$work/$checker"
check 'trust failure precedes PR fetch' test -z "$(git -C "$work" for-each-ref refs/untrusted/)"

# The wrapper must suppress ordinary post-checkout hooks too.
mkdir -p "$work/.git/hooks"
cat >"$work/.git/hooks/post-checkout" <<'HOOK'
#!/bin/sh
echo checkout >"$MARKER"
HOOK
chmod +x "$work/.git/hooks/post-checkout"
git -C "$work" fetch -q origin refs/pull/7/head:refs/untrusted/pr-7
git -C "$work" worktree add -q "$TMP/ctl-hook" refs/untrusted/pr-7
check 'ordinary checkout runs installed post-checkout hook' test -f "$MARKER"
git -C "$work" worktree remove --force "$TMP/ctl-hook"
rm -f "$MARKER"
git -C "$work" update-ref -d refs/untrusted/pr-7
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
git -C "$work" fetch -q origin refs/pull/9/head:refs/untrusted/pr-9
filter_sha=$(git -C "$work" rev-parse refs/untrusted/pr-9)
git -C "$work" cat-file blob "$filter_sha:README" >"$TMP/pr-readme"
printf '%s\n' 'REVIEW THIS PR' >"$TMP/uppercase"
git -C "$work" worktree add -q "$TMP/ctl-filter" refs/untrusted/pr-9
check 'ordinary checkout applies uppercase smudge filter' cmp -s "$TMP/uppercase" "$TMP/ctl-filter/README"
diff_status=0
cmp -s "$TMP/pr-readme" "$TMP/ctl-filter/README" || diff_status=$?
check 'smudge control differs from original blob' test "$diff_status" -eq 1
git -C "$work" worktree remove --force "$TMP/ctl-filter"
rm -f "$MARKER"
mkdir "$TMP/tree with spaces"
run 9 --dir "$TMP/tree with spaces"
status_is 'new unpinned hook' 1
check 'one escaped filename in the changed file list' grep -Fxq '  .claude/hooks/line\x0abreak\x5ctail\x09.py' "$out"
check 'escaped first filename in checker output' grep -Fxq 'FAIL .claude/hooks/line\x0abreak\x5ctail\x09.py: unpinned' "$out"
check 'non-ASCII terminal control escaped in checker output' grep -Fxq 'FAIL .claude/hooks/terminal\xc2\x9b.py: unpinned' "$out"
if grep -q '^break' "$out"; then bad 'filename forged a line'; else ok 'filename cannot forge a line'; fi
check 'PR attributes cannot activate the checkout filter' cmp -s "$TMP/pr-readme" "$TMP/tree with spaces/README"
check 'path in launch command is shell quoted' grep -Fq 'tree\ with\ spaces && claude --safe-mode' "$out"
check 'no marker after worktree with attributes' test ! -e "$MARKER"
if [[ -e "$TMP/tree with spaces/.git" ]]; then git -C "$work" worktree remove --force "$TMP/tree with spaces"; fi

run 10 --no-worktree
status_is 'case variant and invalid filename in PR' 1
check 'case variant in changed file listing' grep -Fxq '  .Claude/settings.local.json' "$out"
check 'invalid UTF-8 escaped in listing' grep -Fxq '  .claude/hooks/raw\xff.py' "$out"
check 'invalid UTF-8 escaped in checker output' grep -Fxq 'FAIL .claude/hooks/raw\xff.py: unpinned' "$out"
grep_status=0
LC_ALL=C grep -q '[^ -~]' "$out" || grep_status=$?
check 'review output is printable ASCII' test "$grep_status" -eq 1

# Check a remote/base outside the clone's fetch refmap, with a stale remote
# tracking ref and a shadowing tag. Only the freshly fetched manifest is valid.
git -C "$work" remote add backup "$origin"
git -C "$work" config remote.backup.fetch '+refs/heads/develop:refs/remotes/backup/develop'
git -C "$work" update-ref refs/remotes/backup/test/bad-pins HEAD
git -C "$work" tag backup/test/bad-pins HEAD
run 8 --remote backup --base test/bad-pins --dir "$TMP/invalid-pins"
refused 'operational checker error from freshly fetched base' 'hook pin checker failed (exit 2)'
check 'checker error stops before worktree add' test ! -e "$TMP/invalid-pins"
run 999999999 --no-worktree
status_is 'unavailable PR' 2
check 'fetch error identifies missing PR ref and remote' grep -Fq 'review-untrusted-pr: fetch of refs/pull/999999999/head from origin failed:' "$err"
git -C "$work" symbolic-ref refs/untrusted/pr-8 refs/heads/develop
run 8 --no-worktree
refused 'refuse to fetch through a symbolic PR ref' 'refusing to fetch into symbolic ref refs/untrusted/pr-8'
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
refused 'checkout failure' 'Git could not populate the detached worktree'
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
