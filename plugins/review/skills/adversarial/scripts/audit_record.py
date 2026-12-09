"""audit_record.py — pure helpers for the review audit trail.

Validates a round record (schema audit-round/v1), redacts secrets, truncates
long bodies, and renders the comment bodies pr-audit.py posts. No I/O here,
so every function can be tested directly.
"""
import re
from collections import Counter
from heapq import merge

SCHEMA = "audit-round/v1"
# GitHub rejects comment and review bodies over 65536 characters. 60000 leaves
# headroom for the marker and for any encoding growth on GitHub's side.
MAX_BODY = 60000
# The old values stay valid: round-record files written by deep-review or adversarial-review
# (for example a round-N.json reused with `recheck --prior`, or a Step 5 rerun) carry them.
SKILLS = {"adversarial", "deep", "adversarial-review", "deep-review"}
ADVERSARIES = {"codex", "gemini", "claude-only"}
MODELS = {"claude", "codex", "gemini"}
SEVERITIES = {"critical", "important", "minor"}
STATUSES = {"survivor", "rejected", "unconfirmed"}
TAG = {"claude": "Claude", "codex": "Codex", "gemini": "Gemini"}

SHA_RE = re.compile(r"^[0-9a-f]{40}$")
RUN_ID_RE = re.compile(r"^[A-Za-z0-9._-]{1,64}$")
FINDING_ID_RE = re.compile(r"^[A-Z][A-Z0-9]{0,3}-\d{3,}$")
MARKER_RE = re.compile(
    r"<!-- audit:v1 run=(?P<run>[A-Za-z0-9._-]{1,64}) "
    r"finding=(?P<finding>[A-Z][A-Z0-9]{0,3}-\d{3,}) "
    r"event=(?P<round>\d+)\.(?P<index>\d+) -->"
)


class RecordError(ValueError):
    """The round record does not match audit-round/v1."""


def _is_int(value):
    return isinstance(value, int) and not isinstance(value, bool)


def _event_problems(where, ev):
    if not isinstance(ev, dict):
        return [f"{where} must be an object"]
    problems = []
    if ev.get("by") not in MODELS:
        problems.append(f"{where}.by must be one of {sorted(MODELS)}")
    if not isinstance(ev.get("text"), str):
        problems.append(f"{where}.text must be a string")
    kind = ev.get("kind")
    if kind == "verdict":
        if ev.get("verdict") not in ("confirm", "refute"):
            problems.append(f"{where}.verdict must be confirm or refute")
    elif kind == "counter":
        pass
    elif kind == "resolution":
        if ev.get("resolution") not in ("fixed", "pushback", "deferred"):
            problems.append(f"{where}.resolution must be fixed, pushback or deferred")
        if "sha" in ev and not SHA_RE.match(str(ev["sha"])):
            problems.append(f"{where}.sha must be a 40-char lowercase hex SHA")
    elif kind == "recheck":
        if ev.get("result") not in ("resolved", "partly", "missed"):
            problems.append(f"{where}.result must be resolved, partly or missed")
    else:
        problems.append(f"{where}.kind must be verdict, counter, resolution or recheck")
    return problems


