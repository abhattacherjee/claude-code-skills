"""Exercise milestone plans through their CLI, with every gh call stubbed on PATH.

Milestone edits and issue assignments use REST numbers. The original listing
identifies rename and close actions. Creates and moves use the resulting titles.
"""
import json
import os
import shlex
import shutil
import subprocess

import pytest

from gbtest import SKILLS_DIR

APPLY_PLAN = SKILLS_DIR / "plan-milestones" / "scripts" / "apply-plan.sh"

pytestmark = pytest.mark.skipif(shutil.which("jq") is None, reason="needs jq")

MILESTONES = [{"title": "v0.5", "number": 5, "state": "closed"},
              {"title": "v0.6", "number": 6, "state": "open"}]

# Logs every call. The milestone list comes from $MS_JSON: closed milestones only with
# state=all in argv, and past the first entry only with --paginate, as GitHub does. $MS_EMPTY
# makes it exit 0 with no output. PATCH prints the milestone number it was sent (what
# --jq .milestone.number prints), 99 for an issue in $PATCH_WRONG, and a 422 body on stdout
# for an issue in $PATCH_FAIL. An issue state read prints open for an issue in $OPEN_ISSUES,
# fails for one in $STATE_FAIL, else closed. POST prints $POST_NUMBER (a warning on stderr
# first when $POST_WARN is set), or fails when it is empty. `issue comment` appends its
# stdin body to $BODY_LOG. `issue view` prints $COMMENTS (default: no comments).
_STUB = r"""#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
case "$*" in
  "api -X PATCH repos/"*"/milestones/"*" --jq .title")
    n="${4##*/}"; title="${6#title=}"
    [ "${RENAME_FAIL:-}" != "$n" ] || { echo "HTTP 422" >&2; echo "invalid title"; exit 1; }
    [ "${RENAME_WRONG:-}" != "$n" ] || { echo "other title"; exit 0; }
    # Persist successful renames so a retry reads the actual partial result.
    jq --argjson n "$n" --arg title "$title" --arg desc "${8#description=}" --arg flag "$7" '
      (.[] | select(.number == $n)) |= (.title = $title |
         if $flag == "-f" then .description = $desc else . end)' "$MS_JSON" > "$MS_JSON.next" &&
      mv "$MS_JSON.next" "$MS_JSON" || exit 1
    printf '%s\n' "$title"; exit 0 ;;
  "api repos/"*"/issues?milestone="*"&state=open&per_page=100 --paginate --jq .[].number")
    n="${2#*milestone=}"; n="${n%%&*}"
    [ "${LIST_FAIL:-}" != "$n" ] || { echo 565; echo "HTTP 502" >&2; exit 1; }
    jq -r --arg n "$n" '.[$n][]?' <<< "${MS_ISSUES:-"{}"}"; exit $? ;;
  "api repos/"*"/milestones/"*" --jq .open_issues")
    n="${2##*/}"
    [ "${COUNT_FAIL:-}" != "$n" ] || { echo 0; echo "HTTP 503" >&2; exit 1; }
    jq -r --arg n "$n" '.[$n] // 0' <<< "${MS_COUNTS:-"{}"}"; exit $? ;;
  "api -X PATCH repos/"*"/milestones/"*" -f state=closed --jq .state")
    n="${4##*/}"
    [ "${CLOSE_FAIL:-}" != "$n" ] || { echo "HTTP 422" >&2; exit 1; }
    [ "${CLOSE_WRONG:-}" != "$n" ] || { echo open; exit 0; }
    echo closed; exit 0 ;;
  "api -X PATCH repos/"*"/issues/"*)
    n="${4##*/}"; m="${6#milestone=}"
    for f in ${PATCH_FAIL:-}; do
      if [ "$f" = "$n" ]; then
        echo '{"message":"Validation Failed","errors":[{"resource":"Issue","field":"milestone","code":"invalid"}]}'
        echo "gh: Validation Failed (HTTP 422)" >&2; exit 1
      fi
    done
    for f in ${PATCH_WRONG:-}; do [ "$f" = "$n" ] && { echo 99; exit 0; }; done
    echo "$m"; exit 0 ;;
  "api repos/"*"/issues/"*" --jq .state")
    n="${2##*/}"
    for f in ${STATE_FAIL:-}; do [ "$f" = "$n" ] && { echo "HTTP 404: Not Found" >&2; exit 1; }; done
    for f in ${OPEN_ISSUES:-}; do [ "$f" = "$n" ] && { echo open; exit 0; }; done
    echo closed; exit 0 ;;
  "api repos/"*"/milestones -X POST"*)
    [ -n "${POST_WARN:-}" ] && echo "warning: rate limit is low" >&2
    [ -n "${POST_NUMBER:-}" ] || { echo "HTTP 403: Resource not accessible" >&2; exit 1; }
    echo "$POST_NUMBER"; exit 0 ;;
  "api repos/"*"/milestones?"*)
    [ -n "${MS_EMPTY:-}" ] && exit 0
    f='.'
    case "$*" in *state=all*) ;; *) f='map(select(.state != "closed"))' ;; esac
    case "$*" in *--paginate*) ;; *) f="$f | .[0:1]" ;; esac
    jq -c "$f" "$MS_JSON"; exit $? ;;
  "issue view"*)
    printf '%s' "${COMMENTS:-{\"comments\":[]\}}"; exit 0 ;;
  "issue comment"*)
    { cat; echo; echo "----"; } >> "$BODY_LOG"; exit 0 ;;
esac
echo "unexpected gh call: $*" >&2
exit 1
"""


