# #400 github-board: prune-branches uses origin's repo; mid-line unclosed comment; -F lint note

Issue: https://github.com/abhattacherjee/claude-code-skills/issues/400 (7 approved criteria).

## Task 1: prune-branches asks gh about origin's repo

Delegate: claude — destructive-path guard (it decides which branches are deleted and which PRs are closed); high-risk, so I write it.

Files: `plugins/github-board/skills/prune-branches/scripts/cleanup-branches.sh`, new `plugins/github-board/tests/test_cleanup_branches_repo.py`, the stubs in `test_cleanup_branches.py`, `test_cleanup_branches_finished.py`, `test_cleanup_branches_safety.py` only if they need to answer `repo view <url>`.

- Read origin's fetch URL (`git remote get-url origin`) and its push URLs (already read).
- `REPO` and `GH_URL` come from `gh repo view "$ORIGIN_FETCH_URL" --json nameWithOwner|url`, never from gh's default repo. Keep the two calls separate (the `URL_RC` stub hook matches `--json url`). gh's stderr stays suppressed: it echoes the URL, and the script never prints a remote URL. Our own message says origin is not a GitHub repo gh can read (an SSH host alias, a local path) and that nothing was changed; exit 1.
- Each push URL is resolved the same way. A push URL that resolves to another repo, or does not resolve: the dry run warns, `--delete` refuses with exit 2 before any write (same pattern as the more-than-one-push-URL check).
- Every `gh pr` / `gh issue` call (lines 139, 236, 281, 378, 592, 619 on develop) gets `--repo "$GH_URL"` after the subcommand (the stub dispatches on `$1 $2`). The URL keeps the host for a non-github.com origin.
- Tests (written first, fail on develop):
  - Stub answers `repo view` with no repo argument with `DEFAULT_REPO` (upstream) and with one with origin's name; `pr list` answers by `--repo`: upstream holds a merged PR at the branch's name and tip, origin holds none. Category 2 (`hotfix/x` on origin/main) → `KEPT (on main, no merged PR at this tip)`, no delete. Category 3 (`temp-x`, not on main/develop) → `KEPT (unmerged work, no open PR)`. An open PR only in origin keeps a temp branch `ACTIVE`.
  - Static scan: every `gh pr` / `gh issue` line in the script carries `--repo "$GH_URL"`.
  - origin that gh cannot resolve → exit 1, the URL not in stdout/stderr, no gh write call.
  - push URL resolving to a different repo → `--delete` exit 2, no branch deleted.

## Task 2: a mid-line unclosed `<!--` hides nothing

Delegate: claude — first planned for codex; more `gh api markdown` probes showed GitHub ends a mid-line comment at its paragraph, which changed the design, so I wrote it.

Files: `plugins/github-board/skills/plan-milestones/scripts/release-focus.py`, `plugins/github-board/skills/plan-week/scripts/weekly-focus.py`, `plugins/github-board/tests/test_release_focus.py`.

- New functions `strip_non_text(body)` and `_unclosed_mid_line_openers(text)`, and `PARAGRAPH_END_RE`, in both files, identical source. `NON_TEXT_RE` stays as it is (`<!--.*?(?:-->|\Z)`, linear).
- A paragraph ends at a blank line (`\n[ \t\r]*\n`) or before a line-start `<!--`. A mid-line `<!--` is unclosed when no `-->` starts at or after `p + 4` in its paragraph (one `rfind` per paragraph). Before the regex runs, each unclosed mid-line `<!--` (not at a line start with 0–3 spaces; a tab makes a code block, so it counts as mid-line) is rewritten to `<!- -`, so GitHub's literal text stays visible. A line-start one is left, so the regex hides from it to the next `-->` or the end, as GitHub does. Linear.
- Both call sites (`release-focus.py:123`, `weekly-focus.py:772`) call `strip_non_text`.
- Rewrite the "Known limits" comment in both copies: mid-line now handled; a `<!--` that opens a list item (`- <!-- x`) or a block quote hides the rest on GitHub but not here.
- Tests (first, fail on develop): the probe cases measured with `gh api markdown` on 2026-11-29 — `Text <!-- mid\nCloses #5` → {5}; `<!-- start\nCloses #5` → set(); `   <!-- indented\nCloses #5` → set(); `- item <!-- x\nCloses #5` → {5}; `\t<!-- tab\nCloses #5` → {5}; `para\n<!-- x\nCloses #5` → set(); a closed comment after an unclosed mid-line one still strips. Timing: `"x" + "<!--" * 16000` and `"x<!--\n" * 10922` each under 0.5 s; the existing `"<!--" * 16000` test goes through `strip_non_text` and still gives `" "`. The identity test also compares `inspect.getsource(strip_non_text)` across the two files.
- Check: `cd plugins/github-board && python3 -m pytest -q tests/test_release_focus.py tests/test_weekly_focus.py tests/test_weekly_focus_fixes.py`

