#!/usr/bin/env python3
"""check-plugin-changelogs.py — plugin versions have changelog sections (#460).

Checks every plugins/*/.claude-plugin/plugin.json for a matching `## [version]`
heading in the plugin's CHANGELOG.md, outside ``` or ~~~ fenced code blocks.

Usage: check-plugin-changelogs.py <repo root>
Exit: 0 clean, 1 missing changelog file or version section, 2 cannot run.
"""
import json
import re
import sys
from pathlib import Path

VERSION_HEADING = re.compile(r"^## \[(\d+\.\d+\.\d+[^\]]*)\]")
# A fence (``` or ~~~) can be indented up to three spaces and have an info
# string; it closes on a run of the same character at least as long.
OPEN_FENCE = re.compile(r"^ {0,3}(`{3,}(?=[^`]*$)|~{3,})")
CLOSE_FENCE = re.compile(r"^ {0,3}(`{3,}|~{3,})[ \t\r]*$")


def changelog_versions(text):
    """Collect versions from headings outside ``` or ~~~ fences."""
    versions = set()
    fence = ""
    for line in text.split("\n"):
        if fence:
            closing = CLOSE_FENCE.match(line)
            if closing and closing[1][0] == fence[0] and len(closing[1]) >= len(fence):
                fence = ""
            continue
        opening = OPEN_FENCE.match(line)
        if opening:
            fence = opening[1]
            continue
        heading = VERSION_HEADING.match(line)
        if heading:
            versions.add(heading[1])
    return versions


def reject_json_constant(value):
    raise ValueError(f"invalid JSON constant {value}")


def main(argv):
    if len(argv) != 2:
        print("Usage: check-plugin-changelogs.py <repo root>", file=sys.stderr)
        return 2
    if argv[1] in ("-h", "--help"):
        print(__doc__, end="")
        return 0

    repo = Path(argv[1])
    plugins = repo / "plugins"
    if not plugins.is_dir():
        print(f"check-plugin-changelogs.py: cannot run: {plugins} is not a directory", file=sys.stderr)
        return 2

    manifests = sorted(plugins.glob("*/.claude-plugin/plugin.json"))
    if not manifests:
        print(
            f"check-plugin-changelogs.py: cannot run: no plugins/*/.claude-plugin/plugin.json under {argv[1]}",
            file=sys.stderr,
        )
        return 2

    problems = []
    for manifest in manifests:
        try:
            data = json.loads(manifest.read_text(encoding="utf-8"), parse_constant=reject_json_constant)
            version = data.get("version") if isinstance(data, dict) else None
            if not isinstance(version, str):
                raise ValueError("no string version")
        except (OSError, ValueError) as err:
            print(f"{manifest.relative_to(repo)}: {err}", file=sys.stderr)
            return 2

        changelog = manifest.parent.parent / "CHANGELOG.md"
        shown = changelog.relative_to(repo).as_posix()
        try:
            contents = changelog.read_bytes().decode("utf-8", "surrogateescape")
        except FileNotFoundError:
            problems.append(f"{shown}: missing (plugin.json version {version})")
            continue
        except OSError as err:
            print(f"{shown}: {err}", file=sys.stderr)
            return 2
        if version not in changelog_versions(contents):
            problems.append(f'{shown}: no "## [{version}]" section for plugin.json version {version}')

    for problem in problems:
        print(problem)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
