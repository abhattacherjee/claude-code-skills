# Release focus: the openclaw re-plan of 2026-11-28

A worked example for step 2 of `plan-milestones`. It shows what the report flagged, what the
re-plan did, and the plan as one `apply-plan.sh` file.

## The state

- Last tag: v1.5.0 (2026-11-18). Work was unreleased on `develop`. The report on
  2026-11-28, measured after the re-plan, counts 14 commits since the tag.
- Five numbered milestones, v1.6 to v1.10, were open at once. None had shipped.
- v1.5 was still open, empty and at or below the last tag.
- The v1.6 description mentioned "(paused)" about another milestone. plan-week reads
  "paused" anywhere in a title or description, so it demoted v1.6 (#349).

## What went wrong first

The first plan put new work (#565 to #570) into an unnumbered milestone. It sorted issues by
theme and never asked when the next release would ship. Only the user's question about
releasing exposed it, and the plan was thrown away.

## The re-plan that worked

1. Trim v1.6 to its P1s and P2 bugs.
2. Defer a feature, an issue waiting on a decision (`question`) and the P3/P4s to an
   unnumbered "Fitness coach" theme. Each move gets a "deferred, not rejected" rationale.
3. Pull three P1s in from other milestones.
4. Unnumber v1.7 to v1.10: rename each to a theme. Give the number v1.7 to the next
   committed work (#565 to #570).
5. Close the shipped, empty v1.5.
6. Reword the v1.6 description. Sync Weekly Focus.

## The plan

The milestone numbers, theme names and issue numbers below are illustrative, except
#565. It stands for the whole #565 to #570 range, which moved the same way. Renames run
first, so the freed title `v1.7` is created in the same plan.

```json
{
  "repo": "O/openclaw",
  "rename_milestones": [
    {"number": 12, "description": "Theme: ship the P1s and P2 bugs on develop."},
    {"number": 13, "new_title": "Fitness coach", "description": "Theme: training-plan features."},
    {"number": 14, "new_title": "Meal planner", "description": "Theme: meal-planning features."},
    {"number": 15, "new_title": "Voice", "description": "Theme: voice input and output."},
    {"number": 16, "new_title": "Notifications", "description": "Theme: reminders and alerts."}
  ],
  "create_milestones": [{"title": "v1.7", "description": "Theme: the next committed work."}],
  "moves": [
    {"issue": 601, "to": "Fitness coach", "rationale": "A feature, not a fix. Deferred, not rejected."},
    {"issue": 602, "to": "Fitness coach", "rationale": "Waits on a decision. Deferred, not rejected."},
    {"issue": 603, "to": "Fitness coach", "rationale": "P3, not needed to ship v1.6. Deferred, not rejected."},
    {"issue": 604, "to": "Fitness coach", "rationale": "P4, not needed to ship v1.6. Deferred, not rejected."},
    {"issue": 610, "to": "v1.6", "rationale": "P1 pulled in from another milestone."},
    {"issue": 611, "to": "v1.6", "rationale": "P1 pulled in from another milestone."},
    {"issue": 612, "to": "v1.6", "rationale": "P1 pulled in from another milestone."},
    {"issue": 565, "to": "v1.7", "rationale": "The next committed work, queued after v1.6."}
  ],
  "close_milestones": [{"number": 11}]
}
```

The dry run prints the renames, creates, moves and closes in that order. The close of #11
passes because v1.5 has no open issues. `apply-plan.sh` would refuse it otherwise.

## What the report flagged

Run `milestone-report.sh --release` before the plan and these lines show up. The
`[TOO-MANY-NUMBERED]` count leaves out `[SHIPPED]` milestones: v1.5 is shipped, so the 5 are
v1.6 to v1.10.

```text
[TOO-MANY-NUMBERED] 5 numbered milestones open, limit 2: unnumber v1.8, v1.9, v1.10 (rename each to a theme).
[SHIPPED] v1.5 #11 is at or below v1.5.0 (open=0): close it.
[PAUSED-WORDING] v1.6 #12: the description mentions "paused", so plan-week skips it (#349). Reword it.
```

The first line names v1.8 to v1.10. The re-plan also renamed v1.7, because the next
committed work took that number. The last line would have caught the demoted v1.6 before
anyone asked why plan-week skipped it.

## Handoff

Step 8 ran the printed `weekly-focus.py set "This week"` for v1.6 and `set Next` for the
new v1.7. `/release` waits until v1.6 has no open issues.
