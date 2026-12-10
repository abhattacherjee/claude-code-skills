---
name: author
description: "Was the skill-authoring skill. Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism. Use when: (1) creating a new skill from scratch, (2) optimizing an existing skill that exceeds 500 lines or has poor discoverability, (3) extracting inline code into scripts/ or reference material into references/, (4) designing orchestrator + sub-agent architectures for complex skills, (5) restructuring a skill directory into SKILL.md + scripts/ + references/ layout, (6) auditing skill cross-references for stale links. Covers: agent-first orchestration, parallel sub-agent design, script-first determinism, frontmatter rules, progressive disclosure, directory layout, description writing, and quality checklist."
metadata:
  version: 1.1.0
---

# Skill Authoring

> **Paths:** This skill's commands call its scripts by absolute path. Claude Code fills in this skill's directory before the text reaches you, so each command works from the project directory. In `references/` files, which get no such filling-in, `<SCRIPTS_DIR>` stands for this skill's scripts directory:
>
> ```text
> <SCRIPTS_DIR> = "${CLAUDE_SKILL_DIR}/scripts"
> ```
>
> Values you only know at run time are `<NAME>` placeholders: write the real value in their place.

**When you write a new skill, do the same, but never copy a path from this file.** Claude Code replaces the skill-directory variable everywhere in a SKILL.md, so any path you see here is already this skill's own absolute path. In the new skill's SKILL.md, call each script as: a double quote, a dollar sign, `{CLAUDE_SKILL_DIR}`, then `/scripts/<name>.sh` and a closing double quote, with no spaces between the parts. `${CLAUDE_SKILL_DIR}/references/skill-templates.md` (section "Script paths") describes the same text with an example. A bare `./scripts/<name>.sh` resolves against the user's project, not the skill, so it fails. A command may not read a shell variable that an earlier block set (each block may run in a fresh shell). The templates in `${CLAUDE_SKILL_DIR}/references/skill-templates.md` and `${CLAUDE_SKILL_DIR}/references/task-tracking-pattern.md`, and the example below, write that prefix as `<SKILL_SCRIPTS>`.

## Core Principles

1. **Decompose into agents** — break complex skills into an orchestrator + specialized
   sub-agents. Each sub-agent has a single focused responsibility. The orchestrator
   delegates, coordinates, and reports — it never does the work itself.
2. **Parallelize aggressively** — launch independent sub-agents in a SINGLE Task tool
   message. If 3 catalogs need processing, launch 3 agents simultaneously, not
   sequentially. Time savings compound: 3 parallel agents = ~1x latency, not 3x.
3. **Script-first for determinism** — if the skill's value can be captured in a
   deterministic script, write the script FIRST, then wrap SKILL.md around it. Scripts
   are testable, runnable outside Claude, and keep SKILL.md lean. Agents handle
   judgement; scripts handle procedure.
4. **Concise is key** — the context window is a shared resource. Only add what Claude
   doesn't already know: skip basic concepts, library purposes and general programming
   knowledge. Challenge each paragraph: "Does this justify its token cost?"
5. **Progressive disclosure** — SKILL.md is the overview; reference files load on-demand.
   Keep SKILL.md body under 500 lines.
6. **Match freedom to fragility** — text instructions for flexible tasks, exact scripts
   for fragile operations, specialized agents for judgement-heavy tasks.
7. **Track progress for long workflows** — skills with 3+ sequential phases must include
   a task manifest script. Use TaskCreate/TaskUpdate to give real-time progress visibility.
   Users should never wonder "what phase is it on?" during a 5-minute workflow.

## Frontmatter Rules

Supported fields: `name`, `description`, `metadata`, plus `model` (sub-agent skills) and `disable-model-invocation` (slash-command-only skills). `validate-skill.sh` rejects any other.

