#!/usr/bin/env bash
set -euo pipefail

if [[ ${1:-} == "-h" || ${1:-} == "--help" ]]; then
    echo "Usage: build.sh <dest-dir>"
    echo "Builds the F2 scope-check fixture as a two-commit git repo at <dest-dir> (base, then the"
    echo "feature commit). The scope brief for it is brief.md, next to this script."
    exit 0
fi

if [[ $# -ne 1 || -z ${1:-} ]]; then
    echo "Usage: build.sh <dest-dir>" >&2
    exit 2
fi

dest=$1
if [[ -e "$dest" || -L "$dest" ]]; then
    echo "Destination already exists: $dest" >&2
    exit 2
fi

fixture_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
mkdir -p -- "$(dirname -- "$dest")"
mkdir -- "$dest"
cd -- "$dest"
git init -q -b main
cp -R "$fixture_dir/base/." .
git add -A
git -c user.email=fixture@example.invalid -c user.name=fixture commit -qm "base"

git rm -rq .
cp -R "$fixture_dir/head/." .
git add -A
git -c user.email=fixture@example.invalid -c user.name=fixture commit -qm "feature: optional timeout and retries"

printf '%s\n' "$dest"
