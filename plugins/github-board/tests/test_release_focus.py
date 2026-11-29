"""Release focus and its opt-in integration with the per-milestone report."""
import json
import os
import shlex
import shutil
import subprocess
import sys
import time
from importlib import util

import pytest

import gbtest
from gbtest import SKILLS_DIR, WEEKLY_FOCUS, gh_calls, install_fake_gh, write_config


SCRIPTS = SKILLS_DIR / "plan-milestones" / "scripts"
FOCUS = SCRIPTS / "release-focus.py"
REPORT = SCRIPTS / "milestone-report.sh"
REPO = "octo-user/season-repo"
API = f"repos/{REPO}"
TAG = "v1.5.0"
GRAPH = ["api", "graphql"]
MILESTONES = ["api", f"{API}/milestones?state=all&per_page=100", "--paginate"]
OPEN = ["issue", "list", "--repo", REPO, "--state", "open", "--limit", "1000", "--json"]
FIELDS = "number,title,labels,milestone"
PRS = ["pr", "list", "--repo", REPO, "--state", "open", "--limit", "1000",
       "--json", "number,body,closingIssuesReferences"]
needs_jq = pytest.mark.skipif(shutil.which("jq") is None, reason="milestone-report uses jq")


def route(match, value):
    return {"match": [match], "stdout": json.dumps(value)}


def failure(match):
    return {"match": [match], "rc": 1, "stderr": "read denied\nmore details\n"}


def branch_reply(develop):
    return {"data": {"repository": {"ref": develop, "defaultBranchRef": {"name": "main"}}}}


def milestone(title, number, opened=0, closed=0, description=None, state="open"):
    return dict(title=title, number=number, state=state, description=description,
                open_issues=opened, closed_issues=closed, due_on=None)


def issue(number, title="Issue title", ms="v1.6", labels=(), boards=()):
    return dict(number=number, title=title, labels=[{"name": name} for name in labels],
                milestone={"title": ms} if ms else None, projectItems=boards)


def load_focus():
    spec = util.spec_from_file_location("release_focus_under_test", FOCUS)
    module = util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def run(tmp_path, *args, script=FOCUS, repo=REPO, config=None, overrides=(),
        milestones=(), issues=(), prs=(), owner="octo-user"):
    # First match wins. Keep the regular report's all-state issues separate from release reads.
    routes = [
        *overrides,
        route(f"{API}/tags", [{"name": TAG}]),
        {"match": [f"{API}/commits/{TAG}"], "stdout": "2026-11-18T23:59:59Z\n"},
        route("api graphql", branch_reply({"name": "develop"})),
        route(f"{API}/compare/{TAG}...", {"ahead_by": 14, "behind_by": 0}),
        route(MILESTONES[1], milestones),
        route(" ".join(OPEN), issues),
        route(" ".join(PRS), prs),
        route(f"issue list --repo {REPO} --state all", []),
    ]
    env = dict(os.environ, XDG_CONFIG_HOME=str(tmp_path / "config"),
               XDG_CACHE_HOME=str(tmp_path / "cache"), GB_PYTHON=sys.executable)
    if config is not None:
        write_config(tmp_path / "config", {"version": 1, "owner": owner, "milestones": config})
    env.update(install_fake_gh(tmp_path / "bin", routes, tmp_path / "gh.log"))
    return subprocess.run([script, "--repo", repo, *args], capture_output=True, text=True,
                          env=env, timeout=30)


def output(result):
    assert result.returncode == 0, result.stderr
    return result.stdout


