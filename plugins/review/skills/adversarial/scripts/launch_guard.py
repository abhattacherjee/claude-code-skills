"""One shell-token check for "no `gemini` (or `env`) launch outside gemini-launch.sh" (#363).

Shared by test_gemini_review.py and test_skill_docs.py. It replaces the regex guards that
each missed a new form (X-005, X-006, X-014, X-015): it splits shell text into commands,
tokenizes each with shlex, and looks at the command word.
"""
import os
import re
import shlex
from pathlib import Path

LAUNCHER = "skills/adversarial/scripts/gemini-launch.sh"  # relative to plugins/review
LAUNCH_WORDS = ("gemini", "env")
# Words that run or prefix the next command. Control keywords and `{` are included so
# `if gemini`, `then gemini`, `{ gemini; }` are seen.
WRAPPERS = frozenset(("exec", "command", "builtin", "nohup", "time", "sudo",
                      "then", "do", "else", "elif", "if", "while", "until", "!", "{", "}"))
SHELLS = frozenset(("bash", "sh", "zsh", "dash", "ksh"))
LOOKUPS = frozenset(("command", "type", "which"))
_FENCE = re.compile(r"^\s*(`{3,}|~{3,})")
_ASSIGN = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*\+?=")


def split_commands(line):
    """Split one line into command strings on control operators, honouring quotes.

    Returns (operator before the command, command text) pairs. Splits on | || && ; & ( $( `
    and on ) that closes a ( or $(. A $( or backtick inside double quotes still starts a
    command. An unquoted # at a word start ends the line.
    """
    out, cur, stack, quote = [], [], [], None
    sep = [""]
    i, n = 0, len(line)

    def cut(op=""):
        out.append((sep[0], "".join(cur)))
        sep[0] = op
        del cur[:]

    while i < n:
        c = line[i]
        two = line[i:i + 2]
        if quote == "'":
            cur.append(c)
            if c == "'":
                quote = None
        elif c == "\\" and i + 1 < n:
            cur.append(line[i:i + 2])
            i += 1
        elif two == "$(":
            cut()
            stack.append(quote)
            quote = None
            i += 1
        elif c == "`":
            cut()
            if stack and stack[-1] == "`":
                quote = None
                stack.pop()
                quote = None
            else:
                stack.append("`")
                quote = None
        elif quote == '"':
            cur.append(c)
            if c == '"':
                quote = None
        elif c in "'\"":
            cur.append(c)
            quote = c
        elif c == "#" and (not cur or cur[-1] in " \t"):
            break
        elif c == "(":
            cut()
            stack.append(quote)
        elif c == ")":
            if stack:
                cut()
                top = stack.pop()
                quote = top if top in ("'", '"') else None
            else:
                cur.append(c)  # a case pattern: `gemini)`
        elif c in "|;&\n":
            if two in ("||", "&&"):
                cut(two)
                i += 1
            else:
                cut(c)
        else:
            cur.append(c)
        i += 1
    cut()
    return [(op, s) for op, s in out if s.strip()]


def tokens(command):
    try:
        return shlex.split(command, posix=True)
    except ValueError:
        return [t.strip("'\"") for t in command.split()]


# In a doc, `codex | gemini | claude-only` is a list of choices, not a pipe. A bare `gemini`
# stage whose left neighbour ends in one of these names is read that way (docs only).
CHOICE_NAMES = frozenset(("codex", "claude", "claude-only", "auto"))


def command_words(line, docs=False, _depth=0):
    """Yield the command word of every command on `line` (after assignments, wrappers and
    leading redirects). `bash -c 'cmd'` and `eval cmd` are searched too. `docs=True` allows
    the choice-list reading above."""
    prev_last = None
    for op, cmd in split_commands(line):
        toks = tokens(cmd)
        last, prev_last = prev_last, (toks[-1] if toks else None)
        k = 0
        while k < len(toks):
            t = toks[k]
            if _ASSIGN.match(t) or t in WRAPPERS:
                k += 1
            elif re.match(r"^\d*[<>]", t):
                k += 1 if re.match(r"^\d*(?:<<?<?|>>?|>&|<&)\S", t) else 2
            else:
                break
        if k >= len(toks):
            continue
        base = os.path.basename(toks[k])
        rest = toks[k + 1:]
        if base in LOOKUPS and rest and rest[0] in ("-v", "-V", "-p"):
            continue  # `command -v gemini`, `type gemini`, `which gemini`: lookups
        if base in ("type", "which"):
            continue
        if base == "gemini" and [t for t in rest if not re.match(r"^\d*[<>]", t)] == ["--version"]:
            continue  # the version probe sends no prompt
        if docs and base == "gemini" and not rest and op == "|" and last in CHOICE_NAMES:
            continue
        yield base
        if _depth < 4 and base == "eval":
            for w in command_words(" ".join(rest), docs, _depth + 1):
                yield w
        elif _depth < 4 and base in SHELLS and "-c" in rest and rest.index("-c") + 1 < len(rest):
            for w in command_words(rest[rest.index("-c") + 1], docs, _depth + 1):
                yield w


