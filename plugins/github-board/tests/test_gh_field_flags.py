"""Reserve gh api's typed field flag for numeric fields."""
import re

from gbtest import PLUGIN, SKILLS_DIR

# -F key=v, -Fkey=v, -F'key=v', -F "key=v", --field key=v, --field=key=v
FIELD_RE = re.compile(
    r"""(?<![\w-])(?:-F|--field)(?:=|\s*)\s*["']?([^\s="'=]+)=""")
ALLOWED = {"num", "number", "p", "milestone"}


def _keys(text):
    return FIELD_RE.findall(text)


def test_field_pattern_self_test():
    for line, key in (
        ("gh api x -F num=1", "num"),
        ("gh api x -Fnum=1", "num"),
        ("gh api x -F'num=1'", "num"),
        ('gh api x -F"num=1"', "num"),
        ("gh api x -F 'num=1'", "num"),
        ("gh api x --field num=1", "num"),
        ("gh api x --field=num=1", "num"),
        ('gh api x --field "num=1"', "num"),
    ):
        assert _keys(line) == [key], line
    for line in ("gh api x -f num=1", "gh api x --raw-field num=1", "gh api x -fnum=1"):
        assert _keys(line) == [], line


def test_typed_fields_use_only_numeric_keys():
    scripts = []
    keys = set()
    for root in (SKILLS_DIR, PLUGIN / "lib"):
        for script in root.rglob("*.sh"):
            scripts.append(script)
            found = set(_keys(script.read_text()))
            assert found <= ALLOWED, (script, found - ALLOWED)
            keys |= found
    # Positive control: a walk that finds nothing would pass vacuously.
    assert len(scripts) > 10, scripts
    assert keys and {"num", "milestone"} <= keys, keys


def test_link_repo_uses_no_typed_fields():
    assert "-F" not in (SKILLS_DIR / "create-board/scripts/link-repo.sh").read_text()
