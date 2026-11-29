# #365 Plan: pin the repo hooks, review contributor PRs with hooks off

Issue: abhattacherjee/claude-code-skills#365. Base: `develop`. One PR.

This is the plan as written before the build. The shipped messages, headings and checks differ in places, and review added case-insensitive path matching and git-config isolation for the worktree. The scripts and CONTRIBUTING.md are the reference.

## Facts measured before planning (2026-11-28)

- The tracked hook surface is `.claude/hooks/{prevent-direct-push,require-preflight,update-changelog-before-pr,validate-branch-name}.py`, `.claude/settings.json` and `.codex/hooks.json`. There is no `.mcp.json`. `.codex/config.toml` exists but is untracked here (not in `git ls-files`), so it is pinned only if tracked. The plan pins whatever of it is tracked; today that is nothing. A PR that adds it is caught by the `watch` rule below.
- sha256 match against the cached repo-hardener templates (`~/.claude/plugins/cache/harden-repo/repo-hardener/<v>/templates/`):
  - `prevent-direct-push.py` f073830f…: 1.4.2, 1.5.0, 1.5.1 → pin 1.5.0
  - `update-changelog-before-pr.py` 358aedb8…: 1.5.0, 1.5.1 → pin 1.5.0
  - `validate-branch-name.py` 903b28bc…: 1.5.0, 1.5.1 → pin 1.5.0
  - `require-preflight.py` c32291d9…: 1.3.2 only. #345's fleet-sync refused to update it alone because 1.5.0 moves the token path and `commit-preflight.sh` must change with it. Pin 1.3.2. Not upgraded here (its own plan).
  - `scripts/pre-commit.sh` ef219ff2…: 1.5.0, 1.5.1 → pin 1.5.0
- CI cannot reach the upstream repo-hardener templates, so the upstream comparison is local only (`--upstream`, against the local plugin cache).
- Live, with control arms: a repo `PreToolUse` hook ran under plain `claude -p` and did not run under `--safe-mode` or `--settings '{"disableAllHooks":true}'`. Only `--safe-mode` is documented.
- Codex runs a repo's `.codex/hooks.json` only after the project and each hook are trusted. `codex --disable hooks` silenced every hook in a live run, but there was no positive control for a trusted project's hooks, so its effect on `.codex/hooks.json` is a hypothesis.
- repo-hardener's fleet-sync does not write `scripts/hook-pins.json`, so a fleet-sync PR fails the CI fail step until someone runs `check-hook-pins.py --update --upstream` on it. Task 1 adds `--update` for this.
- User ruling: when a PR changes a pinned file, CI warns and stays green; the local review script is the gate.

## Pins file: `scripts/hook-pins.json`

```json
{
  "version": 1,
  "watch": [".claude/hooks/", ".claude/settings.json", ".claude/settings.local.json", ".codex/", ".mcp.json"],
  "files": [
    {"path": ".claude/hooks/prevent-direct-push.py", "sha256": "<64 hex>", "source": "repo-hardener", "version": "1.5.0", "template": "templates/hooks/prevent-direct-push.py"},
    {"path": ".claude/settings.json", "sha256": "<64 hex>", "source": "local"}
  ]
}
```

`watch` entries ending in `/` are directories; others are exact paths. Every tracked file under a watch entry must have a pin.

## Task 1: `scripts/check-hook-pins.py`, `scripts/hook-pins.json`, `scripts/test-check-hook-pins.sh`

Delegate: codex — self-contained: three new files under scripts/, one check command, no guarded paths.

Python 3.9, stdlib only, no `X | None`. Exit 0 ok, 1 a pin problem, 2 a usage or operational error.

