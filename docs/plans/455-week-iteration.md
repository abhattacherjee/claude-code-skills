# #455 plan-week: a Week iteration field, stamped on every closed item

Issue: https://github.com/abhattacherjee/claude-code-skills/issues/455 (7 criteria, user story approved 2026-12-09).

## Spike findings (2026-12-09, throwaway boards, deleted)

- `createProjectV2Field` with `dataType: ITERATION` takes `iterationConfiguration {startDate, duration, iterations: [{startDate, duration, title}]}`. With `iterations: []` it creates no iterations.
- `updateProjectV2Field` replaces the whole list. Iterations sent **without** `id` get new ids, and every stamp is cleared. Iterations sent **with** their `id` keep the id and the stamps. Past weeks can be added the same way.
- Completed (past) iterations accept stamps (`item-edit --iteration-id`).
- `fieldValueByName(name:"Week")` returns `null` on a board with no Week field (no error). `field(name:"Week")` errors (NOT_FOUND), so read the field list instead.
- Recorded responses: `plugins/github-board/tests/fixtures/week_field_wire.json` (node ids made synthetic).

## Decisions

- Week list grows on demand: create from the needed Monday, extend past or future when needed. Every update resends every existing iteration with its `id`, then re-reads and refuses (BoardSetupError) if any old id is gone or moved.
- Stamp rule: content state `CLOSED` with a `closedAt` → the iteration containing `local_date(closedAt)`. Write when the stamped iteration differs (covers empty, reopened-then-reclosed, wrong). Open items are never touched.
- `sync` keeps the list from (this Monday − 1 week) to (this Monday + 8 weeks), extending only when fewer than 2 weeks are left ahead. Closed items before the first iteration are counted (`week_skipped`), not stamped. History older than that is `backfill-week`'s job.
- PRs: out of scope. Board #36 holds 0 PRs (1,510 items, all issues, checked 2026-12-09) and plan-week adds only issues. `BOARD_ITEMS_Q` stays Issue-only.
- Installer: no `ensure-week-field` call in `install-launchd.sh` (deviation from the issue's proposal). `sync` creates the field when missing, and the installer tests run with the real PATH, where a new gh call could reach live GitHub.
- Budget: stamps are capped at `remaining - MIN_BUDGET`, like the drain. A capped run reports what is left; the next run picks it up (the stamp rule is idempotent).
- Dry run on a board with no Week field: virtual iterations get placeholder ids `new:YYYY-MM-DD`, so every closed card counts as due.
- In `sync`, the Week step runs after the drain. A Week error (BoardSetupError, GhError) is caught, the report still prints, then sync exits 1.
- Cards the closed-issue backfill adds carry `closed_at` from `CLOSED_Q` (`closed_since()` keeps `closedAt`), so they are stamped in the same run.
- `--since` is floored to Monday once; that Monday is both the field start and the stamp filter.
- New Week queries call `gh()` without `--jq` and parse the whole response body, so tests serve the recorded responses unchanged.

## Task 1: Week field read, create, extend + `ensure-week-field`

Delegate: codex — self-contained in weekly-focus.py plus one new test file, with a pytest check.

Files: `plugins/github-board/skills/plan-week/scripts/weekly-focus.py`, `plugins/github-board/tests/test_weekly_focus_week.py` (new), fixture read-only.

- `WEEK_FIELD = "Week"`, `WEEK_AHEAD = 8`, `WEEK_MIN_AHEAD = 2`.
- `monday(d)`, `week_title(start)` → `"Week of YYYY-MM-DD"`.
- `_WEEK_FIELDS_Q` (owner-formatted in `apply_config`): fields list with `__typename`, `ProjectV2FieldCommon{id name dataType}`, `ProjectV2IterationField{configuration{duration startDay iterations{id startDate duration title} completedIterations{...}}}`.
- `week_field(num)` → `None` when absent; BoardSetupError when a `Week` field is not ITERATION, or any iteration's duration is not 7 or its start is not a Monday; else `{"id", "iterations": [{"id","start","duration","title"}] sorted by start}` from both lists.
- `ensure_week_field(num, pid, since, today=None, dry_run=False)` → `(field, action)`, action in `created|extended|unchanged|would-create|would-extend`. Create covers monday(since)..monday(today)+WEEK_AHEAD weeks. Extend when monday(since) < first start, or last start < monday(today)+WEEK_MIN_AHEAD weeks; extend to cover both ends. Update resends all existing iterations with `id`; re-read; BoardSetupError if any old id is missing or its start changed. Dry run writes nothing and returns a virtual field (new iterations with `id: None`).
- CLI: `ensure-week-field [--since YYYY-MM-DD] [--dry-run] [--json]`. Default since = this Monday − 1 week. Bad date → exit 2.

## Task 2: stamping in `sync` + `backfill-week`

Delegate: codex — same two files plus the sync test fixture in test_weekly_focus.py; pytest check.

- `BOARD_ITEMS_Q` gains `week:fieldValueByName(name:"Week"){... on ProjectV2ItemFieldIterationValue{iterationId}}`; `board_items` stores `"week"`.
- `iteration_for(field, day)`, `week_due(have, field, since=None)` → `(due, skipped)`, `set_iteration(pid, item_id, field_id, iteration_id)` (`gh project item-edit ... --iteration-id`), `stamp_weeks(pid, field, due)` with the budget cap → `(stamped, left)`.
- `sync`: after the drain: ensure (since = this Monday − 1 week), stamp. A Week error is caught, reported (`week_error`), and makes sync exit 1 after the report. JSON keys `week_field`, `week_stamped`, `week_left`, `week_skipped`; human line `week stamped N: ...`.
- CLI: `backfill-week --since YYYY-MM-DD [--dry-run] [--json]`: low budget → exit 3 (as sync); ensure from since; stamp every closed item with local close date ≥ since.
- Existing `Board` test fixture stubs `ensure_week_field` and `set_iteration`.

## Task 3: docs, CHANGELOG, version

Delegate: claude — docs across SKILL.md, README, CHANGELOG and plugin.json; prose, not testable code.

- weekly-focus.py docstring (Task 2 adds the command lines; check them), plan-week SKILL.md + README: the Week field, the two commands, the `status:Done week:@current` view, "never edit Week iterations by hand in a way that drops them".
- CHANGELOG `[Unreleased]`, github-board 1.8.4 → 1.9.0.

## Failure modes

- **Fail-open paths:** a `Week` field of the wrong type or duration → BoardSetupError, exit 1 (test). An update that drops an id → BoardSetupError after the read-back (test). Budget low → capped stamps, reported `week_left` (test).
- **Exit codes:** bad `--since` → 2; low budget at start of backfill-week → 3; setup errors → 1 (tests).
- **Date boundaries:** Sunday 23:30 and Monday 00:10 in a pinned TZ (America/Los_Angeles), since floored to Monday, item exactly at an iteration's first day (tests).
- **Doc counts:** Task 3 states no counts except the version; check by diff.
- **Broken Markdown:** CHANGELOG entry inside `[Unreleased]`; re-read surrounding lines.
- **Unrelated changes:** diff limited to the files above; `git log --name-status` after each cx apply.
- **Inputs:** reads the board (live GraphQL; source of truth) and the config. No disk cache for the Week field (one fields query per run), so no stale copy. A stale per-process `have` after backfill adds is handled: items without `closed_at` are skipped until the next run (test).
- **Bypass routes:** n/a (no gate or guard). The measuring part is the budget cap: an item excluded by `since` or before the first iteration is counted in `week_skipped`, never silently dropped (test).

Principles: make-operations-idempotent — the stamp rule compares the stamped week with the `closedAt` week on every run, so a capped or crashed run just resumes.
