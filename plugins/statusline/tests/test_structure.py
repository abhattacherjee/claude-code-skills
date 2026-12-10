"""Structure of the statusline plugin (#158): three skills, new names only, plugin-relative paths."""
import json
import re
import subprocess
from pathlib import Path
from typing import Optional

import pytest

PLUGIN = Path(__file__).resolve().parent.parent
SKILLS = {"install", "create", "context-bar"}
# context-bar keeps its name, so only the other two old skill names and the two old
# plugin names count as old.
OLD = ["install-statusline", "custom-statusline", "statusline-creator"]
BARE = {n: re.compile(r"(?<![\w/.-])" + re.escape(n) + r"(?![\w.-])") for n in OLD}
SLASH = {n: re.compile(r"(?:^|[\s(`'\"])/" + re.escape(n) + r"(?![\w/.-])") for n in OLD}
FENCE = re.compile(r"^```(?:bash|sh|shell)?\n(.*?)^```", re.M | re.S)
SEMVER = re.compile(r"^\d+\.\d+\.\d+$")


def _frontmatter(path: Path) -> str:
    m = re.match(r"---\n(.*?)\n---\n", path.read_text(), re.S)
    assert m, f"{path}: no frontmatter"
    return m.group(1)


def _field(path: Path, field: str):
    m = re.search(rf"^{field}:\s*(.+?)\s*$", _frontmatter(path), re.M)
    return m.group(1).strip('"') if m else None


def _skill_docs():
    return sorted(p for p in (PLUGIN / "skills").rglob("*.md") if p.name != "CHANGELOG.md")


def _top_changelog_version(text: str) -> Optional[str]:
    heading = re.search(r"^## \[(\d+\.\d+\.\d+)\]", text, re.M)
    return heading.group(1) if heading else None


def _version_problem(version: str, changelog_text: str) -> Optional[str]:
    if not SEMVER.fullmatch(version):
        return f"Plugin version {version!r} must use MAJOR.MINOR.PATCH format"
    changelog_version = _top_changelog_version(changelog_text)
    if version != changelog_version:
        return f"Plugin version {version!r} differs from changelog version {changelog_version!r}"
    return None


@pytest.mark.parametrize("changelog_text,expected", [
    ("## [Unreleased]\n\n## [1.0.4] - 2026-01-01\n", "1.0.4"),
    ("## [1.0.3] - x\n## [1.0.2]\n", "1.0.3"),
    ("# Changelog\n", None),
])
def test_top_changelog_version(changelog_text, expected):
    assert _top_changelog_version(changelog_text) == expected


@pytest.mark.parametrize("version,changelog_text,has_problem", [
    ("1.0.4", "## [1.0.3]\n", True),
    ("1.0", "## [1.0]\n", True),
    ("1.0.3", "## [1.0.3]\n", False),
    ("1.0.3", "# Changelog\n", True),
])
def test_version_problem(version, changelog_text, has_problem):
    problem = _version_problem(version, changelog_text)
    if has_problem:
        assert problem
    else:
        assert problem is None


def test_plugin_manifest():
    data = json.loads((PLUGIN / ".claude-plugin" / "plugin.json").read_text())
    assert data["name"] == "statusline"
    problem = _version_problem(data["version"], (PLUGIN / "CHANGELOG.md").read_text())
    assert problem is None, problem


def test_exactly_the_three_skills():
    assert {p.name for p in (PLUGIN / "skills").iterdir() if p.is_dir()} == SKILLS


@pytest.mark.parametrize("skill", sorted(SKILLS))
def test_skill_name_matches_directory_and_version(skill):
    path = PLUGIN / "skills" / skill / "SKILL.md"
    assert _field(path, "name") == skill
    fm = _frontmatter(path)
    version = re.search(r"^metadata:\n\s+version:\s*(\S+)\s*$", fm, re.M)
    assert version, f"{path}: missing metadata version"
    assert SEMVER.fullmatch(version.group(1)), f"{path}: invalid version {version.group(1)!r}"


@pytest.mark.parametrize("skill,old", [("install", "install-statusline"),
                                       ("create", "statusline-creator")])
def test_description_still_names_the_old_skill(skill, old):
    assert old in _field(PLUGIN / "skills" / skill / "SKILL.md", "description")


def test_no_home_skills_paths_in_the_plugin():
    bad = []
    for p in sorted(PLUGIN.rglob("*")):
        if p.is_file() and "tests" not in p.relative_to(PLUGIN).parts and p.suffix in (".md", ".sh", ".py"):
            for i, line in enumerate(p.read_text().splitlines(), 1):
                if ".claude/skills/" in line:
                    bad.append(f"{p.relative_to(PLUGIN)}:{i}")
    assert bad == []


def test_every_script_reference_in_a_skill_doc_spells_the_full_skill_dir_path():
    bad = []
    for md in _skill_docs():
        for block in FENCE.findall(md.read_text()):
            for line in block.splitlines():
                for m in re.finditer(r"\S*scripts/[\w.-]+\.(?:sh|py)", line):
                    if not m.group(0).lstrip("\"'").startswith("${CLAUDE_SKILL_DIR}/scripts/"):
                        bad.append(f"{md.relative_to(PLUGIN)}: {line.strip()}")
    assert bad == []


