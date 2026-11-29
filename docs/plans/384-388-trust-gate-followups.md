# #384, #388: review trust gate follow-ups and a re-check sign-off that needs reasons

**Goal:** close the gaps left after #382 (#384) and stop a re-check with no reasons from counting
as a sign-off (#388). One branch, one PR, milestone v4.6.

**Threat model for the gate markers (item 1):** honest drift. A maintainer adds a step that runs
code and forgets the gate. The doc author is not hostile: someone who can edit the skill docs can
edit the test too. So the test must catch a forgotten gate, and must not be fooled by a gate word
that happens to sit near the step. It does not try to stop a deliberate bypass.

## Design

**Item 1, gate markers.** The run-code word list stays, but only as the detector: it decides which
units need a marker. Only a marker can accept a unit. Gate words in the prose no longer count.
- A *unit* is a paragraph, a list item at any depth (its first line plus its continuation lines up to
  the next item start or a blank line), a table body row, or a fenced block.
- Markers:
  - `<!-- gate: run-code -->`: the unit runs code. Its own text must also contain `RUN_CODE=yes`,
    so the reader sees the gate. This is an extra condition, never another way to pass.
  - `<!-- gate: describes: <reason> -->`: the unit names running code but tells no one to run it.
    The reason must not be empty.
- Placement: on the unit's first line (for a list item or a table row, inside it; for a paragraph,
  the first line). For a fenced block, the line right above the opening fence. A marker anywhere
  else is an orphan and fails the test.
- Any other `<!-- gate:` text fails. A `describes` marker on a unit with no run-code word fails, so
  stale exemptions are visible.
- `GATE_DESCRIBES_ONLY` (the whole-section allowlist) is removed. The test pins the number of
  `describes` markers per file, so adding an exemption means editing the test, where review sees it.
- The sweep reads `deep/SKILL.md` and every `*.md` under `deep/references/`, recursively.

**Item 2, validator YAML properties.** In `validate-plugin.sh`'s `tools:` reader:
- Strip a tag (`!x`, `!!str`, `!<...>`) or an anchor (`&a`) followed by whitespace or by the end
  of the value. A value that is empty after that is read as a block list start, so with no list
  items it reports `EMPTY`.
- Strip the same properties from each item, in flow lists and block lists.
- An alias item (`*a`, any item that starts with `*` and is longer than `*`) fails as `ALIAS`: the
  validator cannot see what it points at.
- Refuse path, exact alphabet: after stripping quotes and properties, each item must match
  `^[A-Za-z][A-Za-z0-9_-]*(\([^()]*\))?$` (a tool name, with optional `(args)` such as
  `Bash(git:*)`). Anything else fails as `BADITEM`. Measured on 2026-11-29: every tools line in
  `plugins/*/agents/*.md` fits it. This also fails a verbatim tag with a comma (`[!<a,b> "*"]`
  leaves the item `b> "*"`). The existing fixture `["Read # tag", 'Grep # tag']` changes from
  pass to fail; its names are not tool names.
- `scripts/validate-plugin.sh` and `plugins/skill-kit/skills/publish/scripts/validate-plugin.sh`
  stay byte-identical.

**Item 3, fork `origin`.** `pr_trust.py author --pr <N>` fetches the PR's base itself:
- `gh pr view <N> --json url,baseRefName`. Parse the URL as `https://<host>/<owner>/<repo>/pull/<N>`
  with a strict regex. The owner, repo and branch must not start with `-`; the branch must pass
  `git check-ref-format --branch`. Anything else fails.
- Fetch URL: the first remote whose fetch URL names the same host, owner and repo (https,
  `git@host:owner/repo` and `ssh://` forms, `.git` optional, case-insensitive), else
  `https://<host>/<owner>/<repo>.git`. This keeps a private repo reachable over the user's ssh remote.
- First delete `refs/review/pr-<N>/base` (`git update-ref -d`), so a failed fetch can never leave
  an older run's ref for `instructions` to read. Then
  `git fetch --no-tags --no-recurse-submodules <url> +refs/heads/<BASE>:refs/review/pr-<N>/base`
  with `GIT_TERMINAL_PROMPT=0`. It never writes `refs/remotes/origin/*`.
- It prints `BASE_REPO=<owner>/<repo>` and `BASE_REF=refs/review/pr-<N>/base`, before any trust
  comparison, so a report-only run still gets the base for `instructions`. A failed lookup or fetch
  gives `TRUST=other` with `REASON=base-fetch-failed` (exit 3) and no `BASE_REF` line.
- The commit-range check uses that ref, not `refs/remotes/origin/<base>`.
- The docs pass `--base refs/review/pr-<N>/base` to `instructions` in PR mode.
- Test: two local repos stand in for upstream and fork, with different base commits and a
  different `CLAUDE.md`. `origin` points at the fork, and the test repo's git config has
  `url.<upstream path>.insteadOf https://github.com/o/r`. The test asserts that the upstream wins.
  This needs no test hook in the production code.

