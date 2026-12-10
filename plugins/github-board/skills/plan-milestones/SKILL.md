---
name: plan-milestones
description: "Re-organises open GitHub issues across milestones so each milestone stays small, themed, and shippable, deferring the rest to a themed backlog rather than letting one milestone absorb everything. Use when: (1) a milestone keeps growing and never ships, (2) new issues land in the open milestone by default, (3) open issues have no milestone at all, (4) planning what a release actually contains, (5) the user asks to re-arrange, re-scope, or focus milestones, (6) a roadmap pivots and leaves version-numbered milestones that never shipped, (7) 'milestone planning' or /github-milestone-planning (the old name of this skill), (8) the next release keeps slipping or several numbered milestones are open at once. Covers: release focus, milestone themes, accretion detection, keep/defer/backlog triage, what to do with emptied and never-shipped milestones, gh milestone mechanics."
metadata:
  version: 2.3.2
---

# GitHub Milestone Planning

> **Paths:** Each reference file below is written as an absolute path into this skill's directory. Read that exact path; never read a `references/` file from the project directory.

## Problem

Milestones grow because new issues land in whichever one is open. The scoping cohort
ships, the milestone stays open, and everything filed afterwards accumulates in it — so
the release keeps slipping and nobody can say what it contains. The fix is not
prioritising harder; it is deciding membership against a **stated theme**, and moving
everything else somewhere with its own theme.

## Quick Check

```bash
"${CLAUDE_SKILL_DIR}/scripts/release-reconcile.sh" --repo O/R --json release-moves.json  # step 0
"${CLAUDE_SKILL_DIR}/scripts/milestone-report.sh"                      # themes, open issues, accretion flags
"${CLAUDE_SKILL_DIR}/scripts/milestone-report.sh" --unassigned         # + open issues with NO milestone
"${CLAUDE_SKILL_DIR}/scripts/milestone-report.sh" --release --unassigned  # release focus first (step 2)
"${CLAUDE_SKILL_DIR}/scripts/milestone-report.sh" --json               # machine-readable
"${CLAUDE_SKILL_DIR}/scripts/apply-plan.sh" --plan plan.json           # dry-run (default)
"${CLAUDE_SKILL_DIR}/scripts/apply-plan.sh" --plan plan.json --apply   # write
"${CLAUDE_SKILL_DIR}/scripts/task-manifest.sh" refocus                 # task checklist
```

Requires `gh` (authenticated) and `jq`. Step 0 also needs `git` and a checkout of the repo.

## Progress Tracking (MANDATORY)

Build the checklist from `"${CLAUDE_SKILL_DIR}/scripts/task-manifest.sh" refocus` before starting. Mark each
task `in_progress` before it and `completed` after. On abort, mark the rest `deleted` —
never leave a triage looking finished when the moves were never applied.

| # | Task |
|---|---|
| 0 | Check closed issues against their releases |
| 1 | Gather milestone + issue state |
| 2 | Cut the current release (release focus) |
| 3 | Establish the theme for each milestone |
| 4 | Judge each open issue against its milestone theme |
| 5 | Check effort on every keep candidate |
| 6 | Confirm the plan with the user |
| 7 | Apply and verify |
| 8 | Hand off to plan-week and release |

## Workflow

### 0. Release check (every invocation)

Run this first, every time, from a full (not shallow) checkout of the repo:

```bash
"${CLAUDE_SKILL_DIR}/scripts/release-reconcile.sh" --repo O/R --json release-moves.json
```

