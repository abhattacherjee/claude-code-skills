"""Reserve gh api's typed field flag for numeric fields."""
import re

from gbtest import PLUGIN, SKILLS_DIR


def test_typed_fields_use_only_numeric_keys():
    allowed = {"num", "number", "p", "milestone"}
    for root in (SKILLS_DIR, PLUGIN / "lib"):
        for script in root.rglob("*.sh"):
            keys = re.findall(r"""(?<!\S)-F\s+["']?([^\s=]+)=""", script.read_text())
            assert set(keys) <= allowed, (script, set(keys) - allowed)


def test_link_repo_uses_no_typed_fields():
    assert "-F" not in (SKILLS_DIR / "create-board/scripts/link-repo.sh").read_text()
