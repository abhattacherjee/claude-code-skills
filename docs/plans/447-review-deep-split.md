# review:deep split: Phase 1 and Steps 2.0 to 2.6 into references (#447, #454)

Issues: #447 (fit `SKILL.md` under the 20,000-char re-attach cut; move the never-run Phase 1 out)
and #454 (stop pointing at the disabled `pr-review-toolkit` plugin). One branch, one PR.

## Goal

After compaction the harness re-attaches a skill cut at 20,000 chars. review:deep's `SKILL.md` is
40,839 chars, so the cut lands inside Step 2.2, and at least 48 runs used a step whose text was gone
(spike claude-code-config#987). Phase 1 ran in 0 of 435 runs. Move Phase 1 and each of Steps 2.0
to 2.6 into its own reference, read at the step that first uses it, and keep `SKILL.md` under
20,000 chars.

## Layout

New files under `plugins/review/skills/deep/references/`, each a byte-identical move of one
section, except for two rewrites:

- `"${CLAUDE_PLUGIN_ROOT}/skills/adversarial/scripts/` becomes `"<SCRIPTS_DIR>/` (the reference
  rule that `test_skill_paths.py` enforces).
- Links and `./references/<name>.md` paths are rewritten to resolve from the reference file's own
  directory, the style `tiered-lane.md` already uses.

| File | Moved from | Tiered lane reads it at | Legacy lane reads it |
|---|---|---|---|
| `phase1-legacy.md` | `## Phase 1` body: "Each round", "Phase 1 convergence is real only when", the commit paragraph | never | `--lane legacy` or `--phase1-only`, before round 1 |
| `step-2-0-pick-adversary.md` | Step 2.0 | lane start, before T0 | Phase 2 start |
| `step-2-1-r1-discovery.md` | Step 2.1 | T0 `light` path; T1 | R1 |
| `step-2-2-r2-cross-examination.md` | Step 2.2 | T2 | R2 |
| `step-2-3-r3-counter.md` | Step 2.3 | T3 | R3 |
| `step-2-4-converge.md` | Step 2.4 | T0 `light` path; T2 | after R2 |
| `step-2-5-fix-and-finalize.md` | Step 2.5 | T4 | fix |
| `step-2-6-recheck.md` | Step 2.6 | T4 (sets `FIX_K`, `FIX_SHA`); T5 re-reads it | re-check |

The T0 `light` path runs T1's adversary find command (its exit 3 and 4 rules are in Step 2.1) and
`synthesize.py` (Step 2.4) with no T2 Claude step: the spike found 4 of 435 runs did this.
`--phase2-only` reads every step reference in order and not `phase1-legacy.md`.

`SKILL.md` keeps: preamble, When to use, Arguments, Prerequisites, Phase 0 and 0a, a short
`## Phase 1` (legacy only, read `phase1-legacy.md`), `## Phase 2` with its goal paragraph and the
table above, Tiered lane, Final report, Red Flags, Integration. Rule in the body: read each
reference in full at the point named; after a compaction, read it again before acting on that step.

#454: `SKILL.md` "Not for" points at `/code-review`. Prerequisites and Integration say Phase 1
uses `composition.md`'s fallback reviewers (`feature-dev:code-reviewer`, `Explore`,
`general-purpose`) when `pr-review-toolkit` is not installed, which is the normal case here.
`composition.md` and the plugin README say the same. `plugins/skill-kit/skills/author/SKILL.md:351`
keeps `pr-review-toolkit` as a fan-out pattern example (still valid as a pattern).

## Task 1: move the sections and re-point the existing tests

Delegate: codex — mechanical move with one runnable Check (the review doc suite); 10 files but one concern.

Files: `plugins/review/skills/deep/SKILL.md`, the 8 new reference files, and
`plugins/review/skills/adversarial/scripts/test_skill_docs.py`.

- Cut each section as the Layout table says. Gate markers (`<!-- gate: ... -->`) stay on the
  same unit they mark now.
