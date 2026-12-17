# Namespaced Plugin References Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans and the requested cx lane for self-contained changes.

**Goal:** Warn plugin authors when skill instructions call plugins outside their marketplace.

**Architecture:** Find the nearest marketplace above the plugin directory. Read its plugin names once with jq and reuse the validator's warning output. Recognize dispatch arguments, skill calls, and the Agent/Type table form in the historical regression.

**Tech Stack:** Bash, jq, awk and the existing shell tests.

**Spec:** GitHub issue abhattacherjee/claude-code-skills#64, four criteria in the run ledger.

## Global Constraints

- Preserve Bash 3 compatibility and the byte-identical skill-kit publish copy.
- Report each unmatched location as `WARN` with the plugin-relative file, line and identifier. Keep the warning even when the skill documents an external dependency.
- Scan the current marketplace list. It contains nine entries.
- Use the exact historical agent table from a87d3c2, retrieved before implementation.
- Use warnings for these forms. Markdown prose has no structured marker for a required dispatch without a fallback. Do not infer validator errors from a nearby MANDATORY heading, which can belong to a different step.

## Review Focus

- Standalone plugins still validate without a marketplace. A malformed marketplace must produce one clear diagnostic, not disappear into an empty membership list.
- A marketplace lookup must use exact namespace membership, never substring matching or a same-named skill in another plugin.
- Two references on one line, quoted values and multiple matching lines produce complete, accurate warnings.
- A bare namespaced identifier in unrelated prose or a table without Agent and Type columns must not be treated as a call.
- Test that the publish copy resolves the marketplace from the target plugin, independent of where the executable lives.

## Failure Modes

- Fail-open paths. Verify the historical table fails the warning assertion before implementation. Check malformed and missing marketplace behavior.
- Exit codes. Unresolved namespaces still exit 0 on an otherwise valid plugin. Existing broken plugin checks still fail.
- Date boundaries. No dates used.
- Doc counts. Count marketplace entries and validated plugin directories during the audit.
- Broken Markdown. Read the edited dependency note and surrounding table. Run the existing skill validator.
- Unrelated changes. Limit edits to validator, mirror, tests and dependency caveats found during the sweep.
- Inputs. The target plugin's `SKILL.md` files and nearest `.claude-plugin/marketplace.json` supply references and names. Cover missing marketplace and enforce the existing mirror comparison.
- Bypass routes. A checker that only recognizes literal calls misses the historical Agent/Type table. Assert the exact warned identifier and line from the fixture.
- Principles. Boundary discipline keeps marketplace parsing at validator input. Test behavior not implementation drives fixtures via the public CLI and asserts output and status.

### Task 1: Add warnings and regression coverage

Delegate: codex — bounded validator, byte-identical copy and command-line tests.

**Files:** `scripts/validate-plugin.sh`, `plugins/skill-kit/skills/publish/scripts/validate-plugin.sh`, `scripts/test-validate-plugin.sh`, and a local test fixture under `scripts/` if needed.

**Interfaces:** `scripts/validate-plugin.sh <plugin-directory>` emits a `WARN` per unmatched reference location with file, 1-based line and identifier.

- [ ] Add the fixture using the exact Phase 2 table at lines 163–168 of `plugins/spec-review/skills/spec-review/SKILL.md` from a87d3c2. Assert a warning for `feature-dev:code-explorer` at its fixture line.
- [ ] Add explicit dispatch and skill-call fixtures covering the Review Focus cases. Run `./scripts/test-validate-plugin.sh` and verify the new warning assertions fail.
- [ ] Extend section 8 of the validator using Bash, jq and awk. Update its help and mirror the script.
- [ ] Run `./scripts/test-validate-plugin.sh`. Expect exit 0 and a passing mirror check.

### Task 2: Audit published skills

Delegate: codex — bounded documentation edit if the audit finds a missing caveat.

**Files:** Edit only skill entry points the sweep shows need a caveat.

**Interfaces:** Read the plugin list from `.claude-plugin/marketplace.json`. Audit the validator warnings and existing caveats.

- [ ] Run the validator for all local marketplace entries and record counts and unique unresolved namespaces.
- [ ] Verify that the existing feature-dev fallbacks and the optional external skill notes in spec implement cover each warning. Add a caveat or remove the dependency wherever the warning has no corresponding caveat.
- [ ] Re-run the audit and `./scripts/commit-preflight.sh`. Record expected external warnings and all exit results.