def validate(rec):
    """Raise RecordError listing every problem with the record."""
    if not isinstance(rec, dict):
        raise RecordError("record must be a JSON object")
    problems = []
    if rec.get("schema") != SCHEMA:
        problems.append(f"schema must be {SCHEMA!r}")
    if not RUN_ID_RE.match(str(rec.get("run_id", ""))):
        problems.append("run_id must match [A-Za-z0-9._-]{1,64}")
    if rec.get("skill") not in SKILLS:
        problems.append(f"skill must be one of {sorted(SKILLS)}")
    if not isinstance(rec.get("phase"), str) or not rec.get("phase"):
        problems.append("phase must be a non-empty string")
    if not _is_int(rec.get("round")) or rec["round"] < 1:
        problems.append("round must be an integer >= 1")
    if rec.get("adversary") not in ADVERSARIES:
        problems.append(f"adversary must be one of {sorted(ADVERSARIES)}")
    if not SHA_RE.match(str(rec.get("head_sha", ""))):
        problems.append("head_sha must be a 40-char lowercase hex SHA")
    prev = rec.get("prev_head_sha")
    if prev is not None and not SHA_RE.match(str(prev)):
        problems.append("prev_head_sha must be null or a 40-char lowercase hex SHA")
    findings = rec.get("findings")
    if not isinstance(findings, list):
        problems.append("findings must be a list")
        findings = []
    seen = set()
    for i, f in enumerate(findings):
        where = f"findings[{i}]"
        if not isinstance(f, dict):
            problems.append(f"{where} must be an object")
            continue
        fid = str(f.get("id", ""))
        if not FINDING_ID_RE.match(fid):
            problems.append(f"{where}.id {fid!r} must look like X-001")
        elif fid in seen:
            problems.append(f"{where}.id {fid} is duplicated")
        seen.add(fid)
        if f.get("origin") not in MODELS:
            problems.append(f"{where}.origin must be one of {sorted(MODELS)}")
        if f.get("severity") not in SEVERITIES:
            problems.append(f"{where}.severity must be one of {sorted(SEVERITIES)}")
        if f.get("status") not in STATUSES:
            problems.append(f"{where}.status must be one of {sorted(STATUSES)}")
        if "claude_confirmed" in f and not isinstance(f["claude_confirmed"], bool):
            problems.append(f"{where}.claude_confirmed must be a boolean")
        for key in ("title", "category", "rationale"):
            if not isinstance(f.get(key), str):
                problems.append(f"{where}.{key} must be a string")
        if isinstance(f.get("title"), str) and not f["title"].strip():
            problems.append(f"{where}.title must not be empty")
        path = f.get("path")
        if path is not None and (not isinstance(path, str) or not path):
            problems.append(f"{where}.path must be null or a non-empty string")
        line = f.get("line")
        if line is not None and (not _is_int(line) or line < 1):
            problems.append(f"{where}.line must be null or an integer >= 1")
        events = f.get("events")
        if not isinstance(events, list):
            problems.append(f"{where}.events must be a list")
        else:
            for j, ev in enumerate(events):
                problems.extend(_event_problems(f"{where}.events[{j}]", ev))
    if problems:
        raise RecordError("; ".join(problems))


def marker(run_id, finding_id, rnd, index):
    return f"<!-- audit:v1 run={run_id} finding={finding_id} event={rnd}.{index} -->"


def summary_marker(run_id, rnd, part):
    return f"<!-- audit:v1 run={run_id} summary round={rnd} part={part} -->"


def listed_marker(run_id, ids):
    return f"<!-- audit:v1 run={run_id} listed={','.join(sorted(set(ids)))} -->"


def parse_marker(body):
    match = MARKER_RE.search(body or "")
    if not match:
        return None
    return {
        "run": match["run"], "finding": match["finding"],
        "round": int(match["round"]), "index": int(match["index"]),
        "marker": match.group(0),
    }


