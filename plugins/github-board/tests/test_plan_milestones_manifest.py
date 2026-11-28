"""task-manifest.sh: the usage text's task counts match the JSON and the SKILL.md table."""
import json
import re
import subprocess

import pytest

from gbtest import SKILLS_DIR


SKILL = SKILLS_DIR / "plan-milestones"
MANIFEST = SKILL / "scripts" / "task-manifest.sh"


def manifest(*args):
    return subprocess.run(["bash", str(MANIFEST), *args], capture_output=True, text=True, timeout=30)


def tasks(workflow):
    result = manifest(workflow)
    assert result.returncode == 0, result.stderr
    parsed = json.loads(result.stdout)
    assert isinstance(parsed, list)
    assert all({"subject", "activeForm", "description"} <= set(task) for task in parsed)
    return parsed


def test_usage_counts_equal_json_lengths():
    usage = manifest("--help").stdout
    counts = [int(n) for n in re.findall(r"\((\d+) tasks\)", usage)]
    assert counts == [len(tasks("refocus")), len(tasks("audit-only"))]


@pytest.mark.parametrize("workflow", ["refocus", "audit-only"])
def test_release_focus_task_follows_gather(workflow):
    found = tasks(workflow)
    assert [t["subject"] for t in found[:3]] == [
        "Check closed issues against their releases", "Gather milestone + issue state",
        "Cut the current release"]
    assert "--release" in found[1]["description"]


def test_refocus_ends_with_the_handoff():
    last = tasks("refocus")[-1]
    assert last["subject"] == "Hand off to plan-week and release"
    assert "/release" in last["description"]


def test_skill_md_table_has_one_row_per_refocus_task():
    text = (SKILL / "SKILL.md").read_text()
    table = text.split("## Progress Tracking", 1)[1].split("## Workflow", 1)[0]
    rows = re.findall(r"^\| (\d+) \|", table, re.M)
    assert rows == [str(n) for n in range(len(tasks("refocus")))]
