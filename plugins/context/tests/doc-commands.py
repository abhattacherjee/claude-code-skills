"""List every line of a plugin's docs and scripts that looks like a shell command or an install.

This is a golden list of lines, not a parser. It does not know about code fences, blockquotes,
lists, HTML or indentation: it keeps EVERY line, wherever it sits, that matches a keyword pattern.
A command can not hide in a form the extractor fails to parse, because nothing is parsed.

Run it as `python3 -I plugins/<plugin>/tests/doc-commands.py`. It prints the rows for the plugin
it sits in. Add `--write` to rewrite tests/doc-commands.golden next to it. The test compares the
printed rows with the golden file and fails on any difference. Review every changed row against
the #366 and #371 rules before you commit the new golden file.

Each row is `<repo-relative path>\\t<line>`. The line has its CR and trailing spaces removed and
its internal whitespace kept exactly. Rows are sorted with sorted() and are NOT deduplicated, so a
duplicated line shows up twice. There are no line numbers, so moving text does not change the file.

A line is kept when it matches KEYWORDS, case-insensitive. The extra word `say` counts only in the
files a plugin lists under "say" (for demo-video: the narrator agent and produce/SKILL.md), so
ordinary prose elsewhere does not flood the list.

Options for a test that runs the extractor on a copy or on a temporary tree:
  --root DIR                                  use the plugin's file list, but read it under DIR
  --root DIR --prefix PATH --md GLOB [--md GLOB ...] [--src GLOB ...] [--say GLOB ...]

Python 3.9 compatible, standard library only.
"""
import glob
import os
import re
import sys

KEYWORDS = re.compile(
    r"\.sh\b|\bpip3?\b|\bnpm\b|\bnpx\b|\bpnpm\b|\byarn\b|\bbrew\b|\bcurl\b|\bwget\b|http\.server"
    r"|--install|--instructions|--summary|--reason|--task|--name|/ralph-loop|\bpython3? -m\b",
    re.IGNORECASE,
)
SAY = re.compile(r"\bsay\b", re.IGNORECASE)

# The files each plugin scans, relative to the plugin directory. Every copy of this script holds
# the whole table, so the three copies stay byte-identical.
PLUGINS = {
    "demo-video": {
        "md": ["skills/*/SKILL.md", "README.md", "agents/*.md"],
        "src": ["skills/**/*.sh", "skills/**/*.py"],
        "say": ["agents/product-video-narrator.md", "skills/produce/SKILL.md"],
    },
    "context": {"md": ["skills/shield/SKILL.md"], "src": [], "say": []},
    "ui-design": {
        "md": ["skills/*/SKILL.md", "README.md", "agents/*.md"],
        "src": ["skills/**/*.sh"],
        "say": [],
    },
}


def expand(root, patterns):
    found = set()
    for pat in patterns:
        for p in glob.glob(os.path.join(root, pat), recursive=True):
            if os.path.isfile(p):
                found.add(p)
    return sorted(found)


def rows_for(root, prefix, md_pats, src_pats, say_pats):
    """Return the sorted rows. Raises ValueError when no Markdown file matches."""
    md_files = expand(root, md_pats)
    if not md_files:
        raise ValueError("no Markdown file matched")
    say_files = set(expand(root, say_pats))
    rows = []
    for path in sorted(set(md_files) | set(expand(root, src_pats))):
        shown = prefix.rstrip("/") + "/" + os.path.relpath(path, root).replace(os.sep, "/")
        with open(path, encoding="utf-8", errors="replace", newline="") as fh:
            text = fh.read()
        for raw in text.split("\n"):
            line = raw.rstrip(" \t\r")
            if not line:
                continue
            if KEYWORDS.search(line) or (path in say_files and SAY.search(line)):
                rows.append("%s\t%s" % (shown, line))
    return sorted(rows)


def main(argv):
    here = os.path.dirname(os.path.abspath(__file__))
    plugin_dir = os.path.dirname(here)
    root = prefix = None
    md_pats, src_pats, say_pats = [], [], []
    write = False
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--write":
            write = True
            i += 1
            continue
        if a in ("--root", "--prefix", "--md", "--src", "--say") and i + 1 < len(argv):
            v = argv[i + 1]
            if a == "--root":
                root = v
            elif a == "--prefix":
                prefix = v
            elif a == "--md":
                md_pats.append(v)
            elif a == "--src":
                src_pats.append(v)
            else:
                say_pats.append(v)
            i += 2
            continue
        sys.stderr.write("bad argument: %s\n" % a)
        return 2
    if not md_pats:
        name = os.path.basename(plugin_dir)
        if name not in PLUGINS:
            sys.stderr.write("no file list for plugin %r: add it to PLUGINS\n" % name)
            return 2
        root = root or plugin_dir
        prefix = prefix or "plugins/" + name
        md_pats, src_pats, say_pats = PLUGINS[name]["md"], PLUGINS[name]["src"], PLUGINS[name]["say"]
    elif root is None or prefix is None:
        sys.stderr.write("usage: doc-commands.py [--write] [--root DIR] | --root DIR --prefix PATH --md GLOB [--md GLOB ...] [--src GLOB ...] [--say GLOB ...]\n")
        return 2
    try:
        rows = rows_for(root, prefix, md_pats, src_pats, say_pats)
    except ValueError as e:
        sys.stderr.write("%s\n" % e)
        return 2
    if write:
        golden = os.path.join(here, "doc-commands.golden")
        with open(golden, "w", encoding="utf-8", newline="") as fh:
            fh.write("".join(r + "\n" for r in rows))
        sys.stderr.write("wrote %d rows to %s\n" % (len(rows), golden))
        return 0
    for r in rows:
        sys.stdout.write(r + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
