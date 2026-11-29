#!/usr/bin/env bash
# Review a contributor PR from a trusted checkout, without executing the PR's code.
# Usage: scripts/review-untrusted-pr.sh <PR-number> [--remote NAME] [--base BRANCH] [--dir DIR] [--no-worktree]
# Defaults: origin, develop, and a detached tree under a new temporary directory.
# --no-worktree reads Git objects only. --help prints this header.
# Exit 0 when the PR changes no pinned file, 1 for a pin problem (including a
# newly unpinned hook), or 2 for usage or operational errors.

set -euo pipefail
set -E
trap 'exit 2' ERR
export LC_ALL=C GIT_LITERAL_PATHSPECS=1 GIT_NO_REPLACE_OBJECTS=1

die() { printf 'review-untrusted-pr: %s\n' "$1" >&2; exit 2; }

if [[ $# == 1 && $1 == --help ]]; then
  sed -n '2,/^$/s/^# //p' "$0"
  exit 0
fi
[[ ${1-} =~ ^[1-9][0-9]{0,8}$ ]] || die 'expected a PR number from 1 to 999999999'
pr=$1
shift
remote=origin
base=develop
dir=
add_tree=1
while (( $# )); do
  case "$1" in
    --remote|--base)
      [[ ${2-} =~ ^[A-Za-z0-9._/-]+$ && $2 != -* && $2 != *..* ]] || die "invalid $1 name"
      if [[ $1 == --remote ]]; then
        remote=$2
      else
        [[ $2 != /* && $2 != *//* && $2 != *.lock ]] || die 'invalid --base name'
        base=$2
      fi
      shift 2 ;;
    --dir)
      [[ ${2-} == /* ]] || die '--dir requires an absolute path'
      dir=$2
      shift 2 ;;
    --no-worktree) add_tree=0; shift ;;
    *) die 'unknown argument (see --help)' ;;
  esac
done

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
# A caller in a Git hook may have exported a different repository or index.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
  GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_SHALLOW_FILE GIT_GRAFT_FILE \
  GIT_ATTR_SOURCE GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS
repo_git() {
  git -C "$ROOT" -c core.hooksPath=/dev/null -c core.fsmonitor=false "$@"
}
top=$(repo_git rev-parse --show-toplevel)
[[ $top == "$ROOT" ]] || die 'script must be in scripts/ at the trusted repository root'
common=$(repo_git rev-parse --path-format=absolute --git-common-dir)
scratch=
temp_parent=
partial_tree=
# shellcheck disable=SC2329 # Called by the EXIT trap.
cleanup() {
  if [[ -n $partial_tree ]]; then
    repo_git worktree remove --force -- "$partial_tree" || printf 'Could not remove incomplete worktree: %q\n' "$partial_tree" >&2
  fi
  if [[ -n $scratch ]]; then rm -rf -- "$scratch"; fi
  if [[ -n $temp_parent ]]; then rmdir -- "$temp_parent"; fi
}
trap cleanup EXIT

validate_dir() {
  # samefile also catches aliases on case-insensitive volumes. The final slash
  # preserves trailing newlines through shell command substitution.
  dir=$(python3 -I - "$dir" "$ROOT" "$common" "$add_tree" <<'PY'
import os
from pathlib import Path
import sys

try:
    given = Path(sys.argv[1])
    if Path(os.path.abspath(given)).is_relative_to(sys.argv[2]):
        sys.exit("review-untrusted-pr: --dir is inside the trusted repository")
    dest = given.resolve()
    protected = [os.stat(name) for name in sys.argv[2:4]]
    for parent in (dest, *dest.parents):
        try:
            st = parent.stat()
        except FileNotFoundError:
            continue
        if any(os.path.samestat(st, other) for other in protected):
            sys.exit("review-untrusted-pr: --dir is inside the trusted repository")
    if sys.argv[4] == "1" and dest.exists():
        if not dest.is_dir() or any(dest.iterdir()):
            sys.exit("review-untrusted-pr: --dir must be a new or empty directory")
    sys.stdout.buffer.write(os.fsencode(dest) + b"/")
except (OSError, RuntimeError):
    sys.exit("review-untrusted-pr: cannot resolve or inspect --dir")
PY
  )
  dir=${dir%/}
}
temp_root=${TMPDIR:-/tmp}
if [[ $temp_root != /* ]]; then temp_root=$PWD/$temp_root; fi
if (( add_tree )) && [[ -z $dir ]]; then
  temp_parent=$(mktemp -d "$temp_root/review-pr-$pr.XXXXXX")
  dir=$temp_parent/tree
fi
if [[ -n $dir ]]; then validate_dir; fi

base_ref=refs/remotes/$remote/$base
pr_ref=refs/untrusted/pr-$pr
repo_git check-ref-format "refs/heads/$base" || die 'invalid base branch name'
repo_git check-ref-format "$base_ref" || die 'invalid remote-tracking ref name'
repo_git remote get-url --end-of-options "$remote" >/dev/null || die 'expected a configured remote name'
fetch_ref() {
  local diagnostic
  # A narrow clone may not track this base. Supply both ends and don't let a
  # configured fetch refmap redirect the PR into another local ref.
  if repo_git symbolic-ref --quiet --no-recurse --end-of-options "$2" >/dev/null; then
    die "refusing to fetch into symbolic ref $2"
  else
    [[ $? == 1 ]] || die "could not inspect destination ref $2"
  fi
  if ! diagnostic=$(repo_git -c fetch.fsckObjects=true fetch --quiet --no-tags --no-prune \
      --no-recurse-submodules --no-auto-maintenance --no-write-fetch-head --refmap= \
      --end-of-options "$remote" "+$1:$2" 2>&1); then
    # Remote diagnostics can contain repository-controlled text too.
    printf 'review-untrusted-pr: fetch of %s from %s failed: %q\n' "$1" "$remote" "$diagnostic" >&2
    exit 2
  fi
}
fetch_ref "refs/heads/$base" "$base_ref"
base_sha=$(repo_git rev-parse --verify --end-of-options "$base_ref^{commit}")

reviewer=scripts/review-untrusted-pr.sh
checker=scripts/check-hook-pins.py
trust_error="expected clean, tracked copies of $reviewer and $checker identical to $remote/$base"
repo_git ls-files --error-unmatch -- "$reviewer" "$checker" >/dev/null || die "$trust_error"
repo_git diff --cached --no-ext-diff --no-textconv --quiet --end-of-options HEAD -- "$reviewer" "$checker" || die "$trust_error"
for script in "$reviewer" "$checker"; do
  [[ ! -L $ROOT/scripts && ! -L $ROOT/$script && -f $ROOT/$script ]] || die "$trust_error"
  # Git diff can trust index flags or normalize bytes through a clean filter.
  repo_git cat-file --end-of-options blob "$base_sha:$script" | cmp -s - "$ROOT/$script" || die "$trust_error"
done
repo_git diff --no-ext-diff --no-textconv --quiet --end-of-options "$base_sha" -- "$reviewer" "$checker" || die "$trust_error"

fetch_ref "refs/pull/$pr/head" "$pr_ref"
sha=$(repo_git rev-parse --verify --end-of-options "$pr_ref^{commit}")
range=$base_sha...$sha
printf 'PR #%s head %s\nAgent and CI files this PR changes:\n' "$pr" "$sha"
listing=$(repo_git diff --no-renames --no-ext-diff --no-textconv --ignore-submodules=none --name-only -z --end-of-options "$range" -- |
  python3 -I -c '
import sys
import unicodedata

directories = (".claude", ".codex", "scripts", ".github")
exact = {*directories, ".mcp.json", "claude.md", "agents.md", ".gitattributes", ".gitmodules"}
prefixes = tuple(d + "/" for d in directories)

def selected(path):
    name = unicodedata.normalize("NFC", path.decode("utf-8", "surrogateescape")).casefold()
    return name in exact or name.startswith(prefixes)

paths = sys.stdin.buffer.read().split(b"\0")
if paths.pop():
    sys.exit("incomplete Git path listing")
paths = [p for p in paths if selected(p)]
if not paths:
    print("  none")
for path in paths:
    name = "".join(chr(b) if 32 <= b < 127 and b != 92 else f"\\x{b:02x}" for b in path)
    print("  " + name.replace("##[", r"#\x23["))
') || die 'could not list changed paths'
printf '%s\n' "$listing"

check_result=(0 0)
# The checker escapes embedded newlines itself. Also make its diagnostics
# terminal-safe for filenames containing non-ASCII control or invalid bytes.
python3 -I "$ROOT/$checker" --root "$ROOT" --pins-rev "$base_sha" --rev "$sha" 2>&1 |
  python3 -I -c 'import sys
for line in sys.stdin.buffer:
    sys.stdout.write(line.decode("ascii", "backslashreplace"))
' || check_result=("${PIPESTATUS[@]}")
[[ ${check_result[1]} == 0 ]] || die 'could not print hook pin report'
pin_status=${check_result[0]}
case "$pin_status" in
  0) printf 'hook pins: match %s\n' "$base" ;;
  1) printf '%s\n' 'hook pins: the PR changes pinned files (listed above); read those diffs first' ;;
  *) die "hook pin checker failed (exit $pin_status)" ;;
esac

if (( add_tree )); then
  # An ordinary checkout can execute a smudge/process filter selected by the
  # PR's .gitattributes. Register HEAD first, then populate the linked index
  # and tree with Git's normal path protections and a private, empty config.
  scratch=$(mktemp -d "$temp_root/review-checkout.XXXXXX")
  objects=$(repo_git rev-parse --path-format=absolute --git-path objects)
  object_format=$(repo_git rev-parse --show-object-format)
  repo_git worktree add --quiet --no-checkout --detach --end-of-options "$dir" "$sha"
  partial_tree=$dir
  admin=$(repo_git --git-dir="$dir/.git" rev-parse --absolute-git-dir)
  (
    unset GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
    export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ATTR_NOSYSTEM=1
    repo_git init --quiet --bare --template= --object-format="$object_format" "$scratch"
    mkdir -p -- "$scratch/info"
    printf '%s\n' '* -filter -text -crlf -ident !working-tree-encoding' > "$scratch/info/attributes"
    GIT_INDEX_FILE="$admin/index" GIT_OBJECT_DIRECTORY="$objects" \
      repo_git --git-dir="$scratch" --work-tree="$dir" -c core.attributesFile=/dev/null \
        read-tree --no-recurse-submodules -m -u --end-of-options "$sha" 2>/dev/null ||
      die 'Git could not populate the detached worktree'
  )
  printf 'worktree: %q\n' "$dir"
  printf 'Start Claude Code there with hooks off:  cd %q && claude --safe-mode\n' "$dir"
  printf 'Codex: do not trust this path or its hooks. If you must run it: codex --disable hooks -C %q (unverified for trusted project hooks)\n' "$dir"
  printf '%s\n' 'Do not run scripts/, tests, commit-preflight.sh, make or npm in that tree, and do not git commit there.'
fi
# Anchor copyable commands to the trusted checkout, including when invoked elsewhere.
printf 'Read the diff from here: git -C %q diff --no-ext-diff --no-textconv --end-of-options %s  # base %s/%s\n' "$ROOT" "$range" "$remote" "$base"
printf 'Clean up: '
if (( add_tree )); then printf 'git -C %q worktree remove --force %q && ' "$ROOT" "$dir"; fi
printf 'git -C %q update-ref --no-deref -d --end-of-options %s %s' "$ROOT" "$pr_ref" "$sha"
if [[ -n $temp_parent ]]; then printf ' && rmdir -- %q' "$temp_parent"; fi
printf '\n'
partial_tree=
temp_parent=
exit "$pin_status"
