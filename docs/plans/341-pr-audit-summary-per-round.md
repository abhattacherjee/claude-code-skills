# #341 — review audit trail: one summary comment per round

Issue: abhattacherjee/claude-code-skills#341. Base: `develop`.

**Goal.** `pr-audit.py post` writes one PR comment per round (a COMMENT review, edited in place on a rerun) instead of a
thread per finding with a reply per event. Inline threads are opened only for findings still open at the end of the
run (`pr-audit.py open-threads`). A rate-limited write gets one spaced retry per run, then the post reports.

**Why.** The audit trail made 50–115 writes per PR. Several runs at once tripped GitHub's per-account secondary
content-creation limit (HTTP 403 "submitted too quickly") for every session on the account for 20–50 minutes
(issue evidence: 2026-11-22, 11-26, 11-28 twice).

**Measured sizes.** Per-round thread text on the heaviest PRs: openclaw#573 max 12,299 chars, claude-code-skills#382
max 19,095, #348 max 7,059. One comment holds 60,000 (`audit_record.MAX_BODY`), so the size rule below is a fallback.

## Design (user-approved 2026-12-09)

- **Style.** `post --style summary|threads`, default `summary`. `threads` is today's behaviour, kept for one release as a
  cut-over (principle migrate-callers-then-delete-legacy-apis: callers outside the PR — installed plugin copies — may
  still be mid-run); deleting it is a follow-up.
- **Summary body** (`audit_record.round_summary(rec, rows, listed_before, redacted, failures)` → one body, never parts):
  the existing title/count line/table (thread column dropped), then per finding a `<details>` block with its title line,
  rationale, and every event of this round (`opener_content` / `event_content`). Then a hidden line
  `<!-- audit:v1 run=<run> listed=<id>,<id>,... -->` before the summary marker (`part=1`).
- **`listed=` means "rationale posted in full"** (advisor, Phase 4): it leaves out withheld ids and ids on the
  `Cut to fit:` line, so a finding withheld in round 2 and confirmed in round 3 gets its full text in round 3.
  `parse_listed` reads only the line directly above the trailing summary marker, so finding text cannot forge one.
- **"New"**: a finding is new when its id is not in the `listed=` line of any own earlier summary of the same run with a
  lower round. A finding listed before shows its title line and `rationale: see round <K>` instead of the rationale
  (threads post the rationale once too).
- **Size rule.** If the body still passes MAX_BODY: cut the longest rationale/event texts first, each to a short head plus
  `… cut; full text in the run-dir record`, until it fits; name the cut ids in one line `Cut to fit: R-003, X-001`.
  Every finding always keeps its table row and its title line.
- **Withheld** findings (PR not self-authored, adversary text not confirmed by Claude): row only, as today.
- **Rerun**: same body → skip; changed → PUT in place; no new review.
- **`pr-audit.py open-threads --pr N --record R1.json [--record R2.json ...] [--repo O/N]`**: walks the run's records in
  order of each record's `round` field (never argv order: a glob puts `round-10` before `round-2`) and tracks each
  finding's state. Precedence, word for word: a finding starts open when first seen. `status: rejected` closes it. A
  `fixed` resolution closes it. A `resolved` re-check that `should_resolve` accepts closes it. Only a `partly` or `missed`
  re-check, or a `pushback`/`deferred` resolution, reopens it. A record that carries the finding with no events changes
  nothing; neither does a `resolved` re-check that `should_resolve` does not accept (wrong model). So a fixed finding
  carried into a re-check record unchanged stays closed. Withheld findings are skipped. Each open finding gets one inline thread (file-level on 422, none
  on a second 422, as `open_thread` does) with its opener text plus a `State:` line, at most `--max` threads (default 10,
  most severe first, then id); the rest are named on stdout (`not opened: <ids>`) for the final report; marker `finding=<id> event=<last
  round>.0`, deduped against own comments of the run, so a rerun opens nothing new. Records from different runs → exit 2.
- **Retries.** `PR_AUDIT_RETRIES` default 4 → 1, and a value above 1 exits 2 (only stale copies under
  `~/.claude/security-audits/` set it; grep 2026-12-09). The one retry is per run: after it is used, any later rate-limited
  write fails at once. `PR_AUDIT_BACKOFF_BASE` 60 → 300 (vault: retries within minutes extended the block).
  `PR_AUDIT_RETRY_BUDGET` 300 → 360 so a shared cooldown does not silently eat the one retry. `PR_AUDIT_RUN_LIMIT` 540 kept.
- **Comment budget per round**: 1 new review + edits. Per run: + at most 10 threads (`open-threads --max`) for findings
  still open at the end. Worst case for a 9-round run like #382: 9 reviews + 10 threads = 19 writes, against ~190 before.

## Failure modes (self-check classes)

- **Fail-open paths**: a summary write that fails must still exit 1 with the failure listed (test: mock 500 → exit 1).
  An own-summary lookup that fails → exit 1, never a duplicate post (test: reviews read error → no write, exit 1).
- **Exit codes**: `PR_AUDIT_RETRIES=2` → exit 2; open-threads with mixed run ids → exit 2; rate limit twice → exit 1
  with "rerun later" (tests for each).