def _run(tmp_path, plan, *args, milestones=None, patch_fail="", post_number="", **extra):
    bindir = tmp_path / "bin"
    bindir.mkdir(exist_ok=True)
    gh = bindir / "gh"
    gh.write_text(_STUB)
    gh.chmod(0o755)
    ms = tmp_path / "ms.json"
    if milestones is not None or not ms.exists():
        ms.write_text(json.dumps(MILESTONES if milestones is None else milestones))
    plan_path = tmp_path / "plan.json"
    plan_path.write_text(json.dumps(dict({"repo": "O/R"}, **plan) if isinstance(plan, dict)
                                    else plan))
    log = tmp_path / "gh.log"
    bodies = tmp_path / "bodies.log"
    log.write_text("")
    env = dict(os.environ, PATH=f"{bindir}:{os.environ['PATH']}", GH_LOG=str(log),
               MS_JSON=str(ms), PATCH_FAIL=patch_fail, POST_NUMBER=post_number,
               BODY_LOG=str(bodies), **extra)
    r = subprocess.run(["bash", str(APPLY_PLAN), "--plan", str(plan_path), *args],
                       capture_output=True, text=True, env=env, timeout=60)
    calls = log.read_text().splitlines() if log.exists() else []
    return r, calls, (bodies.read_text() if bodies.exists() else "")


def _patches(calls):
    return [c for c in calls if c.startswith("api -X PATCH")]


def test_move_into_closed_milestone_uses_rest_by_number(tmp_path):
    r, calls, _ = _run(tmp_path, {"moves": [
        {"issue": 11, "to": "v0.5", "rationale": "shipped inside v0.5.0"}]}, "--apply")
    assert r.returncode == 0, r.stdout + r.stderr
    assert "api -X PATCH repos/O/R/issues/11 -F milestone=5 --jq .milestone.number" in calls
    assert not [c for c in calls if c.startswith("issue edit")]


def test_moves_still_post_their_rationale_comment(tmp_path):
    r, calls, bodies = _run(tmp_path, {"moves": [
        {"issue": 11, "to": "v0.6", "rationale": "belongs with the v0.6 theme"}]}, "--apply")
    assert r.returncode == 0, r.stdout + r.stderr
    assert calls.index("api -X PATCH repos/O/R/issues/11 -F milestone=6 --jq .milestone.number") < \
        calls.index("issue comment 11 --repo O/R --body-file -")
    assert "belongs with the v0.6 theme" in bodies


def test_rationale_newlines_survive_into_the_comment(tmp_path):
    # @tsv wrote a newline as the two characters \n, so the comment showed a backslash.
    r, _, bodies = _run(tmp_path, {"moves": [
        {"issue": 11, "to": "v0.6", "rationale": "line one\nline two\twith a tab"}]},
        "--apply")
    assert r.returncode == 0, r.stdout + r.stderr
    assert "line one\nline two\twith a tab" in bodies, repr(bodies)
    assert "\\n" not in bodies


def test_closed_moves_need_no_rationale_and_post_no_comment(tmp_path):
    r, calls, _ = _run(tmp_path, {"closed_moves": [{"issue": 181, "to": "v0.6"}]}, "--apply")
    assert r.returncode == 0, r.stdout + r.stderr
    assert "api -X PATCH repos/O/R/issues/181 -F milestone=6 --jq .milestone.number" in calls
    assert not [c for c in calls if c.startswith("issue comment")]


def test_closed_moves_unknown_target_is_refused(tmp_path):
    # The valid entry proves the refusal comes before ANY write, not per issue.
    r, calls, _ = _run(tmp_path, {"closed_moves": [{"issue": 182, "to": "v0.6"},
                                                   {"issue": 181, "to": "v9.9"}]}, "--apply")
    assert r.returncode != 0
    assert "v9.9" in r.stderr
    assert _patches(calls) == []


def test_dry_run_lists_closed_moves(tmp_path):
    r, calls, _ = _run(tmp_path, {
        "moves": [{"issue": 11, "to": "v0.6", "rationale": "belongs with the v0.6 theme"}],
        "closed_moves": [{"issue": 181, "to": "v0.5"}]})
    assert r.returncode == 0, r.stdout + r.stderr
    assert "MOVE   #11 -> v0.6" in r.stdout
    lines = [ln for ln in r.stdout.splitlines() if "#181" in ln]
    assert lines and "v0.5" in lines[0] and "MOVE" not in lines[0], r.stdout
    assert "closed milestone" in lines[0], "the dry run hides that the target is closed"
    assert _patches(calls) == []


def test_non_numeric_milestone_number_is_refused_before_any_patch(tmp_path, monkeypatch):
    # The ambiguity check already drops a milestone without a numeric number, so a real list
    # cannot reach the guard. Stub the producer: a jq shim answers the title -> number map
    # with "@x" and passes every other jq call through.
    shim_dir = tmp_path / "shim"
    shim_dir.mkdir()
    real_jq = shutil.which("jq")
    shim = shim_dir / "jq"
    shim.write_text("#!/bin/sh\n"
                    'case "$*" in *from_entries*) echo \'{"v0.6":"@x"}\'; exit 0;; esac\n'
                    f'exec {shlex.quote(real_jq)} "$@"\n')
    shim.chmod(0o755)
    monkeypatch.setenv("PATH", f"{shim_dir}{os.pathsep}{os.environ['PATH']}")
    r, calls, _ = _run(tmp_path, {"moves": [
        {"issue": 11, "to": "v0.6", "rationale": "belongs with the v0.6 theme"}]}, "--apply")
    assert r.returncode != 0, r.stdout + r.stderr
    assert "#11 -> v0.6: FAILED — milestone v0.6 has a number that is not numeric (@x)" in r.stderr
    assert not [c for c in calls if "milestone=@x" in c], calls
    assert _patches(calls) == []


def test_failed_write_prints_error_and_exits_1(tmp_path):
    r, calls, _ = _run(tmp_path, {"closed_moves": [{"issue": 181, "to": "v0.6"},
                                                   {"issue": 182, "to": "v0.6"}]},
                       "--apply", patch_fail="181")
    assert r.returncode == 1, r.stdout + r.stderr
    assert "422" in r.stdout + r.stderr
    assert "#181" in r.stderr
    # One failure does not stop the rest of the plan.
    assert "api -X PATCH repos/O/R/issues/182 -F milestone=6 --jq .milestone.number" in calls