_HEREDOC = re.compile(r"(?<!<)<<(?!<)-?[ \t]*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1")


def drop_heredoc_bodies(lines, docs=False):
    """Remove here-document bodies (usage text, prompts, python source) from [(no, line)].
    The body is shell only when the command reading it is a shell; an unquoted body is kept
    only on its lines with `$(` or a backtick, which run commands."""
    out, end, quoted, shell = [], None, True, False
    for no, line in lines:
        if end is not None:
            if line.strip() == end:
                end = None
            elif shell or (not quoted and ("$(" in line or "`" in line)):
                out.append((no, line))
            continue
        out.append((no, line))
        m = _HEREDOC.search(line)
        if m:
            end, quoted = m.group(2), bool(m.group(1))
            head = line[:m.start()]
            shell = any(w in SHELLS for w in command_words(head, docs))
    return out


def logical_lines(text):
    """Lines with backslash continuations joined, as (first line number, text)."""
    out, buf, start = [], "", 0
    for no, line in enumerate(text.splitlines(), 1):
        if not buf:
            start = no
        if line.endswith("\\"):
            buf += line[:-1] + " "
            continue
        out.append((start, buf + line))
        buf = ""
    if buf:
        out.append((start, buf))
    return out


def fenced_lines(text):
    """Lines inside any fenced block: three or more backticks or tildes, any info string."""
    out, fence = [], None
    for no, line in logical_lines(text):
        m = _FENCE.match(line)
        if fence is None:
            if m:
                fence = m.group(1)
            continue
        if m and m.group(1)[0] == fence[0] and len(m.group(1)) >= len(fence) and not line.strip().strip(fence[0]):
            fence = None
            continue
        out.append((no, line))
    return out


def shell_text(plugin_root):
    """((relpath, lineno, line), ...) for every `.sh` line outside comments and every line
    in a fenced block of an `.md` file under plugin_root; plus (sh files read, md files with
    a fence read)."""
    plugin_root = Path(plugin_root)
    lines, sh, md = [], 0, 0
    for path in sorted(plugin_root.rglob("*.sh")):
        if "__pycache__" in path.parts:
            continue
        sh += 1
        rel = path.relative_to(plugin_root).as_posix()
        body = drop_heredoc_bodies(logical_lines(path.read_text(encoding="utf-8", errors="replace")))
        lines.extend((rel, no, line) for no, line in body if not line.lstrip().startswith("#"))
    for path in sorted(plugin_root.rglob("*.md")):
        rel = path.relative_to(plugin_root).as_posix()
        fenced = drop_heredoc_bodies(fenced_lines(path.read_text(encoding="utf-8", errors="replace")), True)
        if fenced:
            md += 1
        lines.extend((rel, no, line) for no, line in fenced)
    return lines, sh, md


def find_launches(plugin_root, launcher=LAUNCHER):
    """(sh files read, md files with fences read, [(relpath, lineno, line, word)]).

    A `gemini` command word is allowed only in the launcher; an `env` command word is
    allowed nowhere under plugins/review's gemini path: the launcher no longer uses env,
    and the docs and scripts never start it.
    """
    lines, sh, md = shell_text(plugin_root)
    hits = []
    for rel, no, line in lines:
        for word in command_words(line, docs=rel.endswith(".md")):
            if word == "gemini" and rel != launcher:
                hits.append((rel, no, line.strip(), word))
            elif word == "env" and rel == launcher:
                hits.append((rel, no, line.strip(), word))
    return sh, md, hits