_PK = "PRIVATE" + " KEY"
# The one list of secret formats: redact() uses it on model output, and
# secret_scan.py uses it on everything sent to the adversary model.
# The sk- patterns need a left boundary: without it, kebab-case words such as
# "task-..." or "risk-..." matched as OpenAI keys. The jwt and url-credentials
# patterns start only where their run starts (a lookbehind, not \b), so one long
# line of near-matches costs linear time, not quadratic; test_secret_scan.py
# LinearTimeTests checks every pattern on a 2 MB line.
SECRET_PATTERNS = [
    ("github-token", re.compile(r"(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,})")),
    ("aws-key-id", re.compile(r"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b")),
    ("anthropic-key", re.compile(r"(?<![A-Za-z0-9_-])sk-ant-[A-Za-z0-9_-]{20,}")),
    ("openai-key", re.compile(r"(?<![A-Za-z0-9_-])sk-(?!ant-)[A-Za-z0-9_-]{20,}")),
    ("gitlab-token", re.compile(r"(?<![A-Za-z0-9_-])glpat-[0-9A-Za-z_-]{20,}")),
    ("npm-token", re.compile(r"(?<![A-Za-z0-9_-])npm_[A-Za-z0-9]{36}")),
    ("huggingface-token", re.compile(r"(?<![A-Za-z0-9_-])hf_[A-Za-z]{34,}")),
    ("pypi-token", re.compile(r"(?<![A-Za-z0-9_-])pypi-AgEIcHlwaS5vcmc[A-Za-z0-9_-]{50,}")),
    ("sendgrid-key", re.compile(r"(?<![A-Za-z0-9_-])SG\.[A-Za-z0-9_-]{22}\.[A-Za-z0-9_-]{43}")),
    ("slack-token", re.compile(r"\bxox[abposr]-[A-Za-z0-9-]{10,}")),
    ("google-api-key", re.compile(r"\bAIza[0-9A-Za-z_-]{35}")),
    ("stripe-key", re.compile(r"\b(?:sk|rk)_(?:live|test)_[0-9A-Za-z]{16,}")),
    ("url-credentials", re.compile(
        r"(?<![a-z0-9+.-])[a-z][a-z0-9+.-]{0,30}://[^/\s:@]{1,256}:[^/\s@]{1,256}@")),
    ("private-key", re.compile(
        r"-----BEGIN [A-Z ]*" + _PK + r"-----[\s\S]*?(?:-----END [A-Z ]*" + _PK + r"-----|\Z)")),
    ("jwt", re.compile(r"(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}")),
]
TRUNC_NOTE = "\n\n… truncated ({n} chars); full record in the run dir"

# These heuristics apply to audit text only. Chunked or other encodings and
# paraphrase can still pass. Withholding unconfirmed adversary text is the defence.
BASE64_RUN = re.compile(r"[A-Za-z0-9+/]{48,}={0,2}")
URLSAFE_RUN = re.compile(r"[A-Za-z0-9_-]{48,}")
HEX_RUN = re.compile(r"[A-Fa-f0-9]{41,}")


def _mixed(run):
    return re.search("[A-Z]", run) and re.search("[a-z]", run) and re.search("[0-9]", run)


def _base64_candidate(run):
    if "/" not in run:
        return _mixed(run)
    return any(len(part) >= 32 and _mixed(part) for part in run.rstrip("=").split("/"))


def _redact_known(text):
    counts = Counter()
    for name, rx in SECRET_PATTERNS:
        text, n = rx.subn(f"[REDACTED:{name}]", text)
        if n:
            counts[name] += n
    return text, counts


def redact(text):
    """Mask secrets and long encoded runs in audit text. Returns (text, counts)."""
    text, counts = _redact_known(text)
    # Scan the original runs in each alphabet. Replacing an alphanumeric
    # prefix first could leave the rest of a longer URL-safe token exposed.
    spans = merge((m.span() for m in BASE64_RUN.finditer(text) if _base64_candidate(m[0])),
                  (m.span() for m in URLSAFE_RUN.finditer(text) if _mixed(m[0])),
                  (m.span() for m in HEX_RUN.finditer(text)))
    pieces, end = [], 0
    for start, stop in spans:
        if start >= end:
            pieces.extend((text[end:start], "[REDACTED:encoded]"))
            counts["encoded"] += 1
        end = max(end, stop)
    pieces.append(text[end:])
    return "".join(pieces), counts


def neutralize_mentions(text):
    # Apply inside code too. A partial Markdown parser could disagree with GitHub.
    return re.sub(r"@(?=[A-Za-z0-9])", "@\u200b", text)


def posted_text(text):
    body, counts = redact(text)
    return neutralize_mentions(body), counts


def truncate(text, limit=MAX_BODY):
    """Cut text at a line boundary so the result, note included, fits in limit."""
    if len(text) <= limit:
        return text
    room = limit - 100
    cut = text.rfind("\n", 0, room)
    if cut <= 0:
        cut = room
    return text[:cut] + TRUNC_NOTE.format(n=len(text) - cut)


