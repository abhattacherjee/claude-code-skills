"""Lint for the usual spellings of gh's typed field flag (-F, --field). Not a shell parser.

The real guard is the digit check each script runs before every -F. The checks added for #378
(sync-workflows, board-move, apply-plan, release-reconcile, apply-promotions) each have a
behaviour test. The older checks in inspect-template, find-promotable and board-move's
--project and issue number are not tested here.

Known blind spots:
- Values with quoted spaces, or a single-quoted "$var": the value check sees only the first word.
- A flag split by a line continuation inside the flag name.
- Python files: they are not scanned.

A quoted flag name, such as '-F' num=1 or "--field" num=1, is matched (#400).
"""
import re

from gbtest import PLUGIN, SKILLS_DIR

# -F key=v, -Fkey=v, -F'key=v', -F "key=v", --field key=v, --field=key=v, and a quoted
# flag name: '-F' key=v, "--field" key=v
FIELD_RE = re.compile(
    r"""(?<![\w-])["']?(?:-F|--field)["']?(?:=|\s*)\s*["']?([^\s="'=]+)=([^\s)|;&]*)""")
ALLOWED = {"num", "number", "p", "milestone"}
# A value is all digits or one shell variable expansion, quoted or not.
VALUE_RE = re.compile(r"""^["']?(?:\d+|\$\w+|\$\{\w+\})["']?$""")


def _join(text):
    # Shell line continuations: backslash, newline, leading blanks -> one space.
    return re.sub(r"\\\n\s*", " ", text)


def _pairs(text):
    return FIELD_RE.findall(_join(text))


def _keys(text):
    return [k for k, _ in _pairs(text)]


def _bad_values(text):
    # Comment lines only document usage (e.g. "-F milestone=<number>"); they never run.
    code = re.sub(r"(?m)^\s*#.*$", "", _join(text))
    return [(k, v) for k, v in _pairs(code) if not VALUE_RE.match(v)]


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
    for line in ("gh api x --field \\\n   login=$X", "gh api x -F \\\n login=1"):
        assert _keys(line) == ["login"], line
    for line in ("gh api x -F milestone=true", "gh api x -F num=@x"):
        assert _bad_values(line), line
    for line in ('gh api x -F num="$num"', 'gh api x -F p="$PROJECT"', "gh api x -F n=$NUMBER",
                 'gh api x -F n="${num}"', "gh api x -F num=12", "gh api x -F 'num=1'"):
        assert not _bad_values(line), line
    for line in ("gh api x -f num=1", "gh api x --raw-field num=1", "gh api x -fnum=1"):
        assert _keys(line) == [], line


def test_a_quoted_flag_name_is_matched():
    for line in ("gh api x '-F' num=1", 'gh api x "-F" num=1', "gh api x '--field' num=1",
                 'gh api x "--field" num=1'):
        assert _keys(line) == ["num"], line
    assert _keys("gh api x '-F' num=1") == ["num"]
    assert _bad_values("gh api x '-F' num=true"), "a bad value after a quoted flag must be found"
    assert _bad_values('gh api x "--field" milestone=@x')
    assert not _bad_values("gh api x '-F' num=12")


def test_typed_fields_use_only_numeric_keys():
    scripts = []
    keys = set()
    for root in (SKILLS_DIR, PLUGIN / "lib"):
        for script in root.rglob("*.sh"):
            scripts.append(script)
            text = script.read_text()
            found = set(_keys(text))
            assert found <= ALLOWED, (script, found - ALLOWED)
            assert not _bad_values(text), (script, _bad_values(text))
            keys |= found
    # Positive control: a walk that finds nothing would pass vacuously.
    assert len(scripts) > 10, scripts
    assert keys and {"num", "milestone"} <= keys, keys


def test_link_repo_uses_no_typed_fields():
    assert "-F" not in (SKILLS_DIR / "create-board/scripts/link-repo.sh").read_text()