```yaml
---
name: kebab-case-name          # ≤64 chars, lowercase + hyphens, no "anthropic" or "claude"
description: "Third-person description. Use when: (1) ..., (2) ..."  # ≤1024 chars, single-line quoted
metadata:
  version: 1.0.0               # semver: patch=typos, minor=new content, major=breaking
---
```

**Do NOT include:** `author`, `date`, `tags`, `allowed-tools`, `category`, or
top-level `version` (use `metadata.version` instead). Use double-quoted single-line
strings for `description` — block scalars (`description: |`) cause VS Code linter errors.

**Name rules:** prefer the gerund form, which says what the skill does (`processing-pdfs`,
`analyzing-spreadsheets`); a noun phrase (`pdf-processing`) is fine. Avoid vague names
(`helper`, `utils`, `tools`). `validate-skill.sh` fails a name over 64 characters or one
that contains `anthropic` or `claude`.

**Description rules:**
- Write in **third person** ("Processes files..." not "I help you..." or "You can...")
- Include **both** what it does AND when to use it
- Add numbered trigger conditions: `Use when: (1) ..., (2) ..., (3) ...`
- Include specific symptoms, error messages, framework names
- Claude uses this to choose from 100+ skills — be specific enough to win selection

## Directory Layout

```
your-skill/
├── SKILL.md              # Required — decision workflow, when-to-use, key rules
├── scripts/              # Optional — executable automation
│   ├── extract.sh        # Pre-processing: deterministic data extraction
│   └── apply-fixes.sh    # Post-processing: apply agent results
└── references/           # Optional — lookup material loaded on-demand
    ├── field-tables.md   # Tables, matrices, lookup data
    └── examples.md       # Code examples, past case studies

# Agent definitions live alongside other agents (not inside the skill):
.claude/agents/
├── your-orchestrator.md       # Pure orchestrator — delegates everything
├── your-sub-agent-a.md        # Focused specialist (NOT user-invocable)
└── your-sub-agent-b.md        # Focused specialist (NOT user-invocable)
```

### What Goes Where

| Content Type | Location | Why |
|---|---|---|
| Decision workflow | SKILL.md | Always loaded — guides what to do |
| Trigger conditions | SKILL.md | Must be visible for skill activation |
| Quick-reference commands | SKILL.md | Frequently needed during use |
| Agent orchestration pattern | SKILL.md | Defines how agents coordinate |
| Agent definitions | `.claude/agents/` | Reusable across skills, standard location |
| Lookup tables, field refs | references/ | Consulted occasionally, not always |
| Code examples, case studies | references/ | Large blocks that dilute SKILL.md |
| Executable procedures | scripts/ | Predictable, testable, reusable |

### Reference Rules
- **One level deep** from SKILL.md — no references linking to other references. Claude may
  preview a file it reaches through another reference with `head -100` instead of reading
  all of it, so anything past that is missed.
- **Descriptive filenames** — `api-field-reference.md` not `ref1.md`
- Files over 100 lines start with a `## Contents` list, so a partial read still shows the scope
- `validate-skill.sh` fails a `.md` file that SKILL.md does not name (and no script reads),
  and a file over 100 lines with no `## Contents` heading in its first 30 lines

## Script Extraction

**Default: extract a script.** Only skip if the skill is purely decision guidance
with no deterministic steps.

Extract into `scripts/` when ANY apply:
- The skill checks, validates, or detects something (staleness, sync, coverage)
- The code handles error conditions (missing deps, wrong directory, invalid args)
- The same code block appears in multiple skills
- The script composes with other scripts or CI/hooks
- Users may run it standalone outside the skill context

**Script requirements:**
- Always support `--help` / `-h` with usage examples
- Validate inputs before operating (check files exist, directories writable)
- Use meaningful exit codes (0 = success, 1 = error, 2 = usage)
- **Justify every constant** — a timeout, retry count or limit gets a comment saying why
  that value. Nobody can tune `TIMEOUT=47` if nobody wrote down where 47 came from