def finalize(content, mark):
    """Redact, truncate to leave room for the marker, then append the marker."""
    body, counts = posted_text(content)
    body = truncate(body, MAX_BODY - len(mark) - 1)
    return body + "\n" + mark, counts


def _sha7(sha):
    return sha[:7]


def claude_confirmed(f):
    return (f.get("origin") != "claude" and f.get("status") == "survivor"
            and (f.get("claude_confirmed") is True or any(
                e.get("by") == "claude" and e.get("kind") == "verdict" and e.get("verdict") == "confirm"
                for e in f.get("events", []))))


def postable_finding(f, self_authored):
    """Return the public copy, or None when only the finding's summary row is public."""
    if self_authored:
        return f
    if f.get("origin") != "claude" and not claude_confirmed(f):
        return None
    placeholder = "(adversary text not posted on a PR you did not write)"
    return dict(f, events=[e if e.get("by") == "claude" else dict(e, text=placeholder)
                           for e in f["events"]])


def opener_content(rec, f):
    return (
        f"**[{TAG[f['origin']]}] [{f['severity']}] {f['category']}** — {f['title']}\n\n"
        f"{f['rationale']}\n\n"
        f"Round {rec['round']} · {rec['phase']} · reviewed at `{_sha7(rec['head_sha'])}`"
    )


def event_content(rec, ev):
    kind = ev["kind"]
    if kind == "verdict":
        head = f"verdict: {ev['verdict']}"
    elif kind == "counter":
        head = "counter"
    elif kind == "resolution":
        if ev["resolution"] == "fixed":
            head = f"fixed in `{_sha7(ev['sha'])}`" if ev.get("sha") else "fixed (not yet committed)"
        else:
            head = ev["resolution"]
    else:
        head = f"re-check: {ev['result']}"
    return (
        f"**[{TAG[ev['by']]}] {head}** — {ev['text']}\n\n"
        f"Round {rec['round']} · reviewed at `{_sha7(rec['head_sha'])}`"
    )


def should_resolve(f, rec):
    """Refuted findings close at once. Any other finding closes only when the latest
    re-check in this record says "resolved" and comes from the adversary. With a
    claude-only adversary, a re-check from any model counts."""
    if f["status"] == "rejected":
        return True
    for e in reversed(f["events"]):
        if e["kind"] == "recheck":
            return e.get("result") == "resolved" and (e["by"] == rec["adversary"] or rec["adversary"] == "claude-only")
    return False


def outcome(f):
    if f["status"] == "rejected":
        return "refuted"
    for e in reversed(f["events"]):
        if e["kind"] == "recheck":
            return f"re-check: {e['result']}"
        if e["kind"] == "resolution":
            return e["resolution"]
    return "confirmed" if f["status"] == "survivor" else "unconfirmed"


def _prev_suffix(rec):
    """Return ' (previous `<sha7>`)' or '' for prev_head_sha."""
    prev = rec.get("prev_head_sha")
    return f" (previous `{_sha7(prev)}`)" if prev else ""


def _cell(text):
    return str(text).replace("|", "\\|").replace("\n", " ")


NO_ROOM_NOTE = "Details for findings with no thread were too long to include; they are in the run dir."


def _summary_lines(rec, rows, redacted, failures):
    prev_txt = _prev_suffix(rec)
    title = f"**{rec['skill']} · {rec['phase']} · Round {rec['round']}"
    title, _ = posted_text(title)
    tail = f"** · adversary: {rec['adversary']} · reviewed `{_sha7(rec['head_sha'])}`{prev_txt}"
    counts = Counter(r["outcome"] for r in rows)
    parts = [f"{sum(1 for r in rows if r['new'])} new"] + [f"{n} {k}" for k, n in sorted(counts.items())]
    count_line = f"{len(rows)} findings: " + " · ".join(parts)
    footer = f"Redacted: {redacted} · Posting failures: {failures}"
    return title, tail, count_line, footer