Arguments:
- `--root DIR` (default: the git top level of the cwd). All git calls use `git -C DIR`.
- `--pins FILE` (default `DIR/scripts/hook-pins.json`) or `--pins-rev REV` (read `REV:scripts/hook-pins.json` with `git cat-file blob`). Mutually exclusive.
- `--rev REV`: read every file from the git object store at `REV` (`git ls-tree -r -z REV -- <watch…>` for the tracked list and modes, `git cat-file blob <oid>` for bytes). No checkout, nothing executed. Without `--rev`, read the working tree and take the tracked list from `git ls-files -z -s -- <watch…>`.
- `--upstream [DIR]` (default `~/.claude/plugins/cache/harden-repo/repo-hardener`): for each `repo-hardener` pin, also hash `DIR/<version>/<template>`. Missing file prints `not verified: <path> (repo-hardener <version> not cached)` and does not fail. A different hash fails.
- `--update`: rewrite each pin's `sha256` from the working tree; for a `repo-hardener` pin, set `version` to the highest cached release whose template matches, and fail without writing when none matches. Never adds or removes entries.
- Git hardening: every REV is resolved with `git rev-parse --verify --end-of-options` first, and every git call runs with `GIT_LITERAL_PATHSPECS=1`. Every printed path is escaped, so a filename with a newline cannot forge a verdict line.
- `--changed-from REV`: report-only. Print `changed: <path>` for every pinned or watched path whose bytes differ between `REV` and the files being checked (also the pins file itself); exit status unaffected.

Checks (each problem printed as one line `FAIL <path>: <reason>`, all printed, then exit 1):
- pinned file missing;
- sha256 differs (print both short hashes);
- pinned path is a symlink (working tree: `os.path.islink`; `--rev`: ls-tree mode `120000`) or not a regular file;
- tracked file under a watch entry with no pin (`unpinned`).

Pins file validation (exit 2 on any): JSON object with `version == 1`; `files` a non-empty list; each `path` a relative POSIX path with no `..` component, no leading `/`, no backslash, no NUL or control character, unique; `sha256` matches `^[0-9a-f]{64}$`; `source` is `repo-hardener` or `local`; a `repo-hardener` entry has `version` matching `^[0-9]+\.[0-9]+\.[0-9]+$` and a relative `template` under `templates/` with no `..`. `watch` a list of strings under the same path rules.

On success print `hook-pins: <n> files match` and exit 0.

`scripts/hook-pins.json`: the 7 tracked files listed above (4 hooks, `pre-commit.sh` as repo-hardener; `.claude/settings.json`, `.codex/hooks.json` as local), hashes taken from the tree.

`scripts/test-check-hook-pins.sh` (style of `scripts/test-check-required-checks.sh`: `ok`/`bad` counters, `mktemp -d` + trap, `CHECKER=` override). Each fixture is a throwaway git repo. Cases:
1. clean repo passes, exit 0 (control);
2. one byte appended to a pinned hook → exit 1, names the path;
3. pinned file deleted → exit 1;
4. new tracked `.claude/hooks/extra.py` with no pin → exit 1 `unpinned`;
5. untracked `.claude/hooks/extra.py` → still exit 0 (only tracked files count);
6. pinned path replaced by a symlink to an identical copy → exit 1;
7. `--rev HEAD` after a working-tree edit that is not committed → exit 0 (reads objects, not the tree); after committing it → exit 1;
8. `--pins-rev BASE --rev PR` where PR edits both a hook and its pin → exit 1 (base pins win); `--pins` from PR on the same → exit 0;
9. bad pins: `..` path, absolute path, short sha, unknown source, duplicate path, `version: 2` → each exit 2;
10. `--upstream DIR` with a matching template → exit 0; mismatching → exit 1; version dir absent → exit 0 and prints `not verified`;
11. `--changed-from BASE` lists the edited hook and the pins file, exit status as without it;
12. the real repo: `python3 scripts/check-hook-pins.py` from the repo root exits 0.

Check: `bash scripts/test-check-hook-pins.sh`

## Task 2: `scripts/review-untrusted-pr.sh`, `scripts/test-review-untrusted-pr.sh`

Delegate: codex — self-contained: two new files under scripts/, one check command; depends on Task 1's checker, which it calls by path.

Usage: `scripts/review-untrusted-pr.sh <PR-number> [--remote NAME] [--base BRANCH] [--dir DIR] [--no-worktree]`. Defaults: `origin`, `develop`, `DIR = $(mktemp -d "${TMPDIR:-/tmp}/review-pr-<N>.XXXXXX")/tree`.

