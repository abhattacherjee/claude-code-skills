# Contributing to claude-code-skills

Thank you for your interest in contributing! This guide covers the workflow for submitting changes.

## Getting Started

1. **Fork** this repository on GitHub
2. **Clone** your fork locally:
   ```bash
   git clone https://github.com/YOUR_USERNAME/claude-code-skills.git
   cd claude-code-skills
   ```
3. **Create a branch** for your change:
   ```bash
   git checkout -b my-change
   ```

## Making Changes

### Adding a new skill

1. Create the skill at `plugins/<group>/skills/<name>/` (for example, a new dev-flow skill goes in `plugins/dev-flow/skills/<name>/`). A new plugin also needs `plugins/<group>/.claude-plugin/plugin.json`
2. Add a `SKILL.md` with valid YAML frontmatter
3. Optionally add `scripts/` and `references/` directories

### Improving an existing skill

- Edit the skill's `SKILL.md` to improve instructions or metadata
- Add or improve scripts in the skill's `scripts/` directory
- Add or update reference material in the skill's `references/` directory
- Fix bugs or improve documentation

### Quality Requirements

Every skill must pass validation before merge:

| Requirement | Rule |
|-------------|------|
| `SKILL.md` exists | At the skill root with YAML frontmatter |
| `name` | Lowercase + hyphens, ≤64 characters |
| `description` | ≤1024 chars, third person, includes "Use when:" |
| `metadata.version` | Valid semver (X.Y.Z) |
| Frontmatter fields | Only `name`, `description`, `metadata` allowed |
| Body length | ≤500 lines |
| Scripts | Executable, `#!/usr/bin/env bash` shebang, `--help` flag |

### Local Validation

Run the validation script before pushing:

```bash
scripts/validate-skill.sh <skill-directory>
```

The plugin catalogue is generated. The README plugin table, `.claude-plugin/marketplace.json` and the meta line at the top of each plugin README come from each plugin's `plugin.json`. After you change a `plugin.json`, run `python3 plugins/skill-kit/skills/publish/scripts/catalogue.py .` to write them. `scripts/check-docs.sh` checks the catalogue and every link, repo path and `plugin:skill` name in the docs. It also runs `scripts/check-skill-structure.py`: every plugin SKILL.md body is under 500 lines, every `.md` file in a skill directory is linked from its SKILL.md (or read by one of its scripts), and every such file over 100 lines has a `## Contents` list in its first 30 lines. And it runs `scripts/check-plugin-changelogs.py`: every `plugin.json` version has a `## [<version>]` section in its `plugins/<p>/CHANGELOG.md` (#460). It runs in `scripts/commit-preflight.sh` and in CI.

## Submitting a Pull Request

1. **Push** your branch to your fork:
   ```bash
   git push origin my-change
   ```
2. **Open a Pull Request** against `main` on this repository
3. **Fill out the PR template** — describe your change and confirm the checklist
4. **Wait for CI** — the `validate` check must pass
5. **Address review feedback** if any

## PR Review

- PRs need passing CI before merge, and the maintainer reviews every PR
- The maintainer may suggest changes or ask questions
- Keep PRs focused — one logical change per PR

## Reviewing a contributor's pull request (maintainers)

This repo ships its own Claude Code and Codex hooks. `.claude/settings.json` and `.codex/hooks.json` run the four `.claude/hooks/*.py` files on every Bash tool call. So if you check out a PR branch and then use Claude Code there, the PR's version of those hooks runs on the next tool call, on your machine. The hook files are each over 360 KB, which is too big to review by eye.

Review a PR from outside your main checkout:

```bash
# Run from your main checkout. Nothing from the PR runs.
scripts/review-untrusted-pr.sh <PR-number>
```

The script:

1. refuses to run unless its own copy and `scripts/check-hook-pins.py` are tracked, unmodified and byte-identical to `origin/develop` (the branch you are on doesn't matter);
2. fetches the PR head into `refs/untrusted/pr-<N>`, without checking it out;
3. lists the files the PR changes under `.claude/`, `.codex/`, `scripts/`, `.github/` and other agent config;
4. checks the PR's hook files against `develop`'s pins in `scripts/hook-pins.json`, reading them from git objects. It exits 1 when they differ;
5. adds a detached worktree outside the repo (`--no-worktree` skips this) and prints the next steps.

In that worktree:

- Start Claude Code with `claude --safe-mode`. A live check showed that a repo `PreToolUse` hook runs under plain `claude` and does not run under `--safe-mode`. `--safe-mode` also turns off CLAUDE.md, skills, plugins and MCP servers.
- Don't trust the worktree path or its hooks in Codex. Codex runs a repo's `.codex/hooks.json` only once you trust that project and that hook. `codex --disable hooks` turned off every hook in a live check, but nobody has confirmed what it does to a trusted project's hooks.
- Don't run anything from the PR: no `scripts/`, tests, `commit-preflight.sh`, `make` or `npm`, and no `git commit`. Git hooks in `.git/hooks` are shared by every worktree.
- Read the diff from your main checkout instead: `git diff origin/develop...refs/untrusted/pr-<N>`.

To clean up, run the `Clean up:` line the script prints. It removes the worktree, deletes `refs/untrusted/pr-<N>` and removes the empty temporary directory.

### Hook pins

`scripts/hook-pins.json` records the sha256 of each hook file and its wiring, and the repo-hardener release each vendored file came from. `scripts/check-hook-pins.py` checks them:

```bash
python3 scripts/check-hook-pins.py               # the tree matches the pins
python3 scripts/check-hook-pins.py --upstream    # and each vendored file matches its cached repo-hardener template
python3 scripts/check-hook-pins.py --update --upstream   # after a hook sync: rewrite the hashes and versions
```

`--upstream` reads the local repo-hardener plugin cache. It prints `not verified` for a version that isn't cached. A new file under `.claude/hooks/` or `.codex/`, or a new `.claude/settings.local.json` or `.mcp.json`, fails the check until it has a pin. Names are compared ignoring case and Unicode normalization, as macOS and Windows checkouts do, so `.claude/SETTINGS.LOCAL.JSON` counts as `.claude/settings.local.json`.

### What CI and CODEOWNERS enforce

- The `hook-pins` CI job fails when a pinned file doesn't match the PR's own pins. When a PR changes a pinned file, the pins file, the checker, the review script, `.github/CODEOWNERS` or the workflows, CI stays green. It adds a warning and a step-summary list instead. CI runs the PR's own workflow file, so a PR can change or remove this job. Treat the job as a signal, and treat the review script as the gate.
- A fleet-sync PR from repo-hardener doesn't update `scripts/hook-pins.json`, so its `hook-pins` job fails. Run `check-hook-pins.py --update --upstream` on that branch and push the result.
- `.github/CODEOWNERS` names the owner of `.claude/`, `.codex/`, `scripts/` and `.github/`, so GitHub asks for their review. The `develop` and `main` rulesets need 0 approvals and don't require code-owner review, so CODEOWNERS blocks no merge today.

## Code of Conduct

Be respectful and constructive. We're all here to build useful tools.

## Questions?

Open an issue if you have questions about contributing.
