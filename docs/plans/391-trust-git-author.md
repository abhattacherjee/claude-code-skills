# #391: trust gate reads each commit's git author, not trailer co-authors

**Goal:** `pr_trust.py author` stops calling the user's own PR foreign because every commit carries a
`Co-Authored-By: Claude` trailer. Trust is decided from each commit's git author only.

**Design:** `verified_commit_oids` runs `gh pr view <N> --json commits` with no `--jq` and parses the
JSON in Python. GitHub's GraphQL schema says of `Commit.authors`: "The git author will always be
first." So `authors[0].login` is the git author; later entries come from `Co-authored-by` trailers
and are ignored. Parsing in Python lets the tests feed real-shaped JSON, so `me,claude` vs `other,me`
is testable (a `--jq` that picks `[0]` would hand the stub a pre-computed login).

Rejected: REST `pulls/{n}/commits` (paginates at 30, a second cap to reason about); an allowlist of
trailer identities like `claude` (needs upkeep, and the git author is what matters anyway).

## Task 1: parse commits JSON, trust the git author only

Delegate: codex — self-contained, 2 files, one unittest check command.

Files: `plugins/review/skills/adversarial/scripts/pr_trust.py`,
`plugins/review/skills/adversarial/scripts/test_pr_trust.py`.

- `verified_commit_oids(pr, me, head)` calls `run(["gh", "pr", "view", pr, "--json", "commits"])`,
  then `json.loads`. Keep: the stderr line and `foreign-commit-author` on a `gh` failure; the
  `>= 100` → `too-many-commits` cap; last commit's oid must equal `head` → `head-mismatch`; oid
  regex → `commit-range-mismatch`; return a lowercase oid set. The cap and head checks keep their
  order relative to the author check as today.
- Every bad shape raises `Untrusted("foreign-commit-author")`, never `internal-error`: invalid JSON,
  top level not a dict, `commits` missing or not a list, empty list, a commit that is not a dict, oid
  not a string, `authors` missing / not a list / empty, `authors[0]` not a dict, login missing,
  null, not a string, empty, or with control characters (`single_line`), or not equal to `me`
  (case-insensitive). Logins after `authors[0]` are not read.
- As built, the parse also refuses `NaN` and `Infinity` constants (`parse_constant`) and catches
  `RecursionError` from deeply nested input, both as `foreign-commit-author`. Review added: `gh` runs
  without `CLICOLOR_FORCE` and `GH_FORCE_TTY` in its environment, since either one wraps `--json`
  output in ANSI escapes.
- As built, existing tests that checked only the exit code now use `assertOther`, which also checks
  the exact `REASON=` line.
- Tests: stub `gh` matches argv `pr view <N> --json commits` exactly and prints `STUB_COMMITS_<N>`.
  A helper builds JSON like a real commit (`{"oid":…, "authors":[{"login":…, "email":…, "name":…,
  "id":…}]}`). Convert every existing fixture. New cases: `alice,claude` → self; `alice,mallory` →
  self; `mallory,alice`, `mallory`, `[]`, first login `null`, first login `""`, non-JSON output,
  `{"commits": {}}` → `foreign-commit-author`. Same cases for `--local` through one PR.
- Check: `/usr/bin/python3 -m unittest plugins/review/skills/adversarial/scripts/test_pr_trust.py`

## Task 2: docs and changelogs

Delegate: claude — a few lines of prose across three docs; wording needs judgment.

- `plugins/review/skills/deep/references/untrusted-input.md:144`: the git author of every reported
  commit must match; `Co-authored-by` trailers do not count either way.
- `plugins/review/skills/adversarial/CHANGELOG.md`, `plugins/review/skills/deep/CHANGELOG.md` and
  `plugins/review/CHANGELOG.md`: a new `[Unreleased]` `### Fixed` entry (#391). Do not edit the
  #360 line.

## Failure modes

- **Fail-open paths:** each malformed shape listed in Task 1 has a test that expects
  `foreign-commit-author`; an unexpected exception still ends as `internal-error` via `guarded`.
- **Exit codes:** every untrusted case asserts exit 3 (`assertOther`); the trusted cases assert 0.
- **Date boundaries:** none; no dates are read.
- **Doc counts:** no numbers added to docs.
- **Broken Markdown:** CHANGELOG entries go inside the `[Unreleased]` block; markdownlint in preflight.
- **Unrelated changes:** only the files named in Tasks 1 and 2, the root `CHANGELOG.md` (the repo's
  changelog hook requires it) and this plan; test `07f`/`10d` change meaning
  (`alice,mallory` is now trusted) and are rewritten, named in the self-check.
- **Inputs:** `gh pr view --json commits` (GitHub is the source of truth for logins) and local git
  for the range. A stale or missing copy: `gh` failure and empty list tests.
- **Bypass routes:** the cheapest passing input is a commit with git author = me and any trailer;
  accepted by the issue (the author chose the trailer). A commit with me only as co-author
  (`mallory,alice`) must fail: tested. An unlinked git-author email gives `login: null`: tested.
  The git author field itself can be forged by anyone who can push to the branch, as before.
