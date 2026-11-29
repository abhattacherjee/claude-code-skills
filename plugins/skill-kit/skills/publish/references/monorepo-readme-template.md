# Monorepo README Template

Used by `scripts/sync-monorepo.sh` to generate the root README.md for the monorepo.
Placeholders: `{{SKILL_CATALOG_TABLE}}`, `{{GITHUB_USER}}`, `{{SKILL_COUNT}}`, `{{LAST_UPDATED}}`,
`{{SKILL_INSTALL_ALL_COMMANDS}}`, `{{PLUGIN_SECTION}}`. The plugin section holds an empty
`<!-- catalogue:start -->` / `<!-- catalogue:end -->` block; `catalogue.py` writes the plugin
table between the markers after the README is written (#190). A plugin-only monorepo never
uses this template: there `catalogue.py` writes only the marked block of the existing README.

---

# Claude Code Skills

A curated collection of {{SKILL_COUNT}} reusable [Agent Skills](https://agentskills.io) for
Claude Code, Cursor, Codex CLI, and Gemini CLI.

## Skills

{{SKILL_CATALOG_TABLE}}

{{PLUGIN_SECTION}}

## Installation

### Install all skills

```bash
CCS="$(mktemp -d)"
git clone https://github.com/{{GITHUB_USER}}/claude-code-skills.git "$CCS"
{{SKILL_INSTALL_ALL_COMMANDS}}
rm -rf "$CCS"
```

### Install a single skill from the monorepo

```bash
# Clone the monorepo into a fresh temp dir
CCS="$(mktemp -d)"
git clone https://github.com/{{GITHUB_USER}}/claude-code-skills.git "$CCS"

# Copy the skill you want
cp -r "$CCS"/SKILL_NAME ~/.claude/skills/SKILL_NAME

# Clean up
rm -rf "$CCS"
```

### Sparse checkout (single skill, minimal download)

```bash
CCS="$(mktemp -d)"
git clone --filter=blob:none --sparse https://github.com/{{GITHUB_USER}}/claude-code-skills.git "$CCS"
git -C "$CCS" sparse-checkout set SKILL_NAME
cp -r "$CCS"/SKILL_NAME ~/.claude/skills/SKILL_NAME
rm -rf "$CCS"
```

### Install from individual repo

Each skill is also available as a standalone repository:

```bash
git clone https://github.com/{{GITHUB_USER}}/SKILL_NAME.git ~/.claude/skills/SKILL_NAME
```

See the table above for links to individual repos.

## Updating

```bash
cd /path/to/your/clone && git pull
# Then re-copy updated skills to ~/.claude/skills/
```

## Compatibility

These skills follow the **Agent Skills** standard — a `SKILL.md` file with YAML frontmatter. This format is recognized by:

- [Claude Code](https://docs.anthropic.com/en/docs/agents-and-tools/claude-code/overview) (Anthropic)
- [Cursor](https://www.cursor.com/)
- [Codex CLI](https://github.com/openai/codex) (OpenAI)
- [Gemini CLI](https://github.com/google-gemini/gemini-cli) (Google)

## License

[MIT](LICENSE)

---
*Last synced: {{LAST_UPDATED}}*