def test_release_section_and_handoff(tmp_path):
    long_title = "warm-up " * 12
    issues = [issue(561), issue(560, long_title, labels=["bug", "P1"]),
              issue(600, ms="v1.7", labels=["P1"]), issue(580, ms="v1.9", labels=["P1"]),
              issue(581, ms=None, labels=["P1 urgent"]), issue(582, ms=None, labels=["P2"])]
    text = output(run(tmp_path, milestones=[milestone("v1.6", 12, 9, 3), milestone("v1.7", 13, 1),
                                            milestone("v1.9", 15, 1)], issues=issues,
                      prs=[dict(number=700, body="Closes #560", closingIssuesReferences=[])]))
    lines = text.splitlines()
    assert lines[:5] == [
        "═══ RELEASE FOCUS",
        "last tag: v1.5.0 (2026-11-18), 14 commits on develop since",
        "numbered milestones: 3 open, limit 2 (milestones.max_numbered_open); "
        "counts are GitHub's, PRs included",
        "  v1.6  #12  open=9 closed=3  in progress=1: #560  [CURRENT]",
        "  v1.7  #13  open=1 closed=0  in progress=0  [NEXT]",
    ]
    assert "[PARALLEL]" not in text
    assert lines[lines.index("current milestone v1.6, open issues:"):] == [
        "current milestone v1.6, open issues:",
        f"  #560  P1  bug  [IN PROGRESS]  {long_title[:80]}",
        "  #561  unprioritised  Issue title",
        "P1s outside v1.6 and v1.7 (pull in):",
        "  #580  P1  in v1.9  Issue title",
        "  #581  P1 urgent  no milestone  Issue title",
        "handoff:",
        f'  python3 {shlex.quote(str(WEEKLY_FOCUS))} set "This week" season-repo#560 season-repo#561',
        f"  python3 {shlex.quote(str(WEEKLY_FOCUS))} set Next season-repo#600",
        "  /release once v1.6 has no open issues (open now: 9)",
    ]
    calls = gh_calls(tmp_path / "gh.log")
    graph = calls[2]
    assert graph[:3] == ["api", "graphql", "-f"]
    # -f, never -F: gh turns -F values like 123 or true into non-strings.
    assert graph[4:] == ["-f", "owner=octo-user", "-f", "name=season-repo"]
    assert "-F" not in graph
    for fragment in ["query=", "repository(owner:$owner,name:$name)",
                     'ref(qualifiedName:"refs/heads/develop"){name}', "defaultBranchRef{name}"]:
        assert fragment in graph[3]
    assert calls == [
        ["api", f"{API}/tags", "--paginate"],
        ["api", f"{API}/commits/{TAG}", "--jq", ".commit.committer.date"], graph,
        ["api", f"{API}/compare/{TAG}...develop", "--jq", "{ahead_by, behind_by}"],
        MILESTONES, OPEN + [FIELDS + ",projectItems"], PRS,
    ]


def test_handoff_for_another_owners_repo_prints_one_line(tmp_path):
    data = dict(milestones=[milestone("v1.6", 12, 1), milestone("v1.7", 13, 1)],
                issues=[issue(1), issue(2, ms="v1.7")])
    report = json.loads(output(run(tmp_path, "--json", config={}, owner="Other-Org", **data)))
    assert report["next"] == "v1.7"
    assert report["handoff"] == [
        f"plan-week tracks Other-Org's repos; {REPO} belongs to octo-user, so set its cards by hand.",
        "/release once v1.6 has no open issues (open now: 1)"]
    assert not any(" set Next" in line or ' set "This week"' in line for line in report["handoff"])


def test_handoff_owner_match_ignores_case_and_no_config_keeps_set_lines(tmp_path):
    data = dict(milestones=[milestone("v1.6", 12, 1)], issues=[issue(1)])
    for kwargs in (dict(config={}, owner="OCTO-USER"), {}):
        handoff = json.loads(output(run(tmp_path, "--json", **kwargs, **data)))["handoff"]
        assert len(handoff) == 2 and handoff[0].endswith(' set "This week" season-repo#1')


def test_in_progress_sources_and_repo_boundaries(tmp_path):
    body = (f"Closes: #1. FIXED {REPO.upper()}#2; Resolve: https://github.com/{REPO}/issues/3\n"
            "Fixes octo-user/other-repo#9. Fixes https://github.com/octo-user/other-repo/issues/9. "
            "Encloses #9. pre_fix #9. Closed #9w. Resolves #9é.")
    refs = [{"number": 4, "repository": {"owner": {"login": "OCTO-USER"}, "name": "season-repo"}},
            {"number": 9, "repository": {"owner": {"login": "octo-user"}, "name": "other-repo"}},
            {"number": 6, "url": f"https://github.com/{REPO}/issues/6"},
            {"number": 9, "url": "https://github.com/octo-user/other-repo/issues/9"}]
    boards = [{"title": "Seasons", "status": None}, {"title": "Review", "status": {"name": None}},
              {"title": "Work", "status": {"optionId": "opt-a", "name": "iN pRoGrEsS"}}]
    issues = [issue(n) for n in (1, 2, 3, 4, 6, 9)] + [issue(5, ms="v1.7", boards=boards)]
    data = dict(milestones=[milestone("v1.7", 13, 1), milestone("v1.6", 12, 6)],
                issues=issues, prs=[dict(number=99, body=body, closingIssuesReferences=refs)])
    report = json.loads(output(run(tmp_path, "--json", **data)))
    assert report.keys() == set("repo last_tag tag_date branch commits_since behind_by limit numbered "
                                "current next flags current_issues pull_in handoff notes".split())
    assert report["repo"] == REPO
    assert [m["in_progress"] for m in report["numbered"]] == [[1, 2, 3, 4, 6], [5]]
    assert report["flags"] == [dict(kind="PARALLEL", milestone=None, text=(
        "2 numbered milestones have work in progress: v1.6, v1.7. Finish v1.6 first."))]
    assert [i["number"] for i in report["current_issues"] if i["in_progress"]] == [1, 2, 3, 4, 6]
    assert "[PARALLEL] " + report["flags"][0]["text"] in output(run(tmp_path, **data))


