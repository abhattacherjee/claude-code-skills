"""One shell-token check for "no `gemini` (or `env`) launch outside gemini-launch.sh" (#363).

Shared by test_gemini_review.py and test_skill_docs.py. It replaces the regex guards that
each missed a new form (X-005 to X-027): it splits shell text into commands, tokenizes each,
and looks at the command word. It is a best-effort lint, not a shell parser; the runtime
defence is gemini-launch.sh, which is the only place that may start Gemini.
"""
import os
import re
from pathlib import Path

LAUNCHER = "skills/adversarial/scripts/gemini-launch.sh"  # relative to plugins/review
LAUNCH_WORDS = ("gemini", "env")
# Words that run or prefix the next command. Control keywords and `{` are included so
# `if gemini`, `then gemini`, `{ gemini; }` are seen.
WRAPPERS = frozenset(("exec", "command", "builtin", "nohup", "time", "sudo", "nice", "setsid", "timeout",
                      "then", "do", "else", "elif", "if", "while", "until", "!", "{", "}"))
# Wrappers that take options before the command. OPT_ARGS lists the options that take a value
# in the next token (`exec -a name x`, `sudo -u user x`).
OPTION_WRAPPERS = frozenset(("exec", "command", "builtin", "nohup", "time", "sudo", "nice", "setsid", "timeout"))
OPT_ARGS = {
    "exec": frozenset(("-a",)),
    "sudo": frozenset(("-u", "-g", "-h", "-p", "-C", "-D", "-R", "-T", "-U", "-r", "-t", "--user", "--group",
                       "--host", "--prompt", "--chdir", "--chroot", "--role", "--type", "--other-user")),
    "time": frozenset(("-f", "-o", "--format", "--output")),
    "nice": frozenset(("-n", "--adjustment")),
    "timeout": frozenset(("-s", "-k", "--signal", "--kill-after")),
    "env": frozenset(("-u", "-C", "-S", "--unset", "--chdir", "--split-string")),
}
SHELLS = frozenset(("bash", "sh", "zsh", "dash", "ksh"))
LOOKUPS = frozenset(("type", "which"))
# A here-document read only by these commands is data, not shell.
DATA_CMDS = frozenset(("cat", "tee", "printf", "echo", ":", "true"))
_FENCE = re.compile(r"^\s*(`{3,}|~{3,})")
_ASSIGN = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*\+?=")
_REDIR = re.compile(r"&>>?|<<<|<<-?|<>|<&|>&|>>|>\||<|>")
_DASH_C = re.compile(r"^-[A-Za-z]*c[A-Za-z]*$")


def split_commands(line):
    """Split one line into command strings on control operators, honouring quotes.

    Returns (operator before the command, command text, tight) triples; tight is true for a
    `|` with no space on either side. Splits on | || && ; & ( $( ` and on ) that closes a ( or
    $(. A $( or backtick inside double quotes still starts a command. An unquoted # at a word
    start ends the line. A & that is part of a redirect (`2>&1`, `&>f`) does not split.
    """
    out, cur, stack, quote = [], [], [], None
    sep = ["", False]
    i, n = 0, len(line)

    def cut(op="", tight=False):
        out.append((sep[0], "".join(cur), sep[1]))
        sep[0], sep[1] = op, tight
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
        elif c == "&" and two != "&&" and ((i > 0 and line[i - 1] in "<>") or line[i + 1:i + 2] == ">"):
            cur.append(c)  # `2>&1`, `>&2`, `&>out`
        elif c in "|;&\n":
            if two in ("||", "&&"):
                cut(two)
                i += 1
            elif c == "|":
                tight = 0 < i and i + 1 < n and not line[i - 1].isspace() and not line[i + 1].isspace()
                cut(c, tight)
            else:
                cut(c)
        else:
            cur.append(c)
        i += 1
    cut()
    return [(op, s, t) for op, s, t in out if s.strip()]