def test_failed_move_posts_no_rationale_comment(tmp_path):
    r, calls, _ = _run(tmp_path, {"moves": [
        {"issue": 11, "to": "v0.6", "rationale": "belongs with the v0.6 theme"}]},
        "--apply", patch_fail="11")
    assert r.returncode == 1
    assert not [c for c in calls if c.startswith("issue comment")]


def test_ambiguous_title_is_refused(tmp_path):
    r, calls, _ = _run(tmp_path, {"closed_moves": [{"issue": 181, "to": "v0.5"}]}, "--apply",
                       milestones=[{"title": "v0.5", "number": 5, "state": "closed"},
                                   {"title": "v0.5", "number": 9, "state": "open"}])
    assert r.returncode != 0
    assert "v0.5" in r.stderr and "ambiguous" in r.stderr.lower()
    assert _patches(calls) == []


def test_created_milestone_number_comes_from_the_post_response(tmp_path):
    r, calls, _ = _run(tmp_path, {
        "create_milestones": [{"title": "v0.7", "description": "Theme: next"}],
        "moves": [{"issue": 11, "to": "v0.7", "rationale": "belongs with the v0.7 theme"}]},
        "--apply", post_number="7")
    assert r.returncode == 0, r.stdout + r.stderr
    assert "api -X PATCH repos/O/R/issues/11 -F milestone=7 --jq .milestone.number" in calls


def test_failed_create_fails_its_moves_and_exits_1(tmp_path):
    r, calls, _ = _run(tmp_path, {
        "create_milestones": [{"title": "v0.7", "description": "Theme: next"}],
        "moves": [{"issue": 11, "to": "v0.7", "rationale": "belongs with the v0.7 theme"},
                  {"issue": 12, "to": "v0.6", "rationale": "belongs with the v0.6 theme"}]},
        "--apply")
    assert r.returncode == 1, r.stdout + r.stderr
    assert "403" in r.stderr
    assert not [c for c in calls if "issues/11" in c]
    assert "api -X PATCH repos/O/R/issues/12 -F milestone=6 --jq .milestone.number" in calls


@pytest.mark.parametrize("entry", [
    pytest.param({"issue": "11/lock", "to": "v0.6"}, id="path-in-issue"),
    pytest.param({"issue": 0, "to": "v0.6"}, id="zero"),
    pytest.param({"issue": 1.5, "to": "v0.6"}, id="fraction"),
    pytest.param({"issue": 11}, id="no-target"),
    pytest.param({"issue": 11, "to": ""}, id="empty-target"),
])
def test_malformed_entry_is_refused_before_any_write(tmp_path, entry):
    r, calls, _ = _run(tmp_path, {"closed_moves": [entry]}, "--apply")
    assert r.returncode == 1, r.stdout + r.stderr
    assert _patches(calls) == []


def test_issue_listed_twice_is_refused(tmp_path):
    r, calls, _ = _run(tmp_path, {
        "moves": [{"issue": 11, "to": "v0.6", "rationale": "belongs with the v0.6 theme"}],
        "closed_moves": [{"issue": 11, "to": "v0.5"}]}, "--apply")
    assert r.returncode == 1
    assert "#11" in r.stderr and "more than once" in r.stderr
    assert _patches(calls) == []


def test_malformed_repo_is_refused(tmp_path):
    r, calls, _ = _run(tmp_path, {"closed_moves": [{"issue": 1, "to": "v0.6"}]}, "--apply",
                       "--repo", "O/R/issues/2")
    assert r.returncode == 1
    assert calls == []


def test_milestone_without_a_number_is_refused(tmp_path):
    r, calls, _ = _run(tmp_path, {"closed_moves": [{"issue": 181, "to": "v0.5"}]}, "--apply",
                       milestones=[{"title": "v0.5", "state": "closed"}])
    assert r.returncode == 1
    assert "no number" in r.stderr
    assert _patches(calls) == []


def test_move_without_a_real_rationale_is_refused(tmp_path):
    r, calls, _ = _run(tmp_path, {"moves": [{"issue": 11, "to": "v0.6", "rationale": "short"}]},
                       "--apply")
    assert r.returncode == 1
    assert "rationale" in r.stderr
    assert _patches(calls) == []


@pytest.mark.parametrize("flag", ["--plan", "--repo"])
def test_flag_without_a_value_is_a_usage_error(tmp_path, flag):
    # `shift 2` with one argument left failed under set -e: exit 1, no message.
    r, calls, _ = _run(tmp_path, {"closed_moves": [{"issue": 1, "to": "v0.6"}]}, flag)
    assert r.returncode == 2, r.stdout + r.stderr
    assert "needs a value" in r.stderr
    assert calls == []


# ---- PR #205 review round 1 ---------------------------------------------------------------

def _posts(calls):
    return [c for c in calls if "-X POST" in c]


CREATE_V07 = {"create_milestones": [{"title": "v0.7", "description": "Theme: next"}],
              "moves": [{"issue": 11, "to": "v0.7", "rationale": "belongs with the v0.7 theme"}]}


def test_create_with_a_stderr_warning_still_completes(tmp_path):
    # stderr went into the number, and `--argjson n` crashed the run under set -e.
    r, calls, _ = _run(tmp_path, CREATE_V07, "--apply", post_number="7", POST_WARN="1")
    assert r.returncode == 0, r.stdout + r.stderr
    assert "api -X PATCH repos/O/R/issues/11 -F milestone=7 --jq .milestone.number" in calls


def test_create_returning_a_non_number_exits_1(tmp_path):
    r, calls, _ = _run(tmp_path, CREATE_V07, "--apply", post_number="7\n8")
    assert r.returncode == 1, r.stdout + r.stderr
    assert "v0.7" in r.stderr
    assert _patches(calls) == []