## Task 3: lint note for a quoted `'-F'`

Delegate: claude — one docstring line and one assert; a brief costs more than the edit.

File: `plugins/github-board/tests/test_gh_field_flags.py`. Add X-038 to "Known blind spots": a quoted flag (`'-F' num=1`, `"--field" ...`) is not seen. Pin it: `_keys("gh api x '-F' num=1") == []`.

## Task 4: version and CHANGELOG

Delegate: claude — version numbers race with three peer PRs; I read them at PR time and before merge.

github-board 1.8.1 → next free patch; `prune-branches` 2.1.1 → 2.1.2, `plan-milestones` 2.3.1 → 2.3.2, `plan-week` 2.3.2 → 2.3.3. Files: `plugin.json`, `.claude-plugin/marketplace.json`, root `README.md`, `plugins/github-board/README.md`, the three `SKILL.md`, `plugins/github-board/CHANGELOG.md` (entry on top; correct the 1.8.1 sentence's claim by saying what changed). The CHANGELOG names the new stop for an origin gh cannot read (SSH host alias).

## Failure modes

1. **Fail-open paths:** `gh repo view <origin>` fails → today's code would fall back to nothing; the new code exits 1 (test). A push URL that fails to resolve counts as a mismatch, not a pass (test). A `pr list --repo` failure keeps the existing UNKNOWN path (existing tests). In Task 2 an empty or `None` body still goes through `or ""`.
2. **Exit codes:** unresolvable origin → 1, push repo mismatch on `--delete` → 2, both before any write; tests assert the code and that no gh write and no `git push` ran.
3. **Date boundaries:** none; no dates are read or compared.
4. **Doc counts:** the CHANGELOG and PR body name six gh call sites; count them from the diff with `grep -c -- '--repo "\$GH_URL"'`.
5. **Broken Markdown:** CHANGELOG entry goes above `## [1.8.1]` inside the file's list format; re-read five lines around it; markdownlint runs in preflight.
6. **Unrelated changes:** none planned; `git diff --stat origin/develop...HEAD` and `--diff-filter=D` checked in the self-check.
7. **Inputs:** origin's fetch and push URLs from git (resolved insteadOf rules), gh's answer for each; the source of truth for "which repo" is origin, not gh's default (`gh repo set-default`, `GH_REPO`). Test: gh default differs from origin. `release-focus.py` and `weekly-focus.py` are two copies; the identity test fails when they drift.

### Bypass routes (Task 1 is a guard)

- Cheapest input that passes today: a gh default repo (upstream) holding a merged PR with the same branch name and tip. Test above.
- `GH_REPO` env set to upstream: `--repo` on every call and an explicit repo argument to `repo view` win over it. Test runs with `GH_REPO=upstream/app` set.
- A missed call site: the static scan fails on any `gh pr` / `gh issue` line without `--repo`.
- Fetch from one repo, push to another (`pushurl`): ancestry proof would come from one repo and the delete go to another; `--delete` refuses (test).
- The token: it already covers `repo`, `gh-url` and push URLs, and now `REPO`/`GH_URL` come from origin, so a token minted under one gh default cannot act under another only if the plan text differs; the plan's `repo` line now always names origin's repo.