def summary_bodies(rec, rows, redacted, failures, details="", limit=MAX_BODY):
    title, tail, count_line, footer = _summary_lines(rec, rows, redacted, failures)
    table_head = "| id | severity | origin | this round | thread |\n|---|---|---|---|---|"
    lines = []
    for r in rows:
        note = r['note'] or 'unknown'
        note, _ = redact(note)
        status = r["outcome"]
        if status == "withheld":
            status = "withheld: not confirmed by Claude"
            link = "—"
        elif r["thread"]:
            # A GitHub repository name can itself look like an encoded run.
            url, _ = _redact_known(r["thread"])
            link = f"[thread]({url})" + (f" ({_cell(note)})" if r["note"] else "")
        else:
            link = f"no thread: {_cell(note)}"
        row = f"| {_cell(r['id'])} | {_cell(r['severity'])} | {_cell(r['origin'])} | {_cell(status)} | {link} |"
        lines.append(neutralize_mentions(row))
    fixed = len(title) + len(tail) + len(count_line) + len(table_head) + len(footer) + 200
    budget = limit - fixed
    chunks = [[]]
    size = 0
    for ln in lines:
        if chunks[-1] and size + len(ln) + 1 > budget:
            chunks.append([])
            size = 0
        chunks[-1].append(ln)
        size += len(ln) + 1
    n = len(chunks)
    bodies = []
    for i, chunk in enumerate(chunks, 1):
        numbered = f" ({i}/{n})" if n > 1 else ""
        body = "\n".join([title + numbered + tail, count_line, "", table_head, *chunk, "", footer])
        mark = summary_marker(rec["run_id"], rec["round"], i)
        if i == n and details:
            details, _ = posted_text(details)
            room = limit - len(body) - len(mark) - 4
            if room > 200:
                closing = "\n</details>" if details.endswith("\n</details>") else ""
                body += "\n\n" + truncate(details.removesuffix(closing), room - len(closing)) + closing
            elif room > len(NO_ROOM_NOTE) + 4:
                body += "\n\n" + NO_ROOM_NOTE
        bodies.append(body + "\n" + mark)
    return bodies


def _quote(text):
    return "> " + text.replace("\n", "\n> ")


def _escape_details(text):
    return re.sub(r"</?details", lambda m: "&lt;" + m[0][1:], text, flags=re.IGNORECASE)


def _round_text(text):
    return _escape_details(posted_text(text)[0])


