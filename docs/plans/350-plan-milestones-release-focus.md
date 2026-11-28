# #350 plan-milestones: release-focus pass

Issue: https://github.com/abhattacherjee/claude-code-skills/issues/350
Branch: `feature/350-release-focus` → `develop`.

**Goal:** plan-milestones asks "what is the shortest path to the next release?" first. It reports
the release state, keeps at most two numbered milestones, cuts the current one, and can rename
and close milestones through `apply-plan.sh`.

All paths below are relative to `plugins/github-board/`. Tests run with
`python3 -m pytest plugins/github-board/tests -q` from the repo root.

## Rulings made before the build

- **One "numbered" predicate**, in `lib/config.py`: `numbered_key(title)` returns the version
  tuple when the title *starts with* `vX.Y` or `vX.Y.Z` (the `v` optional), followed by the end
  or whitespace. So `v1.6` and `v1.6 — Fitness` are numbered; `Superseded — v0.3 (never
  shipped)` and `Backlog` are not. `VERSION_TITLE_RE` (full match, used by `next-release` and
  move-card) is **not** changed; that is #325. The report flags a numbered title with text after
  the version as `[VERSION-TITLE]`, because release-reconcile and move-card cannot read it.
- **The report prints facts; the cut-line rule lives in SKILL.md** (advisor ruling). The report
  shows priority, labels and in-progress for each issue, and the P1s outside current and next.
  It does not classify keep/defer.
