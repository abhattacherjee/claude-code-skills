# Changelog

All notable changes to the **shield** skill (was `context-shield`) are documented here.

## [1.3.0] - 2026-11-28

### Added

- `manage-manifest.sh mark-done --summary-file PATH` and `mark-failed --reason-file PATH` store the file's bytes exactly. They refuse both forms together, a missing, symlinked, empty or whitespace-only file, and leave the manifest unchanged. `--summary` and `--reason` still work (#366).

### Security

- Step 3 and the ralph-loop prompt write each distiller reply to `<OUTPUT_DIR>/reply-N.md` with the Write tool and pass the file. A summary of a hostile page can hold `$(...)` or backticks, and typed inside double quotes it would run (#366).

## [1.2.0] - 2026-11-28

### Added

- `manage-manifest.sh create` no longer needs `--output-dir`. Without it, the script makes a private directory (mode 700) and prints the manifest path in the `Manifest created:` line and the directory in the `Output:` line (#367).

### Security

- `manage-manifest.sh` refuses a `--batch-size` or a manifest `batchSize`, `currentBatch` or `iteration` that is not a plain whole number, before doing any sums with it (#367).
- `create` makes a new `--output-dir` private (mode 700). It refuses a run directory or `manifest.json` that is a symlink, a directory owned by another user, and an existing directory that group or others can write to. Every command refuses a `--manifest` that is a symlink (#367).
- `visualize.sh` refuses `--count`, `--batch`, `--done`, `--total`, `--iteration` and `--remaining` values that are not whole numbers (#367).
- The examples no longer use fixed `/tmp/cs-*` paths (#367).

## [1.1.0] - 2026-11-28

### Changed

- Figma sources: the orchestrator calls `get_design_context`, saves the result to `<OUTPUT_DIR>/figma-<index>.md` and passes that path to `content-distiller`, which has no Figma tool (#361). Ralph mode does the same.
- Figma results go into context once: when Claude Code saved the MCP result to a file, that path is the item's location and there is no second Write. Figma nodes are fetched one at a time, so results do not pile up across a batch (#361). Ralph mode does the same.

## [1.0.2] - 2026-10-09

### Changed

- Cut the Architecture diagram and token math, which restated the workflow, and eight of the ten near-identical `manage-manifest.sh create` examples. The large-site (auto-ralph) and monorepo-audit examples stay; the other source kinds are one line each under "Other sources" (#210).

## [1.0.1] - 2026-10-04

### Changed

- The related-skill pointers say `ui-design:figma` (was `figma-ui-designer`), after the skill moved into the `ui-design` plugin (#164).

## [1.0.0] - 2026-10-04

### Changed

- Moved into the `context` plugin as `context:shield` (#163). Same workflow as `context-shield` 1.3.2. The old name and `/context-shield` still match as trigger phrases.
- Every command is written to work from your project directory (checked statically by `check-skill-commands.py`; the skill was also run through headless Claude): `"${CLAUDE_SKILL_DIR}/scripts/<name>.sh"`, with `<OUTPUT_DIR>` for the run directory. The old text set `SCRIPTS=~/.claude/skills/context-shield/scripts` and read `$SCRIPTS` in later blocks, which only worked from a loose copy (#163).
- The content-distiller agent now ships in the plugin and is started as `context:content-distiller`. The old text started a general-purpose agent and told it to read `~/.claude/agents/content-distiller.md` (#163).

### Fixed

- `manage-manifest.sh` works on jq 1.6 (an unquoted `label` key and a `$label` variable), `next-batch` adds the manifest `task` to each item, `mark-done` rejects an index outside the manifest (and one with a leading zero such as `08`, which bash and jq read differently, or more than 9 digits; `next-batch --batch-size` follows the same rule), and the new `mark-failed --index N --reason TEXT` records a source that could not be read. Step 3 uses it when the distiller replies `FAILED: <reason>`, and `summaries` lists failed sources apart from the summaries (#163).
- `visualize.sh` no longer stops on bash 3.2 when `--labels` is empty (#163).

## History before 1.0.0 (as `context-shield`)

### context-shield 1.3.2 - 2026-10-04

#### Changed

- The published plugin is rebuilt from this source, so its README matches `SKILL.md` and it now ships this changelog (#105).

### context-shield 1.3.1 - 2026-10-04

#### Changed

- The related-skill pointers say `spec:review` (was `spec-review`), after the three spec skills merged into the `spec` plugin (#160).

### context-shield 1.3.0 - 2026-02-28

#### Added

- **6 new common patterns** — API reference/framework docs, monorepo code audit, dependency upgrade research, large PR review, competitive feature matrix, security advisory review
- **Expanded When to Use table** — added triggers for code audits, dependency research, large PRs, competitive analysis, security advisories
- **Enhanced description** — broader trigger conditions for skill activation across all new use cases

### context-shield 1.2.0 - 2026-02-28

#### Added

- **Auto-detect ralph-loop mode** — automatically determines whether to use direct processing (≤2 batches) or ralph-loop (>2 batches) based on source count and batch size
- **Large Website / Documentation Site pattern** — new common pattern for breaking a single large site into section URLs with auto-ralph activation
- **Enhanced When to Use table** — added auto-ralph signals and large documentation site trigger

#### Fixed

- **Unbound variable with empty arrays** — `manage-manifest.sh` crashed under `set -u` when `local_args` array was empty. Fixed with safe expansion pattern `${array[@]+"${array[@]}"}`

### context-shield 1.1.0 - 2026-02-28

#### Added

- **Manifest-driven batch processing** — `manage-manifest.sh` script for creating, tracking, and collecting content distillation work across batches
- **Visualization system** — `visualize.sh` shows animated progress of agents being dispatched, working, and returning through the context boundary
- **Content-distiller agent** — isolated sub-agent that reads one source (URL, Figma, file, wiki, codebase) and returns a ~500-token distilled summary
- **Ralph-loop integration** — hand off multi-batch processing to `/ralph-loop` for fresh context per iteration
- **Five source types** — `url`, `figma`, `file`, `wiki`, `codebase` with type-specific reading strategies
- **Common patterns** — Figma design analysis, competitor research, GitHub wiki crawl

#### Included

- **1 skill**: `context-shield`
- **1 agent**: `content-distiller`
- **2 scripts**: `manage-manifest.sh`, `visualize.sh`