def round_summary(rec, rows, listed_before, redacted, failures, limit=MAX_BODY):
    """Render one summary, returning its body, cut ids, and cumulative listed ids.

    Raise ValueError if the required table and footer cannot fit within limit.
    """
    title, tail, count_line, footer = _summary_lines(rec, rows, redacted, failures)
    lines = [_escape_details(title) + tail, count_line, "",
             "| id | severity | origin | this round |", "|---|---|---|---|"]
    outcomes = {}
    for row in rows:
        status = row["outcome"]
        if status == "withheld":
            status = "withheld: not confirmed by Claude"
        else:
            outcomes[row["id"]] = _round_text(status)
        cells = (row["id"], row["severity"], row["origin"], status)
        lines.append(neutralize_mentions("| " + " | ".join(map(_cell, cells)) + " |"))
    header = "\n".join(lines)

    blocks = {}
    candidates = []
    cut_note = "… cut; full text in the run-dir record"

    def add_text(fid, parts, text, render):
        full = render(text)
        if len(text) > 200:
            short = render(text[:200] + cut_note)
            if len(short) < len(full):
                candidates.append((len(text), fid, len(parts), short))
        parts.append(full)

    rec = dict(rec, phase=_round_text(rec["phase"]))
    for f in rec["findings"]:
        fid = f["id"]
        if fid not in outcomes:
            continue
        parts = [f"<details><summary><b>{fid}</b> · {outcomes[fid]}</summary>"]
        public = dict(f, title=_round_text(f["title"]), category=_round_text(f["category"]))
        if fid in listed_before:
            parts.append(opener_content(rec, dict(public, rationale="rationale: see an earlier round")))
        else:
            add_text(fid, parts, _round_text(f["rationale"]),
                     lambda text: opener_content(rec, dict(public, rationale=text)))
        for event in f["events"]:
            add_text(fid, parts, _round_text(event["text"]),
                     lambda text: _quote(event_content(rec, dict(event, text=text))))
        parts.append("</details>")
        blocks[fid] = parts

    cut_ids = set()
    listed_ids = set(listed_before) | blocks.keys()
    run_id = rec["run_id"]
    mark = summary_marker(run_id, rec["round"], 1)

    def ending():
        cut_line = f"\nCut to fit: {', '.join(sorted(cut_ids))}" if cut_ids else ""
        return f"{footer}{cut_line}\n{listed_marker(run_id, listed_ids)}\n{mark}"

    # Include the blank line after each block and between its parts.
    size = len(header) + 2 + sum(sum(len(part) + 2 for part in parts) for parts in blocks.values())
    if size + len(ending()) > limit:
        candidates.sort(key=lambda candidate: candidate[0], reverse=True)
        for _, fid, index, short in candidates:
            parts = blocks[fid]
            size += len(short) - len(parts[index])
            parts[index] = short
            cut_ids.add(fid)
            if fid not in listed_before:
                listed_ids.discard(fid)
            if size + len(ending()) <= limit:
                break

    while size + len(ending()) > limit and blocks:
        fid, parts = blocks.popitem()
        size -= sum(len(part) + 2 for part in parts)
        cut_ids.add(fid)
        if fid not in listed_before:
            listed_ids.discard(fid)

    tail = ending()
    if size + len(tail) > limit:
        raise ValueError("round summary table and footer exceed the body limit")
    return "\n\n".join([header, *("\n\n".join(parts) for parts in blocks.values()), tail]), cut_ids, listed_ids


def no_thread_details(rec, findings):
    if not findings:
        return "", Counter()
    parts = ["<details><summary>Findings with no inline thread</summary>", ""]
    for f in findings:
        parts.append(f"**{f['id']}** · " + opener_content(rec, f))
        for e in f["events"]:
            parts.append(_quote(event_content(rec, e)))
        parts.append("")
    parts.append("</details>")
    return posted_text("\n".join(parts))


def trailing_line(body):
    """Last non-empty line of a comment body, stripped ("" if none)."""
    if not body:
        return ""
    lines = body.strip().split("\n")
    for line in reversed(lines):
        stripped = line.strip()
        if stripped:
            return stripped
    return ""


def parse_listed(body):
    """Read the listed marker immediately above the trailing summary marker."""
    lines = (line for line in reversed((body or "").split("\n")) if line.strip())
    summary = next(lines, "").strip()
    if not re.fullmatch(r"<!-- audit:v1 run=[A-Za-z0-9._-]{1,64} summary round=\d+ part=\d+ -->", summary):
        return None
    line = next(lines, "").removesuffix("\r")
    match = re.fullmatch(r"<!-- audit:v1 run=(?P<run>[A-Za-z0-9._-]{1,64}) listed=(?P<ids>[^ ]*) -->", line)
    if not match:
        return None
    ids = set(match["ids"].split(",")) if match["ids"] else set()
    if any(not FINDING_ID_RE.fullmatch(fid) for fid in ids):
        return None
    return match["run"], ids


def markdown(rec):
    prev_txt = _prev_suffix(rec)
    lines = [
        f"## {rec['skill']} · {rec['phase']} · Round {rec['round']}", "",
        f"Adversary: {rec['adversary']} · reviewed `{_sha7(rec['head_sha'])}`{prev_txt}", "",
    ]
    for f in rec["findings"]:
        where = f" · `{f['path']}:{f['line']}`" if f.get("path") and f.get("line") else (
            f" · `{f['path']}`" if f.get("path") else "")
        lines += [f"### {f['id']} · {outcome(f)}{where}", "", opener_content(rec, f), ""]
        for e in f["events"]:
            lines += [_quote(event_content(rec, e)), ""]
    return redact("\n".join(lines))