def tokens(command):
    """Words of one command, with quotes removed and every redirect (`<f`, `2>&1`, `<<EOF`,
    with its target word) dropped, so a redirect never hides or becomes the command word."""
    out, buf = [], []
    state = {"has": False, "plain": True, "skip": False}

    def flush():
        if state["has"]:
            if state["skip"]:
                state["skip"] = False
            else:
                out.append("".join(buf))
        del buf[:]
        state["has"], state["plain"] = False, True

    i, n = 0, len(command)
    while i < n:
        c = command[i]
        if c in " \t\n":
            flush()
            i += 1
        elif c == "\\":
            if i + 1 < n:
                buf.append(command[i + 1])
            state["has"], state["plain"] = True, False
            i += 2
        elif c == "'":
            j = command.find("'", i + 1)
            j = n if j < 0 else j
            buf.append(command[i + 1:j])
            state["has"], state["plain"] = True, False
            i = j + 1
        elif c == '"':
            i += 1
            while i < n and command[i] != '"':
                if command[i] == "\\" and i + 1 < n and command[i + 1] in '"\\$`':
                    i += 1
                buf.append(command[i])
                i += 1
            state["has"], state["plain"] = True, False
            i += 1
        elif c in "<>" or (c == "&" and command[i + 1:i + 2] == ">"):
            m = _REDIR.match(command, i)
            if state["has"] and state["plain"] and "".join(buf).isdigit():
                del buf[:]  # the fd number: `2>&1`
                state["has"] = False
            else:
                flush()
            if m:
                i = m.end()
                state["skip"] = True
            else:
                i += 1
        else:
            buf.append(c)
            state["has"] = True
            i += 1
    flush()
    return out


# In a doc, `codex | gemini | claude-only` is a list of choices, not a pipe (docs only).
CHOICE_NAMES = frozenset(("codex", "claude", "claude-only", "auto"))


def _skip_options(name, toks, k):
    """Index after the options of wrapper `name` (k is just past the name), and whether the
    wrapper is a lookup (`command -v`, `command -V`)."""
    takes = OPT_ARGS.get(name, ())
    lookup = False
    while k < len(toks):
        t = toks[k]
        if t == "--":
            k += 1
            break
        if len(t) > 1 and t[0] == "-":
            if name == "command" and t[1] != "-" and set(t[1:]) & set("vV"):
                lookup = True
            k += 1
            if t in takes and k < len(toks):
                k += 1
            continue
        break
    if name == "timeout" and k < len(toks):
        k += 1  # the duration
    return k, lookup


def _command_index(toks):
    """Index of the command word after assignments and wrappers (with their options), or
    None when there is none or the wrapper is a lookup."""
    k = 0
    while k < len(toks):
        t = toks[k]
        if _ASSIGN.match(t):
            k += 1
        elif t in OPTION_WRAPPERS:
            k, lookup = _skip_options(t, toks, k + 1)
            if lookup:
                return None
        elif t in WRAPPERS:
            k += 1
        else:
            return k
    return None


def _words_of(toks, docs, depth):
    k = _command_index(toks)
    if k is None:
        return
    base = os.path.basename(toks[k])
    rest = toks[k + 1:]
    if base in LOOKUPS:
        return
    if base == "gemini" and rest == ["--version"]:
        return  # the version probe sends no prompt
    yield base
    if depth >= 4:
        return
    if base == "env":
        for w in _words_of(rest[_skip_options("env", rest, 0)[0]:], docs, depth + 1):
            yield w
    elif base == "eval":
        for w in command_words(" ".join(rest), docs, depth + 1):
            yield w
    elif base in SHELLS:
        for j, t in enumerate(rest):
            if _DASH_C.match(t) and j + 1 < len(rest):
                for w in command_words(rest[j + 1], docs, depth + 1):
                    yield w
                break


def _choice_exempt(chain):
    """Indexes of bare `gemini` stages in a pipe chain [(tight, tokens)] that are a list of
    choices: every stage a single bare name (`auto | codex | gemini`), or an option value
    (`--adversary codex|gemini`, no spaces around the pipes)."""
    if len(chain) < 2:
        return set()
    names = CHOICE_NAMES | {"gemini"}
    bare = [len(toks) == 1 and toks[0] in names for _, toks in chain]
    first = chain[0][1]
    option_value = (len(first) >= 2 and first[-2].startswith("--") and first[-1] in CHOICE_NAMES
                    and all(t for t, _ in chain[1:]))
    if not (all(bare) or (option_value and all(bare[1:]))):
        return set()
    return {j for j in range(1, len(chain)) if chain[j][1] == ["gemini"]}


def command_words(line, docs=False, _depth=0):
    """Yield the command word of every command on `line` (after assignments, wrappers with
    their options, and redirects). `bash -c 'cmd'`, `eval cmd` and `env ... cmd` are searched
    too. `docs=True` allows the choice-list reading above."""
    cmds = [(op, tight, tokens(text)) for op, text, tight in split_commands(line)]
    exempt, chain, start = set(), [], 0
    for idx, (op, tight, toks) in enumerate(cmds + [("", False, None)]):
        if op != "|":
            if docs:
                exempt.update(start + j for j in _choice_exempt(chain))
            chain, start = [], idx
        chain.append((tight, toks))
    for idx, (op, tight, toks) in enumerate(cmds):
        if idx in exempt:
            continue
        for w in _words_of(toks, docs, _depth):
            yield w


