# #378 github-board: small hardening items — plan

Issue: abhattacherjee/claude-code-skills#378 (scan L7, 2026-11-28). Four independent fixes, each with its own test file. All paths are under `plugins/github-board/`.

Out of scope (scan hypotheses, not in the issue): `cleanup-branches.sh` judging on `origin` but deleting on gh's default repo; `create-board/SKILL.md` suggesting option names inlined into GraphQL text. Named in the PR only.

## Failure modes

- **Fail-open paths:** Task 1 adds a `gh` lookup to a delete path. A failed lookup must go to `unknown_branch` (left alone), never to `DELETE_REMOTE`. Test: stub `gh pr list --head` fails → branch is UNKNOWN, no delete. Task 3: a failed write still raises `ConfigError` (config) or returns False (cache); a leftover tmp file is removed.
- **Exit codes:** unchanged. `cleanup-branches.sh` exit 2 on refusals, `config.py` raises the same errors. Existing tests cover these.
- **Date boundaries:** none; no dates touched.
- **Doc counts:** `prune-branches/SKILL.md` text on Category 2 must match the new rule (ancestor AND merged PR head). No numeric counts.
- **Broken Markdown:** only the SKILL.md sentence and CHANGELOG entry; re-read surrounding lines.
- **Unrelated changes:** none. Other `-F` sites keep `-F` (they pass Int values).
- **Inputs:** Task 1 reads `refs/remotes/origin/main` and `gh pr list --head <branch> --json state,headRefOid,isCrossRepository` (source of truth: GitHub). Stale ref: the fetch-failed path already makes every remote branch UNKNOWN (existing test). Task 2 reads PR bodies; the two regex copies are kept identical by `test_release_focus.py:218`. Task 3 reads nothing new. Task 4 reads CLI args.
- **Bypass routes (Task 1 is a guard on a delete):** cheapest input that passes the old check is a hotfix/release branch pushed from `main` with no commits of its own (tip is an ancestor). Failing test planned for it. Also: a fork PR with the same head name (`isCrossRepository == true`) must not count — `merged_pr_heads` already filters it; test it. A reused name whose tip moved past the merged PR head: tip ≠ headRefOid → left alone; test it. The `--delete` re-audit runs the same audit, so the plan token still covers the new rule; the push lease still guards the delete.

## Task 1: prune-branches Category 2 needs a merged PR at the exact tip

Delegate: codex — one script plus one test file, has a pytest check.

Files: `skills/prune-branches/scripts/cleanup-branches.sh`, new `tests/test_cleanup_branches_finished.py`. (SKILL.md text is Task 5.)

Change in the Category 2 loop (`cleanup-branches.sh` ~lines 205-216): after `git merge-base --is-ancestor "$sha" refs/remotes/origin/main` exits 0, call `merged_pr_heads "$branch"`. If the call fails → `unknown_branch "$branch" "merged PR lookup failed"`. If its output contains `$sha` exactly (`grep -qxF`) → `STALE (merged to main)` and `DELETE_REMOTE+=`. Otherwise → print `  KEPT (on main, no merged PR at this tip): $branch` and skip. Keep the existing exit-1 vs other-exit handling of `--is-ancestor`.

Tests (write first; run against the real script with the `gh` stub pattern from `tests/test_cleanup_branches.py`, extended so `pr list --head <branch>` answers from an env var):
- release branch pushed from main with no commits, stub returns no merged PR → not in plan, no `push ... :refs/heads/release/...` in the dry-run plan.
- same, stub returns a merged same-repo PR with `headRefOid` = tip → listed STALE.
- merged PR `headRefOid` ≠ tip (name reused) → kept.
- merged PR with `isCrossRepository: true` and matching oid → kept.
- `pr list --head` fails → UNKNOWN, not deleted.
- branch not an ancestor of main → not listed (unchanged).

Check: `/usr/bin/python3 -m pytest -q plugins/github-board/tests/test_cleanup_branches.py plugins/github-board/tests/test_cleanup_branches_safety.py plugins/github-board/tests/test_cleanup_branches_finished.py`

## Task 2: linear-time NON_TEXT_RE in both copies

Delegate: codex — two one-line regex edits plus tests, pytest check.

Files: `skills/plan-milestones/scripts/release-focus.py:103`, `skills/plan-week/scripts/weekly-focus.py:691`, `tests/test_release_focus.py`, `tests/test_weekly_focus.py`.