- **In progress** = an open issue that an open PR closes, or whose board Status is
  `In Progress`. `closingIssuesReferences` is empty for a PR into a non-default base (checked
  live: PR #348 → `develop`, body `Closes #347`, refs `[]`), so the PR body is also parsed for
  `close[sd]?|fix(e[sd])?|resolve[sd]?` + `#N` (case-insensitive, same repo only).
- **Rename order is the plan's order.** `apply-plan.sh` simulates renames in list order. Each
  new title must be free at its point in that order; otherwise refuse, saying which rename to put
  first. A swap (cycle) is refused, with a hint to use an interim title.
- **A failed rename stops the run** before any create, move or close, so no move can land in
  a milestone that kept its old title.
- **Close check uses one count source at plan time and apply time:** the issues API list for
  the milestone (`state=open`, PRs included, as `open_issues` includes them). Plan time
  subtracts the plan's own moves out of that milestone. Apply time re-reads `open_issues` from
  `repos/O/R/milestones/N` right before the close.
- **New gh reads run only when the new keys are present**, so the 35 existing apply-plan tests
  keep their stub as is.
- Worked example: openclaw may be named (`test_no_personal_values` allows it); the owner login
  may not.

## Task 1: `milestones.max_numbered_open` config key + `numbered_key()`

Delegate: codex — one file plus its test, a Check command that exits 0, interfaces pinned below.

Files: `lib/config.py`, `tests/test_config.py` (new tests may go in a new
`tests/test_release_focus_config.py`).

- `_validate_milestones`: validate `max_numbered_open` **before** the early `return` when
  `next_release` is absent. Must be an int (not bool) ≥ 1, else `ConfigError` keyed
  `milestones.max_numbered_open`.
- `max_numbered_open(cfg) -> int`: the configured value, else `DEFAULT_MAX_NUMBERED_OPEN = 2`.
- `numbered_key(title) -> Optional[tuple]` per the ruling above; `(major, minor, patch or 0)`.
- Tests: default 2 with no config / no key; 3 when set; 0, -1, "2", true, 1.5 refused with the
  key in the message; config with only `max_numbered_open` (no `next_release`) still validated;
  `numbered_key` on `v1.6`, `1.6`, `v1.6.2`, `v1.6 — Theme`, `v1.6-rc` (not numbered: dash
  follows directly), `Superseded — v0.3`, `Backlog`, `v1.10` > `v1.9`.

Check: `python3 -m pytest plugins/github-board/tests -q -k "config or numbered"`

## Task 2: release-focus report

Delegate: codex — new script plus wiring plus its test file, all specified here; three files.

Files: `skills/plan-milestones/scripts/release-focus.py` (new),
`skills/plan-milestones/scripts/milestone-report.sh`, `tests/test_release_focus.py` (new).

`release-focus.py --repo O/R [--branch B] [--json]`. Loads `lib/config.py` from
`Path(__file__).resolve().parents[3] / "lib" / "config.py"` as weekly-focus.py does. Reads, in
order; any failed read prints `ERROR: …` and exits 1 (never a partial report), except the board
status read:

1. Config: `load()`; no config (exit-4 class) → defaults. Invalid config → exit 2 with the message.
2. Newest tag: `newest_version_tag(repo)`. None → `last tag: none`; commits since → `n/a`.
3. Tag date: `gh api repos/O/R/commits/<tag> --jq .commit.committer.date`.
4. Branch: `--branch` (validated `^[A-Za-z0-9._/-]+$`, no `..`), else `develop` when
   `gh api repos/O/R/branches/develop` succeeds, else `gh api repos/O/R --jq .default_branch`.
   Only a 404 on `branches/develop` means "no develop"; any other failure exits 1.
5. `gh api repos/O/R/compare/<tag>...<branch> --jq '{ahead_by, behind_by}'`. `behind_by > 0`
   → warning line: the tag is not in `<branch>`'s history (squashed release?), so the count
   includes released work.
6. Milestones: `load_milestones(repo)` (all states).
7. Open issues: `gh issue list --repo O/R --state open --limit 1000 --json
   number,title,labels,milestone,projectItems`. On failure, retry without `projectItems` and
   print `note: board status not read (<first line of gh error>)`. 1000 results → warn that the
   list may be cut.
8. Open PRs: `gh pr list --repo O/R --state open --limit 1000 --json
   number,body,closingIssuesReferences`.

Text output, first section of the report (exact prefixes are the contract the tests check):

```
═══ RELEASE FOCUS
last tag: v1.5.0 (2026-11-18), 14 commits on develop since
numbered milestones: 5 open, limit 2 (milestones.max_numbered_open)
  v1.6  #12  open=9 closed=3  in progress=2: #560 #561  [CURRENT]
  v1.7  #13  open=4 closed=0  in progress=0  [NEXT]
  v1.8  #14  open=6 closed=0  in progress=1: #570
[PARALLEL] 2 numbered milestones have work in progress: v1.6, v1.8. Finish v1.6 first.
[TOO-MANY-NUMBERED] 5 numbered milestones open, limit 2: unnumber v1.8, v1.9, v1.10 (rename each to a theme).
[SHIPPED] v1.5 #11 is at or below v1.5.0 (open=0): close it.
[VERSION-TITLE] v1.6 — Fitness #12: text after the version; release-reconcile and move-card read only plain vX.Y titles (#325).
[PAUSED-WORDING] v1.6 #12: the description mentions "paused", so plan-week skips it (#349). Reword it.
current milestone v1.6, open issues:
  #560  P1  bug  [IN PROGRESS]  title…
P1s outside v1.6 and v1.7 (pull in):
  #580  P1  in v1.9  title…
handoff:
  weekly-focus.py set "This week" O/R#560 O/R#561 …
  weekly-focus.py set Next O/R#600 …
  /release once v1.6 has no open issues (open now: 9)
```

- Shipped = numbered, open, version ≤ newest tag; excluded from current/next/limit counts.
- Current = `configured_next_release(cfg, repo)` when set and open, else the lowest numbered
  unshipped open milestone. Next = the following one by version. Unnumber list = numbered
  unshipped open milestones past current and next, beyond the limit, in version order.
- `[PARALLEL]` when ≥ 2 numbered unshipped milestones have ≥ 1 in-progress issue.
- `[PAUSED-WORDING]`: `paused` (case-insensitive) in the description of an open milestone.
- When current has 0 open issues, the handoff says `/release now: v1.6 has no open issues`.
- No numbered milestone → `numbered milestones: 0 open` and no current/handoff sections.
- `--json` prints `{repo, last_tag, tag_date, branch, commits_since, behind_by, limit,
  numbered: [...], current, next, flags: [{kind, milestone, text}], current_issues,
  pull_in, handoff: [...], notes: [...]}`.

`milestone-report.sh --release`: runs `release-focus.py --repo "$REPO"` (with `--json` in JSON
mode) and prints its text **before** the per-milestone report; with `--json` the report gains a
`release` key. A release-focus failure makes milestone-report exit with the same code.
Usage text and examples gain `--release`.

Tests (subprocess, fake gh from `tests/gbtest.py::install_fake_gh`, `XDG_CONFIG_HOME` → tmp):
one numbered milestone with work (no `[PARALLEL]`); two with work (`[PARALLEL]`); five open
with default limit (names the 3 to unnumber); limit 3 from config (names 2); shipped v1.5
flagged and not counted; `next_release` config picks current; themed title flagged
`[VERSION-TITLE]`; paused wording flagged; a PR with empty `closingIssuesReferences` but
`Closes #560` in its body marks #560 in progress; `Fixes #9` from another repo URL does not;
board Status `In Progress` marks an issue; projectItems failure → note and still exit 0; no tag;
`behind_by > 0` warning; tag-date read failure → exit 1 and no report; handoff lines; P1 in
v1.9 listed under pull-in; `milestone-report.sh --release --json` has `.release`.

Check: `python3 -m pytest plugins/github-board/tests -q -k "release_focus or config"`

## Task 3: `apply-plan.sh` `rename_milestones` and `close_milestones`

Delegate: codex — two files, plan contract pinned below, existing stub extended.

Files: `skills/plan-milestones/scripts/apply-plan.sh`, `tests/test_apply_plan.py`.

Plan keys:

```json
"rename_milestones": [{"number": 13, "new_title": "Fitness coach", "description": "Theme: …"}],
"close_milestones":  [{"number": 11}, {"title": "v1.5"}]
```

- Identify by exactly one of `number` (positive int) or `title` (non-empty string). It must
  match exactly one milestone (all states), else refuse. Same milestone twice in one list →
  refuse.
- Rename needs `new_title` (non-empty string) and/or `description` (string). Neither → refuse.
- Shape check: both keys join the list/object shape check.
- Simulate renames in list order over the title set; refuse when a `new_title` is held at that
  point (`rename "v1.7" -> "v1.6": v1.6 is still held by #12; rename it first`). The final
  title set has no duplicates.
- `create_milestones`, move targets and the dry run all resolve against the **post-rename**
  titles. `rename #13 v1.7 → Fitness coach` + `create v1.7` + `move #565 → v1.7` creates a new
  v1.7 and moves #565 into it; `move → Fitness coach` lands in #13.
- A move target that is in `close_milestones` → refuse.
- Close check (only when `close_milestones` is present): for each, `gh api
  "repos/O/R/issues?milestone=<N>&state=open&per_page=100" --paginate` (numbers). Those not moved
  to another milestone by `moves` → refuse, listing them. An already-closed milestone → dry run
  says `CLOSE milestone X: already closed`, nothing written.
- Dry run lines: `RENAME milestone #13 v1.7 -> Fitness coach` (plus `(description)` when
  set), `CLOSE  milestone #11 v1.5`, printed in apply order: renames, creates, moves, closes.
- Apply order: renames → creates → moves → closes.
  - Rename: `gh api -X PATCH repos/O/R/milestones/<N> -f title=… [-f description=…] --jq
    .title`; the reply must equal the new title. Any rename failure → print it, then
    `stopped after a failed rename: nothing else was written` and exit 1.
  - Close: `gh api repos/O/R/milestones/<N> --jq .open_issues` must be `0`, then `gh api -X
    PATCH repos/O/R/milestones/<N> -f state=closed --jq .state` must print `closed`. Otherwise a
    failure (`milestone:<title>`), run continues, exit 1 at the end.
- Usage text gains both keys and their refusals.

Tests: dry run lists renames and closes in order; rename by number and by title; unknown
identifier refused; both identifiers refused; rename to a held title refused; ordered chain
(`v1.7→Fitness`, then `v1.8→v1.7`) accepted; swap refused; rename + create freed title + move
resolves to the created number; failed rename stops before creates and moves (no POST, no
issue PATCH in the log); close with open issues refused (lists them); close allowed when the
plan moves its last issue out; close at apply time with `open_issues` 1 fails and exits 1;
move into a milestone being closed refused; closing an already-closed milestone writes nothing;
a plan without the new keys makes no new gh calls (existing tests stay green).

Check: `python3 -m pytest plugins/github-board/tests/test_apply_plan.py -q`

## Task 4: docs, manifest, versions

Delegate: claude — SKILL.md workflow prose, cross-file wording and step renumbering.

Files: `skills/plan-milestones/SKILL.md`, `skills/plan-milestones/scripts/task-manifest.sh`,
`skills/plan-milestones/references/release-focus-example.md` (new),
`skills/plan-milestones/references/triage-criteria.md` (if it names steps), `README.md`,
`CHANGELOG.md`, `.claude-plugin/plugin.json`, repo `.claude-plugin/marketplace.json`.

- New step 2 **Release focus** after Gather: run `milestone-report.sh --release --unassigned`;
  one numbered milestone at a time rule; renumbering rules from old step 7 in the normal path
  (now through `rename_milestones` / `close_milestones`, not hand-run `gh api`); cut line
  (keep: P1, P2 bugs, in progress, small unblocked; defer: features, `question`, P3/P4, big
  per the effort step) with deferred items going to an unnumbered theme milestone with the
  "deferred, not rejected" comment; P1 pull-in rule; the theme-vs-cut split stated next to
  "Priority labels do not decide membership".
- New last step **Handoff**: plan-week `set "This week"` / `set Next` commands, `/release`
  when current is empty.
- `(paused)` wording warning until #349 ships.
- Old step 7 becomes "After a pivot" notes that point at the release-focus step.
- Renumber every `step N` reference; task-manifest refocus gains the release-focus and handoff
  tasks (count in usage text updated from the JSON).
- Versions: skill 2.2.2 → 2.3.0; plugin 1.5.1 → 1.6.0 in both plugin.json and marketplace.json.

Check: `bash scripts/validate-skill.sh plugins/github-board/skills/plan-milestones && python3 -m pytest plugins/github-board/tests -q`

## Failure modes (self-check classes)

1. **Fail-open paths:** a failed tag/compare/milestone/issue/PR read must exit 1, not print an
   empty section (Task 2 test: tag-date failure). A 5xx on `branches/develop` is not "no
   develop" (test). Close check read failure refuses the plan (Task 3 test). A failed rename
   stops the run (test).
2. **Exit codes:** release-focus 0/1/2 (invalid config); milestone-report passes the code on
   (test); apply-plan exit 1 on a failed close at apply time (test).
3. **Date boundaries:** tag date is printed as the date part of an ISO timestamp; no week math.
   Commits-since comes from the compare API, not dates. Not otherwise applicable.
4. **Doc counts:** "(N tasks)" in task-manifest usage and the SKILL.md table must match the
   JSON; test counts the refocus JSON entries against the usage text.
5. **Broken Markdown:** SKILL.md table and CHANGELOG entry inserted inside their blocks;
   `validate-skill.sh` and markdown re-read after edit.
6. **Unrelated changes:** none planned; `git diff --stat origin/develop...HEAD` checked before PR.
7. **Inputs:** milestones/issues/PRs are read live from GitHub (source of truth); config from
   `~/.config/github-board/config.json` (missing → defaults, test; invalid → exit 2, test).
   The milestone cache in `load_milestones` is not passed (no `--cache`), so no stale copy.

**Bypass routes** (apply-plan refuse paths): a close identified by title that matches two
milestones (refused: exactly-one rule, test); a rename whose new title collides only after a
later rename (simulation in order, test); a move into a milestone closed in the same plan
(refused, test); closing a milestone whose last issue's move fails at apply time (apply-time
`open_issues` re-read, test).
