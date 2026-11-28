# #350 plan amendments (after the Phase 4 advisor pass, 2026-11-28)

These override `350-plan-milestones-release-focus.md` where they differ.

- **Python 3.9** (CI `github-board-tests`): no `X | None`, no `match`, standard library only.
- **Task 1 adds** `fetch_milestone_rows(repo) -> list`: every milestone, all states, all pages,
  with `title, number, state, description, open_issues, closed_issues, due_on`
  (`load_milestones`/`parse_milestone_pages` keep only title/number/state).
- **Task 2:**
  - Branch: one GraphQL call,
    `repository(owner,name){ ref(qualifiedName:"refs/heads/develop"){name} defaultBranchRef{name} }`.
    A null `ref` means no develop. Any failed read exits 1 (no error classification).
  - `projectItems` shape (live, #350):
    `[{"status":{"optionId":"…","name":"In Progress"},"title":"<board>"}]`.
  - Closing keywords: reuse `release-reconcile.sh`'s `CLOSE_RE` grammar (keyword, optional
    colon, then `#N`, `O/R#N` or this repo's issue URL; left word boundary).
  - A configured `next_release` that is missing, closed or shipped → a `note:` line, then the
    lowest-version fallback.
  - Keep the lowest `limit` unshipped numbered milestones (current first); `[NEXT]` only when
    `limit >= 2`.
  - `[SHIPPED]` with open issues says `move its N open issues, then close it`.
  - The `/release` zero comes from REST `open_issues` of the current milestone.
  - Handoff keys are `<repo name>#N` (plan-week `KEY_RE`), and the command is the full path to
    `plan-week/scripts/weekly-focus.py` resolved from `__file__`.
  - `milestone-report.sh` sources `lib/config.sh` and runs the script with `$GB_PYTHON`. Usage
    exit codes: `0 ok · 1 error · 2 usage or invalid config`.
- **Task 3:**
  - Identifiers (`number`/`title`) resolve against the pre-plan listing; REST paths use the number.
  - Re-run: a rename whose milestone already has the new title (and description, when given)
    is a no-op (`already renamed`). A milestone's own title is not a collision.
  - Stop message:
    `stopped after a failed rename (<k> of <n> renames applied); nothing else was written`.
  - Test: run, rename 2 fails, re-run succeeds.
- **Unverified:** whether a milestone's `open_issues` counts PRs (the live check ran on a
  milestone with none). Plan time counts PRs too, the stricter side either way.
- The "35 existing tests" figure is dropped: it counted `def test` lines, not collected tests.
