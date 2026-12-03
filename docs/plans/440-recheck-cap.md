# Plan: review:deep `--recheck-cap N` and an unsigned-reason line (#440)

**Goal:** callers can set the re-check cap (default 3, range 1–6), and every unsigned run prints one
reason (`cap`, `claude-only`, `stopped` or `other`).

**Approach:** a small helper script, `recheck_cap.py`, next to the other review scripts, so the cap
check, the loop decision and the reason mapping are code with unit tests. SKILL.md, T5 and
`redesign-stop.md` call it in place of the fixed `3`.

## Task 1: `recheck_cap.py` and its tests

Delegate: codex — self-contained new script + new test file, 2 files, one check command.

Files:
- Create `plugins/review/skills/adversarial/scripts/recheck_cap.py` (executable, Python 3.9, stdlib only).
- Create `plugins/review/skills/adversarial/scripts/test_recheck_cap.py` (unittest).

Interface:
- `recheck_cap.py parse [VALUE]`. No VALUE: prints `RECHECK_CAP=3`, exit 0. VALUE must match
  `^[1-6]$` exactly, checked on the raw string (no strip, no `int()` first, so ` 5`, `05`, `+5`,
  `5.0`, `٥` fail). Valid: prints `RECHECK_CAP=<N>`, exit 0. Invalid: stderr
  `recheck_cap: --recheck-cap must be a whole number from 1 to 6 (got <repr>)`, exit 2.
- `recheck_cap.py next --round R --cap N [--redesign-tripped]`. Called right after
  `RECHECK_ROUND` goes up by 1. `R` is a whole number ≥ 1; `N` passes the `parse` rule.
  `--redesign-tripped` wins: prints `stop redesign`. Else `R >= N`: prints `stop cap`. Else prints
  `continue`. Exit 0 for each decision; bad arguments exit 2.
- `recheck_cap.py reason` reads the report's first line from stdin (first line only).
  A line that does not start with `Not signed off:` prints nothing and exits 3 (signed off: no
  reason line). Else prints exactly one line, `Unsigned reason: <token>`, exit 0, by prefix after
  `Not signed off: `:
  - `re-check cap reached` → `cap`
  - `no cross-model pass` → `claude-only`
  - `redesign needed`, `Codex unavailable during the re-check`, `Codex refused the re-check`,
    `re-check stopped` → `stopped`
  - anything else (`report only`, `re-check gave no reasons`, unknown) → `other`
- Tests: parse default, parse 5, parse 1 and 6, invalid values (`0`, `7`, `-1`, `abc`, `5.0`,
  ` 5`, `05`, empty string, `٥`); `next` with cap 3 stops at round 3, with cap 5 continues at 3 and 4
  and stops at 5; `--redesign-tripped` at round 2 under cap 5 prints `stop redesign`; each reason
  prefix maps to its token; signed-off line exits 3 with no output; only the first stdin line is read.

Check: `python3 -m unittest discover -s plugins/review/skills/adversarial/scripts -p 'test_recheck_cap.py'`

## Task 2: docs, doc tests, changelogs, version

Delegate: claude — edits SKILL.md contract prose and existing doc tests that pin it; cross-file wording.

Files:
- `plugins/review/skills/deep/SKILL.md`: Arguments line for `--recheck-cap N`; flag check before
  Phase 0 (run `recheck_cap.py parse`, exit 2 is a usage error: print Arguments, run nothing);
  Step 2.6 uses `RECHECK_CAP` and `recheck_cap.py next`; names the first lines for the cap,
  refused and stopped cases; Final report gets the `Unsigned reason:` line (second line, from
  `recheck_cap.py reason`).
- `plugins/review/skills/deep/references/tiered-lane.md` T5: `RECHECK_CAP` in place of 3; the cap
  first line.
- `plugins/review/skills/deep/references/redesign-stop.md`: runs ahead of the cap at any cap value.
- `plugins/review/skills/adversarial/scripts/test_skill_docs.py`: update the `reaches 3` test;
  add doc tests for the flag, the default, the reason line.
- CHANGELOGs: review plugin 1.10.0, adversarial 1.9.0, deep 1.8.0; `plugin.json` 1.10.0.

Check: `bash plugins/review/skills/adversarial/scripts/run-tests.sh` and `./scripts/commit-preflight.sh`.

## Failure modes

- **Fail-open paths:** an invalid cap that parses as valid would let the loop run longer than 6;
  tested by the invalid-value list. A missing `--cap` in `next` exits 2, never `continue`.
  `reason` on an unknown first line gives `other`, never nothing.
- **Exit codes:** parse 0/2; next 0/2; reason 0/3, and 2 on bad usage. Each tested.
- **Date boundaries:** none; the change has no dates.
- **Doc counts:** CHANGELOG versions counted from plugin.json; no stated counts otherwise.
- **Broken Markdown:** Arguments block stays one fence; run-tests' doc tests read sections by heading.
- **Unrelated changes:** none; the default 3 leaves every other caller's behaviour as before.
- **Inputs:** the helper reads only its argv and stdin. SKILL.md is the source of truth for the
  flag; the script is the source of truth for the cap range and reason tokens; doc tests assert the
  docs name the script.
- **Bypass routes (a cap is a limit):** the cheapest input that passes a sloppy check is
  `int(" 5")` or `"05"` or a unicode digit; the raw-string regex `^[1-6]$` (with `fullmatch`, so a
  trailing newline fails) blocks them, each tested. The loop could skip the cap by never calling
  `next`; the docs make `next` the only stop check, and the doc test pins it. The redesign stop is
  checked before the cap, so a larger cap cannot hide it; tested at round 2 under cap 5.