Steps:
1. PR number must match `^[1-9][0-9]{0,8}$`; remote and base must match `^[A-Za-z0-9._/-]+$` and not start with `-`. Else exit 2.
2. Must be run from a trusted checkout: `git fetch <remote> <base>`, then refuse (exit 2) unless this checkout's `scripts/review-untrusted-pr.sh` and `scripts/check-hook-pins.py` are byte-identical to `<remote>/<base>` (`git diff --quiet <remote>/<base> -- <both>`; compare the working tree).
3. `git fetch <remote> +refs/pull/<N>/head:refs/untrusted/pr-<N>`; `SHA=$(git rev-parse --verify refs/untrusted/pr-<N>^{commit})`.
4. Print `PR #<N> head <SHA>`. Print the files the PR changes under `.claude .codex scripts .github .mcp.json CLAUDE.md AGENTS.md .gitattributes` (`git diff --name-only <remote>/<base>...<SHA> -- …`), or `none`.
5. Run THIS checkout's checker: `python3 <this checkout>/scripts/check-hook-pins.py --pins-rev <remote>/<base> --rev <SHA>`. Exit 0: print `hook pins: match <base>`. Exit 1: print `hook pins: the PR changes pinned files (see above); read those diffs before anything else`. Exit 2: stop, exit 2. The script goes on after exit 1 (the reviewer still needs the worktree), and its own exit status is 1 in that case.
6. Unless `--no-worktree`: `git -c core.hooksPath=/dev/null worktree add --detach <DIR> <SHA>`. A non-empty existing DIR → exit 2.
7. Print, as plain text, the next steps:
   - `cd <DIR> && claude --safe-mode`;
   - `codex --disable hooks -C <DIR>`, and: do not trust this path or its hooks in Codex;
   - do not run `scripts/`, tests, `commit-preflight.sh`, `make`, `npm`, or `git commit` in DIR;
   - read the diff from here: `git diff <remote>/<base>...<SHA>`;
   - clean up: `git worktree remove --force <DIR>` and `git update-ref -d refs/untrusted/pr-<N>`.
8. Never `cd` into DIR, never source or execute a file from it or from `<SHA>`.

`scripts/test-review-untrusted-pr.sh`: build a bare `origin.git` with a `develop` branch holding a copy of the repo's `scripts/check-hook-pins.py`, `scripts/review-untrusted-pr.sh`, `scripts/hook-pins.json` (regenerated for the fixture's own hook files) and a `.claude/settings.json` + `.claude/hooks/h.py`. Push a PR commit to `refs/pull/7/head` that: edits `h.py` to `touch "$MARKER"` when run, updates its pin in `hook-pins.json`, and replaces `scripts/check-hook-pins.py` with one that touches the marker and exits 0. Clone, check out `develop`, run the script. Cases:
1. control: running the PR's planted `h.py` and the planted checker directly creates the marker;
2. the script exits 1, prints `the PR changes pinned files`, lists `.claude/hooks/h.py` and `scripts/check-hook-pins.py`, and the marker does not exist afterwards;
3. the worktree exists at the PR head SHA, detached;
4. a PR that changes nothing pinned → exit 0, `hook pins: match develop`;
5. bad PR number `7;x`, `-1`, `0` → exit 2, no ref created;
6. checkout whose `scripts/check-hook-pins.py` differs from `origin/develop` → exit 2;
7. `--no-worktree` → no worktree added.

Check: `bash scripts/test-review-untrusted-pr.sh`

## Task 3: CI job, CODEOWNERS, docs, CHANGELOG

Delegate: claude — touches `.github/` (guarded; `cx apply` refuses it) and the workflow wiring.

