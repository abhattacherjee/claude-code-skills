#!/usr/bin/env python3
"""Report the release branch, numbered milestones and open work leading to the next release."""
import argparse
import importlib.util
import json
import re
import shlex
import subprocess
from collections import defaultdict
from datetime import datetime
from pathlib import Path
from urllib.parse import quote


def _load_github_board_lib():
    """lib/config.py of the plugin this script ships in (found from this file, never from HOME)."""
    path = Path(__file__).resolve().parents[3] / "lib" / "config.py"
    spec = importlib.util.spec_from_file_location("github_board_config", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


gbconfig = _load_github_board_lib()
WEEKLY_FOCUS = Path(__file__).resolve().parents[2] / "plan-week" / "scripts" / "weekly-focus.py"
BRANCH_QUERY = """query($owner:String!, $name:String!) {
  repository(owner:$owner,name:$name) {
    ref(qualifiedName:"refs/heads/develop"){name}
    defaultBranchRef{name}
  }
}"""


class ReadError(Exception):
    pass


def gh(*args):
    try:
        result = subprocess.run(["gh", *args], stdin=subprocess.DEVNULL, capture_output=True,
                                text=True, timeout=120)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise ReadError(str(exc)) from exc
    if result.returncode:
        lines = result.stderr.strip().splitlines()
        raise ReadError(lines[0] if lines else f"gh {' '.join(args)} exited {result.returncode}")
    return result.stdout


# The shared parsers own tag selection and pagination. Give their private import here
# the same timeout and closed stdin as the other reads in this report.
def gh_pages(path, what, repo):
    try:
        return gh("api", path, "--paginate")
    except ReadError as exc:
        raise ReadError(f"could not list {what} for {repo}: {exc}") from exc


gbconfig._gh_pages = gh_pages


def count(value, field):
    if type(value) is not int or value < 0:
        raise ReadError(f"invalid {field} count from gh: {value!r}")
    return value


def release_history(repo, branch):
    tag = gbconfig.newest_version_tag(repo)
    date = ahead = behind = None
    if tag:
        stamp = gh("api", f"repos/{repo}/commits/{tag}", "--jq", ".commit.committer.date").strip()
        date = datetime.fromisoformat(stamp.replace("Z", "+00:00")).date().isoformat()
    if branch is None:
        owner, name = repo.split("/")
        # -f, not -F: -F turns a name like 123 or true into a non-string GraphQL value.
        reply = json.loads(gh("api", "graphql", "-f", f"query={BRANCH_QUERY}",
                              "-f", f"owner={owner}", "-f", f"name={name}"))
        if reply.get("errors"):
            raise ReadError(f"branch query failed: {reply['errors']}")
        repository = reply["data"]["repository"]
        ref = repository["ref"]
        if ref is None:
            ref = repository["defaultBranchRef"]
        if not ref or not isinstance(ref["name"], str) or not ref["name"]:
            raise ReadError(f"no release branch found for {repo}")
        branch = ref["name"]
    if tag:
        comparison = json.loads(gh("api", f"repos/{repo}/compare/{tag}...{quote(branch)}",
                                   "--jq", "{ahead_by, behind_by}"))
        ahead = count(comparison["ahead_by"], "ahead_by")
        behind = count(comparison["behind_by"], "behind_by")
    return dict(last_tag=tag, tag_date=date, branch=branch, commits_since=ahead, behind_by=behind)


# Copied from plan-week's weekly-focus.py so both read PR bodies the same way;
# test_release_focus.py checks they stay identical. The signal is a hint, never a refusal.
#
# Comments, as GitHub renders them (checked with `gh api markdown`, #400): a <!-- that starts
# a line (up to 3 spaces) hides everything up to the next -->, or to the end. A mid-line <!--
# is a comment only when --> closes it in the same paragraph; otherwise GitHub shows it as
# text, and a Closes #N after it counts.
# A line-start <!-- may follow block quote and list markers ("> <!-- x", "- <!-- x",
# "1. <!-- x"): up to 3 spaces, any run of markers, up to 3 spaces.
# Known limits: a stripped region becomes a space, so "Fixes `#1` #44" marks #44. Only a
# blank line or a line-start <!-- ends a paragraph here; GitHub also ends one at a heading,
# list item or fence. Indented code (4 spaces or a tab) is never stripped.
CLOSING_RE = re.compile(
    r"(?i)\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)[ \t]*:?[ \t]+"
    r"(?:(?:([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+))?#|"
    r"https?://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/issues/)(\d+)\b")
NON_TEXT_RE = re.compile(r"<!--.*?(?:-->|\Z)|```.*?```|~~~.*?~~~|`[^`\n]*`", re.S)
# Each marker is followed by its own run of up to 3 spaces, so the pattern cannot match the same
# text two ways (no backtracking blow-up).
LINE_PREFIX = r" {0,3}(?:(?:>|[-*+](?= )|\d{1,9}[.)](?= )) {0,3})*"
LINE_PREFIX_RE = re.compile(LINE_PREFIX)
PREFIX_CHARS = frozenset(" >-*+0123456789.)")
PARAGRAPH_END_RE = re.compile(r"\n[ \t\r]*\n|\n(?=" + LINE_PREFIX + r"<!--)")


def _unclosed_mid_line_openers(text):
    """Offsets of each mid-line <!-- that no --> closes within its paragraph. Linear time."""
    found = []
    start = 0
    ends = [m.start() for m in PARAGRAPH_END_RE.finditer(text)] + [len(text)]
    for end in ends:
        last_close = text.rfind("-->", start, end)
        at = text.find("<!--", start, end)
        while at != -1:
            # Walk back over the characters a line prefix can hold, then match that run.
            before = at
            while before > start and text[before - 1] in PREFIX_CHARS:
                before -= 1
            line_start = ((before == 0 or text[before - 1] == "\n")
                          and LINE_PREFIX_RE.fullmatch(text, before, at) is not None)
            if not line_start and at + 4 > last_close:
                found.append(at)
            at = text.find("<!--", at + 4, end)
        start = end
    return found


def strip_non_text(body):
    """The body with comments and code replaced by a space, as text GitHub would not show."""
    text = body or ""
    parts, done = [], 0
    for at in _unclosed_mid_line_openers(text):
        # GitHub shows this <!-- as text: break it so NON_TEXT_RE does not hide the rest.
        parts += [text[done:at], "<!- -"]
        done = at + 4
    return NON_TEXT_RE.sub(" ", "".join(parts) + text[done:])


def closing_issues(repo, prs):
    numbers = set()
    for pr in prs:
        for ref in pr["closingIssuesReferences"]:
            source = ref.get("repository")
            if source:
                full_name = source.get("nameWithOwner") or f"{source['owner']['login']}/{source['name']}"
                same_repo = full_name.casefold() == repo.casefold()
            else:
                issue_url = f"https://github.com/{repo}/issues/{ref['number']}"
                same_repo = ref["url"].casefold() == issue_url.casefold()
            if same_repo:
                numbers.add(ref["number"])
        text = strip_non_text(pr["body"])
        for m in CLOSING_RE.finditer(text):
            owner, name = (m.group(1), m.group(2)) if m.group(2) else (m.group(3), m.group(4))
            if not name or f"{owner}/{name}".casefold() == repo.casefold():
                numbers.add(int(m.group(5)))
    return numbers


def object_list(raw, what):
    rows = json.loads(raw)
    if not isinstance(rows, list) or not all(isinstance(row, dict) for row in rows):
        raise ReadError(f"expected a list of {what} from gh")
    return rows


def read_issues(repo, notes):
    args = ["issue", "list", "--repo", repo, "--state", "open", "--limit", "1000", "--json"]
    fields = "number,title,labels,milestone"
    try:
        raw = gh(*args, fields + ",projectItems")
    except ReadError as exc:
        notes.append(f"board status not read ({exc})")
        raw = gh(*args, fields)
    issues = object_list(raw, "issues")
    if len(issues) == 1000:
        notes.append("1000 open issues returned (the limit), so the list may be cut.")
    prs = object_list(gh("pr", "list", "--repo", repo, "--state", "open", "--limit", "1000",
                         "--json", "number,body,closingIssuesReferences"), "PRs")
    if len(prs) == 1000:
        notes.append("1000 open PRs returned (the limit), so in-progress may be undercounted.")
    closing = closing_issues(repo, prs)
    result = []
    for row in issues:
        labels = [label["name"] for label in row["labels"]]
        priority = min((label for label in labels if re.match(r"^P[0-9]", label)),
                       default="unprioritised")
        statuses = ((item.get("status") or {}).get("name") for item in row.get("projectItems") or [])
        on_board = any((status or "").casefold() == "in progress" for status in statuses)
        milestone = row["milestone"]
        result.append(dict(number=row["number"], title=row["title"], labels=labels,
                           priority=priority, milestone=milestone["title"] if milestone else None,
                           in_progress=row["number"] in closing or on_board))
    return sorted(result, key=lambda issue: (issue["priority"], issue["number"]))


def below_current(m, current):
    # At or below: an equal version (v1.7.0 beside v1.7) ships with the current one too.
    return m is not current and gbconfig.numbered_key(m["title"]) <= gbconfig.numbered_key(current["title"])


def numbered_milestones(rows, by_title, tag, configured, limit, notes):
    numbered, milestone_flags = [], []
    tag_key = gbconfig._version_key(tag)
    for row in rows:
        title, state = row["title"], row["state"]
        if not isinstance(title, str) or state not in ("open", "closed"):
            raise ReadError("milestone missing its title or state")
        if state == "closed":
            continue
        key = gbconfig.numbered_key(title)
        label = f"{title} #{row['number']}"
        if key is not None:
            opened = count(row["open_issues"], "open_issues")
            count(row["closed_issues"], "closed_issues")
            if tag_key is not None and key <= tag_key:
                action = f"move its {opened} open issues, then close it" if opened else "close it"
                text = f"{label} is at or below {tag} (open={opened}): {action}."
                milestone_flags.append(dict(kind="SHIPPED", milestone=title, text=text))
            else:
                progress = sorted(i["number"] for i in by_title[title] if i["in_progress"])
                numbered.append(dict(row, in_progress=progress))
            if gbconfig._version_key(title) is None:
                text = (f"{label}: text after the version; release-reconcile and move-card "
                        "read only titles that are exactly X.Y or X.Y.Z, with or without a leading v (#325).")
                milestone_flags.append(dict(kind="VERSION-TITLE", milestone=title, text=text))
        # A milestone paused on purpose says so in its title; only a stray mention is noise.
        if "paused" in (row["description"] or "").casefold() and "paused" not in title.casefold():
            text = f'{label}: the description mentions "paused", so plan-week skips it (#349). Reword it.'
            milestone_flags.append(dict(kind="PAUSED-WORDING", milestone=title, text=text))

    # Order: the current (the configured one, else the lowest), then strictly higher versions
    # ascending, then those at or below it. A milestone at or below the current ships with or
    # before it, so it is never Next, and the search for Next goes on past it.
    def by_version(m):
        return (gbconfig.numbered_key(m["title"]), m["number"])

    pinned = next((m for m in numbered if m["title"] == configured), None)
    first = pinned or (min(numbered, key=by_version) if numbered else None)

    def order(m):
        below = m is not first and gbconfig.numbered_key(m["title"]) <= gbconfig.numbered_key(first["title"])
        return (m is not first, below) + by_version(m)

    numbered.sort(key=order)
    titles = [m["title"] for m in numbered]
    if configured and configured not in titles:
        states = {m["title"]: m["state"] for m in rows}
        reason = states.get(configured, "missing")
        if reason == "open":
            reason = "shipped" if gbconfig.numbered_key(configured) is not None else "unnumbered"
        fallback = f"using {titles[0]}" if titles else "no open numbered release remains"
        notes.append(f"configured next_release {configured} is {reason}; {fallback}.")

    flags = []
    active = [m["title"] for m in numbered if m["in_progress"]]
    if len(active) >= 2:
        text = (f"{len(active)} numbered milestones have work in progress: {', '.join(active)}. "
                f"Finish {titles[0]} first.")
        flags.append(dict(kind="PARALLEL", milestone=None, text=text))
    if len(titles) > limit:
        text = (f"{len(titles)} numbered milestones open, limit {limit}: "
                f"unnumber {', '.join(titles[limit:])} (rename each to a theme).")
        flags.append(dict(kind="TOO-MANY-NUMBERED", milestone=None, text=text))
    if numbered:
        first = numbered[0]
        for m in numbered:
            if below_current(m, first):
                text = (f"{m['title']} #{m['number']} is at or below the current release {first['title']}: "
                        f"it ships with or before it; move its issues into {first['title']} "
                        "or unnumber it.")
                flags.append(dict(kind="BELOW-CURRENT", milestone=m["title"], text=text))
    return numbered, flags + milestone_flags


def handoff(repo, current, following, by_title, owner=None):
    lines = []
    repo_owner, repo_name = repo.split("/")
    # plan-week keys are repo#N under its configured owner, so another owner's repo cannot be set.
    foreign = bool(owner) and owner.casefold() != repo_owner.casefold()
    if foreign:
        lines.append(f"plan-week tracks {owner}'s repos; {repo} belongs to {repo_owner}, "
                     "so set its cards by hand.")
    for milestone, focus in ([] if foreign else [(current, '"This week"'), (following, "Next")]):
        if milestone and by_title[milestone["title"]]:
            keys = " ".join(f"{repo_name}#{i['number']}" for i in by_title[milestone["title"]])
            lines.append(f"python3 {shlex.quote(str(WEEKLY_FOCUS))} set {focus} {keys}")
    if current:
        title, opened = current["title"], current["open_issues"]
        if opened:
            lines.append(f"/release once {title} has no open issues (open now: {opened})")
        else:
            lines.append(f"/release now: {title} has no open issues")
    return lines


def release_focus(repo, branch, cfg):
    history = release_history(repo, branch)
    notes = []
    if history["behind_by"]:
        notes.append(f"warning: {history['last_tag']} is not in {history['branch']}'s history "
                     "(a squashed release, or a tag on main not yet merged back?), so the count "
                     "may include released work.")
    rows = gbconfig.fetch_milestone_rows(repo)
    issues = read_issues(repo, notes)
    by_title = defaultdict(list)
    for issue in issues:
        by_title[issue["milestone"]].append(issue)
    limit = gbconfig.max_numbered_open(cfg)
    numbered, flags = numbered_milestones(rows, by_title, history["last_tag"],
                                          gbconfig.configured_next_release(cfg, repo), limit, notes)
    focus = numbered[:min(limit, 2)]
    current = focus[0] if focus else None
    following = focus[1] if len(focus) == 2 and not below_current(focus[1], current) else None
    titles = [m["title"] for m in (current, following) if m]
    pull_in = []
    for issue in issues:
        if issue["milestone"] not in titles:
            p1 = next((label for label in issue["labels"] if label.startswith("P1")), None)
            if p1:
                pull_in.append(dict(issue, priority=p1))
    return dict(repo=repo, **history, limit=limit, numbered=numbered, flags=flags,
                current=current["title"] if current else None,
                next=following["title"] if following else None,
                current_issues=by_title[current["title"]] if current else [],
                pull_in=pull_in, handoff=handoff(repo, current, following, by_title, cfg.get("owner")),
                notes=notes)


def text_report(report):
    lines = ["═══ RELEASE FOCUS"]
    branch = report["branch"]
    if report["last_tag"]:
        lines.append(f"last tag: {report['last_tag']} ({report['tag_date']}), "
                     f"{report['commits_since']} commits on {branch} since")
    else:
        lines.append(f"last tag: none, commits since: n/a (branch: {branch})")
    lines.append(f"numbered milestones: {len(report['numbered'])} open, limit {report['limit']} "
                 "(milestones.max_numbered_open); counts are GitHub's, PRs included")
    current, following = report["current"], report["next"]
    for m in report["numbered"]:
        title, progress = m["title"], m["in_progress"]
        line = (f"  {title}  #{m['number']}  open={m['open_issues']} closed={m['closed_issues']}"
                f"  in progress={len(progress)}")
        if progress:
            line += ": " + " ".join(f"#{n}" for n in progress)
        if title == current:
            line += "  [CURRENT]"
        elif title == following:
            line += "  [NEXT]"
        lines.append(line)
    lines.extend(f"[{flag['kind']}] {flag['text']}" for flag in report["flags"])
    if current:
        lines.append(f"current milestone {current}, open issues:")
        for issue in report["current_issues"]:
            priority = issue["priority"]
            fields = [f"#{issue['number']}", priority]
            others = ", ".join(label for label in issue["labels"] if label != priority)
            if others:
                fields.append(others)
            if issue["in_progress"]:
                fields.append("[IN PROGRESS]")
            lines.append("  " + "  ".join(fields + [issue["title"][:80]]))
    if current or report["pull_in"]:
        outside = " and ".join(title for title in (current, following) if title)
        lines.append(f"P1s outside {outside or 'numbered milestones'} (pull in):")
        for issue in report["pull_in"]:
            where = "in " + issue["milestone"] if issue["milestone"] else "no milestone"
            lines.append(f"  #{issue['number']}  {issue['priority']}  {where}  {issue['title'][:80]}")
        if not report["pull_in"]:
            lines.append("  (none)")
    if report["handoff"]:
        lines.append("handoff:")
        lines.extend("  " + line for line in report["handoff"])
    lines.extend("note: " + note for note in report["notes"])
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--repo", required=True, metavar="OWNER/REPO")
    parser.add_argument("--branch", metavar="NAME", help="compare against this release branch")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    if not gbconfig._repo_ok(args.repo):
        parser.error("--repo must be OWNER/REPO")
    if args.branch is not None and (not re.fullmatch(r"[A-Za-z0-9._/-]+", args.branch)
                                    or ".." in args.branch):
        parser.error("invalid --branch name")
    try:
        cfg = gbconfig.load()
    except gbconfig.ConfigError as exc:
        if exc.exit_code != 4:
            parser.exit(2, f"ERROR: {exc}\n")
        cfg = {}
    try:
        report = release_focus(args.repo, args.branch, cfg)
        output = json.dumps(report, indent=2) if args.json else text_report(report)
    except (gbconfig.MilestoneListError, ReadError, ValueError, TypeError, KeyError, AttributeError) as exc:
        parser.exit(1, f"ERROR: {exc}\n")
    print(output)


if __name__ == "__main__":
    main()
