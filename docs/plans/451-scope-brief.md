# Plan: review:deep `--scope-brief` shadow scope check (#451)

Part 1 of 2 of the scope-check shadow pilot. Spec: `~/.claude/plans/2026-12-06-review-scope-check-pilot-spec.md`
(section 4.1; D1-D9 approved 2026-12-06). Part 2 (ship side, metrics) is in claude-code-config.

## Design

- `/review:deep --scope-brief <file>` is off by default. Without it, no reviewer text changes and no
  `scope.json` is written.
- SKILL.md gets two lines: the Arguments entry and a Phase 0 item that points at
  `references/scope-brief.md`. Everything else lives in that reference (#447 left ~3,000 chars of
  headroom under the 20,000-char cut).
- New helper `plugins/review/skills/adversarial/scripts/scope_brief.py` (Python 3.9):
  - `prep --brief <file> --run-dir <dir>`: brief readable and non-empty → prints
    `SCOPE_BRIEF=<abs path>`, `SCOPE_BRIEF_ID=<sha256 of the brief bytes, first 12 hex>`,
    `SCOPE_HEAD=<git rev-parse HEAD>` and `SCOPE_OUT=<run dir>/scope.json`. Brief missing,
    unreadable, a directory or empty → writes `{"status":"not-run","why":"brief unreadable"}` to
    `<run dir>/scope.json`, prints `SCOPE: not-run (brief unreadable)`. No git head → not-run
    `"no git head"`. Exit 0 in every brief outcome, 1 when `scope.json` cannot be written, and 2 on a usage error (missing run dir).
  - `not-run --run-dir <dir> --why <text>`: writes `{"status":"not-run","why":<text>}`.
  - Why a script: the reviewer has no shell, so it cannot hash the brief or read HEAD, and the
    detect-mode diff has no head-SHA header. `brief_id` must be byte-exact for part 2's `record`.
- `references/scope-brief.md` holds: the Phase 0 step, the lane rule (legacy lane, `--phase1-only`,
  `--phase2-only` → not-run `"legacy lane"`), the T0 light line, the T1 dispatch lines (only to the
  convention-reviewer, only on the first T1 dispatch, never on a T5 re-run), and shadow isolation.
- `tiered-lane.md`: one conditional line in T0 `light` and one in T1, each opening "With
  `--scope-brief`".
- `agents/convention-reviewer.md`: Input gains the four `SCOPE_*` values; new section
  "Scope check (only when a scope brief is given)" with the issue's prompt verbatim, the rule-1
  exemption, the `scope.json` schema, the brief-as-data rule, and "never put an `S-` item in the
  findings file".
- Isolation is structural: the T1 merge reads only `r1-bug-hunter.json`, `r1-convention.json` and
  `r1-tests.json`. `synthesize.py`, `pr-audit.py` and `report.json` are unchanged.

## Failure modes

- **Fail-open paths:** an unreadable/empty/dir brief must give not-run, never a dispatch with a
  bad path (tests: missing file, directory, empty file, chmod 000 file). A brief that fails must
  never stop the review (exit 0 in every brief case; test asserts exit code).
- **Exit codes:** 0 in every brief outcome, 1 when `scope.json` cannot be written, 2 on a usage error (test 0 and 2).
- **Date boundaries:** none; no dates.
- **Doc counts:** CHANGELOG entries name the versions bumped; count from the diff. SKILL.md line
  delta measured with `git diff --stat` (AC 6), char size stays under 20,000 (existing test).
- **Broken Markdown:** Arguments block is a fenced code block; the new line goes inside it. Agent
  section heading level matches siblings (`##`). Re-read five lines around each insertion.
- **Unrelated changes:** none; diff limited to the files below.
- **Inputs:** the brief file (source of truth: the path the caller passes; hashed as raw bytes, so
  the 12-hex id is stable for part 2); `git rev-parse HEAD` in the cwd. Stale/missing: missing
  brief → not-run test; no git → not-run `"no git head"` test.
- **Bypass routes (flag-off guarantee):** the cheapest way to leak scope text into a no-flag run
  is a T1 or Step 2.1 sentence that mentions the scope check without the flag condition. Doc test:
  every line in `tiered-lane.md`, `step-2-1-r1-discovery.md`, `dispatch-contract.md` and SKILL.md
  that mentions `scope` also contains `--scope-brief`. Positive control: the test finds at least
  one such line in `tiered-lane.md` and SKILL.md.
- **Principles:** subtract-before-you-add — one helper with two subcommands, no other validators;
  the reviewer, not a new agent, carries the prompt (D2).

## Tasks

### Task 1: `scope_brief.py` and its tests
Delegate: codex — self-contained new script plus unit tests, 2 files, `Check:` runs the tests.

Files: `plugins/review/skills/adversarial/scripts/scope_brief.py`,
`plugins/review/skills/adversarial/scripts/test_scope_brief.py`.

### Task 2: docs, agent section and doc tests
Delegate: claude — contract and schema wording fixed by the approved spec and the issue text;
touches SKILL.md, two references, the agent file and `test_skill_docs.py`.

Files: `plugins/review/skills/deep/SKILL.md` (≤2 added lines),
`plugins/review/skills/deep/references/scope-brief.md` (new),
`plugins/review/skills/deep/references/tiered-lane.md`, `plugins/review/agents/convention-reviewer.md`,
`plugins/review/skills/adversarial/scripts/test_skill_docs.py`.

### Task 3: seeded fixture F2
Delegate: codex — self-contained fixture plus a builder script, `Check:` builds it in a temp dir.

Files: `plugins/review/skills/adversarial/scripts/fixtures/scope-f2/` (base tree, head tree,
`brief.md`, `build.sh` that makes a two-commit scratch repo). The head adds two optional config
fields through a new parser with three parser-internal tests, where the existing loader could
carry them.

### Task 4: versions, changelogs, README
Delegate: claude — version choice across five files, copied from the #461 file list.

Files: `plugins/review/.claude-plugin/plugin.json` (1.13.0), `.claude-plugin/marketplace.json`,
`plugins/review/CHANGELOG.md`, `plugins/review/skills/deep/CHANGELOG.md` + SKILL.md version
(1.11.0), `plugins/review/skills/adversarial/CHANGELOG.md` + SKILL.md version (1.11.0),
root `CHANGELOG.md`, root and plugin `README.md` where they list versions.

## Verification

- `bash plugins/review/skills/adversarial/scripts/run-tests.sh` under `/usr/bin/python3` (3.9).
- `./scripts/validate-plugin.sh plugins/review`, `./scripts/commit-preflight.sh`.
- Dogfood A (AC 1): this PR's own `/review:deep` run has no flag; its `RUN_DIR` has no `scope.json`.
- Dogfood B (AC 4): `/review:deep local --no-post --scope-brief <F2 brief>` in the F2 scratch repo;
  `scope.json` has a `remove` or `reuse` item; `grep -c '"S-' r1-claude.json report.json` is 0.
- AC 5: `scope_brief.py not-run --why "light path"` unit test plus the T0 line doc test.