def test_no_shell_variable_is_set_in_one_block_and_used_in_another():
    # The Bash tool keeps no state between calls, so each fenced block in a SKILL.md stands
    # alone. references/item-recipes.md is exempt: its snippets are pasted into one script.
    bad = []
    for md in sorted((PLUGIN / "skills").glob("*/SKILL.md")):
        blocks = FENCE.findall(md.read_text())
        for i, block in enumerate(blocks):
            for var in re.findall(r"^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)=", block, re.M):
                for j, other in enumerate(blocks):
                    if j != i and re.search(r"\$\{?" + var + r"\b", other) and not re.search(
                            r"^\s*(?:export\s+)?" + var + "=", other, re.M):
                        bad.append(f"{md.relative_to(PLUGIN)}: {var}")
    assert bad == []


def test_every_script_a_skill_doc_names_exists():
    for md in _skill_docs():
        skill_dir = md.parent if md.name == "SKILL.md" else md.parent.parent
        for rel in re.findall(r"\$\{CLAUDE_SKILL_DIR\}/(scripts/[\w.-]+)", md.read_text()):
            assert (skill_dir / rel).is_file(), f"{md}: {rel} missing"


def _allowed(line: str) -> bool:
    # Trigger phrases live in description:; "was …" notes name the old name on purpose.
    return line.startswith(("description:", "name:")) or re.search(r"\bwas\b", line) is not None


def _hits(paths):
    out = []
    for p in paths:
        for i, line in enumerate(p.read_text().splitlines(), 1):
            if _allowed(line):
                continue
            for n in OLD:
                if BARE[n].search(line) or SLASH[n].search(line):
                    out.append(f"{p.relative_to(PLUGIN)}:{i}: {n}")
    return out


def test_no_old_name_in_skill_docs_or_scripts():
    scripts = [p for p in (PLUGIN / "skills").rglob("*") if p.suffix in (".sh", ".py")]
    assert _hits(_skill_docs() + sorted(scripts)) == []


def test_context_bar_ships_no_statusline_script_of_its_own():
    assert not list((PLUGIN / "skills" / "context-bar").rglob("statusline-command.sh"))


def test_install_ships_the_three_tier_statusline():
    ref = PLUGIN / "skills" / "install" / "references" / "statusline-command.sh"
    assert "3-tier adaptive" in ref.read_text()


REPO = PLUGIN.parent.parent
OLD_PLUGINS = ["context-bar", "custom-statusline", "statusline-creator"]


def _market():
    return {r["name"]: r for r in json.loads(
        (REPO / ".claude-plugin" / "marketplace.json").read_text())["plugins"]}


def test_marketplace_lists_the_plugin():
    row = _market()["statusline"]
    plugin = json.loads((PLUGIN / ".claude-plugin" / "plugin.json").read_text())
    assert row["source"] == "./plugins/statusline"
    assert row["version"] == plugin["version"]
    assert row["description"] == plugin["description"]


@pytest.mark.parametrize("old", OLD_PLUGINS)
def test_old_plugins_are_removed(old):
    # The three old plugins were removed in v4.0.0 (#198).
    assert old not in _market()
    assert not (REPO / "plugins" / old).exists()


def _readme_row(name):
    rows = [line for line in (REPO / "README.md").read_text().splitlines()
            if line.startswith(f"| [{name}](./plugins/{name}/)")]
    assert len(rows) == 1, name
    return [c.strip() for c in rows[0].strip("|").split("|")]


def test_readme_catalogue_row_counts_match_the_plugin():
    cells = _readme_row("statusline")
    skills = [p for p in (PLUGIN / "skills").iterdir() if (p / "SKILL.md").is_file()]
    plugin = json.loads((PLUGIN / ".claude-plugin" / "plugin.json").read_text())
    assert cells[1:4] == [plugin["version"], str(len(skills)), "0"]


@pytest.mark.parametrize("old", OLD_PLUGINS)
def test_readme_has_no_row_for_the_old_plugins(old):
    assert f"(./plugins/{old}/)" not in (REPO / "README.md").read_text()


def test_plugin_readme_counts_match():
    text = (PLUGIN / "README.md").read_text()
    n = len([p for p in (PLUGIN / "skills").iterdir() if (p / "SKILL.md").is_file()])
    assert f"**{n}** skills" in text


def test_create_doc_item_count_matches_the_generator():
    # SKILL.md sends the reader to --list for the item table (#210), so --list must print
    # every item the generator accepts, and the counts in the docs must match it.
    text = (PLUGIN / "skills" / "create" / "SKILL.md").read_text()
    script = PLUGIN / "skills" / "create" / "scripts" / "generate-statusline.sh"
    listed = subprocess.run(["bash", str(script), "--list"], capture_output=True, text=True, check=True).stdout
    rows = re.findall(r"^  ([a-z0-9-]+) {2,}\S", listed, re.M)
    m = re.search(r"\n    (model\|model-full\|.*?)\) ;;", script.read_text(), re.S)
    valid = set(re.split(r"[|\\\s]+", m.group(1))) - {""}
    assert len(rows) == len(valid) == 20 and set(rows) == valid
    assert "## Available Items (20 composable blocks)" in text
    assert "20 composable items" in json.loads((PLUGIN / ".claude-plugin" / "plugin.json").read_text())["description"]
