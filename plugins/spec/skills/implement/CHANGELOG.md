# Changelog

All notable changes to the **implement** skill (was `spec-implement`) are documented here.

## [1.0.3] - 2026-12-10

### Fixed

- Reference files are now named as `${CLAUDE_SKILL_DIR}/references/<file>`, so the skill reads its own copy, never a same-named `references/` file in your project (#70).

## [1.0.2] - 2026-11-28

### Security

- The spec, and anything it quotes from an issue, is data. Before running a command from the spec that is not the project's own build, lint or test command, the skill shows it and asks. It also asks before running those project commands when the change edits a file they run, such as a package.json script or a Makefile. Before `git push` and `gh pr create`, it shows the branch, commits and files and asks (#372).

## [1.0.1] - 2026-10-09

### Fixed

- Phase 8 stages the story's files by name instead of `git add -A`, and ends the commit with the session's own attribution line instead of a hard-coded `Claude Opus 4.6 (1M context)` trailer, and omits it when the session gives none (#210).

## [1.0.0] - 2026-10-04

### Changed

- Moved into the `spec` plugin as `spec:implement` (#160). Same workflow as `spec-implement` 1.0.0. The slash command is `/spec:implement`; the old name still matches as a trigger phrase.

### Fixed

- Every command calls `"${CLAUDE_SKILL_DIR}/scripts/<name>.sh"`. The old `./scripts/<name>.sh` resolved against the user's project, not the skill, so the commands did not run as written.

## History before 1.0.0 (as `spec-implement`)

### spec-implement 1.0.0 - 2026-07-25

Initial plugin release.

#### Added

- `spec-implement` skill published as a marketplace plugin (#59).
- Bundled `references/delegated-verification.md` so the delegated-work
  verification step resolves without the `ship` skill installed.

#### Fixed

- Replaced hardcoded `~/.claude/skills/spec-implement/scripts/` invocations with
  skill-relative `./scripts/` paths, and added a "Path convention" note after
  the title clarifying that a leading `./` means this skill's base directory
  while a bare path means the target project, not the Bash tool's working
  directory (#59).
- Delegation matrix and Phase 3 now reference `Skill(superpowers:brainstorming)`
  (its real registered name) instead of the unqualified `Skill(brainstorming)` (#59).
- Tightened the "Path convention" note to also cover `./references/…` paths
  explicitly (previously only `./scripts/…` was called out, leaving bare
  `references/...` references ambiguous between skill-relative and
  target-project meanings) and prefixed the `references/delegated-verification.md`
  reference in Phase 4 accordingly (#59).
- Replaced the per-row `ui-from-requirements` "requires a separately installed
  skill" caveats in the Skill Delegation Matrix and Phase 3 with a single
  blanket note above the matrix and in See Also, and reworded the frontmatter
  description to say the skill "optionally delegates" to separately-installed
  skills — the per-row caveats had landed inconsistently, appearing at some
  call sites but not others (#59, #60).
- Reworded a hardcoded `SendMessage your final result to main` instruction in
  `references/delegated-verification.md` to `the orchestrator that dispatched
  you`, since `main` is one workspace's orchestrator name, not universal (#60).
- Restored the optional-external-plugin caveat at the Phase 3 execution site
  (the previous round's blanket note above the matrix left Phase 3, the actual
  invocation point, with no caveat of its own), and narrowed the matrix-level
  note's wording from "All skills in this matrix" to "Every `Skill(...)`
  referenced in this matrix" so it no longer implies the built-in `Agent`
  tool (also a matrix row) is an optional external plugin (#59, #60).
- Renamed the See Also entry for `finish` to `git-flow:finish`, its real
  registered name from the separately-installed `git-flow` plugin, and
  removed the `ui-pr-review` entry, which named a skill that doesn't exist
  anywhere in this repo or marketplace (#59).
- Relabeled the hardcoded "Implementation rules" list in Phase 4 as an
  example drawn from the authoring project's CLAUDE.md rather than
  unattributed defaults, since a reading agent could otherwise apply
  another codebase's design system as if the installer had authored it;
  Phase 5's build/lint step now points at the tooling discovered in Phase 1
  instead of hardcoding `npm run build` / `npm run lint` (#59).
- Phase 2's branch-creation commands and Phase 8's `gh pr create --base
  develop` now explicitly reference the integration branch discovered in
  Phase 1, so a single-trunk repo with no `develop` branch doesn't dead-end
  on a Git-Flow-only assumption (#59).