It refuses (exit 2) when not in a git checkout, when the checkout's `origin` is another repo, or a host other than
github.com (`$GH_HOST` when set), or when the clone is shallow (`shallow clone: run git
fetch --unshallow origin, then re-run`). Then it runs `git fetch --tags origin` (skip with `--no-fetch`). For each closed issue (done, not "not planned") that a merged PR
names with a closing keyword, it finds the first release tag containing the PR's merge
commit. Inside a tag, the issue belongs to that release's milestone (`vX.Y.Z`, else
`vX.Y`), even when that milestone is closed. After the last tag, it belongs to the
next-release milestone: `milestones.next_release["O/R"]` in the github-board config, else
the open milestone with the lowest version above the newest tag (a milestone at or below
it has shipped, even if it is still open). Tags are ordered by version, with the leading
`v` optional. When several merged PRs name an issue, the earliest release wins and the
line says so.

- **Show its summary line to the user even when it is clean:**
  `release check: N issues checked, M mismatches, K flagged`. "Checked" counts the issues
  whose milestone was compared. An issue that only a commit names is checked for `FLAG`
  only, and the line adds `, C named only by a commit`.
- **Fold its `closed_moves` into the plan before any theme work.** Each `MISMATCH` line
  gives the issue, PR, commit, tag (or "after <last tag>"), and the current and target
  milestone. `--json` writes `{"repo", "closed_moves"}`, which `apply-plan.sh` takes as is.
- **Raise every `FLAG` line.** It is a closed issue whose linked PRs never merged while a
  merged PR, or a commit on develop or the default branch, names it. The line names the
  branch. Check which PR really shipped the work.
- `NOTE` lines say why an issue was not checked or not moved: its tag has no milestone,
  two milestones match the tag, there is no next-release milestone (for example, every
  open version milestone is at or below the newest tag), or the number does not exist.
- A squashed `release/* -> main` merge breaks tag containment. A merge commit that no tag
  contains but that is older than the newest **release** tag (`vX.Y.0` or `vX.Y`) gets
  `NOTE #N: PR #P merged before <tag> but no tag contains it (squashed release?);
  milestone left as <current>`, and no move. This applies only when the release tag's
  commit is not a merge (a squashed or direct-commit release). After a merge release, a
  commit the tag does not hold was merged during or after the release window, so it moves
  to the next release. Hotfix tags (`vX.Y.Z`, Z > 0) are ignored for this date test, so
  develop work merged before a hotfix still moves. With only hotfix tags, no date test
  applies. Known false NOTE: develop work merged during a squashed release's window gets
  the NOTE. It fails safe (nothing moves); check it by hand.
- Exit 1 means the result is incomplete, and no JSON is written (an old `--json` file is
  deleted at the start of every run). It happens when git, gh or jq is missing, the fetch
  fails, the default branch cannot be read, a merged-PR list fails, returns no output,
  is not a list or hits the 1000-PR limit, a merged PR has no
  merge commit, the milestone list fails, an issue cannot be read, or a merge commit is
  not in the clone.

### 1. Gather

```bash
"${CLAUDE_SKILL_DIR}/scripts/milestone-report.sh" --release --unassigned
```

Read three things from the output:

- **`RELEASE FOCUS`** — the section printed first. Step 2 says how to read it.
- **`THEME:`** — the milestone's description. `⚠ NONE SET` means stop; see step 3.
- **`[ACCRETION]`** — this issue was created after the newest *closed* issue in the
  milestone. When every open issue is flagged, the script says so explicitly: the
  original scope is finished and the milestone is now absorbing new work by default.
  That is the signal that a re-focus is overdue.

Always pass `--unassigned`. A tidy milestone list proves nothing if the real queue is
parked outside it — the first run of this script on its origin repo found 75 unassigned
open issues, three of them P1-high.

### 2. Release focus (before any theme work)

Ask one question first: what is the shortest path to the next release, so new work can
start? Themes decide where issues live. They do not make a release ship.

**What the report prints.** `milestone-report.sh --release` puts the `RELEASE FOCUS`
section above the per-milestone report:

- `last tag: <tag> (<date>), N commits on <branch> since`: the newest version tag and the
  commits on the integration branch (`develop`, else the default branch) after it.