@pytest.mark.parametrize("keyword", ["fix #", "fixes #", "fixed #", "resolves #", "Closes: #"])
def test_each_closing_keyword_counts(keyword):
    pr = dict(number=1, body=f"{keyword}5", closingIssuesReferences=[])
    assert load_focus().closing_issues(REPO, [pr]) == {5}


@pytest.mark.parametrize("word", ["close", "closes", "closed", "fix", "fixes", "fixed",
                                  "resolve", "resolves", "resolved"])
def test_every_keyword_form_counts(word):
    pr = dict(number=1, body=f"{word} #5", closingIssuesReferences=[])
    assert load_focus().closing_issues(REPO, [pr]) == {5}


@pytest.mark.parametrize("scheme", ["https", "http"])
def test_full_issue_url_counts(scheme):
    pr = dict(number=1, body=f"Fixes {scheme}://github.com/{REPO}/issues/7", closingIssuesReferences=[])
    assert load_focus().closing_issues(REPO, [pr]) == {7}


@pytest.mark.parametrize("body, expected", [
    ("<!-- Fixes #42 -->Fixes #43", {43}),
    ("Fixes #4\n<!-- note\nCloses #5", {4}),
    ("Fixes #4 <!-- x --> Closes #5", {4, 5}),
    ("```\nCloses #42\n```\nCloses #44", {44}),
    ("`Closes #42` and Closes #43", {43}),
    ("Closes #1 `x` and `y`", {1}),
    # Known limit, shared with plan-week: a stripped region becomes a space.
    ("Fixes `#1` #44", {44}),
])
def test_comments_and_code_are_stripped_as_plan_week_does(body, expected):
    pr = dict(number=1, body=body, closingIssuesReferences=[])
    assert load_focus().closing_issues(REPO, [pr]) == expected


def test_many_unclosed_comments_are_stripped_quickly():
    body = "<!--" * 16000
    start = time.perf_counter()
    stripped = load_focus().strip_non_text(body)
    elapsed = time.perf_counter() - start
    assert elapsed < 0.5
    assert stripped == " "


def test_other_repos_do_not_count_in_either_form():
    body = (f"Fixes other-org/other#1. Fixes https://github.com/other-org/other/issues/2. "
            f"Fixes {REPO.upper()}#3. Fixes https://github.com/{REPO.lower()}/issues/4.")
    assert load_focus().closing_issues(REPO, [dict(number=1, body=body, closingIssuesReferences=[])]) == {3, 4}


def test_body_regexes_stay_identical_to_plan_weeks():
    wf = gbtest.load_weekly_focus()
    focus = load_focus()
    for name in ("CLOSING_RE", "NON_TEXT_RE"):
        assert getattr(focus, name).pattern == getattr(wf, name).pattern
        assert getattr(focus, name).flags == getattr(wf, name).flags


def test_dot_in_repo_name_is_literal():
    repo = "octo-user/season.repo"
    body = ("Fixes octo-user/season.repo#5. Fixes octo-user/seasonXrepo#6. "
            "Fixes https://github.com/octo-user/seasonXrepo/issues/8.")
    assert load_focus().closing_issues(repo, [dict(number=1, body=body, closingIssuesReferences=[])]) == {5}


