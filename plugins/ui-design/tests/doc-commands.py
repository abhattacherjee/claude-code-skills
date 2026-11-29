"""List every shell command a plugin's docs and scripts show, one per line, sorted and unique.

Run as `python3 -I doc-commands.py --root DIR --prefix plugins/NAME --md GLOB ... [--src GLOB ...]`.
The test compares the output with doc-commands.golden. Any difference fails the test: a reviewer
must read the changed command before the golden file is updated.

Output lines (tab separated):
  <path>\t<command>              each line of a fenced block whose info string is empty, bash, sh,
                                shell, zsh or console, with backslash continuations joined and
                                whitespace collapsed
  <path>\t<source line>          each *.sh / *.py line (from --src) that has "pip install" or
                                "pip3 install"
  <path>\tINLINE\t<span>         each inline code span in the Markdown (outside fences) that holds
                                --install, pip install, npx , npm install, http.server, say  or
                                --instructions
  <path>\tPROSE\t<line>          each Markdown line outside fences that has pip install or pip3 install

`--stats` prints `STAT\t<path>\tfences=<N>\tshell=<M>\tmarkers=<K>` per Markdown file instead
(fences counts every fenced block, shell counts the ones that are listed, markers counts fence
lines), so a test can check the parser against an independent count.

Python 3.9 compatible, standard library only.
"""
import glob
import os
import re
import sys

SHELL_INFO = ("", "bash", "sh", "shell", "zsh", "console")
INLINE_KEYS = ("--install", "pip install", "pip3 install", "npx ", "npm install", "http.server", "say ", "--instructions")
FENCE_RE = re.compile(r"^\s*(`{3,}|~{3,})(.*)$")
SPAN_RE = re.compile(r"(`+)(.+?)(?<!`)\1(?!`)")


def collapse(text):
    return " ".join(text.split())


def parse_markdown(text):
    """Return (blocks, prose_paragraphs, markers). blocks: list of (info, [lines])."""
    blocks, prose, para = [], [], []
    fence = None  # (char, length, info, lines)
    markers = 0
    for raw in text.split("\n"):
        m = FENCE_RE.match(raw)
        if fence is None:
            if m:
                markers += 1
                info = m.group(2).strip().split(" ")[0].lower() if m.group(2).strip() else ""
                if "`" in m.group(2) and m.group(1)[0] == "`":
                    # an inline span that starts a line, not a fence
                    markers -= 1
                    para.append(raw)
                    continue
                if para:
                    prose.append("\n".join(para))
                    para = []
                fence = (m.group(1)[0], len(m.group(1)), info, [])
                continue
            if raw.strip() == "":
                if para:
                    prose.append("\n".join(para))
                    para = []
            else:
                para.append(raw)
        else:
            if m and m.group(1)[0] == fence[0] and len(m.group(1)) >= fence[1] and not m.group(2).strip():
                markers += 1
                blocks.append((fence[2], fence[3]))
                fence = None
            else:
                fence[3].append(raw)
    if fence is not None:
        # an unclosed fence: keep what it holds, so nothing is silently dropped
        blocks.append((fence[2], fence[3]))
    if para:
        prose.append("\n".join(para))
    return blocks, prose, markers


def join_continued(lines):
    out, buf = [], ""
    for line in lines:
        stripped = line.rstrip()
        if stripped.endswith("\\"):
            buf += stripped[:-1] + " "
            continue
        out.append(buf + line)
        buf = ""
    if buf:
        out.append(buf)
    return out


def expand(root, patterns):
    found = set()
    for pat in patterns:
        for p in glob.glob(os.path.join(root, pat), recursive=True):
            if os.path.isfile(p):
                found.add(p)
    return sorted(found)


def main(argv):
    root = prefix = None
    md_pats, src_pats = [], []
    stats = False
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--stats":
            stats = True
            i += 1
            continue
        if a in ("--root", "--prefix", "--md", "--src") and i + 1 < len(argv):
            v = argv[i + 1]
            if a == "--root":
                root = v
            elif a == "--prefix":
                prefix = v
            elif a == "--md":
                md_pats.append(v)
            else:
                src_pats.append(v)
            i += 2
            continue
        sys.stderr.write("bad argument: %s\n" % a)
        return 2
    if root is None or prefix is None or not md_pats:
        sys.stderr.write("usage: doc-commands.py --root DIR --prefix PATH --md GLOB [--md GLOB ...] [--src GLOB ...] [--stats]\n")
        return 2

    def shown(path):
        return prefix.rstrip("/") + "/" + os.path.relpath(path, root).replace(os.sep, "/")

    md_files = expand(root, md_pats)
    if not md_files:
        sys.stderr.write("no Markdown file matched\n")
        return 2
    lines = set()
    for path in md_files:
        with open(path, encoding="utf-8") as fh:
            blocks, prose, markers = parse_markdown(fh.read())
        name = shown(path)
        listed = 0
        for info, body in blocks:
            if info not in SHELL_INFO:
                continue
            listed += 1
            if stats:
                continue
            for cmd in join_continued(body):
                cmd = collapse(cmd)
                if cmd:
                    lines.add("%s\t%s" % (name, cmd))
        if stats:
            lines.add("STAT\t%s\tfences=%d\tshell=%d\tmarkers=%d" % (name, len(blocks), listed, markers))
            continue
        for para in prose:
            flat = collapse(para)
            for _ticks, span in SPAN_RE.findall(flat):
                span = collapse(span)
                if any(k in span for k in INLINE_KEYS):
                    lines.add("%s\tINLINE\t%s" % (name, span))
            for ln in para.split("\n"):
                if "pip install" in ln or "pip3 install" in ln:
                    lines.add("%s\tPROSE\t%s" % (name, collapse(ln)))
    if not stats:
        for path in expand(root, src_pats):
            with open(path, encoding="utf-8", errors="replace") as fh:
                for ln in fh:
                    if "pip install" in ln or "pip3 install" in ln:
                        lines.add("%s\t%s" % (shown(path), ln.strip()))
    for ln in sorted(lines):
        print(ln)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