**Item 4, instruction scope.** `instructions` takes a required
`--scope committed|worktree|untracked`:
- `committed`: `merge_base..HEAD` only, for PR mode.
- `worktree`: committed, staged and unstaged changes (today's behaviour), for local mode.
- `untracked`: `worktree` plus `git ls-files --others --exclude-standard`, for local mode with
  `--include-untracked`.
- A missing `--scope` is a usage error (exit 2), so a caller that was not updated stops instead of
  keeping the old scope.

**#388, re-check reasons.**
- `pr-audit.py recheck`: after the Gemini conversion, so Codex is covered too, a `resolved` item
  whose reason is empty or whitespace gets no event. It is listed in `unchecked=` and in a new
  `pr-audit: no_reason=<N> (<ids>)` stderr line. T5's existing `unchecked=0` rule then refuses
  the sign-off.
- Gemini `--prior` prompt: `prior_status` becomes
  `{"<id>": {"status": "resolved"|"unresolved", "reason": "<one line citing the fix>"}}`. The parser
  accepts the old string form as "no reason".
- `synthesize.py` writes `summary.confirm_rate_guard` to `report.json`: for each direction, `fired`,
  `confirm_rate` and `judged`. It also takes `--guard-log <file>` and appends one JSON line per
  fired direction. The log is append-only, so a later T2 pass over a few new findings cannot reset
  it. T2's command passes `--guard-log "<RUN_DIR>/guard-log.jsonl"`. T5: when that file has a
  line, the first line of the report puts `(confirm-rate guard fired in T2: <direction> <rate>
  over <n>)` next to the sign-off.

**Item 5, documented limits.** This is a watch list of limits that are already documented
(trust-gate.md steps 1 and 3, untrusted-input.md, shield's Figma step). It has no criterion and
needs no change here.

**Rulings (2026-11-29):**
- Phase 6 runs `/review:deep` with Gemini as the adversary, using this worktree's scripts. Codex
  wrote Tasks 2 to 6, so Codex must not re-check them. The worktree's scripts carry the #388 fix,
  so the Gemini re-check must give reasons: that is the dogfood pass for #388.
- Each item's doc edit lands in its code task's commit, so no commit leaves a doc naming a
  command that does not exist yet. Task 7 is versions and CHANGELOGs only.
- `deep/SKILL.md` has 6 body lines of headroom (494 of 500), so it stays at net zero.
- `untracked` scope lists instruction files even with secret-looking names (paths only, nothing is
  sent). Listing more is the safe direction: a listed file is treated as part of the diff, never as
  guidance.
- `committed` scope diffs `merge_base..HEAD`. When `HEAD` is not the PR head, `author` already says
  `head-mismatch` and the run is report-only.

## Failure modes (self-check classes)

- **Fail-open paths:**
  - Item 1: a unit with run words but no marker must fail (planted, including in a new section).
  - A gate word elsewhere in the same paragraph or list must not pass (planted: the two #382
    bypasses).
  - A marker on one list item must not cover a sibling item (planted).
  - Item 3: a fetch failure must never fall back to `origin` (test: fetch fails → exit 3, no
    `BASE_REF`).
  - #388: a whitespace reason must not count as a reason (test).
- **Exit codes:**
  - `author` keeps exit 3 for every failure, including `base-fetch-failed`.
  - `instructions` without `--scope` exits 2 (test).
  - `recheck` stays exit 0 with `unchecked>0`, as today. The caller reads the count; T5 already says so.
- **Date boundaries:** none. No dates are read or compared.
- **Doc counts:**
  - The pinned `describes` counts are counted from the files by the test itself.
  - CHANGELOG version numbers are checked by `validate-plugin.sh`.
- **Broken Markdown:**
  - Inline markers in table rows and list items must leave the row or item in its block.
  - `check-docs.sh` and the markdown lint in preflight run on every changed doc.
- **Unrelated changes:** only the files named per task. Check with `git diff --stat` and
  `--diff-filter=D`.
- **Inputs:**
  - Item 3 reads `gh pr view` (the source of truth for the base repo) and the remotes' URLs.
  - A stale `origin/<base>` is the bug itself, and the fork test covers it.
  - Item 4 reads the git index and worktree.
  - #388 reads the Gemini output, which may be in the old shape (tested).
- **Bypass routes:**
  - Item 1:
    - A run-code step worded so no detector word matches. This is a known residual, since the
      word list is only a hint. Planted cases cover every word in the list.
    - A `describes` marker with filler text. The pinned per-file count makes each new one a test
      edit.
    - A marker inside a fenced code sample. Markers inside fences are ignored and the fence needs
      its own marker above it (planted).
  - Item 3:
    - A crafted URL or branch name. Strict regexes cover it (tests: a leading `-`, `..`, extra
      path parts).
    - A remote URL that looks like the base repo but is not. The match is exact on host, owner and
      repo (test: an `owner/repo-fork` remote does not match).
  - #388:
    - A reason of `"."` still passes. That is a known residual: the rule demands *some* reason, and
      judging the reason's quality stays with T5's reader.

## Task 1: gate markers in review:deep's docs

Delegate: claude — judgment over nine doc files and the test design; every later doc edit is checked by it.

Files: `plugins/review/skills/adversarial/scripts/test_skill_docs.py`, `plugins/review/skills/deep/SKILL.md`,
`plugins/review/skills/deep/references/*.md`.

- Replace `GATE_WORDS`/`GATE_DESCRIBES_ONLY`/`gate_sweep` with a unit splitter plus marker checks,
  as in the Design.
- Mark the 29 hits found today, one unit at a time. Rewrite a unit's prose where it runs code but
  does not say `RUN_CODE=yes`.
- Planted tests: an unmarked step in a new section; a gate word in the same paragraph; a sibling
  list item; a far paragraph; an orphan marker; an unknown marker; an empty reason; a stale
  `describes`; a fenced block; a table row; every detector word.
- Check: `python3 -m pytest plugins/review/skills/adversarial/scripts/test_skill_docs.py -q`.

## Task 2: validator YAML properties

Delegate: codex — self-contained, 3 files, one check command.

Files: `scripts/validate-plugin.sh`, `plugins/skill-kit/skills/publish/scripts/validate-plugin.sh`,
`scripts/test-validate-plugin.sh`.

- As in the Design. New `ALIAS` result: `fail "agents/$base: tools: must not use an alias"`.
- Tests (each a new agent fixture that must fail):
  - `tools: &a # none`;
  - `tools: !!str`;
  - `tools: &a`;
  - `tools: [&a "*"]`;
  - `tools:` followed by `  - &a "*"`;
  - `tools: *a`;
  - `tools: [Read, *a]`.
- Must still pass:
  - `tools: &a Read, Grep`;
  - `tools: !!str Read`;
  - `tools: [&x Read]`.
- Check: `bash scripts/test-validate-plugin.sh && cmp scripts/validate-plugin.sh plugins/skill-kit/skills/publish/scripts/validate-plugin.sh`.

## Task 3: `author --pr` fetches the PR's own base

Delegate: codex — 2 files, one check command; security gate, so Job: hard.

Files: `plugins/review/skills/adversarial/scripts/pr_trust.py`, `plugins/review/skills/adversarial/scripts/test_pr_trust.py`.

- As in the Design, item 3. New reason `base-fetch-failed`.
- Check: `python3 -m pytest plugins/review/skills/adversarial/scripts/test_pr_trust.py -q`.

## Task 4: `instructions --scope`

Delegate: codex — same 2 files as Task 3, run after it.

- As in the Design, item 4. Pin `untracked` against `detect-mode.sh --include-untracked` on one
  fixture: the same instruction files are listed.
- Check: `python3 -m pytest plugins/review/skills/adversarial/scripts/test_pr_trust.py -q`.

## Task 5: re-check needs a reason (#388, scripts)

Delegate: codex — 4 files, one check command.

Files: `plugins/review/skills/adversarial/scripts/pr-audit.py`, `plugins/review/skills/adversarial/scripts/gemini-review.sh`,
`plugins/review/skills/adversarial/scripts/test_pr_audit_recheck.py`, `plugins/review/skills/adversarial/scripts/test_gemini_review.py`.

- As in the Design, #388.
- Tests:
  - a Codex re-check with `reason: ""` and one with `"  "`: unchecked, no event, `no_reason=2`;
  - Gemini, old string form: unchecked;
  - Gemini, new form with a reason: an event with `text` set;
  - a fixture with all reasons empty: `unchecked` equals the count;
  - the prompt asks for a reason.
- Check: `python3 -m pytest plugins/review/skills/adversarial/scripts/test_pr_audit_recheck.py plugins/review/skills/adversarial/scripts/test_gemini_review.py -q`.

## Task 6: confirm-rate guard in report.json

Delegate: codex — 2 files, one check command.

Files: `plugins/review/skills/adversarial/scripts/synthesize.py`, `plugins/review/skills/adversarial/scripts/test_synthesize_adversary.py`.

- `summary.confirm_rate_guard = {"<adv>_on_claude": {"fired", "confirm_rate", "judged"}, "claude_on_<adv>": {...}}`.
- Check: `python3 -m pytest plugins/review/skills/adversarial/scripts/test_synthesize_adversary.py -q`.

## Task 7: docs, versions, CHANGELOGs

Delegate: claude — versions and CHANGELOGs across two plugins; checked by validate-plugin.sh.

- Doc edits ride with their code task (see Rulings). This task bumps versions: review plugin to
  1.9.0, `adversarial` and `deep` minor, skill-kit `publish` and plugin patch. It updates the
  CHANGELOGs.
- Check: `./scripts/commit-preflight.sh`, plus the full review suite `plugins/review/skills/adversarial/scripts/run-tests.sh`.