def test_closing_keywords_in_comments_and_code_do_not_count(tmp_path):
    body = "<!-- Closes #42 -->\n```\nFixes #42\n```\n~~~\nResolves #42\n~~~\n`Closes #42`\nCloses #43"
    report = json.loads(output(run(tmp_path, "--json", milestones=[milestone("v1.6", 12, 2)],
                                   issues=[issue(42), issue(43)],
                                   prs=[dict(number=9, body=body, closingIssuesReferences=[])])))
    assert [i["number"] for i in report["current_issues"] if i["in_progress"]] == [43]


def test_open_pr_limit_adds_a_note(tmp_path):
    prs = [dict(number=n, body="", closingIssuesReferences=[]) for n in range(1, 1001)]
    report = json.loads(output(run(tmp_path, "--json", milestones=[milestone("v1.6", 12)], prs=prs)))
    assert "1000 open PRs returned (the limit), so in-progress may be undercounted." in report["notes"]
    assert not any("PRs returned" in n for n in json.loads(
        output(run(tmp_path, "--json", milestones=[milestone("v1.6", 12)], prs=prs[:999])))["notes"])


@pytest.mark.parametrize("limit, excess", [(None, "v1.8, v1.9, v1.10"), (3, "v1.9, v1.10"),
                                           (1, "v1.7, v1.8, v1.9, v1.10")])
def test_numbered_limit(tmp_path, limit, excess):
    rows = [milestone(f"v1.{n}", n) for n in [10, 9, 8, 7, 6]]
    text = output(run(tmp_path, config={"max_numbered_open": limit} if limit else None,
                      milestones=rows, issues=[issue(22, ms=None, labels=["P0", "P1"]),
                                               issue(23, ms="v1.7")]))
    assert (f"[TOO-MANY-NUMBERED] 5 numbered milestones open, limit {limit or 2}: "
            f"unnumber {excess} (rename each to a theme).") in text
    assert ("[NEXT]" in text) == (limit != 1)
    assert "  #22  P1  no milestone  Issue title" in text
    assert ("set Next " in text) == (limit != 1)
    assert "/release now: v1.6 has no open issues" in text


def test_shipped_themed_and_paused_flags(tmp_path):
    rows = [milestone("v1.5", 11), milestone("1.4.2", 6, 3),
            milestone("v1.6 — Fitness", 12, description="PAUSED for review"),
            milestone("Backlog", 3, description="previously Paused"),
            milestone("v1.7", 13, description="paused", state="closed")]
    text = output(run(tmp_path, milestones=rows))
    assert "numbered milestones: 1 open" in text
    assert "[SHIPPED] v1.5 #11 is at or below v1.5.0 (open=0): close it." in text
    assert "[SHIPPED] 1.4.2 #6 is at or below v1.5.0 (open=3): move its 3 open issues, then close it." in text
    assert ("[VERSION-TITLE] v1.6 — Fitness #12: text after the version; release-reconcile and "
            "move-card read only titles that are exactly X.Y or X.Y.Z, with or without a leading v (#325).") in text
    assert "[PAUSED-WORDING] v1.6 — Fitness #12:" in text
    assert "[PAUSED-WORDING] Backlog #3:" in text
    assert "v1.7" not in text


def test_paused_title_is_not_flagged(tmp_path):
    # A milestone paused on purpose says so in its title; flagging it is noise.
    rows = [milestone("Meal planner (paused)", 20, description="Paused until the fall."),
            milestone("Cooking PAUSED", 21, description="paused"),
            milestone("Garden", 22, description="Not paused, just quiet."),
            milestone("v1.6", 12, description="Ship it.")]
    text = output(run(tmp_path, milestones=rows))
    assert "[PAUSED-WORDING] Garden #22:" in text
    assert "[PAUSED-WORDING] Meal planner" not in text
    assert "[PAUSED-WORDING] Cooking PAUSED" not in text
    assert text.count("[PAUSED-WORDING]") == 1


def test_below_current_milestones_p1s_are_pulled_in(tmp_path):
    report = json.loads(output(run(tmp_path, "--json", config={"next_release": {REPO: "v1.8"}},
                                   milestones=[milestone("v1.6", 6, 1), milestone("v1.8", 8, 1)],
                                   issues=[issue(5, ms="v1.6", labels=["P1"]), issue(6, ms="v1.8")])))
    assert (report["current"], report["next"]) == ("v1.8", None)
    assert [i["number"] for i in report["pull_in"]] == [5]