- Every existing test that reads a moved section from `SKILL.md` (`section(self.read("SKILL.md"),
  "### Step 2.N", ...)`, the Phase 1 tests, `## Phase 2` to `## Final report`) reads the moved
  file instead. No assertion is weakened or removed.

Check: `/usr/bin/python3 -m unittest discover -s plugins/review/skills/adversarial/scripts -p 'test_skill_*.py'`

## Task 2: read points, #454 wording, and the new tests

Delegate: codex — self-contained doc edits plus tests in one test file; one runnable Check.

Files: `plugins/review/skills/deep/references/tiered-lane.md`, `SKILL.md`,
`references/composition.md`, `plugins/review/README.md`, `test_skill_docs.py`.

- `tiered-lane.md`: a "Read `<file>` now" line at each point in the Layout table, and its intro
  says Steps 2.0 to 2.6 live in references.
- New tests (class `DeepSplitTest`):
  - `test_skill_md_is_under_the_reattach_cut`: `len(text) < 20000` for `SKILL.md` read as UTF-8.
  - `test_every_reference_the_body_names_exists`: every `./references/<x>.md` and
    `references/<x>.md` link target in `SKILL.md` and in each reference is a file.
  - `test_stop_phrases_survive_the_split`: the 74 `(file, phrase)` rows generated from the
    pre-change body (the brief carries them), each a substring of its file after whitespace
    collapse.
  - `test_tiered_lane_reads_each_step_reference_where_it_is_first_used`: each step file is named
    in the tiered-lane section the Layout table gives (Step 2.0 before `### T0`; Steps 2.1 and 2.4
    in the T0 `light` bullet; and so on), and `SKILL.md` names `phase1-legacy.md` with all three
    legacy flags.
  - `test_deep_names_no_disabled_quick_look_command`: no `pr-review-toolkit:review-pr` in
    `SKILL.md`; `/code-review` is named; the fallback sentence is present.

Check: `/usr/bin/python3 -m unittest discover -s plugins/review/skills/adversarial/scripts -p 'test_skill_*.py'`

## Task 3: versions and changelogs

Delegate: claude — version files and `.claude-plugin/marketplace.json`, which `cx apply` may refuse; small.

review plugin 1.11.0 to 1.12.0 (`plugin.json`, marketplace entry, `plugins/review/CHANGELOG.md`,
root `CHANGELOG.md`, plugin README if it shows a version); deep skill 1.9.0 to 1.10.0
(`SKILL.md` metadata, `skills/deep/CHANGELOG.md`).

## Failure modes

- **Fail-open paths:** a step reference never read (the vault's #381/#397 lesson). Covered by the
  read-point test and the T5 dry run on a real PR.
- **Exit codes:** none change; the moved text keeps every exit rule (stop-phrase test).
- **Date boundaries:** not applicable; no dates are computed.
- **Doc counts:** the 20,000 figure and the 74-row count come from the files; the size test reads
  the real file. Measure the final size on the final head.
- **Broken Markdown:** a section cut mid-fence or mid-list. Covered by the gate-marker sweep, which
  parses units in every reference, and `scripts/check-doc-refs.py`.
- **Unrelated changes:** the move must be byte-identical bar the two rewrites. Verified by a
  scratch script that rebuilds the old sections from the new files and diffs them.
- **Inputs:** the source of truth is the pre-change `SKILL.md` at `origin/develop` (`ef411ce`). The
  stop phrases are generated from it, not from the new files, so a dropped stop fails.
- **Bypass routes (size cap):** the cheapest pass is moving a stop out of the body into a file
  nothing reads. The stop-phrase test pins each phrase to a named file, and the read-point test
  pins each file to a read. Counting bytes instead of chars would hide nothing here (ASCII apart
  from dashes), but the test counts chars, as the harness does.

## Principles

- build-the-lever: the stop-phrase list and the move check are generated by scripts from the
  pre-change file, not typed by hand.
- test-behavior-not-implementation: tests assert what a reader observes (size, phrases present,
  files exist, read points named), not how the split was done.
