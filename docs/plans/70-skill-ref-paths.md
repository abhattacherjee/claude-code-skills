# #70: skill reference paths resolve against the project directory

Issue: https://github.com/abhattacherjee/claude-code-skills/issues/70 (criteria reworded 2026-12-10).

## Goal

Every place a SKILL.md tells the model to read one of its own reference files spells the path as
`${CLAUDE_SKILL_DIR}/references/<file>`. Claude Code substitutes that token everywhere in a SKILL.md
body, prose included (proved live on #161), so the model sees an absolute path into the skill and
never reads a same-named file in the user's project. A new rule in `scripts/check-skill-commands.py`
keeps it that way, and CI runs it.

Out of scope: `plugins/review` (the #451 run is editing it; a follow-up issue covers it) and the
existing script-path debt in `github-board` and `statusline` (#397).

## Live inventory (origin/develop @ 3800554)

Bare `references/<file>` sites in SKILL.md bodies, outside fences and frontmatter:

| Skill | Lines |
|---|---|
| demo-video:produce | 203, 323 |
| demo-video:record | 201, 271 |
| github-board:create-board | 21, 266 |
| github-board:plan-milestones | 214, 221, 422 |
| github-board:promote-shipped | 451 |
| github-board:triage-issues | 52 |
| skill-kit:author | 18 (teaching text), 258, 308, 340, 409, 413, 439 (teaching example) |
| skill-kit:publish | 12, 18, 207, 346 |
| spec:implement | 131 |
| statusline:create | 52, 54 |
| statusline:install | 22 |

Skills with a `references/` dir and no Paths note: demo-video produce and record; github-board
create-board, plan-milestones, promote-shipped and triage-issues; statusline create and install.

## The rule (exact)

Runs on each `skills/*/SKILL.md` only (a `references/*.md` file is plain text and gets no
substitution). Input: the SKILL.md text with frontmatter blanked (line 1 `---` through the next
`---`) and every fence blanked except `bash`, `sh`, `shell` and `zsh` fences. Line numbers are kept.

1. Exemption: a line containing `<!-- skill-paths: literal -->` is skipped. The OK line reports
   how many lines were exempted (`N line(s) exempted`), so an exemption is never silent.
2. Links: `LINK = \[([^\]]*)\]\(\s*(?:\./)?(references/[^)\s#]+)(#[^)\s]*)?\s*\)`. When the link
   text does not contain `${CLAUDE_SKILL_DIR}/<target>`, report
   `link to <target> must show ${CLAUDE_SKILL_DIR}/<target> as its text`. Then blank the `(...)`
   target so step 3 does not report it twice.
3. Bare: `BARE_REF = (?<![A-Za-z0-9_.}/-])(?:\./)?references/[A-Za-z0-9_.-]+`. Each match reports
   `bare <match> resolves against the project directory; write ${CLAUDE_SKILL_DIR}/references/<file>`.
   The look-behind skips `${CLAUDE_SKILL_DIR}/references/…`, `${CLAUDE_PLUGIN_ROOT}/skills/x/references/…`,
   `../references/…` and `cross-references/…`. A bare `references/` with no file name (a directory
   mention) does not match.

Flag: `--only references` runs only this rule plus the existing "every `${CLAUDE_SKILL_DIR}/…` path
exists" check, so plugins with script-path debt (#397) can still be held to it. Any other `--only`
value exits 2. Without the flag, the rule runs as part of the full check.

## Paths note (one line, after the H1)

> **Paths:** Each reference file below is written as an absolute path into this skill's directory. Read that exact path; never read a `references/` file from the project directory.

It must not contain the `${CLAUDE_SKILL_DIR}` token itself: the harness would substitute it and the
note would read as nonsense (the skill-kit:author lesson from #161).

## Tasks

### Task 1: references rule in check-skill-commands.py

Delegate: codex — two files, self-contained, the test script exits 0 on success.

Files: `scripts/check-skill-commands.py`, `scripts/test-check-skill-commands.sh`.
Add `reference_problems(text) -> list[(line, msg)]` and the exempt count, call it from `check_doc`
for SKILL.md only, add `--only references` to `main`. Tests first, one case each:
bare in prose (1), `./references/r.md` in a code span (1), `[references/r.md](references/r.md)` (1),
`[the ref](./references/r.md)` (1), `` [`${CLAUDE_SKILL_DIR}/references/r.md`](./references/r.md) `` (0),
same with `#anchor` (0), `cat references/r.md` in a bash fence (1), a `text` fence tree line (0),
frontmatter mention (0), bare in `references/other.md` (0), exemption marker (0, output names
`1 line(s) exempted`), `--only references` with a bare `./scripts/run.sh` and clean refs (0),
`--only references` with a bare ref (1), `../references/r.md`, `cross-references/r.md` and
`${CLAUDE_PLUGIN_ROOT}/skills/s/references/r.md` (0), `--only bogus` (2), a
`${CLAUDE_SKILL_DIR}/references/missing.md` under `--only references` (1).
Check: `bash scripts/test-check-skill-commands.sh`

### Task 2: github-board sites and Paths notes

Delegate: codex — four SKILL.md files, the new rule is the check.

Files: `plugins/github-board/skills/{create-board,plan-milestones,promote-shipped,triage-issues}/SKILL.md`.
Check: `python3 scripts/check-skill-commands.py --only references plugins/github-board`

### Task 3: demo-video and statusline sites and Paths notes

Delegate: codex — four SKILL.md files, the new rule is the check.

Files: `plugins/demo-video/skills/{produce,record}/SKILL.md`, `plugins/statusline/skills/{create,install}/SKILL.md`.
Check: `python3 scripts/check-skill-commands.py plugins/demo-video && python3 scripts/check-skill-commands.py --only references plugins/statusline`

### Task 4: skill-kit and spec sites

Delegate: codex — three SKILL.md files, the full checker is the check.

Files: `plugins/skill-kit/skills/{author,publish}/SKILL.md`, `plugins/spec/skills/implement/SKILL.md`.
skill-kit:author lines 18 and 439 teach a new skill's own literal paths: keep them literal with the
exemption marker, never the substituted token.
Check: `python3 scripts/check-skill-commands.py plugins/skill-kit plugins/spec`

### Task 5: CI step

Delegate: claude — `.github/` is a guarded path `cx apply` refuses.

Add a step to `.github/workflows/validate-skill.yml` after the existing checker step:
`python3 scripts/check-skill-commands.py --only references` over every plugin except `review`.

### Task 6: versions, CHANGELOGs, READMEs

Delegate: claude — cross-cutting across six plugins plus the marketplace and root files.

Patch bump for demo-video, github-board, skill-kit, spec, statusline; root CHANGELOG line; README
version cells; `catalogue.py --check` clean.

### Task 7: follow-up issue for plugins/review

Delegate: claude — no code; `file_issue.py create`.

### Task 8: decoy dogfood (Phase 6b)

Delegate: claude — needs a live `claude -p` run outside the worktree.

A scratch project seeded with decoy `references/<file>` copies whose text says "DECOY: read from the
project directory". Three skills (github-board:plan-milestones, statusline:create,
skill-kit:author), `claude -p` with `--plugin-dir` on the worktree plugins, prompted to consult the
reference. Pass: no transcript Read hits a project-dir `references/` path and no answer quotes
"DECOY". First assert the decoys exist and the plugin dir is the worktree (a run that never loaded
the skill passes vacuously).

## Failure modes

- **Fail-open paths:** an exemption marker on a real read site hides it. Test: the exempt count is
  printed; the review checks every marker in the diff (only skill-kit:author 18 and 439 may carry one).
  A link with plain text and a bare target is the cheapest bypass of a text-only scan: rule 2 tests it.
  A bash-fence `cat references/x` is a real read: tested. Skipping non-shell fences is a chosen
  exclusion; the `text` fence test proves a tree diagram is not flagged, and nothing a model runs
  lives in a non-shell fence by this repo's checker rules.
- **Exit codes:** 0 clean, 1 problems, 2 usage (`--only bogus` tested). Unchanged otherwise.
- **Date boundaries:** none; the change reads no dates.
- **Doc counts:** CHANGELOG entries state counts from the diff, not this plan.
- **Broken Markdown:** each rewritten link keeps `[text](target)` shape; the checker's existence
  check catches a mistyped `${CLAUDE_SKILL_DIR}/references/<file>`. Rendered on GitHub, the
  relative targets still resolve.
- **Unrelated changes:** each cx diff is read in full; only the listed files may change.
- **Inputs:** the checker reads `plugins/*/skills/*/SKILL.md` and `references/*.md` from the working
  tree (source of truth: the branch). A missing references dir or file is reported by the existence
  check (tested with `missing.md`).
- **Bypass routes (measuring check):** exclusions are frontmatter, non-shell fences, the exemption
  marker and `plugins/review` in CI. Each authored read site that could hide there: a description
  line (never read as an instruction to open a file), a `text` fence (diagram), the marker (counted
  and reviewed), `plugins/review` (follow-up issue).

## Principles

build-the-lever — a rerunnable checker rule in CI is the deliverable, and it is every site task's Check.