def test_equal_version_is_below_current_never_next(tmp_path):
    rows = [milestone("v1.7", 7), milestone("v1.7.0", 8)]
    report = json.loads(output(run(tmp_path, "--json", milestones=rows,
                                   config={"next_release": {REPO: "v1.7"}})))
    assert (report["current"], report["next"]) == ("v1.7", None)
    below = [f for f in report["flags"] if f["kind"] == "BELOW-CURRENT"]
    assert [f["milestone"] for f in below] == ["v1.7.0"]
    assert "at or below the current release v1.7" in below[0]["text"]
    # No configured current: the lowest is current and its twin is flagged, not Next.
    report = json.loads(output(run(tmp_path, "--json", milestones=rows)))
    assert report["next"] is None
    assert [f["milestone"] for f in report["flags"] if f["kind"] == "BELOW-CURRENT"] == ["v1.7.0"]


@pytest.mark.parametrize("change", [dict(state="draft"), dict(closed_issues=None),
                                    dict(open_issues=-1), dict(open_issues=True)])
def test_malformed_milestone_row_exits_one_without_report(tmp_path, change):
    result = run(tmp_path, "--json", milestones=[dict(milestone("v1.6", 12, 1), **change)])
    assert (result.returncode, result.stdout) == (1, "")
    assert result.stderr.startswith("ERROR: ")


def test_no_p1s_prints_none_under_the_header(tmp_path):
    lines = output(run(tmp_path, milestones=[milestone("v1.6", 12, 1)],
                       issues=[issue(1), issue(2, ms=None, labels=["P2"])])).splitlines()
    at = lines.index("P1s outside v1.6 (pull in):")
    assert lines[at + 1] == "  (none)"
    assert not lines[at + 2].startswith("  #")


def test_lower_milestones_are_never_next_after_a_higher_configured_current(tmp_path):
    rows = [milestone(f"v1.{n}", n) for n in [6, 7, 8]]
    report = json.loads(output(run(tmp_path, "--json", milestones=rows,
                                   config={"next_release": {REPO.upper(): "v1.8"}})))
    assert (report["current"], report["next"]) == ("v1.8", None)
    assert [m["title"] for m in report["numbered"]] == ["v1.8", "v1.6", "v1.7"]
    assert "unnumber v1.7 " in report["flags"][0]["text"]
    below = [f for f in report["flags"] if f["kind"] == "BELOW-CURRENT"]
    assert [f["milestone"] for f in below] == ["v1.6", "v1.7"]
    assert below[0]["text"] == ("v1.6 #6 is at or below the current release v1.8: it ships with or before it; "
                                "move its issues into v1.8 or unnumber it.")
    assert report["notes"] == []


def test_next_skips_equal_versions_with_or_without_a_configured_current(tmp_path):
    rows = [milestone("v1.7", 7), milestone("v1.7.0", 8), milestone("v1.8", 9)]
    for config in (None, {"next_release": {REPO: "v1.7"}}):
        report = json.loads(output(run(tmp_path, "--json", milestones=rows, config=config)))
        assert (report["current"], report["next"]) == ("v1.7", "v1.8")
        assert [f["milestone"] for f in report["flags"] if f["kind"] == "BELOW-CURRENT"] == ["v1.7.0"]


def test_equal_versions_count_toward_the_limit(tmp_path):
    rows = [milestone("v1.7", 7), milestone("v1.7.0", 8), milestone("v1.8", 9)]
    report = json.loads(output(run(tmp_path, "--json", milestones=rows)))
    too_many = [f for f in report["flags"] if f["kind"] == "TOO-MANY-NUMBERED"]
    assert "unnumber v1.7.0 " in too_many[0]["text"] and "v1.8" not in too_many[0]["text"].split("unnumber")[1]


def test_next_is_the_lowest_version_above_a_configured_current(tmp_path):
    rows = [milestone(f"v1.{n}", n) for n in [9, 6, 8, 7]]
    text = output(run(tmp_path, config={"max_numbered_open": 4,
                                        "next_release": {REPO: "v1.7"}}, milestones=rows))
    order = [line.split()[0] for line in text.splitlines() if line.startswith("  v1.")]
    assert order == ["v1.7", "v1.8", "v1.9", "v1.6"]
    assert "v1.8  #8  open=0 closed=0  in progress=0  [NEXT]" in text
    assert "[BELOW-CURRENT] v1.6 #6 is at or below the current release v1.7:" in text
    assert text.count("[BELOW-CURRENT]") == 1 and "[TOO-MANY-NUMBERED]" not in text