- `numbered milestones: N open, limit L (milestones.max_numbered_open); counts are GitHub's,
  PRs included`, then one line per numbered milestone: `open=`, `closed=`, `in progress=`
  with the issue numbers, and a `[CURRENT]` or `[NEXT]` tag. "Numbered" means the title
  starts with `vX.Y` or `vX.Y.Z`. `open=` and `closed=` are GitHub's milestone counts and
  include PRs; the list of issues below counts issues only, so the two can differ.
  `[SHIPPED]` milestones are not counted in `N open`. A configured `next_release` is
  always the current one. After it come the higher versions, lowest first; the ones at or
  below it (an equal version too) come last and are never `[NEXT]`. `[NEXT]` is the lowest
  version strictly above the current one.
  An issue is in progress when an open PR closes it (`closingIssuesReferences`, or a closing
  keyword in the PR body: GitHub records no link for a PR into a non-default base) or its
  board Status is In Progress. Keywords are `close`, `closes`, `closed`, `fix`, `fixes`,
  `fixed`, `resolve`, `resolves` and `resolved`, followed by `#N`, `owner/repo#N` or an
  `http(s)` issue URL, for this repo only. The keywords are read with plan-week's parser
  (`weekly-focus.py`), so both skills agree; a test checks the two stay identical. Known
  limit: a stripped region (comment, fence or code span) becomes a space, so
  ``Fixes `#1` #44`` marks #44. The signal is a hint, never a refusal.