def heredoc_starts(line):
    """[(delimiter, quoted)] for each here-document operator on `line`: only `<<` outside
    quotes, comments, backslash escapes and (( )) arithmetic counts; `<<<` does not."""
    out, quote, arith = [], None, 0
    i, n = 0, len(line)
    while i < n:
        c = line[i]
        if quote == "'":
            quote = None if c == "'" else quote
        elif quote == '"':
            if c == "\\":
                i += 1
            elif c == '"':
                quote = None
        elif c == "\\":
            i += 1
        elif c in "'\"":
            quote = c
        elif c == "#" and (i == 0 or line[i - 1] in " \t"):
            break
        elif line[i:i + 2] == "((":
            arith += 1
            i += 1
        elif line[i:i + 2] == "))" and arith:
            arith -= 1
            i += 1
        elif line[i:i + 3] == "<<<":
            i += 2
        elif line[i:i + 2] == "<<" and not arith:
            j = i + 2
            if line[j:j + 1] == "-":
                j += 1
            while line[j:j + 1] in (" ", "\t"):
                j += 1
            word = re.match(r"""(?:[^\s;|&()<>'"\\]|'[^']*'|"[^"]*"|\\.)+""", line[j:])
            if word:
                raw = word.group(0)
                delim = re.sub(r"""['"\\]""", "", raw)
                if delim:
                    out.append((delim, delim != raw))
                j += len(raw)
            i = max(i + 1, j - 1)
        i += 1
    return out


def drop_heredoc_bodies(lines, docs=False):
    """Remove here-document bodies (usage text, prompts) from [(no, line)]. A body is shell,
    and kept, unless every command on the starting line is a data command (cat, tee, printf,
    echo, :) with no pipe to a shell or anything else; a data body is kept only on its lines
    with `$(` or a backtick when the delimiter is unquoted, because those run commands."""
    out, pending = [], []
    for no, line in lines:
        if pending:
            delim, quoted, shell = pending[0]
            if line.strip() == delim:
                pending.pop(0)
            elif shell or (not quoted and ("$(" in line or "`" in line)):
                out.append((no, line))
            continue
        out.append((no, line))
        starts = heredoc_starts(line)
        if starts:
            words = list(command_words(line, docs))
            shell = not (words and all(w in DATA_CMDS for w in words))
            pending = [(d, q, shell) for d, q in starts]
    return out


def logical_lines(text):
    """Lines with backslash-newline pairs removed (Bash joins them with no space), as
    (first line number, text). An even run of trailing backslashes is not a continuation."""
    out, buf, start = [], "", 0
    for no, line in enumerate(text.splitlines(), 1):
        if not buf:
            start = no
        if (len(line) - len(line.rstrip("\\"))) % 2:
            buf += line[:-1]
            continue
        out.append((start, buf + line))
        buf = ""
    if buf:
        out.append((start, buf))
    return out


_CONTAINER = re.compile(r"^[ \t]*(?:>|(?:[-*+]|\d{1,9}[.)])(?=[ \t]))")


def _open_container(line):
    """(blockquote depth, text) of a line with its `>` markers and list markers stripped."""
    depth = 0
    while True:
        m = _CONTAINER.match(line)
        if not m:
            return depth, line
        depth += m.group(0).strip() == ">"
        line = line[m.end():]


def _strip_quotes(line, depth):
    for _ in range(depth):
        s = line.lstrip(" \t")
        if not s.startswith(">"):
            break
        line = s[1:]
    return line


def fenced_lines(text):
    """Lines inside any fenced block: three or more backticks or tildes, any info string.
    The fence may sit in a blockquote (`> ```), a list item or both; the body and the closing
    line lose the same `>` markers."""
    out, fence, depth = [], None, 0
    for no, line in logical_lines(text):
        if fence is None:
            d, stripped = _open_container(line)
            m = _FENCE.match(stripped)
            if m:
                fence, depth = m.group(1), d
            continue
        body = _strip_quotes(line, depth)
        m = _FENCE.match(body)
        if m and m.group(1)[0] == fence[0] and len(m.group(1)) >= len(fence) and not body.strip().strip(fence[0]):
            fence = None
            continue
        out.append((no, body))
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