def test_failed_create_with_no_moves_still_exits_1(tmp_path):
    r, calls, _ = _run(tmp_path, {"create_milestones": [{"title": "v0.7"}]}, "--apply")
    assert r.returncode == 1, r.stdout + r.stderr
    assert "403" in r.stderr


def test_create_target_that_exists_is_not_posted(tmp_path):
    r, calls, _ = _run(tmp_path, {"create_milestones": [{"title": "v0.5"}],
                                  "closed_moves": [{"issue": 181, "to": "v0.5"}]}, "--apply")
    assert r.returncode == 0, r.stdout + r.stderr
    assert _posts(calls) == []
    assert "v0.5: EXISTS (closed), will not create" in r.stdout
    assert "api -X PATCH repos/O/R/issues/181 -F milestone=5 --jq .milestone.number" in calls


def test_dry_run_says_an_existing_create_target_will_not_be_created(tmp_path):
    r, calls, _ = _run(tmp_path, {"create_milestones": [{"title": "v0.5"}, {"title": "v0.6"},
                                                        {"title": "v0.7"}]})
    assert r.returncode == 0, r.stdout + r.stderr
    assert "CREATE milestone v0.5: EXISTS (closed), will not create" in r.stdout
    assert "CREATE milestone v0.6: EXISTS (open), will not create" in r.stdout
    assert "CREATE milestone v0.7\n" in r.stdout
    assert _posts(calls) == []


@pytest.mark.parametrize("entry", [
    pytest.param({}, id="no-title"),
    pytest.param({"title": ""}, id="empty-title"),
    pytest.param({"title": 5}, id="number-title"),
])
def test_create_entry_without_a_string_title_is_refused(tmp_path, entry):
    r, calls, _ = _run(tmp_path, {"create_milestones": [entry]}, "--apply", post_number="7")
    assert r.returncode == 1, r.stdout + r.stderr
    assert "title" in r.stderr
    assert _posts(calls) == [] and _patches(calls) == []


@pytest.mark.parametrize("plan,key", [
    pytest.param({"moves": "x"}, "moves", id="moves-string"),
    pytest.param({"moves": 5}, "moves", id="moves-number"),
    pytest.param({"moves": ["x"]}, "moves[0]", id="moves-entry-string"),
    pytest.param({"closed_moves": {"issue": 1}}, "closed_moves", id="closed-moves-object"),
    pytest.param({"create_milestones": "v0.7"}, "create_milestones", id="creates-string"),
    pytest.param({"rename_milestones": None}, "rename_milestones", id="renames-null"),
    pytest.param({"rename_milestones": ["v1.7"]}, "rename_milestones[0]", id="rename-string"),
    pytest.param({"close_milestones": {}}, "close_milestones", id="closes-object"),
    pytest.param({"close_milestones": [11]}, "close_milestones[0]", id="close-number"),
    pytest.param({"keep": 5}, "keep", id="keep-number"),
    pytest.param([1, 2], "plan", id="plan-is-a-list"),
])
def test_wrong_shape_is_refused_not_a_jq_crash(tmp_path, plan, key):
    r, calls, _ = _run(tmp_path, plan, "--apply", "--repo", "O/R")
    assert r.returncode == 1, r.stdout + r.stderr
    assert key in r.stderr, r.stderr
    assert calls == []


@pytest.mark.parametrize("repo", ["../..", "o/..", "./r", "../r"])
def test_dot_segments_in_repo_are_refused(tmp_path, repo):
    r, calls, _ = _run(tmp_path, {"closed_moves": [{"issue": 1, "to": "v0.6"}]}, "--apply",
                       "--repo", repo)
    assert r.returncode == 1
    assert calls == []


def test_empty_milestone_listing_is_an_error(tmp_path):
    r, calls, _ = _run(tmp_path, {"closed_moves": [{"issue": 181, "to": "v0.6"}]}, "--apply",
                       MS_EMPTY="1")
    assert r.returncode == 1, r.stdout + r.stderr
    assert "could not" in r.stderr
    assert _patches(calls) == []


@pytest.mark.parametrize("mode", [[], ["--apply"]])
def test_closed_moves_open_issue_is_refused(tmp_path, mode):
    r, calls, _ = _run(tmp_path, {"closed_moves": [{"issue": 182, "to": "v0.6"},
                                                   {"issue": 181, "to": "v0.6"}]}, *mode,
                       OPEN_ISSUES="181")
    assert r.returncode == 1, r.stdout + r.stderr
    assert "#181" in r.stderr and "moves" in r.stderr and "rationale" in r.stderr
    assert "api repos/O/R/issues/181 --jq .state" in calls
    assert _patches(calls) == []


def test_closed_moves_state_read_failure_is_refused(tmp_path):
    r, calls, _ = _run(tmp_path, {"closed_moves": [{"issue": 182, "to": "v0.6"},
                                                   {"issue": 181, "to": "v0.6"}]}, "--apply",
                       STATE_FAIL="181")
    assert r.returncode == 1, r.stdout + r.stderr
    assert "#181" in r.stderr and "404" in r.stderr
    assert _patches(calls) == []


def test_patch_reply_with_another_milestone_is_a_failure(tmp_path):
    r, calls, _ = _run(tmp_path, {"closed_moves": [{"issue": 181, "to": "v0.6"}]}, "--apply",
                       PATCH_WRONG="181")
    assert r.returncode == 1, r.stdout + r.stderr
    assert "99" in r.stderr and "#181" in r.stderr


def test_422_body_detail_is_printed(tmp_path):
    r, _, _ = _run(tmp_path, {"closed_moves": [{"issue": 181, "to": "v0.6"}]}, "--apply",
                   patch_fail="181")
    assert r.returncode == 1
    assert '"code":"invalid"' in r.stderr, r.stderr