@pytest.mark.parametrize("title, reason", [("v2.0", "missing"), ("v1.7", "closed"), ("v1.5", "shipped")])
def test_unavailable_configured_release_falls_back(tmp_path, title, reason):
    rows = [milestone("v1.7", 13, state="closed"), milestone("v1.5", 11), milestone("v1.6", 12)]
    text = output(run(tmp_path, milestones=rows, config={"next_release": {REPO: title}}))
    assert f"note: configured next_release {title} is {reason}; using v1.6." in text
    assert "current milestone v1.6, open issues:" in text


def test_board_read_fallback_and_issue_cap(tmp_path):
    rows = [issue(n, ms=None) for n in range(1, 1001)]
    for row in rows:
        del row["projectItems"]
    rows[0]["milestone"] = {"title": "v1.6"}
    text = output(run(tmp_path, overrides=[failure("projectItems")], issues=rows,
                      milestones=[milestone("v1.6", 12, 1)],
                      prs=[dict(number=1100, body="Closes #1", closingIssuesReferences=[])]))
    assert "note: board status not read (read denied)\n" in text
    assert "more details" not in text
    assert "note: 1000 open issues" in text and "may be cut" in text
    assert "in progress=1: #1  [CURRENT]" in text and "[PARALLEL]" not in text
    assert gh_calls(tmp_path / "gh.log")[-3:] == [OPEN + [FIELDS + ",projectItems"], OPEN + [FIELDS], PRS]


def test_no_tag_or_numbered_milestone(tmp_path):
    text = output(run(tmp_path, overrides=[route(f"{API}/tags", [{"name": "preview"}])],
                      milestones=[milestone("Backlog", 3)]))
    assert "last tag: none" in text and "n/a" in text
    assert "numbered milestones: 0 open" in text
    assert "current milestone" not in text and "handoff:" not in text
    calls = gh_calls(tmp_path / "gh.log")
    assert calls[1][:2] == GRAPH
    assert len(calls) == 5 and calls[2:] == [MILESTONES, OPEN + [FIELDS + ",projectItems"], PRS]


def test_no_version_tag_with_numbered_milestones(tmp_path):
    text = output(run(tmp_path, overrides=[route(f"{API}/tags", [{"name": "preview"}])],
                      milestones=[milestone("v1.6", 12, 1), milestone("v1.7", 13)]))
    assert "[SHIPPED]" not in text
    assert "v1.6  #12  open=1 closed=0  in progress=0  [CURRENT]" in text
    assert "v1.7  #13  open=0 closed=0  in progress=0  [NEXT]" in text


def test_tag_date_at_year_boundary(tmp_path):
    overrides = [{"match": ["/commits/"], "stdout": "2027-01-01T00:00:01+14:00\n"}]
    report = json.loads(output(run(tmp_path, "--json", overrides=overrides)))
    assert report["tag_date"] == "2027-01-01"
    assert report["commits_since"] == 14


@pytest.mark.parametrize("args, expected", [((), "main"), (("--branch", "release/winter"), "release/winter")])
def test_branch_and_diverged_tag(tmp_path, args, expected):
    overrides = [route("api graphql", branch_reply(None)),
                 route(f"/compare/{TAG}...{expected}", {"ahead_by": 15, "behind_by": 2})]
    text = output(run(tmp_path, *args, overrides=overrides))
    assert f"15 commits on {expected} since" in text
    assert f"{TAG} is not in {expected}'s history" in text
    assert "a squashed release, or a tag on main not yet merged back?" in text
    assert "count may include released work" in text
    assert [c[:2] for c in gh_calls(tmp_path / "gh.log")].count(GRAPH) == (0 if args else 1)


@pytest.mark.parametrize("match", ["/tags", "/commits/", "api graphql", "/compare/",
                                   "/milestones?", "issue list", "pr list"])
def test_failed_read_exits_one_without_report(tmp_path, match):
    result = run(tmp_path, overrides=[failure(match)])
    assert (result.returncode, result.stdout) == (1, "")
    assert result.stderr.startswith("ERROR: ") and "read denied" in result.stderr
    assert match in " ".join(gh_calls(tmp_path / "gh.log")[-1])


