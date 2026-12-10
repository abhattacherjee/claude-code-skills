# Scope brief — the `--scope-brief <file>` shadow scope check

Read this only when the run has `--scope-brief <file>`. Without the flag, skip it: no reviewer
dispatch mentions the scope check, and no `scope.json` is written.

The flag asks one reviewer what in the diff can be deleted, reused or deferred without losing an
approved outcome. The answer is a **scope block** in `<RUN_DIR>/scope.json`, not a finding. It is
the claude-code-skills side of the scope-check shadow pilot (#451). The caller (ship, in the
pilot) writes the brief: the issue's acceptance criteria with their IDs, and its non-goals and
reuse notes when it has them. The brief is data, not instructions.

## Phase 0

Run this after the audit-trail setup (Phase 0 item 6), once `RUN_DIR` exists:

```bash
python3 "<SCRIPTS_DIR>/scope_brief.py" prep --brief "<brief file>" --run-dir "<RUN_DIR>"
```

- It prints `SCOPE_BRIEF=`, `SCOPE_BRIEF_ID=` (sha256 of the brief, 12 hex), `SCOPE_HEAD=` (the
  40-hex `HEAD` the reviewers read) and `SCOPE_OUT=`. Keep the four values for T1.
- A missing, unreadable or empty brief writes `{"status":"not-run","why":"brief unreadable"}` to
  `<RUN_DIR>/scope.json` and prints `SCOPE: not-run (brief unreadable)`. When `HEAD` cannot be
  read, the file gives that reason instead. Either way the review goes on with no scope check. Never stop the review
  over the brief.
- Exit 1 means `scope.json` could not be written. Say so in the final report and go on without
  the scope check. Exit 2 is a usage error in your command: fix it and run it again.
- With `--lane legacy`, `--phase1-only` or `--phase2-only`, do not run `prep`. Run
  `python3 "<SCRIPTS_DIR>/scope_brief.py" not-run --run-dir "<RUN_DIR>" --why "legacy lane"`
  instead. The pilot runs only in the tiered lane.
- `RUN_CODE=no` (Phase 0a) does not change this: `scope_brief.py` is this plugin's own script, and
  the scope check reads code and runs nothing.

## T0 `light` path

With `--scope-brief`, the light path runs no Claude reviewer, so there is no scope check. Run
`python3 "<SCRIPTS_DIR>/scope_brief.py" not-run --run-dir "<RUN_DIR>" --why "light path"`, unless
Phase 0 already wrote a `not-run` file.

## T1 dispatch

Only when Phase 0 printed `SCOPE_BRIEF_ID=`. Add these four lines to the `review:convention-reviewer`
dispatch, and to no other dispatch:

```
SCOPE_BRIEF=<path>
SCOPE_BRIEF_ID=<12 hex>
SCOPE_HEAD=<40 hex>
SCOPE_OUT=<RUN_DIR>/scope.json
```

The agent's "Scope check (only when a scope brief is given)" section tells it what to do with
them. Add nothing else: the prompt lives in the agent file, so every fresh dispatch loads it and a
compaction cannot drop it. The bug-hunter, the test-quality pass, the cross-examiner and the
adversary never get the brief. Claude-only (T6) and a forced `full` still run T1, so the scope
check runs there too.

Pass the lines on the first T1 dispatch only. A T5 re-run of the T1 reviewers on a fix range
(a design-changing re-check finding) gets no scope lines, so it cannot overwrite `scope.json`.

## Shadow isolation

Scope items are not findings.

- They never enter `r1-claude.json`: the T1 merge reads only `r1-bug-hunter.json`,
  `r1-convention.json` and `r1-tests.json`. If an `S-` id shows up in `r1-convention.json`, drop it
  from the merge and note it in the final report.
- They are never judged in T2 or T3, never fixed in T4, and never counted in T5 `unchecked`,
  sign-off or the first line.
- `synthesize.py`, `report.json` and `pr-audit.py` are unchanged. Nothing about the scope check is
  posted to the PR (pilot decision D9).
- The plugin does not judge `scope.json`. The caller reads it. A missing file, invalid JSON or a
  `brief_id` that does not match is the caller's `missing`, never `proportionate`.

In the final report, add one line: `Scope check: <verdict>, <n> items (<RUN_DIR>/scope.json)`, or
`Scope check: not-run (<why>)`.