def test_final_line_lists_the_failed_issues(tmp_path):
    r, _, _ = _run(tmp_path, {"closed_moves": [{"issue": 11, "to": "v0.6"},
                                               {"issue": 12, "to": "v0.6"},
                                               {"issue": 13, "to": "v0.6"}]}, "--apply",
                   patch_fail="11 13")
    assert r.returncode == 1
    assert "completed with 2 failure(s): #11 #13" in r.stderr, r.stderr


def test_rerun_does_not_post_the_same_rationale_again(tmp_path):
    rationale = "line one\nline two"
    r, calls, bodies = _run(tmp_path, {"moves": [
        {"issue": 11, "to": "v0.6", "rationale": rationale}]}, "--apply",
        COMMENTS=json.dumps({"comments": [{"body": rationale}]}))
    assert r.returncode == 0, r.stdout + r.stderr
    assert not [c for c in calls if c.startswith("issue comment")]
    assert bodies == ""
    assert "already posted" in r.stdout


def test_a_comment_that_only_contains_the_rationale_does_not_suppress_it(tmp_path):
    rationale = "belongs with the v0.6 theme"
    r, calls, bodies = _run(tmp_path, {"moves": [
        {"issue": 11, "to": "v0.6", "rationale": rationale}]}, "--apply",
        COMMENTS=json.dumps({"comments": [{"body": "see also: " + rationale + " (maybe)"}]}))
    assert r.returncode == 0, r.stdout + r.stderr
    assert [c for c in calls if c.startswith("issue comment")]
    assert rationale in bodies
    assert "already posted" not in r.stdout


def test_an_existing_comment_differing_only_in_edge_whitespace_counts_as_posted(tmp_path):
    rationale = "belongs with the v0.6 theme"
    r, calls, bodies = _run(tmp_path, {"moves": [
        {"issue": 11, "to": "v0.6", "rationale": rationale}]}, "--apply",
        COMMENTS=json.dumps({"comments": [{"body": "\n  " + rationale + " \r\n\n"}]}))
    assert r.returncode == 0, r.stdout + r.stderr
    assert not [c for c in calls if c.startswith("issue comment")]
    assert bodies == ""
    assert "already posted" in r.stdout


def test_a_different_existing_comment_does_not_suppress_the_rationale(tmp_path):
    r, calls, bodies = _run(tmp_path, {"moves": [
        {"issue": 11, "to": "v0.6", "rationale": "belongs with the v0.6 theme"}]}, "--apply",
        COMMENTS=json.dumps({"comments": [{"body": "unrelated chatter"}]}))
    assert r.returncode == 0, r.stdout + r.stderr
    assert "belongs with the v0.6 theme" in bodies


RELEASE_MS = [
    {"number": 11, "title": "v1.5", "state": "open"},
    {"number": 13, "title": "v1.7", "state": "open", "description": "Next release"},
    {"number": 14, "title": "v1.8", "state": "open"},
]
MS_LIST = "api repos/O/R/milestones?state=all&per_page=100 --paginate"
LIST_11 = "api repos/O/R/issues?milestone=11&state=open&per_page=100 --paginate --jq .[].number"
COUNT_11 = "api repos/O/R/milestones/11 --jq .open_issues"
CLOSE_11 = "api -X PATCH repos/O/R/milestones/11 -f state=closed --jq .state"


def _move(number, title):
    return {"issue": number, "to": title, "rationale": "Belongs with this theme"}


@pytest.mark.parametrize("apply", [False, True], ids=["preview", "apply"])
def test_freed_title_is_created_and_all_actions_follow_plan_order(tmp_path, apply):
    milestones = [dict(m, state="closed") if m["number"] == 13 else m for m in RELEASE_MS]
    plan = {
        "rename_milestones": [{"number": 13, "new_title": "Fitness coach", "description": "Theme: coaching"}],
        "create_milestones": [{"title": "v1.7"}, {"title": "Fitness coach"}],
        "moves": [_move(565, "v1.7")],
        "closed_moves": [{"issue": 566, "to": "Fitness coach"}],
        "keep": [{"issue": 567}],
        "close_milestones": [{"title": "v1.5"}],
    }
    r, calls, _ = _run(tmp_path, plan, *(["--apply"] if apply else []),
                       milestones=milestones, post_number="15", MS_ISSUES='{"11":[565]}')
    assert r.returncode == 0, r.stderr
    lines = [line for line in r.stdout.splitlines()
             if line.startswith(("RENAME ", "CREATE ", "MOVE ", "FIX ", "KEEP ", "CLOSE "))]
    assert lines == [
        "RENAME milestone #13 v1.7 -> Fitness coach (description)",
        "CREATE milestone v1.7",
        "CREATE milestone Fitness coach: EXISTS (closed), will not create",
        "MOVE   #565 -> v1.7",
        "FIX    #566 -> Fitness coach [closed milestone]  (closed_moves: no comment)",
        "KEEP   #567",
        "CLOSE  milestone #11 v1.5",
    ]
    assert LIST_11 in calls
    if apply:
        assert [c for c in calls if "-X " in c or c == COUNT_11] == [
            "api -X PATCH repos/O/R/milestones/13 -f title=Fitness coach -f description=Theme: coaching --jq .title",
            "api repos/O/R/milestones -X POST -f title=v1.7 -f state=open -f description= --jq .number",
            "api -X PATCH repos/O/R/issues/565 -F milestone=15 --jq .milestone.number",
            "api -X PATCH repos/O/R/issues/566 -F milestone=13 --jq .milestone.number",
            COUNT_11, CLOSE_11,
        ]
        assert calls.index(LIST_11) < calls.index(_patches(calls)[0])
    else:
        assert not _patches(calls) and not _posts(calls) and COUNT_11 not in calls