- `.github/workflows/validate-skill.yml`: new job `hook-pins` (ubuntu-24.04, checkout pinned SHA as the other jobs, `fetch-depth: 0`, `persist-credentials: false`). Steps:
  1. Pick the checker: if `origin/${BASE}:scripts/check-hook-pins.py` exists, copy it to `$RUNNER_TEMP` with `git show` and use it; otherwise (bootstrap) use the PR's copy and print `::notice::`. `BASE` from `github.base_ref` via `env:`.
  2. Fail step: the checker with the PR's own pins against the tree (`--pins scripts/hook-pins.json`). A tampered file without a matching pin fails here.
  3. Warn step: the checker with `--pins-rev origin/${BASE} --changed-from origin/${BASE}`. On exit 1, write `::warning::` per changed path and a step-summary section `Pinned hook files changed in this PR`; exit 0. Also warn when the PR changes `scripts/hook-pins.json`, `.github/workflows/`, `.github/CODEOWNERS`, `scripts/check-hook-pins.py` or `scripts/review-untrusted-pr.sh`. Skip with a notice when base has no pins file.
  - Add `hook-pins` to `required-checks.needs`. Add `bash scripts/test-check-hook-pins.sh` and `bash scripts/test-review-untrusted-pr.sh` to `validate-plugin-tests`.
- `.github/CODEOWNERS`: `/.claude/`, `/.codex/`, `/scripts/`, `/.github/` → `@abhattacherjee`. After the push, `gh api repos/abhattacherjee/claude-code-skills/codeowners/errors?ref=<branch>` must return `{"errors":[]}`.
- `CONTRIBUTING.md`: new section `## Reviewing a contributor's pull request (maintainers)`: why (repo hooks run on the next tool call after a checkout), the review script, the hook-off launch lines with what each was verified to do and the Codex hypothesis, never run scripts or commit in the review worktree, how to update pins (`check-hook-pins.py --upstream` after a fleet-sync), and what CODEOWNERS and the CI job do and don't enforce (rulesets need 0 approvals and no code-owner review today; a PR can edit the workflow it runs on).
- `SECURITY.md`: one line under Scope pointing to that section.
- `CHANGELOG.md`: one `### Security` entry under `[Unreleased]`.

Check: `./scripts/check-docs.sh && python3 scripts/check-required-checks.py .github/workflows/validate-skill.yml && ./scripts/commit-preflight.sh`

## Failure modes

- **Fail-open paths:** checker crash, unreadable pins or git failure must exit 2, never 0 (tests 9); CI fail step treats any non-zero as failure; the warn step treats exit 2 as a failure, not a warning; review script stops on checker exit 2. The upstream check's "not verified" path is the one deliberate non-failure and prints a line every time (test 10).
- **Exit codes:** 0/1/2 asserted per case in both test files; the review script returns 1 after a pin mismatch even though it continues.
- **Date boundaries:** none; no time logic.
- **Doc counts:** the CHANGELOG and CONTRIBUTING state no counts except "four hook files"; counted from `git ls-files .claude/hooks`.
- **Broken Markdown:** `check-docs.sh` (doc refs to new paths must resolve) runs in Task 3's check.
- **Unrelated changes:** no edit to the hook files, `commit-preflight.sh` or `validate-plugin.sh`.
- **Inputs:** the pins file (source of truth: `develop`'s copy for review and the CI warn step; the PR's copy only for the CI fail step), the tracked file list from git (not the filesystem: test 5), the upstream template cache (absent → "not verified", test 10), the PR ref fetched fresh each run (stale ref overwritten by `+refspec`).
- **Bypass routes:**
  - Edit a hook and its pin together: passes the CI fail step by design; caught by base pins in the review script and the CI warning (tests 8, review 2).
  - Replace the checker in the PR: the review script runs the trusted checkout's checker and refuses when that copy differs from base (review 6); CI uses base's checker once one exists.
  - Add a new hook file or a new settings file (`.claude/settings.local.json`, `.mcp.json`, `.codex/config.toml`): `watch` + `unpinned` (test 4).
  - Symlink a pinned path to a file outside the tree: refused (test 6).
  - Edit the workflow to drop the job: not preventable in `pull_request` CI; the warn list names `.github/workflows/`, and the doc says so.
  - Wiring change in `settings.json` pointing at a non-pinned script: `settings.json` is pinned, so any change shows.
  - Pin path traversal (`../`) or absolute path in a PR's pins: exit 2 (test 9).
  - Run the review script from the PR's own checkout: refused when its copy differs from base (review 6).