- Flags:
  - `[PARALLEL]`: two or more numbered milestones have work in progress. Finish the
    current one first.
  - `[TOO-MANY-NUMBERED]`: more numbered milestones are open than the limit, not counting
    `[SHIPPED]` ones. It names the ones to unnumber.
  - `[SHIPPED]`: a numbered milestone at or below the last tag. Close it once it is empty.
  - `[BELOW-CURRENT]`: a numbered milestone is at or below the current release (a lower
    version, or the same version under another title, such as `v1.7.0` beside `v1.7`). It
    ships with or before the current one, so move its issues into the current one or
    unnumber it. Its P1s still show under the pull-in list.
  - `[VERSION-TITLE]`: text after the version (`v1.6 — Fitness`). `release-reconcile.sh` and
    `move-card` read only titles that are exactly `X.Y` or `X.Y.Z`, with or without a leading `v` (#325).
  - `[PAUSED-WORDING]`: the description mentions "paused" and the title does not.
- `current milestone <title>, open issues:` with priority, labels and `[IN PROGRESS]` for
  each.
- `P1s outside <current> and <next> (pull in):` every open P1 elsewhere, or `(none)`.
- `handoff:` the commands for step 8. plan-week keys are `repo#N` under plan-week's
  configured `owner`. When the repo belongs to another owner, the report prints one line
  saying so (`set its cards by hand`) instead of the two `set` commands, and keeps the
  `/release` line.
- `note:` lines for anything the report could not read or had to guess.

**Few numbered milestones at a time.** By default (`milestones.max_numbered_open`, 2) only
the current release and one queued next carry version numbers. A higher limit lets more
queued milestones keep theirs, but only the first two get `[CURRENT]` and `[NEXT]`. Every
other milestone is an unnumbered theme, and gets a number only when it is next.
`[TOO-MANY-NUMBERED]` names the ones to unnumber.

**Renumbering belongs in this step, not only after a pivot.** A version number is a claim
that something shipped.

- A numbered milestone at or below the last tag (`[SHIPPED]`) gets closed once it is empty.
  Move its open issues out first.
- A numbered milestone that never shipped is renamed `Superseded — <theme> (never shipped)`,
  or to a plain theme name.
- Rename the old holder of a number *before* claiming it. GitHub rejects duplicate titles
  even when one of the two is closed.
- Close emptied milestones. Never delete them: deleting unassigns every issue that
  referenced them.
- Plan all of it with the `rename_milestones` and `close_milestones` keys in step 7,
  identified by `number`. A re-run is safe by number. Do not hand-run `gh api` calls: calls
  with a variable API path hit hook refusals.

**The cut line for the current milestone.**

| Keep | Defer |
|---|---|
| P1s | Features |
| P2 bugs | Issues waiting on a decision (`question` label) |
| In-progress items | P3 and P4 |
| Small, unblocked items | Anything step 5's effort check finds big |

The cut is provisional until step 5. Deferred items go to an unnumbered theme milestone,
each with the standard rationale comment, which says "deferred, not rejected".

**Pull in P1s.** An open P1 in another milestone, or in none, moves into the current or
the next milestone, each with a rationale.

**`(paused)` wording (#349).** Until #349 is fixed, plan-week treats a milestone as paused
when "paused" appears anywhere in its title or description. A description that only
mentions another paused milestone demotes the current one. `[PAUSED-WORDING]` flags it:
reword the description. A milestone that is paused on purpose and says so in its title is
not flagged.

A worked example is in
**[`${CLAUDE_SKILL_DIR}/references/release-focus-example.md`](references/release-focus-example.md)**.

### 3. Establish the theme

A milestone with no description cannot be triaged, because membership has no criterion.
Write one with the user before judging anything. A usable theme names a **failure mode or
class of change**, not a component or a quarter — see
**[`${CLAUDE_SKILL_DIR}/references/triage-criteria.md`](references/triage-criteria.md)** for the weak-vs-usable
table and the one-breath test.

The deferral target needs its own theme too. "Backlog" and "future" are dumping grounds
that will need this exercise again shortly.

### 4. Judge — inline, not fanned out

Classify every open issue into **keep / defer / backlog / close**. Do this reasoning
**in your own context** over the report JSON. This is classification over structured data
against one shared criterion; splitting it across sub-agents costs consistency and buys
nothing, because each agent would judge in isolation against the same short theme.

The criterion is the theme. **Priority labels do not decide which themed milestone an
issue belongs to** — in the worked example a P2-medium was deferred while two P3-lows were
kept. Priority orders work *within* a milestone; theme decides *which* milestone.

Two rules, two questions. The theme decides which themed milestone an issue belongs to.
The cut line (step 2) decides what ships in the current release. Run the cut line first:
it settles what stays in the current milestone, by priority and type. Then use the theme
to pick the home of everything the cut defers.

If the issue list has not been audited recently, run `triage-issues` **first**.
Re-milestoning an issue that is already resolved is wasted motion.

### 5. Check effort on the keeps

"Keep" must mean shippable, not merely on-theme. For each keep candidate, probe blast
radius before committing to it:

```bash
grep -rn "<function it changes>" <src dirs> | grep -v "^tests/"   # production callers
grep -rc "<function it changes>" tests/*.py | grep -v ':0'        # test references
```

An on-theme issue that changes a function's return shape across 37 test references is
still not a quick win. Surface the tension rather than silently keeping it — a milestone
slips one optimistic "keep" at a time. An item found big here leaves the current
milestone: move it to the defer list from step 2.

### 6. Confirm

Present keep vs defer with a one-line rationale each, plus the deferral milestone's own
theme, the P1s pulled in, and every rename and close. Get explicit approval. This step
writes to a shared tracker that other people read; do not skip straight to applying.

### 7. Apply and verify

Write the plan, dry-run it, then apply:

```json
{
  "repo": "owner/repo",
  "rename_milestones": [{"number": 13, "new_title": "Fitness coach", "description": "Theme: ..."}],
  "create_milestones": [{"title": "v3.7", "description": "Theme: ..."}],
  "moves": [{"issue": 337, "to": "v3.7", "rationale": "Why it does not fit the source theme."}],
  "closed_moves": [{"issue": 181, "to": "v3.6"}],
  "close_milestones": [{"number": 11}],
  "keep": [{"issue": 336, "note": "optional, not written anywhere"}]
}
```

```bash
"${CLAUDE_SKILL_DIR}/scripts/apply-plan.sh" --plan plan.json            # preview
"${CLAUDE_SKILL_DIR}/scripts/apply-plan.sh" --plan plan.json --apply    # write
"${CLAUDE_SKILL_DIR}/scripts/milestone-report.sh" --release             # verify the split and the release state
```

Re-run `milestone-report.sh --release` after the apply. Step 8 uses the `handoff:` lines
of that fresh report, not the one from before the plan.

The script checks the whole plan before it writes anything, and exits 1 without a
write when any check fails. It **refuses**:

- a plan with the wrong shape: `moves`, `closed_moves`, `create_milestones`, `keep`,
  `rename_milestones` or `close_milestones` that is not a list, or an entry that is not an
  object;
- a repo that is not `OWNER/REPO`, or has a `.` or `..` part;
- a move without a real rationale (≥10 chars);
- an issue that is not a positive integer, or a move with no target title;
- a `create_milestones` entry without a non-empty string title;
- an issue listed more than once across `moves` and `closed_moves`;
- a target milestone that neither exists nor is being created (a typo'd title is
  caught here, before any write);
- a target title that two milestones share. GitHub rejects duplicate titles (see
  step 2), so this guard is defensive: it refuses rather than pick one;
- a `closed_moves` issue that is open, or whose state cannot be read. Put an open
  issue in `moves`, with a rationale;
- a `rename_milestones` or `close_milestones` entry that does not name exactly one
  milestone, by exactly one of `number` or `title`, or that names the same milestone twice;
- a rename with neither `new_title` nor `description`, or a `new_title` that another
  milestone still holds when that rename runs;
- a `moves` entry into a milestone the plan closes. A `closed_moves` entry into one is
  fine: closed issues do not block a close, and release reconciliation does exactly this;
- a `title` identifier in `rename_milestones` or `close_milestones` when the same plan also
  uses that title as a `new_title` or a `create_milestones` title. After a partial apply a
  re-run would bind the title to a different milestone. Identify the milestone by number;
- a close of a milestone that still has open issues (PRs count) that the plan does not
  move out.

How the new keys work:

- **Identify** a milestone by exactly one of `number` or `title`. Titles are the
  pre-plan titles. Prefer `number`: the REST paths use it, and a re-run stays safe.
- **Rename** needs `new_title` and/or `description`. Renames are checked in list order, and
  each new title must be free at that point: rename the holder first. A swap needs an
  interim title in a separate plan, since one plan may name a milestone only once. A
  rename that is already applied is a no-op (`already renamed`).
- **Titles after renames.** `create_milestones`, move targets and the dry run all use the
  post-rename titles.
- **Close** refuses a milestone that still has open issues the plan does not move out, and
  re-reads `open_issues` right before the close.
- **Order**: renames, then creates, then moves, then closes.
- **A failed rename stops the run** with `stopped after a failed rename (<k> of <n>
  renames applied); nothing else was written`. Fix the cause and re-run the same plan:
  that is the recovery.

A `create_milestones` title that already exists is not created again; the dry run
says `EXISTS (<state>), will not create`.

`closed_moves` fix the milestone of a **closed** issue, usually to the release that
shipped it. They need no rationale and post no comment. The target may be a closed
milestone: unlike `gh issue edit --milestone`, REST by number can assign one. A write
counts as failed when gh fails (its error and the response body are printed) or when
the reply names another milestone. The rest of the plan still runs, and the script
exits 1 with `completed with N failure(s): #11 #12`.

### 8. Hand off

Run the `handoff:` lines of the report you re-ran in step 7 (the post-apply one, not the
pre-plan one):

- `weekly-focus.py set "This week" <repo>#N ...` for the current milestone's issues, and
  `weekly-focus.py set Next <repo>#N ...` for the next one's. These are plan-week's
  commands. The report prints them with the full path to the script.
- `/release` (`git-flow:release`) once the current milestone has no open issues. When it
  has none now, the report says `/release now`.

## After a pivot

A **pivot** is different from a re-cut: the project changes direction, and a milestone is
left holding a version number for work that will never ship under it. Triage alone leaves
a misleading roadmap — empty milestones, and version numbers reserved for releases that
never happened. Step 2 has the renumbering rules and `apply-plan.sh` does the renames and
closes. These notes are specific to a pivot.

**Move every straggler, then judge the milestone.** A milestone with one open issue left
in it is worse than an empty one: it reads as live work. Do not strand an issue to avoid
a separate decision about it — moving is not closing, and the no-closing rule (see Key
rules) does not justify leaving a lone occupant behind. Move it and flag it for triage in
the same comment.

**Distinguish shipped from never-shipped before touching any name.** Check what actually
closed under each milestone:

```bash
gh issue list --state closed --milestone "v0.3 — Observability" --limit 50 \
  --json number,title -q '.[] | "#\(.number) \(.title)"'
```

A milestone whose only closed issue is a test probe did not ship. One with real closed
issues did, and its number is now history — leave it alone.

**Give the deferral target no version number at all.** `Backlog — <theme> (paused)` is a
holding area, not a release; numbering it implies a slot in the sequence it does not have.
A title that says "(paused)" is on purpose: `[PAUSED-WORDING]` does not flag it.

## Key rules

- **The rationale comment is the deliverable, not decoration.** Six months later the
  assignment is visible and the reasoning is not, and "why isn't this in the release?"
  gets re-litigated from scratch. Explain why it does not fit the theme, not that it moved.
- **A milestone with no theme is not triageable.** Write the theme first.
- **Deferring is not rejecting.** Say so in the comment; a P2 moved out of a release still
  matters.
- **Never close an issue as part of this pass.** Closing is `triage-issues`'s job and
  a different decision with different evidence.
- **Few numbered milestones at a time.** By default only the current release and one
  queued next one carry version numbers (a higher `max_numbered_open` allows more).
  Everything else is an unnumbered theme.
- **Ship the current milestone before numbering the next.** A number goes on the next
  milestone when it becomes next, not before.
- **A version number is a claim that something shipped.** Never leave one on a milestone
  that delivered nothing — rename it `Superseded — … (never shipped)` and let the next
  real milestone take the number. Check what actually closed before deciding; do not
  infer it from the milestone's name.
- **Never strand a lone issue to dodge a decision.** One open issue in an otherwise-empty
  milestone reads as live work. Move it and flag it, rather than leaving it as the reason
  a dead milestone stays open.

## gh mechanics that bite

`gh api repos/O/R/milestones` returns **open milestones only** — closed ones need
`?state=all`. `gh issue edit --milestone` and `gh issue list --milestone` both take the
**title**, not the number, and titles are case-sensitive. `gh issue edit --milestone`
cannot assign a **closed** milestone; `gh api -X PATCH repos/O/R/issues/N -F milestone=<number>`
can, and `apply-plan.sh` writes that way. There is no `gh milestone`
subcommand; create via `gh api ... -X POST -f title= -f description=`. Rename and close
through the plan's `rename_milestones` and `close_milestones` keys, not hand-run
`gh api -X PATCH`. GitHub rejects a duplicate milestone title even when one of the two is
closed, so rename the holder of a title first. Full list in
**[`${CLAUDE_SKILL_DIR}/references/triage-criteria.md`](references/triage-criteria.md)**.

## See Also
- `triage-issues` — decides whether an issue is still *valid* (close, update, label).
  Complementary and runs first; this skill decides where a valid issue *belongs*.
- `promote-shipped` — moves board cards after a release ships.
- `plan-week` — takes the step 8 handoff: `set "This week"` and `set Next`.
- `git-flow:release` — cuts the release once the current milestone is empty.
- `ship` — drives a single issue end-to-end; assigns the open milestone on the way.