def test_ordered_chain_and_close_identified_by_number(tmp_path):
    # A title that the plan reuses is identified by number (see the refusal tests below).
    plan = {"rename_milestones": [{"number": 13, "new_title": "Fitness"},
                                  {"number": 14, "new_title": "v1.7"}],
            "moves": [_move(565, "v1.7")], "close_milestones": [{"number": 13}]}
    r, calls, _ = _run(tmp_path, plan, "--apply", milestones=RELEASE_MS, MS_ISSUES='{"13":[565]}')
    assert r.returncode == 0, r.stderr
    assert "CLOSE  milestone #13 Fitness" in r.stdout
    assert _patches(calls) == [
        "api -X PATCH repos/O/R/milestones/13 -f title=Fitness --jq .title",
        "api -X PATCH repos/O/R/milestones/14 -f title=v1.7 --jq .title",
        "api -X PATCH repos/O/R/issues/565 -F milestone=14 --jq .milestone.number",
        "api -X PATCH repos/O/R/milestones/13 -f state=closed --jq .state",
    ]


@pytest.mark.parametrize("entry,reason", [
    ({"number": 99}, "unknown"), ({"title": "Fitness"}, "unknown"),
    ({}, "exactly one"), ({"title": "v1.7", "number": 13}, "exactly one"),
    ({"title": "v1.7", "number": None}, "exactly one"),
    ({"title": ""}, "non-empty"), ({"title": 13}, "non-empty"),
    ({"number": 0}, "positive integer"), ({"number": -1}, "positive integer"),
    ({"number": 1.5}, "positive integer"), ({"number": True}, "positive integer"),
    ({"number": "13"}, "positive integer"), ({"number": "13/lock"}, "positive integer"),
])
@pytest.mark.parametrize("key", ["rename_milestones", "close_milestones"])
def test_identifier_must_resolve_before_writes(tmp_path, key, entry, reason):
    if key == "rename_milestones":
        entry = dict(entry, new_title="Fitness")
    r, calls, _ = _run(tmp_path, {key: [entry], "create_milestones": [{"title": "new"}]},
                       "--apply", milestones=RELEASE_MS)
    assert r.returncode == 1 and reason in r.stderr
    assert calls == [MS_LIST]


@pytest.mark.parametrize("entry", [{}, {"new_title": ""}, {"new_title": None, "description": "ok"},
                                   {"new_title": 7}, {"description": None}, {"description": False}])
def test_rename_requires_valid_changes(tmp_path, entry):
    r, calls, _ = _run(tmp_path, {"rename_milestones": [dict(entry, number=13)]},
                       "--apply", milestones=RELEASE_MS)
    assert r.returncode == 1 and "rename #13" in r.stderr
    assert calls == [MS_LIST]


@pytest.mark.parametrize("key", ["rename_milestones", "close_milestones"])
def test_milestone_listed_twice_by_different_identifiers(tmp_path, key):
    entries = [{"number": 13}, {"title": "v1.7"}]
    if key == "rename_milestones":
        entries = [dict(entry, new_title="Fitness") for entry in entries]
    r, calls, _ = _run(tmp_path, {key: entries}, "--apply", milestones=RELEASE_MS)
    assert r.returncode == 1 and "#13" in r.stderr and "more than once" in r.stderr
    assert calls == [MS_LIST]


def test_close_title_is_ambiguous_across_states_even_if_rename_would_free_it(tmp_path):
    milestones = RELEASE_MS + [{"number": 15, "title": "v1.7", "state": "closed"}]
    r, calls, _ = _run(tmp_path, {"rename_milestones": [{"number": 13, "new_title": "Fitness"}],
                                  "close_milestones": [{"title": "v1.7"}]}, "--apply", milestones=milestones)
    assert r.returncode == 1 and "ambiguous" in r.stderr and "v1.7" in r.stderr
    assert calls == [MS_LIST]


def test_rename_resolves_previously_ambiguous_move_target(tmp_path):
    milestones = RELEASE_MS + [{"number": 15, "title": "v1.7", "state": "closed"}]
    r, calls, _ = _run(tmp_path, {"rename_milestones": [{"number": 13, "new_title": "Fitness"}],
                                  "moves": [_move(565, "v1.7")]}, "--apply", milestones=milestones)
    assert r.returncode == 0, r.stderr
    assert "MOVE   #565 -> v1.7 [closed milestone]" in r.stdout
    assert "api -X PATCH repos/O/R/issues/565 -F milestone=15 --jq .milestone.number" in calls


def test_move_and_create_use_the_exact_renamed_title(tmp_path):
    title = "Coaching\n"
    plan = {"rename_milestones": [{"number": 13, "new_title": title}],
            "create_milestones": [{"title": title}], "moves": [_move(565, title)]}
    r, calls, _ = _run(tmp_path, plan, "--apply", milestones=RELEASE_MS)
    assert r.returncode == 0, r.stderr
    assert not _posts(calls)
    assert json.loads((tmp_path / "ms.json").read_text())[1]["title"] == title
    assert "api -X PATCH repos/O/R/issues/565 -F milestone=13 --jq .milestone.number" in calls


@pytest.mark.parametrize("changes", [
    {"rename_milestones": [{"number": 13, "description": "one\0two"}]},
    {"create_milestones": [{"title": "v1.5\0new"}], "moves": [_move(565, "v1.5\0new")]},
])
def test_nul_cannot_truncate_a_gh_argument_after_preflight(tmp_path, changes):
    plan = dict(changes, close_milestones=[{"title": "v1.5"}])
    r, calls, _ = _run(tmp_path, plan, "--apply", milestones=RELEASE_MS)
    assert r.returncode == 1 and "NUL" in r.stderr
    assert calls == [MS_LIST]


@pytest.mark.parametrize("target", ["v1.7", "\n"])
def test_unknown_post_rename_move_target_stops_all_writes(tmp_path, target):
    plan = {"rename_milestones": [{"number": 13, "new_title": "Fitness"}],
            "moves": [_move(565, target)]}
    r, calls, _ = _run(tmp_path, plan, "--apply", milestones=RELEASE_MS)
    assert r.returncode == 1 and "move targets that neither exist nor are being created" in r.stderr
    assert calls == [MS_LIST]