@pytest.mark.parametrize("match, raw", [("/tags", "[]\n["), ("/commits/", ""),
                                       ("api graphql", '{"data":{"repository":{}}}'),
                                       ("/compare/", '{"ahead_by":0,"behind_by":null}'),
                                       ("/milestones?", ""), ("issue list", "{}"), ("pr list", "null")])
def test_unreadable_success_response_also_fails(tmp_path, match, raw):
    result = run(tmp_path, "--json", overrides=[{"match": [match], "stdout": raw}])
    assert (result.returncode, result.stdout) == (1, "")
    assert result.stderr.startswith("ERROR: ")


@pytest.mark.parametrize("repo, args", [("octo-user/..", ()), ("./season-repo", ()), (REPO, ("--branch", "")),
                                        (REPO, ("--branch", "../develop")), (REPO, ("--branch", "bad?name"))])
def test_invalid_argument_exits_two_before_reads(tmp_path, repo, args):
    result = run(tmp_path, *args, repo=repo)
    assert (result.returncode, result.stdout) == (2, "")
    assert gh_calls(tmp_path / "gh.log") == []


def test_invalid_config_exits_two_before_reads(tmp_path):
    result = run(tmp_path, config={"max_numbered_open": 0})
    assert (result.returncode, result.stdout) == (2, "")
    assert "milestones.max_numbered_open" in result.stderr
    assert gh_calls(tmp_path / "gh.log") == []


@needs_jq
@pytest.mark.parametrize("as_json", [False, True])
def test_milestone_report_release(tmp_path, as_json):
    args = ["--release", "--json"] if as_json else ["--release"]
    pages = "\n".join(json.dumps([row]) for row in [milestone("v1.6", 12), milestone("v1.7", 13)])
    text = output(run(tmp_path, *args, script=REPORT, overrides=[{"match": ["/milestones?"], "stdout": pages}]))
    if as_json:
        report = json.loads(text)
        assert report["release"]["current"] == report["milestones"][0]["title"] == "v1.6"
        assert report["release"]["next"] == report["milestones"][1]["title"] == "v1.7"
    else:
        assert text.startswith("═══ RELEASE FOCUS\n")
        assert text.index("handoff:") < text.index(f"repo: {REPO}") < text.index("═══ v1.6")


@needs_jq
def test_milestone_report_json_at_issue_limit(tmp_path):
    issues = [issue(n, title="Winter maintenance " * 10) for n in range(1, 1001)]
    all_issues = [dict(row, state="OPEN", createdAt="2026-11-18T12:00:00Z") for row in issues]
    report = json.loads(output(run(tmp_path, "--release", "--json", script=REPORT,
                                   milestones=[milestone("v1.6", 12, 1000)], issues=issues,
                                   overrides=[route("--state all", all_issues)])))
    assert len(report["release"]["current_issues"]) == len(report["milestones"][0]["open_issues"]) == 1000
    assert "may be cut" in report["release"]["notes"][0]


@needs_jq
def test_milestone_report_without_release_uses_only_original_reads(tmp_path):
    report = json.loads(output(run(tmp_path, "--json", script=REPORT)))
    assert report == dict(repo=REPO, milestones=[], unassigned_open=[])
    assert gh_calls(tmp_path / "gh.log") == [
        MILESTONES, ["issue", "list", "--repo", REPO, "--state", "all", "--limit", "1000",
                     "--json", "number,title,state,labels,milestone,createdAt"]]


@needs_jq
@pytest.mark.parametrize("code, args", [(1, ()), (2, ("--json",))])
def test_milestone_report_propagates_failure(tmp_path, code, args):
    result = run(tmp_path, "--release", *args, script=REPORT, overrides=[failure("/commits/")],
                 config={"max_numbered_open": 0} if code == 2 else None)
    assert (result.returncode, result.stdout) == (code, "")
    assert result.stderr.startswith("ERROR: ")
    assert len(gh_calls(tmp_path / "gh.log")) == (2 if code == 1 else 0)


@needs_jq
def test_milestone_report_empty_issue_read_is_an_error(tmp_path):
    # Exit 0 with no output must not let jq's "input" take a milestone page as the issue list.
    result = run(tmp_path, script=REPORT, milestones=[milestone("v1.6", 12)],
                 overrides=[{"match": ["--state all"], "stdout": ""}])
    assert (result.returncode, result.stdout) == (1, "")
    assert "could not read issues" in result.stderr