- **Date boundaries**: n/a — waits use monotonic/relative seconds only; existing tests cover the clock.
- **Doc counts**: docs state "4 retries" / "60 s" / "300 s" today; `test_skill_docs.py` pins the `audit-trail.md` env
  table to the code defaults, so Task 2 changes the code, the `pr-audit.py` docstring and that table in one commit; grep the
  plugin for `RETRIES`, `60 s`, `thread per finding`, `as replies` after the doc task.
- **Broken Markdown**: a finding text with `</details>`, `|`, backticks or `@user` inside a `<details>` block —
  test it renders inside its block (text is redacted + mentions neutralised as today; `</details>` in text escaped).
- **Unrelated changes**: none — only `plugins/review/` files, the plan file and CHANGELOGs.
- **AC1 live evidence** (Phase 6): this PR's own `/review:deep` must post with the branch's `pr-audit.py`, not the
  installed plugin copy; count the PR's comments and reviews via the API afterwards.
- **Inputs**: the round record JSON (source of truth; run dir), own earlier reviews on the PR (for `listed=`), own
  comments (open-threads dedup). Stale/missing: no earlier summary → every finding new (test); an earlier summary by
  another user carrying a `listed=` line is ignored (test: trust only `me`, as markers do today).
- **Bypass routes** (the retry cap is a guard): `PR_AUDIT_RETRIES=1.5`/`-1`/`01` → exit 2 or parsed as int 1 (existing
  int parse); a run that hits two rate limits on two different writes must still retry only once (test).

**Principles**: migrate-callers-then-delete-legacy-apis — keep `--style threads` one release, then delete.
make-operations-idempotent — rerun edits the one summary; open-threads dedups by marker.

## Task 1: one summary body per round in audit_record.py

Delegate: codex — self-contained render function in 2 files with a unittest check.

Files: `plugins/review/skills/adversarial/scripts/audit_record.py`, `.../scripts/test_audit_record.py`.
Add `round_summary(rec, rows, listed_before, redacted, failures, limit=MAX_BODY) -> (body, cut_ids)` and
`listed_marker(run_id, ids)` / `parse_listed(body) -> (run_id, set)`. Keep `summary_bodies` for `--style threads`.
Check: `python3 -m unittest plugins/review/skills/adversarial/scripts/test_audit_record.py`

## Task 2: `post --style summary` (default) and the retry policy in pr-audit.py

Delegate: codex — one script plus its tests; flags, exit codes and env names fixed above.

Files: `.../scripts/pr-audit.py`, `.../scripts/test_pr_audit.py`, `.../scripts/test_pr_audit_recheck.py`,
`plugins/review/skills/deep/references/audit-trail.md` (env table rows and the retry sentence only).
Existing thread tests pass `--style threads`. New tests: one write per round; rerun identical → 0 writes; changed →
1 PUT; `listed=` from an earlier round makes a finding not new; another user's `listed=` ignored; 403 "submitted too
quickly" twice → 2 attempts, one sleep, exit 1; two rate-limited writes in one threads-style run → one retry total;
`PR_AUDIT_RETRIES=2` → exit 2; defaults 1/300/360.
Check: `bash plugins/review/skills/adversarial/scripts/run-tests.sh`

## Task 3: `pr-audit.py open-threads`

Delegate: codex — new subcommand in one script plus tests.

Files: `.../scripts/pr-audit.py`, new `.../scripts/test_pr_audit_open_threads.py`.
Tests: open set over a 4-round fixture (rejected, fixed, re-check resolved by the wrong model → open, pushback → open,
withheld → skipped); rerun opens nothing; mixed run ids → exit 2; 422 fallbacks.
Check: `python3 -m unittest plugins/review/skills/adversarial/scripts/test_pr_audit_open_threads.py`

## Task 4: AC2 parity test on a recorded run

Delegate: codex — one new test file plus a fixture directory.

Files: new `.../scripts/test_pr_audit_parity.py`, new `.../scripts/fixtures/parity-run/round-{1..4}.json`.
Fixture: a recorded run of this repo's own review (rounds 1–3 copied from a real `/review:deep` run dir found on
2026-12-09, `tmp.gRmLcQIMKO`, head SHAs in this repo; no other repo's text), plus hand-built `phase2-fix` and
`phase2-recheck` rounds that continue the same run id, plus with a withheld finding, a no-path finding, a finding across
all rounds, and one oversize round. Drive `post_round` twice through a mock `gh` that records every payload: once
`--style threads`, once `--style summary`. Assert every opener text and every event text the threads payloads carry
appears in the summary payloads (after the same redaction), except texts named on a `Cut to fit:` line, and that the
oversize round's cut ids are listed.
Check: `python3 -m unittest plugins/review/skills/adversarial/scripts/test_pr_audit_parity.py`

## Task 5: docs, changelogs, review:deep call site

Delegate: claude — prose across 8 files with pinned-phrase tests; judgment on wording.

Files: `deep/references/audit-trail.md` (why + budget + open-threads + new defaults), `deep/SKILL.md` (thread wording at
88, 356–429; one call to open-threads before the Final report), `deep/references/tiered-lane.md`, `recheck-cap.md`,
`adversarial/SKILL.md` (450, 468), `adversarial/scripts/sink.sh` help, both `CHANGELOG.md` [Unreleased], plugin version
bump. Keep deep `SKILL.md` net size flat or smaller (#447).
Check: `bash plugins/review/skills/adversarial/scripts/run-tests.sh && ./scripts/validate-plugin.sh plugins/review`