@pytest.mark.parametrize("override", [{"number": None}, {"number": "13"}, {"state": None}])
def test_unusable_listing_entry_cannot_supply_a_close_path(tmp_path, override):
    r, calls, _ = _run(tmp_path, {"close_milestones": [{"title": "v1.7"}]}, "--apply",
                       milestones=[dict(RELEASE_MS[1], **override)])
    assert r.returncode == 1 and "invalid milestone in listing" in r.stderr
    assert calls == [MS_LIST]


def test_extra_json_document_cannot_bypass_preflight(tmp_path):
    path = tmp_path / "multiple.json"
    path.write_text('{"repo":"O/R"}\n{"close_milestones":[{"number":13}]}')
    r, calls, _ = _run(tmp_path, {}, "--apply", "--plan", str(path))
    assert r.returncode == 1 and "single valid JSON object" in r.stderr
    assert calls == []


@pytest.mark.parametrize("renames,holder,swap", [
    ([(13, "v1.8")], 14, False),
    ([(13, "v1.8"), (14, "v1.7")], 14, True),
    ([(13, "Fitness"), (14, "Fitness")], 13, False),
], ids=["held", "swap", "claimed-earlier"])
def test_cannot_claim_a_held_title(tmp_path, renames, holder, swap):
    plan = {"rename_milestones": [{"number": n, "new_title": t} for n, t in renames]}
    r, calls, _ = _run(tmp_path, plan, "--apply", milestones=RELEASE_MS)
    assert r.returncode == 1 and f"held by #{holder}" in r.stderr and "rename it first" in r.stderr
    if swap:
        assert "interim title" in r.stderr
    assert calls == [MS_LIST]


@pytest.mark.parametrize("changes,noop", [({"new_title": "v1.7", "description": ""}, False),
                                          ({"description": "Theme: fitness\n"}, False),
                                          ({"new_title": "v1.7"}, True),
                                          ({"description": "Next release"}, True)])
def test_own_title_and_description_only_renames_are_idempotent(tmp_path, changes, noop):
    plan = {"rename_milestones": [dict(changes, number=13)]}
    already = "RENAME milestone #13 v1.7: already renamed"
    for args in [(), ("--apply",)]:
        r, calls, _ = _run(tmp_path, plan, *args, milestones=RELEASE_MS)
        assert r.returncode == 0, r.stderr
        assert (already in r.stdout) == noop
        if not noop:
            assert "RENAME milestone #13 v1.7 -> v1.7 (description)" in r.stdout
        if noop or not args:
            assert calls == [MS_LIST]
        else:
            saved_ms = json.loads((tmp_path / "ms.json").read_text())
            assert saved_ms[1]["description"] == changes["description"]
            assert len(_patches(calls)) == 1
    retry, calls, _ = _run(tmp_path, plan, "--apply")
    assert retry.returncode == 0 and already in retry.stdout
    assert calls == [MS_LIST]


@pytest.mark.parametrize("failure,detail", [("RENAME_FAIL", "HTTP 422"), ("RENAME_WRONG", "other title")])
def test_second_rename_failure_stops_all_later_writes_and_retry_succeeds(tmp_path, failure, detail):
    plan = {"rename_milestones": [{"number": 13, "new_title": "Fitness", "description": "Theme: coaching"},
                                  {"number": 14, "new_title": "v1.7"}],
            "create_milestones": [{"title": "v1.8"}], "moves": [_move(565, "v1.8")],
            "close_milestones": [{"number": 11}]}
    r, calls, _ = _run(tmp_path, plan, "--apply", milestones=RELEASE_MS, **{failure: "14"})
    assert r.returncode == 1 and detail in r.stderr
    if failure == "RENAME_FAIL":
        assert "invalid title" in r.stderr
    assert "stopped after a failed rename (1 of 2 renames applied); nothing else was written" in r.stderr
    assert _patches(calls) == [
        "api -X PATCH repos/O/R/milestones/13 -f title=Fitness -f description=Theme: coaching --jq .title",
        "api -X PATCH repos/O/R/milestones/14 -f title=v1.7 --jq .title",
    ]
    assert not _posts(calls) and COUNT_11 not in calls

    retry, calls, _ = _run(tmp_path, plan, "--apply", post_number="15")
    assert retry.returncode == 0, retry.stderr
    assert "RENAME milestone #13 Fitness: already renamed" in retry.stdout
    assert _patches(calls) == [
        "api -X PATCH repos/O/R/milestones/14 -f title=v1.7 --jq .title",
        "api -X PATCH repos/O/R/issues/565 -F milestone=15 --jq .milestone.number",
        CLOSE_11,
    ]
    assert len(_posts(calls)) == 1


def test_move_into_renamed_milestone_being_closed_is_refused(tmp_path):
    plan = {"rename_milestones": [{"number": 13, "new_title": "Fitness"}],
            "close_milestones": [{"title": "v1.7"}], "moves": [_move(565, "Fitness")]}
    r, calls, _ = _run(tmp_path, plan, "--apply", milestones=RELEASE_MS)
    assert r.returncode == 1 and "being closed" in r.stderr and "Fitness" in r.stderr
    assert calls == [MS_LIST]


def test_closed_move_into_a_milestone_being_closed_is_allowed(tmp_path):
    # Closed issues do not block a close; release reconciliation relies on this.
    plan = {"rename_milestones": [{"number": 13, "new_title": "Fitness"}],
            "close_milestones": [{"title": "v1.7"}],
            "closed_moves": [{"issue": 565, "to": "Fitness"}]}
    r, calls, _ = _run(tmp_path, plan, milestones=RELEASE_MS)
    assert r.returncode == 0, r.stderr
    assert "FIX    #565 -> Fitness" in r.stdout and not _patches(calls)
    r, calls, _ = _run(tmp_path, plan, "--apply", milestones=RELEASE_MS)
    assert r.returncode == 0, r.stderr
    assert _patches(calls) == [
        "api -X PATCH repos/O/R/milestones/13 -f title=Fitness --jq .title",
        "api -X PATCH repos/O/R/issues/565 -F milestone=13 --jq .milestone.number",
        "api -X PATCH repos/O/R/milestones/13 -f state=closed --jq .state",
    ]