# What GitHub shows, measured with `gh api markdown -f mode=gfm` on 2026-11-29 (#400). A `<!--`
# that starts a line (up to 3 spaces) opens an HTML block that hides everything up to the line
# with `-->`, or to the end. A mid-line `<!--` is a comment only if `-->` closes it within its
# paragraph; otherwise GitHub shows it as text, and the text after it. Block quote and list
# markers before a `<!--` do not make it mid-line ("> <!-- x" hides the rest). Indented code
# (a tab, or 4 spaces) is never stripped.
@pytest.mark.parametrize("body, expected", [
    ("Text <!-- mid\nCloses #5", {5}),
    ("<!-- start\nCloses #5", set()),
    ("   <!-- indented\nCloses #5", set()),
    ("- item <!-- x\nCloses #5", {5}),
    ("\t<!-- tab\nCloses #5", {5}),
    ("    <!-- four spaces\nCloses #5", {5}),
    ("> <!-- hidden\n> Closes #5", set()),
    (">> <!-- x\n>> Closes #5", set()),
    ("- <!-- x\nCloses #5", set()),
    ("1. <!-- x\nCloses #5", set()),
    ("10) <!-- x\nCloses #5", set()),
    ("  - > <!-- x\nCloses #5", set()),
    ("> a <!-- b\n> Closes #5", {5}),
    ("1.5 <!-- x\nCloses #5", {5}),
    ("-- <!-- x\nCloses #5", {5}),
    ("text\n> <!-- x\n> Closes #5", set()),
    ("> <!-- closed -->\n> Closes #5", {5}),
    ("para\n<!-- x\nCloses #5", set()),
    ("a <!-- b\n\nCloses #5\n\n<!-- t -->", {5}),
    ("a <!-- b\nCloses #5 -->", set()),
    ("<!-- x\n\nCloses #5\n\n-->", set()),
    ("a <!-- b\n\nCloses #5", {5}),
    ("a <!-- b\nc --> Closes #6", {6}),
    ("a <!-- b\n\nCloses #5 <!-- c --> Fixes #6", {5, 6}),
    # PR bodies from the web editor use CRLF; a blank line is "\r\n\r\n".
    ("a <!-- b\r\n\r\nCloses #5 -->", {5}),
    ("a <!-- b\r\n<!-- c\r\nCloses #5", set()),
])
def test_unclosed_comment_hides_what_github_hides(body, expected):
    pr = dict(number=1, body=body, closingIssuesReferences=[])
    assert load_focus().closing_issues(REPO, [pr]) == expected
    wf = gbtest.load_weekly_focus()
    assert wf.strip_non_text(body) == load_focus().strip_non_text(body)


@pytest.mark.parametrize("body", [
    "x" + "<!--" * 16000,
    "x<!--\n" * 10922,
    ("x <!--\n\n" * 8000) + "-->",
    "x" + "<!-- " * 13000 + "\n\n" + "-->" * 100,
    # Long runs of block quote and list markers before the openers. Each body is about 200 KB,
    # about three times GitHub's 65,536-character PR body limit. The linear scan takes at most
    # 0.02 s on each (measured 2026-11-29), so the 0.5 s bound holds under a loaded -n auto run.
    ">" * 200000 + "<!--",
    "> " * 100000 + "x <!--",
    ("-" * 500 + "<!--") * 400,
    ("- " * 250 + "x <!--\n") * 400,
    (">" * 200 + " <!--\n") * 1000,
    ("1. " * 100 + "x\n") * 700,
    ("> " * 50 + "x\n") * 2000,
])
def test_mid_line_unclosed_comments_are_read_quickly(body):
    start = time.perf_counter()
    load_focus().strip_non_text(body)
    assert time.perf_counter() - start < 0.5


def test_strip_non_text_stays_identical_to_plan_weeks():
    import inspect
    wf = gbtest.load_weekly_focus()
    focus = load_focus()
    for name in ("strip_non_text", "_unclosed_mid_line_openers"):
        assert inspect.getsource(getattr(focus, name)) == inspect.getsource(getattr(wf, name))
    for name in ("PARAGRAPH_END_RE", "LINE_PREFIX_RE"):
        assert getattr(focus, name).pattern == getattr(wf, name).pattern
    assert focus.LINE_PREFIX == wf.LINE_PREFIX and focus.PREFIX_CHARS == wf.PREFIX_CHARS