New pattern, identical in both files:
`NON_TEXT_RE = re.compile(r"<!--.*?(?:-->|\Z)|```.*?```|~~~.*?~~~|`[^`\n]*`", re.S)`
Only the comment branch changes: fence branches are already linear (an opener equals its closer; measured). An unclosed `<!--` now hides the rest of the body. `gh api markdown` shows GitHub does the same when the comment starts a line, but not mid-line (`a <!-- b\nCloses #5` still shows `Closes #5`), so a `Closes #N` after a mid-line unclosed comment is missed. The user chose this (option A) over a helper that keeps the old results exactly. Update the "Known limit" comment above `CLOSING_RE` in both files to say so.

Tests: a body of `"<!--" * 16000` (64 KB) is stripped by `NON_TEXT_RE.sub` in under 0.5 s (3.0 s before); `"Fixes #4 <!-- note\nCloses #5"` gives {4} only, in both `release-focus.closing_issues` and weekly-focus `body_closing_keys` (or whatever the weekly-focus reader is named — find it at `weekly-focus.py:767`); a closed comment still strips only its span. The identity test at `test_release_focus.py:218` must still pass.

Check: `/usr/bin/python3 -m pytest -q plugins/github-board/tests/test_release_focus.py plugins/github-board/tests/test_weekly_focus.py`

## Task 3: config and cache files written 0600

Delegate: codex — one module plus one test file, pytest check.

Files: `lib/config.py` (writers at ~:376, ~:450, ~:621; `cache_dir().mkdir` at ~:447), `tests/test_config.py` or `tests/test_cache.py`.

Add one helper `_write_private(path: Path, text: str) -> None`: `fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.", suffix=".tmp")`, write text, `os.fchmod(fd, 0o600)` (mkstemp already gives 0600; keep it explicit), close, `os.replace(tmp, path)`; on any exception remove `tmp` and re-raise. Use it in all three writers; keep each caller's error handling (ConfigError / warn-once False / silent pass). Config symlink rule stays: write to the resolved target. `cache_dir().mkdir(parents=True, exist_ok=True, mode=0o700)` — mode applies only to newly created dirs; never chmod an existing dir.

Tests (force `os.umask(0o022)` in the test, restore after): new config file is 0600; replacing an existing 0644 config gives 0600; a symlinked config keeps the link and the target is 0600; `cache_put` file is 0600 and a new cache dir is 0700; `load_milestones(cache=...)` file is 0600; no `*.tmp` left after a forced write failure.

Check: `/usr/bin/python3 -m pytest -q plugins/github-board/tests/test_config.py plugins/github-board/tests/test_cache.py`

## Task 4: `-f` for ID values; digits check before every `-F`

Delegate: codex — small shell edits plus a test, pytest check.

Files: `skills/create-board/scripts/link-repo.sh:45` (`-F pid=` / `-F rid=` → `-f`), plus each remaining `-F` site where the value is not already digits-checked upstream: `board-move.sh:164,207,269`, `apply-plan.sh:484`, `release-reconcile.sh:281`, `sync-workflows.sh:83,114`, `inspect-template.sh:113,139`, `find-promotable.sh:290`, `apply-promotions.sh:529`. For each, find whether the value is already validated as `^[0-9]+$`; add `[[ "$v" =~ ^[0-9]+$ ]] || { echo "...: not a number: $v" >&2; exit 2; }` only where it is missing (`-F` also reads `@file`). Tests: `tests/test_create_board_scripts.py` gets a case that `link-repo.sh` sends `-f pid=` and `-f rid=` (gh stub logs argv); a static test that greps every `-F` in github-board scripts and asserts each key is in an allow-list of Int keys (`num`, `number`, `p`, `milestone`).

Check: `/usr/bin/python3 -m pytest -q plugins/github-board/tests/test_create_board_scripts.py plugins/github-board/tests/test_board_move_milestone.py plugins/github-board/tests/test_apply_plan.py`

## Task 5: docs and CHANGELOG

Delegate: claude — CHANGELOG has one writer (ship), plus version bump decisions.

`plugins/github-board/CHANGELOG.md` entry under Unreleased/next patch; `prune-branches/SKILL.md` Category 2 sentence: a merged-locally release with no PR is now left alone.