def test_close_by_title_is_refused_when_the_plan_reuses_the_title(tmp_path):
    plan = {"rename_milestones": [{"number": 13, "new_title": "Fitness"}],
            "create_milestones": [{"title": "v1.7"}], "close_milestones": [{"title": "v1.7"}]}
    r, calls, _ = _run(tmp_path, plan, "--apply", milestones=RELEASE_MS, post_number="15")
    assert r.returncode == 1
    assert ('close_milestones: title "v1.7" is also claimed by this plan; '
            'identify the milestone by number') in r.stderr
    assert calls == [MS_LIST]
    r, calls, _ = _run(tmp_path, dict(plan, close_milestones=[{"number": 13}]), milestones=RELEASE_MS)
    assert r.returncode == 0, r.stderr
    assert "CLOSE  milestone #13 Fitness" in r.stdout


def test_rename_by_title_is_refused_when_another_rename_claims_the_title(tmp_path):
    plan = {"rename_milestones": [{"title": "v1.7", "new_title": "Fitness"},
                                  {"number": 14, "new_title": "v1.7"}]}
    r, calls, _ = _run(tmp_path, plan, "--apply", milestones=RELEASE_MS)
    assert r.returncode == 1
    assert ('rename_milestones: title "v1.7" is also claimed by this plan; '
            'identify the milestone by number') in r.stderr
    assert calls == [MS_LIST]
    plan["rename_milestones"][0] = {"number": 13, "new_title": "Fitness"}
    r, calls, _ = _run(tmp_path, plan, "--apply", milestones=RELEASE_MS)
    assert r.returncode == 0, r.stderr
    # A title kept as its own new_title (a description-only edit) claims nothing else.
    own = {"rename_milestones": [{"title": "v1.7", "new_title": "v1.7", "description": "Next"}]}
    r, _, _ = _run(tmp_path, own, milestones=RELEASE_MS)
    assert r.returncode == 0, r.stderr


@pytest.mark.parametrize("env,reason", [
    ({"MS_ISSUES": '{"11":[565,571,574]}'}, "still has open issues: #571 #574"),
    ({"LIST_FAIL": "11"}, "HTTP 502"),
])
def test_close_preflight_refuses_before_any_write(tmp_path, env, reason):
    plan = {"rename_milestones": [{"number": 13, "new_title": "Fitness"}],
            "create_milestones": [{"title": "v1.7"}], "moves": [_move(565, "Fitness")],
            "closed_moves": [{"issue": 571, "to": "Fitness"}], "close_milestones": [{"number": 11}]}
    r, calls, _ = _run(tmp_path, plan, "--apply", milestones=RELEASE_MS, **env)
    assert r.returncode == 1 and reason in r.stderr and "#11" in r.stderr
    assert LIST_11 in calls and not _patches(calls) and not _posts(calls)


@pytest.mark.parametrize("env,detail,attempt_patch", [
    ({"MS_COUNTS": '{"11":1}'}, "got '1'", False),
    ({"MS_COUNTS": '{"11":"unknown"}'}, "unknown", False),
    ({"COUNT_FAIL": "11"}, "HTTP 503", False),
    ({"CLOSE_FAIL": "11"}, "HTTP 422", True),
    ({"CLOSE_WRONG": "11"}, "got 'open'", True),
])
def test_failure_at_close_is_reported_and_other_closes_continue(tmp_path, env, detail, attempt_patch):
    plan = {"close_milestones": [{"number": 11}, {"number": 14}]}
    r, calls, _ = _run(tmp_path, plan, "--apply", milestones=RELEASE_MS, **env)
    assert r.returncode == 1 and detail in r.stderr
    assert r.stderr.splitlines()[-1] == "completed with 1 failure(s): milestone:v1.5"
    assert COUNT_11 in calls and (CLOSE_11 in calls) == attempt_patch
    assert calls[-1] == "api -X PATCH repos/O/R/milestones/14 -f state=closed --jq .state"


def test_failed_last_move_cannot_close_occupied_milestone(tmp_path):
    plan = {"moves": [_move(565, "v1.7")], "close_milestones": [{"number": 11}]}
    r, calls, _ = _run(tmp_path, plan, "--apply", milestones=RELEASE_MS,
                       patch_fail="565", MS_ISSUES='{"11":[565]}', MS_COUNTS='{"11":1}')
    assert r.returncode == 1
    assert r.stderr.splitlines()[-1] == "completed with 2 failure(s): #565 milestone:v1.5"
    assert calls[-1] == COUNT_11 and CLOSE_11 not in calls


@pytest.mark.parametrize("args", [(), ("--apply",)])
def test_already_closed_skips_all_close_reads_and_writes(tmp_path, args):
    r, calls, _ = _run(tmp_path, {"close_milestones": [{"number": 5}]}, *args)
    assert r.returncode == 0 and "CLOSE  milestone #5 v0.5: already closed" in r.stdout
    assert calls == [MS_LIST]


def test_legacy_plan_makes_exactly_the_original_gh_calls(tmp_path):
    r, calls, _ = _run(tmp_path, CREATE_V07, "--apply", post_number="7")
    assert r.returncode == 0, r.stderr
    assert calls == [
        MS_LIST,
        "api repos/O/R/milestones -X POST -f title=v0.7 -f state=open -f description=Theme: next --jq .number",
        "api -X PATCH repos/O/R/issues/11 -F milestone=7 --jq .milestone.number",
        "issue view 11 --repo O/R --json comments",
        "issue comment 11 --repo O/R --body-file -",
    ]