- Include a `--fix` mode where applicable (detect + auto-remediate)
- Make executable: `chmod +x scripts/*.sh`
- Use `#!/usr/bin/env bash` shebang (portable)
- **Choose `set` flags by script purpose:** `set -euo pipefail` for **validation**
  scripts; `set -eu` (without pipefail) for **context-gathering** scripts, whose
  `head`-terminated pipes and zero-count `grep -c` would otherwise abort them. Under `set -e`,
  `((var++))` with var=0 aborts the script (use `VAR=$((VAR + 1))`), and a `while read` loop
  at the end of a pipe runs in a subshell, so its variables are lost (use a `for` loop or `< file`)

**After writing the script, slim SKILL.md:**
- Replace procedural prose with a Quick Check section pointing to the script
- Keep SKILL.md focused on when/why/context, not how (the script handles that)
- Move lookup tables (field mappings, inventories) into the script or references/

**Reference from SKILL.md:**
````markdown
## Quick Check
```bash
<SKILL_SCRIPTS>/validate.sh /tmp/data.json           # Report only
<SKILL_SCRIPTS>/validate.sh /tmp/data.json --fix     # Auto-remediate
<SKILL_SCRIPTS>/validate.sh --help                   # Usage
```
````

## Agent & Orchestration Design

**Default: decompose into agents.** Only skip if the skill is a single-step check or
pure decision guidance. Every skill with 2+ independent subtasks should use parallel agents.

### When to Use Agents

| Signal | Agent Approach | Teams? |
|--------|---------------|--------|
| Task has 2+ independent subtasks | Parallel sub-agents for each | No |
| Task requires web search, content reading, or AI judgement | Dedicated agent per domain | No |
| Task processes N items of the same type | Fan-out: one agent per item (or per batch) | No |
| Task has sequential phases with parallel work within | Orchestrator coordinates phase gates | Maybe |
| Task is a single deterministic check | **No agent** — use a script instead | No |
| Multi-phase workflow with inter-agent feedback | Named teammates via TeamCreate | **Yes** |

### Orchestrator Pattern

The **pure orchestrator** pattern is the gold standard for complex skills:

```
Orchestrator (coordinates, decides, reports)
├── Sub-agent A (focused task 1) ─── launched in parallel ──┐
├── Sub-agent B (focused task 2) ─── launched in parallel ──┤ SINGLE message
├── Sub-agent C (focused task 3) ─── launched in parallel ──┘
└── Script (deterministic pre/post-processing)
```

**Orchestrator rules:**
- **Pure delegation** — the orchestrator NEVER does the work itself. It launches agents,
  collects results, makes phase-gate decisions, and generates the final report.
- **Parallel by default** — launch all independent agents in a SINGLE Task tool message.
  Only sequence agents when one depends on another's output.
- **Progress reporting** — output status updates between tool calls so the user is never
  left wondering what's happening.

### MCP Tool Constraint (CRITICAL for skills using MCP servers)

**Agent Teams teammates and sub-agents CANNOT call MCP tools.** MCP server connections
and tool permissions are session-scoped — they don't propagate to tmux panes or child
agent sessions. When a teammate calls an MCP tool, it shows "Permission request sent to
team leader" and deadlocks — the lead has no mechanism to approve.

**"Lead Reads, Agents Analyze" pattern:**
1. The orchestrator/lead reads ALL MCP content in Phase 1 (it has the permissions)
2. File contents are passed as TEXT in agent prompts — agents analyze text, not MCP resources
3. Agents must NOT call any `mcp__*` or `ReadMcpResourceTool` tools

This applies to ALL MCP servers (Figma, Sentry, Railway, etc.) and both Agent Teams
teammates and non-team sub-agents (`Agent` tool calls). Always design skills that use
MCP data with this constraint in mind.

### Sub-Agent Design

Each sub-agent should be **maximally specialized**:

- **Single responsibility** — one agent per focused task (e.g., "validate curated catalog
  URLs" not "validate all URLs across all catalogs")
- **Self-contained prompt** — include all context the agent needs in its Task prompt.
  Don't rely on the agent inferring context from the conversation.
- **Structured output** — define the exact JSON/report format the agent should return.
  The orchestrator parses this to make decisions.
- **Appropriate model** — use `haiku` for fast/simple tasks (data extraction, formatting),
  `sonnet` for moderate judgement (code review, validation), `opus` only when deep
  reasoning is essential.

### Parallelization Patterns

**Fan-out by item** — one agent per catalog, per PR, per test folder:
```
# 3 catalogs → 3 parallel agents (SINGLE message)
Task(agent=general-purpose, prompt="Validate curated catalog URLs...")
Task(agent=general-purpose, prompt="Validate google-places catalog URLs...")
Task(agent=general-purpose, prompt="Validate experiences catalog URLs...")
```

**Fan-out by concern** — one agent per review dimension:
```
# 3 review concerns → 3 parallel agents (SINGLE message)
Task(agent=code-reviewer, prompt="Review for bugs/correctness...")
Task(agent=code-reviewer, prompt="Review for simplicity/DRY...")
Task(agent=code-reviewer, prompt="Review for project conventions...")
```

**Phased parallelism** — sequential phases, parallel within each:
```
Phase 1: Script extracts data (deterministic)
Phase 2: 3 parallel agents process data (judgement)
Phase 3: Script applies fixes (deterministic)
Phase 4: 1 agent validates results (judgement)
```

### Agent + Script Composition

The most powerful pattern combines both:
- **Scripts** handle deterministic pre-processing (extraction, transformation, validation)
- **Agents** handle judgement-heavy work (content verification, research, code review)
- **Scripts** handle deterministic post-processing (applying fixes, generating reports)

Example flow: `extract-urls.sh` → 3 parallel verification agents → `apply-fixes.sh`

### Agent Teams Orchestration

See [`${CLAUDE_SKILL_DIR}/references/agent-teams.md`](references/agent-teams.md): teams vs sub-agents, the team pattern, conditional team usage, and the teams variant of the complex template.

### Defining Agent Files

For skills that spawn agents, create `.claude/agents/<agent-name>.md`:

```markdown
---
name: agent-name
description: "Single-purpose description. NOT user-invocable — spawned by <orchestrator>."
model: sonnet  # or haiku for simple tasks
---

You are a **<Role Name>**. Your mission is to <focused task>.

## Input (provided by orchestrator)
[What the orchestrator passes in the Task prompt]

## Output Format
[Exact JSON/report structure to return]

## Workflow
[Step-by-step procedure]
```

**Agent registration:** If the skill uses an orchestrator, include a Sub-Agent Registry
table in the orchestrator's agent file listing all sub-agents, their concurrency model
(parallel/sequential), purpose, and model tier.

## Progress Tracking for Long-Running Workflows

Skills with 3+ sequential phases or workflows lasting >2 minutes should include a
**task manifest** — a script that defines the exact TaskCreate checklist for each workflow
the skill supports.

### When to Add Task Tracking

| Signal | Required? |
|--------|-----------|
| 3+ sequential phases | **Yes** — users need visibility |
| Multiple workflows/subcommands | **Yes** — each workflow gets its own manifest |
| Single-phase script | **No** — overkill |
| Pure decision guidance (no execution) | **No** — nothing to track |

### Task Manifest Script Pattern

Every skill with tracking should include `scripts/task-manifest.sh` — a bash `case`
statement that emits a JSON array of tasks per workflow. Each task has `subject`,
`activeForm`, and `description` fields matching TaskCreate parameters.

See **[`${CLAUDE_SKILL_DIR}/references/task-tracking-pattern.md`](references/task-tracking-pattern.md)** for
the full script template with examples.

**Key rules:**
- Each workflow is a `case` branch emitting a JSON array
- `--list` returns machine-readable workflow names; `--help` shows usage
- SKILL.md includes a "Progress Tracking (MANDATORY)" section with the task table
- Mark tasks `in_progress` before starting, `completed` after, `deleted` on abort

### Generating a Task Manifest for a New Skill

```bash
"${CLAUDE_SKILL_DIR}/scripts/generate-task-manifest.sh" \
  --skill-dir /path/to/my-skill \
  --workflows "full-audit:5,quick-check:2"
```

## Creating a New Skill — Workflow

1. **Check existing skills** — search project + user-level directories
2. **Decide**: create new vs update existing (see decision table below)
3. **Write evaluations first** — before the docs, write at least three scenarios the skill
   must handle and run each without the skill. What Claude gets wrong is the baseline the
   skill must beat; write only what closes those gaps
4. **Evaluate decomposition** — can this be split into parallel agents? (see below)
5. **Evaluate script-first** — can deterministic parts be captured in scripts? (see below)
6. **Evaluate progress tracking** — does the skill have 3+ phases? (see below)
7. **Write agents** (if applicable) — orchestrator + sub-agent definitions
8. **Write scripts** (if applicable) — with `--help`, error handling, exit codes
9. **Write task manifest** (if applicable) — `scripts/task-manifest.sh` for each workflow
10. **Write SKILL.md** — frontmatter + body; reference agents, scripts, and task manifest
11. **Extract references/** — if lookup material exceeds ~30 lines
12. **Validate** — run [`${CLAUDE_SKILL_DIR}/references/quality-checklist.md`](references/quality-checklist.md)
13. **Dry-run test** — run scripts against real project data (see below)
14. **Version** — start at `1.0.0`

### Decomposition Evaluation (Step 4)

Ask: "Can this task be split into independent subtasks that run in parallel?"

| Answer | Approach | Example |
|--------|----------|---------|
| **Yes — N independent items** | Fan-out: one agent per item, orchestrator collects | `catalog-url-validator`: 3 parallel agents, one per catalog |
| **Yes — N independent concerns** | Fan-out by concern: one agent per dimension | `pr-review-toolkit`: parallel reviewers for code, tests, errors, types |
| **Partially — phases with parallel steps** | Phased: script → parallel agents → script | `catalog-maintainer`: backup → fetch → enrich → validate → embed |
| **No — single sequential task** | No orchestrator needed; single agent or script | `catalog-embedding-sync`: one script checks all |

### Script-First Evaluation (Step 5)

Ask: "Can the skill's core action be expressed as a deterministic check or procedure?"

| Answer | Approach | Example |
|--------|----------|---------|
| **Yes — fully deterministic** | Write script first, SKILL.md is thin wrapper | `catalog-embedding-sync`: script checks timestamps + counts |
| **Mostly — with some judgement** | Script handles the deterministic parts, agents handle judgement | `catalog-url-validator`: script extracts URLs, agents verify content |
| **No — primarily decision guidance** | Prose-first SKILL.md, no script needed | `catalog-field-lifecycle`: decision tree for field preservation |

**Why script-first wins:** A 140-line script replaces ~60 lines of prose in SKILL.md while being
testable, runnable standalone, and composable with CI/hooks. The SKILL.md drops from "explain
everything" to "explain when/why + point to script".

### Progress Tracking Evaluation (Step 6)

Ask: "Does this skill have 3+ sequential phases or take >2 minutes?"

| Answer | Approach | Example |
|--------|----------|---------|
| **Yes — 3+ phases** | Add `scripts/task-manifest.sh` with one entry per phase | `review-dependabot-prs`: 8 tasks across triage→apply→test→deploy |
| **Yes — multiple workflows** | Add one `case` branch per workflow | `triage-issues` (github-board plugin): full-audit (5 tasks) + quick-check (2 tasks) |
| **No — 1-2 fast phases** | Skip task manifest — no tracking needed | `catalog-embedding-sync`: single script, <30 seconds |

### Dry-Run Testing (Step 13)

**Every skill with scripts MUST be dry-run tested against real project data before release.**
Scripts that look correct often fail due to: regex format mismatches, `grep` pipe chains
where `head` causes SIGPIPE, `find` including coverage/build artifacts, and classification
heuristics that misfire on edge cases.

**Procedure:**
1. Run each script with human-readable output (no `--json`), scan for zero counts,
   unexpected items, misclassified entries, empty sections
2. Run with `--json` — verify field values match human-readable output
3. Test with 2-3 varied inputs (different formats, different project areas)
4. Fix and re-test — bugs cluster (one broken heuristic often means others are too)

**Common catches:** `grep -rlq ... | head -1` always exits 0 on empty `-q` output;
`find` without `-not -path "*/coverage/*"` includes test artifacts; regex assumes one
heading format but project uses another (e.g., `### Sub-Task` vs `### AC1:`).

### Create vs Update Decision

| Found | Action |
|---|---|
| Nothing related | Create new |
| Same trigger + same fix | Update existing (minor version bump) |
| Same trigger, different root cause | Create new, add `See Also` links both ways |
| Same domain, different trigger | Update existing with new variant subsection |
| Stale or wrong | Deprecate in Notes, create replacement |

## Skill Template

See [`${CLAUDE_SKILL_DIR}/references/skill-templates.md`](references/skill-templates.md) for the simple (script-only) and complex (orchestrator + parallel agents + scripts + task tracking) templates.

## Quality Checklist

Before you publish, go through [`${CLAUDE_SKILL_DIR}/references/quality-checklist.md`](references/quality-checklist.md): decomposition and agents, scripts, progress tracking, teams, frontmatter, structure, cross-references and testing, with commands that check them.

## Anti-Patterns

Not covered by the rules above:

- **Too many options** — provide a default with escape hatch, not 5 alternatives.
- **Time-sensitive info** — "After August 2025, use X" becomes stale. Use "Current method" / "Legacy" sections.
- **Inconsistent terminology** — pick one term ("endpoint" not alternating "URL/route/path").
- **Incomplete CLI templates in agents** — when agents create GitHub artifacts (`gh issue
  create`, `gh pr create`), include ALL metadata flags (`--label`, `--assignee`,
  `--milestone`) explicitly in the template. Agents improvise missing fields with
  plausible-but-wrong values (e.g., `dependencies` label instead of project's `dependabot`
  label). Include a selection guide for dynamic fields like priority labels.
- **Using teams for one-shot parallel work** — teams add overhead (shared task list, message
  routing). For independent fan-out tasks, sub-agents are faster and cheaper.

## Optimizing Existing Skills

When a skill exceeds 500 lines, has poor structure, or runs slowly:

1. **Audit for parallelization** — identify independent subtasks that could be agents
2. **Decompose monolithic agents** — split "does everything" agents into focused specialists
3. **Extract scripts/** — move deterministic procedures out of agent prompts
4. **Extract references/** — move lookup tables and code examples
5. **Replace inline content** with links:
   For `See … for the full lookup table.`, use a bold link. Its text is a code span containing a dollar sign, `{CLAUDE_SKILL_DIR}`, then `/references/your-file.md`, with no spaces between the parts. Keep the target relative as `(references/your-file.md)`. <!-- skill-paths: literal -->
6. **Validate cross-references** — grep for `references/` and `scripts/` links, verify all exist
7. **Fix stale cross-references** — search for skill names that no longer exist
8. **Bump version** — minor for content reorganization, major for agent architecture changes

## See Also
- `skill-kit:extract` — when to extract knowledge into skills (the WHY/WHEN)
- `skill-kit:publish` — package and distribute skills as plugins (the container)
- Anthropic docs: [Skill authoring best practices](https://platform.claude.com/docs/en/agents-and-tools/agent-skills/best-practices)
- GitHub: [skill-kit](https://github.com/abhattacherjee/claude-code-skills/tree/main/plugins/skill-kit) — install instructions, changelog, and releases
