"""CLI tests for pr-audit.py against a stateful `gh` stub."""
import fcntl
import importlib.util
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from contextlib import redirect_stderr, redirect_stdout
from unittest import mock
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import audit_record as ar  # noqa: E402
PR_AUDIT = HERE / "pr-audit.py"
STUB = HERE / "fixtures" / "gh_stub.py"
SHA1, SHA2, SHA3 = "1" * 40, "2" * 40, "3" * 40
FAKE_GH = "ghp_" + "A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8"


def finding(fid="X-001", **over):
    f = {
        "id": fid, "origin": "codex", "path": "src/a.py", "line": 41,
        "severity": "important", "category": "bug",
        "title": "Retry loop never resets the backoff",
        "rationale": "The delay doubles forever.",
        "status": "survivor", "events": [],
    }
    f.update(over)
    return f


def record(findings, rnd=1, head=SHA1, prev=None, **over):
    r = {
        "schema": "audit-round/v1", "run_id": "ar-test-1", "skill": "deep-review",
        "phase": "phase2", "round": rnd, "adversary": "codex",
        "head_sha": head, "prev_head_sha": prev, "findings": findings,
    }
    r.update(over)
    return r


def ev(kind, by="claude", text="because", **kw):
    e = {"by": by, "kind": kind, "text": text}
    e.update(kw)
    return e


class Harness:
    def __init__(self, test, **state):
        self.dir = Path(tempfile.mkdtemp(prefix="pr-audit-test-"))
        test.addCleanup(shutil.rmtree, self.dir, True)
        bindir = self.dir / "bin"
        bindir.mkdir()
        (bindir / "python3").symlink_to(sys.executable)
        (bindir / "gh").symlink_to(STUB)
        self.state_path = self.dir / "state.json"
        self.log_path = self.dir / "log.jsonl"
        self.state_path.write_text(json.dumps(state))
        # TMPDIR can be inside the checkout. Only discover Git repos created by the tests.
        self.env = {**os.environ, "PATH": f"{bindir}{os.pathsep}{os.environ['PATH']}",
                    "GIT_CEILING_DIRECTORIES": str(self.dir.parent),
                    "GH_STUB_STATE": str(self.state_path), "GH_STUB_LOG": str(self.log_path),
                    "PR_AUDIT_WRITE_GAP": "0", "PR_AUDIT_BACKOFF_BASE": "0.05",
                    "PR_AUDIT_STATE_DIR": str(self.dir / "pace"),
                    "PYTHONDONTWRITEBYTECODE": "1"}
        self.fallback = self.dir / "fallback.md"

    def write(self, rec, name="round.json"):
        path = self.dir / name
        path.write_text(json.dumps(rec) if isinstance(rec, dict) else rec)
        return path

    def run(self, *args, **kw):
        return subprocess.run([sys.executable, str(PR_AUDIT), *map(str, args)],
                              capture_output=True, text=True, env=self.env, cwd=self.dir, **kw)

    def make_repo(self):
        repo = self.dir.resolve() / "repo"
        subprocess.run(["git", "init", "-q", repo], check=True, env=self.env)
        return repo

    def post(self, rec, name="round.json", style="threads", **kw):
        return self.run("post", "--pr", "7", "--repo", "octo/demo", "--style", style,
                        "--record", self.write(rec, name), "--fallback-out", self.fallback, **kw)

    def calls(self):
        if not self.log_path.exists():
            return []
        return [json.loads(line) for line in self.log_path.read_text().splitlines()]

    def posted(self, kind):
        out = []
        for c in self.calls():
            argv = c["argv"]
            if "-X" not in argv:
                continue
            ep = next(a for a in argv if a.startswith("repos/"))
            if (kind == "thread" and ep.endswith("/comments")) or \
               (kind == "reply" and ep.endswith("/replies")) or \
               (kind == "review" and ep.endswith("/reviews")):
                out.append(c)
        return out

    def resolves(self):
        return [c for c in self.calls() if "graphql" in c["argv"]
                and any("resolveReviewThread" in a for a in c["argv"])]

    def writes(self):
        return [c for c in self.calls() if "-X" in c["argv"]
                or any("resolveReviewThread" in a for a in c["argv"])]

    def state(self):
        return json.loads(self.state_path.read_text())

    def set_state(self, **over):
        state = self.state()
        state.update(over)
        self.state_path.write_text(json.dumps(state))


class InputTests(unittest.TestCase):
    def test_malformed_record_exits_2_and_makes_no_calls(self):
        h = Harness(self)
        res = h.run("post", "--pr", "7", "--record", h.write("{not json"))
        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertIn("invalid record", res.stderr)
        self.assertEqual(h.calls(), [])

    def test_short_head_sha_exits_2(self):
        h = Harness(self)
        res = h.post(record([finding()], head="abc1234"))
        self.assertEqual(res.returncode, 2)
        self.assertIn("head_sha", res.stderr)
        self.assertEqual(h.calls(), [])


class LocalTests(unittest.TestCase):
    def assert_local_recovery(self, run, expected_success, **state):
        h = Harness(self, **state)
        out = h.make_repo() / "branch.adversarial-review.md"
        sentinel = h.dir / "sentinel"
        sentinel.write_bytes(b"sentinel\x00\xff")
        out.symlink_to(sentinel)
        rec = h.write(record([finding()]))
        res = run(h, rec, out)
        recovered = rec.with_name(out.name)
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn(f"pr-audit: refusing to write through a symlink or non-regular file: {out}",
                      res.stderr)
        self.assertIn(f"saved the audit trail to {recovered}", res.stderr)
        self.assertTrue(out.is_symlink())
        self.assertEqual(sentinel.read_bytes(), b"sentinel\x00\xff")
        self.assertIn("Retry loop never resets the backoff", recovered.read_text())

        out.unlink()
        out.write_text("# existing report\n")
        res = run(h, rec, out)
        self.assertEqual(res.returncode, expected_success, res.stderr)
        self.assertTrue(out.read_text().startswith("# existing report\n"))
        self.assertIn("Retry loop never resets the backoff", out.read_text())

    def test_local_recovers_from_symlinked_out(self):
        self.assert_local_recovery(
            lambda h, rec, out: h.run("local", "--record", rec, "--out", out), 0)

    def test_post_recovers_from_symlinked_fallback_out(self):
        self.assert_local_recovery(
            lambda h, rec, out: h.run("post", "--pr", "7", "--record", rec,
                                      "--fallback-out", out), 1, auth=False)

    def test_local_refuses_a_symlink_at_the_run_dir_destination_too(self):
        h = Harness(self)
        out = h.make_repo() / "trail.md"
        rec = h.write(record([finding()]))
        out.symlink_to(rec)
        rec.with_name(out.name).symlink_to(rec)
        original = rec.read_bytes()
        res = h.run("local", "--record", rec, "--out", out)
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn(f"could not save the audit trail to {rec.with_name(out.name)}", res.stderr)
        self.assertEqual(rec.read_bytes(), original)

    def test_local_refusal_does_not_append_to_the_input_record(self):
        h = Harness(self)
        rec = h.write(record([finding()]))
        out = h.make_repo() / rec.name
        out.symlink_to(rec)
        original = rec.read_bytes()
        res = h.run("local", "--record", rec, "--out", out)
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn("it is the input record", res.stderr)
        self.assertEqual(rec.read_bytes(), original)

    def test_local_refusal_without_a_basename_is_incomplete(self):
        h = Harness(self)
        res = h.run("local", "--record", h.write(record([finding()])), "--out", ".")
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn("without a basename", res.stderr)

    def test_local_appends_markdown_without_markers(self):
        h = Harness(self)
        out = h.dir / "branch.adversarial-review.md"
        out.write_text("# existing report\n")
        rec = record([finding(events=[ev("verdict", verdict="confirm", text="Reproduced it.")])])
        res = h.run("local", "--record", h.write(rec), "--out", out)
        self.assertEqual(res.returncode, 0, res.stderr)
        text = out.read_text()
        self.assertTrue(text.startswith("# existing report\n"))
        self.assertIn("Retry loop never resets the backoff", text)
        self.assertIn("**[Claude] verdict: confirm** — Reproduced it.", text)
        self.assertNotIn("<!-- audit:v1", text)
        self.assertEqual(h.calls(), [])

    def test_post_without_auth_falls_back_to_local(self):
        h = Harness(self, auth=False)
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn("not logged in", res.stderr)
        self.assertEqual(res.stdout, "")
        self.assertIn("Retry loop never resets the backoff", h.fallback.read_text())
        self.assertEqual([c["argv"] for c in h.calls()], [["api", "user", "-q", ".login"]])

    def test_post_with_empty_login_falls_back_to_local(self):
        h = Harness(self, login="")
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn("gh returned no login", res.stderr)
        self.assertTrue(h.fallback.exists(), "fallback file was not written")
        self.assertEqual([c["argv"] for c in h.calls()], [["api", "user", "-q", ".login"]])

    def test_gh_error_text_is_the_reason_given(self):
        h = Harness(self, user_error="error connecting to api.github.com")
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn("error connecting to api.github.com", res.stderr)
        self.assertNotIn("not logged in", res.stderr)
        self.assertTrue(h.fallback.exists(), "fallback file was not written")

    def test_missing_gh_is_the_reason_given(self):
        h = Harness(self)
        (h.dir / "bin" / "gh").unlink()
        h.env["PATH"] = str(h.dir / "bin")
        res = subprocess.run([sys.executable, str(PR_AUDIT), "post", "--pr", "7", "--repo",
                              "octo/demo", "--record", str(h.write(record([finding()]))),
                              "--fallback-out", str(h.fallback)],
                             capture_output=True, text=True, env=h.env, cwd=h.dir)
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn("gh is not installed", res.stderr)
        self.assertTrue(h.fallback.exists(), "fallback file was not written")

    def test_local_output_is_redacted(self):
        h = Harness(self)
        out = h.dir / "branch.adversarial-review.md"
        rec = record([finding(rationale=f"leaked {FAKE_GH}",
                              events=[ev("verdict", verdict="confirm", text=f"saw {FAKE_GH}")])])
        res = h.run("local", "--record", h.write(rec), "--out", out)
        self.assertEqual(res.returncode, 0, res.stderr)
        text = out.read_text()
        self.assertNotIn(FAKE_GH, text)
        self.assertIn("[REDACTED:github-token]", text)

    def test_fallback_output_is_redacted(self):
        h = Harness(self, auth=False)
        rec = record([finding(rationale=f"leaked {FAKE_GH}")])
        res = h.post(rec)
        self.assertEqual(res.returncode, 1, res.stderr)
        text = h.fallback.read_text()
        self.assertNotIn(FAKE_GH, text)
        self.assertIn("[REDACTED:github-token]", text)


class SinkTests(unittest.TestCase):
    def run_local(self, h, repo, report, record=None):
        extra = ["--record", record] if record else []
        return subprocess.run(
            ["bash", HERE / "sink.sh", "--mode", "local", "--branch", "feature/test",
             "--report-md", report, "--report-json", h.write({"findings": []}, "report.json")] + extra,
            cwd=repo, env=h.env, capture_output=True, text=True)

    def test_a_refused_report_still_saves_the_audit_trail_next_to_the_record(self):
        h = Harness(self)
        repo = h.make_repo()
        report = h.write("# report\n", "report.md")
        rec = h.write(record([finding(title="Retry loop never resets the backoff")]),
                      "round.json")
        sentinel = h.dir / "sentinel"
        sentinel.write_bytes(b"sentinel")
        out = repo / "feature-test.adversarial-review.md"
        out.symlink_to(sentinel)
        res = self.run_local(h, repo, report, record=rec)
        self.assertEqual(res.returncode, 4, res.stderr)
        self.assertIn(f"WARNING: refused to write the local report to {out}", res.stderr)
        backup = rec.with_name(out.name)
        self.assertIn(f"saved the audit trail to {backup}", res.stderr)
        self.assertIn("Retry loop never resets the backoff", backup.read_text())
        self.assertEqual(sentinel.read_bytes(), b"sentinel")
        self.assertTrue(out.is_symlink())

    def test_local_sink_refuses_symlinked_report(self):
        h = Harness(self)
        repo = h.make_repo()
        report = h.write("# report\n", "report.md")
        sentinel = h.dir / "sentinel"
        sentinel.write_bytes(b"sentinel\x00\xff")
        out = repo / "feature-test.adversarial-review.md"
        out.symlink_to(sentinel)
        res = self.run_local(h, repo, report)
        self.assertEqual(res.returncode, 4, res.stderr)
        self.assertIn("# report", res.stdout)
        self.assertIn(f"WARNING: refused to write the local report to {out}", res.stderr)
        self.assertIn(f"the report is at {report}", res.stderr)
        self.assertTrue(out.is_symlink())
        self.assertEqual(sentinel.read_bytes(), b"sentinel\x00\xff")

        out.unlink()
        out.write_text("old, longer report\n")
        res = self.run_local(h, repo, report)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(out.read_bytes(), report.read_bytes())

    def test_local_sink_warns_for_symlinked_gitignore_and_succeeds(self):
        h = Harness(self)
        repo = h.make_repo()
        report = h.write("# report\n", "report.md")
        sentinel = h.dir / "sentinel"
        sentinel.write_bytes(b"sentinel\x00\xff")
        gitignore = repo / ".gitignore"
        gitignore.symlink_to(sentinel)
        res = self.run_local(h, repo, report)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn(f"WARNING: could not add '*.adversarial-review.md' to {gitignore}",
                      res.stderr)
        self.assertEqual(sentinel.read_bytes(), b"sentinel\x00\xff")
        self.assertTrue(gitignore.is_symlink())
        self.assertEqual((repo / "feature-test.adversarial-review.md").read_bytes(),
                         report.read_bytes())

        gitignore.unlink()
        gitignore.write_bytes(b"node_modules")
        res = self.run_local(h, repo, report)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(gitignore.read_bytes(), b"node_modules\n*.adversarial-review.md\n")


class PostingTrustTests(unittest.TestCase):
    def test_withheld_fields_never_reach_any_write(self):
        h = Harness(self, pr_author="someone-else")
        f = finding(title="private title", category="private category", path="private/path",
                    rationale="private rationale", events=[ev("counter", text="private reply")])
        rec = record([f, dict(f, id="X-002", path=None, status="rejected")])
        res = h.post(rec)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("pr-audit: trust=other (author-differs)", res.stdout.splitlines())
        self.assertEqual(h.posted("thread") + h.posted("reply") + h.resolves(), [])
        review, = h.posted("review")
        body = review["input"]["body"]
        self.assertEqual(body.count("withheld: not confirmed by Claude"), 2)
        for fid in ("X-001", "X-002"):
            self.assertIn(f"| {fid} | important | codex |", body)
        self.assertNotIn("private", json.dumps(h.writes()))
        self.assertNotIn("<details>", body)

    def test_confirmed_and_claude_findings_post_with_adversary_replies_withheld(self):
        h = Harness(self, pr_author="someone-else")
        token = "qY2" * 16
        events = [ev("verdict", verdict="confirm", text="Claude reason"),
                  ev("counter", by="gemini", text="private reply")]
        rec = record([finding(events=events, rationale=token),
                      finding("C-001", origin="claude", path=None, events=events[1:])])
        res = h.post(rec)
        self.assertEqual(res.returncode, 0, res.stderr)
        state = h.state()
        self.assertNotIn("private reply", json.dumps(h.writes()))
        placeholder = "(adversary text not posted on a PR you did not write)"
        self.assertIn("[REDACTED:encoded]", state["comments"][0]["body"])
        self.assertIn("Claude reason", state["comments"][1]["body"])
        self.assertIn("**[Gemini] counter** — " + placeholder, state["comments"][2]["body"])
        self.assertIn("**[Claude] [important]", state["reviews"][0]["body"])
        self.assertIn(placeholder, state["reviews"][0]["body"])
        self.assertIn("Redacted: 1", state["reviews"][0]["body"])

    def test_later_claude_confirmation_opens_withheld_thread(self):
        h = Harness(self, pr_author="someone-else")
        f = finding(status="unconfirmed")
        rec = record([f])
        self.assertEqual(h.post(rec).returncode, 0)
        self.assertEqual(h.posted("thread"), [])
        f.update(status="survivor", events=[ev("verdict", verdict="confirm")])
        self.assertEqual(h.post(rec).returncode, 0)
        self.assertEqual(len(h.posted("thread")), 1)
        self.assertEqual(len(h.posted("reply")), 1)
        self.assertNotIn("withheld", h.state()["reviews"][0]["body"])

    def test_withheld_finding_skips_even_an_existing_opener(self):
        h = Harness(self)
        f = finding()
        self.assertEqual(h.post(record([f])).returncode, 0)
        h.set_state(pr_author="someone-else")
        f.update(status="rejected", events=[ev("verdict", verdict="refute", text="private reason")])
        post = h.post(record([f], rnd=2, head=SHA2))
        self.assertEqual(post.returncode, 0, post.stderr)
        self.assertEqual(h.posted("reply") + h.resolves(), [])
        self.assertNotIn("private reason", json.dumps(h.writes()))
        self.assertIn("withheld: not confirmed by Claude", h.state()["reviews"][-1]["body"])


    def test_later_self_opens_withheld_thread_and_preserves_existing_replies(self):
        h = Harness(self, fail=["pr_commits"])
        event = ev("counter", by="codex", text="full reply")
        rec = record([finding(events=[event]), finding("C-001", origin="claude", events=[event])])
        first = h.post(rec)
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assertIn("pr-audit: trust=other (gh-failed)", first.stdout.splitlines())
        self.assertEqual(len(h.posted("thread")), 1)
        prior_reply = h.state()["comments"][1]
        self.assertNotIn("full reply", prior_reply["body"])
        h.set_state(fail=[])
        second = h.post(rec)
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertIn("pr-audit: trust=self", second.stdout.splitlines())
        self.assertEqual(len(h.posted("thread")), 2)
        self.assertEqual(len(h.posted("reply")), 2)
        self.assertIn(prior_reply, h.state()["comments"])
        self.assertIn("full reply", h.state()["comments"][-1]["body"])

    def fix_record(self, confirmed):
        # The shape review:deep writes by hand for phase2-fix: only a resolution event, so the
        # only proof that Claude confirmed the adversary's finding is the flag.
        f = finding(events=[ev("resolution", resolution="fixed", sha=SHA2, text="added a cap")])
        if confirmed:
            f["claude_confirmed"] = True
        return record([f], rnd=4, head=SHA2, phase="phase2-fix")

    def test_a_confirmed_fix_record_posts_its_resolution_on_someone_elses_pr(self):
        h = Harness(self, pr_author="someone-else")
        res = h.post(self.fix_record(True))
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("pr-audit: trust=other (author-differs)", res.stdout.splitlines())
        self.assertEqual(len(h.posted("thread")), 1)
        reply, = h.posted("reply")
        self.assertIn("added a cap", json.dumps(reply))
        self.assertNotIn("withheld", h.state()["reviews"][0]["body"])

    def test_the_same_fix_record_without_the_flag_is_withheld(self):
        h = Harness(self, pr_author="someone-else")
        res = h.post(self.fix_record(False))
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(h.posted("thread") + h.posted("reply"), [])
        self.assertIn("withheld: not confirmed by Claude", h.state()["reviews"][0]["body"])
        self.assertNotIn("added a cap", json.dumps(h.writes()))

    def test_recheck_from_a_confirmed_fix_record_keeps_the_flag(self):
        for confirmed in (True, False):
            with self.subTest(confirmed=confirmed):
                h = Harness(self)
                prior = h.write(self.fix_record(confirmed), "round-4.json")
                checks = h.write({"adversary": "codex", "findings": [],
                                  "rechecks": [{"id": "X-001", "result": "resolved", "reason": "ok"}]},
                                 "recheck-codex.json")
                out = h.dir / "round-5.json"
                res = h.run("recheck", "--prior", prior, "--rechecks", checks, "--round", 5,
                            "--head-sha", SHA3, "--out", out)
                self.assertEqual(res.returncode, 0, res.stderr)
                self.assertIs(json.loads(out.read_text())["findings"][0]["claude_confirmed"], confirmed)

    def test_trust_checked_once_before_writes_with_discovered_repo(self):
        h = Harness(self, repo="Org/Project")
        res = h.run("post", "--style", "threads", "--pr", 23, "--record", h.write(record([finding()])))
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("pr-audit: trust=self", res.stdout.splitlines())
        reads = [c["argv"] for c in h.calls() if c["t"] < h.writes()[0]["t"]]
        for ep in ("user", "repos/Org/Project/pulls/23", "repos/Org/Project/pulls/23/commits?per_page=100"):
            args = ["api", ep] + (["--jq", ".login"] if ep == "user" else [])
            self.assertEqual(reads.count(args), 1)

    def test_local_file_keeps_literal_mentions(self):
        h = Harness(self)
        out = h.dir / "local.md"
        res = h.run("local", "--record", h.write(record([finding(rationale="@octocat")])), "--out", out)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("@octocat", out.read_text())
        self.assertNotIn("\u200b", out.read_text())


class PostTests(unittest.TestCase):
    def test_first_round_opens_threads_and_posts_summary(self):
        h = Harness(self)
        rec = record([finding(events=[ev("verdict", verdict="confirm")]),
                      finding("X-002", path=None, title="No location")])
        res = h.post(rec)
        self.assertEqual(res.returncode, 0, res.stderr)
        threads = h.posted("thread")
        self.assertEqual(len(threads), 1)
        body = threads[0]["input"]
        self.assertEqual(body["commit_id"], SHA1)
        self.assertEqual((body["path"], body["line"], body["side"]), ("src/a.py", 41, "RIGHT"))
        self.assertTrue(body["body"].endswith("<!-- audit:v1 run=ar-test-1 finding=X-001 event=1.0 -->"))
        self.assertEqual(len(h.posted("reply")), 1)
        reviews = h.posted("review")
        self.assertEqual(len(reviews), 1)
        self.assertEqual(reviews[0]["input"]["event"], "COMMENT")
        self.assertEqual(reviews[0]["input"]["commit_id"], SHA1)
        summary = reviews[0]["input"]["body"]
        self.assertIn("| X-002 | important | codex | confirmed | no thread: no path |", summary)
        self.assertIn("Findings with no inline thread", summary)
        self.assertIn("posted 3,", res.stdout)

    def test_second_round_replies_to_existing_thread(self):
        h = Harness(self)
        self.assertEqual(h.post(record([finding()])).returncode, 0)
        second = record([finding(events=[ev("resolution", resolution="fixed", sha=SHA2)])],
                        rnd=2, head=SHA2, prev=SHA1)
        res = h.post(second, "round2.json")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(len(h.posted("thread")), 1)
        replies = h.posted("reply")
        self.assertEqual(len(replies), 1)
        self.assertIn("/comments/1001/replies", " ".join(replies[0]["argv"]))
        self.assertIn("fixed in `2222222`", replies[0]["input"]["body"])
        self.assertEqual(h.resolves(), [])

    def test_refuted_is_resolved_in_same_run(self):
        h = Harness(self)
        rec = record([finding(status="rejected", events=[ev("verdict", verdict="refute")])])
        res = h.post(rec)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(len(h.resolves()), 1)
        self.assertEqual(h.state()["resolved"], [1001])
        self.assertIn("resolved 1,", res.stdout)

    def test_fixed_stays_open_until_recheck(self):
        h = Harness(self)
        h.post(record([finding()]))
        h.post(record([finding(events=[ev("resolution", resolution="fixed", sha=SHA2)])],
                      rnd=2, head=SHA2), "r2.json")
        self.assertEqual(h.resolves(), [])
        h.post(record([finding(events=[ev("recheck", by="codex", result="resolved")])],
                      rnd=3, head=SHA3), "r3.json")
        self.assertEqual(len(h.resolves()), 1)

    def test_422_falls_back_to_file_then_summary(self):
        h = Harness(self, reject_inline=[["src/a.py", 41], ["src/b.py", 9]], reject_file=["src/b.py"])
        rec = record([finding(), finding("X-002", path="src/b.py", line=9)])
        res = h.post(rec)
        self.assertEqual(res.returncode, 0, res.stderr)
        file_level = [c["input"] for c in h.posted("thread") if c["input"].get("subject_type") == "file"]
        self.assertEqual([c["path"] for c in file_level], ["src/a.py", "src/b.py"])
        comments = h.state()["comments"]
        self.assertEqual([c["path"] for c in comments], ["src/a.py"])
        summary = h.posted("review")[0]["input"]["body"]
        self.assertIn("| X-002 | important | codex | confirmed | no thread: GitHub rejected", summary)
        self.assertIn("[thread](https://github.com/octo/demo/pull/7#discussion_r1001) "
                      "(inline rejected (422); file-level) |", summary)

    def test_path_without_line_is_noted_as_file_level(self):
        h = Harness(self)
        res = h.post(record([finding(line=None)]))
        self.assertEqual(res.returncode, 0, res.stderr)
        summary = h.posted("review")[0]["input"]["body"]
        self.assertIn("(file-level (no line)) |", summary)

    def test_rerun_posts_nothing(self):
        h = Harness(self)
        rec = record([finding(status="rejected", events=[ev("verdict", verdict="refute")])])
        h.post(rec)
        before = len(h.calls())
        res = h.post(rec)
        self.assertEqual(res.returncode, 0, res.stderr)
        new = h.calls()[before:]
        self.assertEqual([c for c in new if "-X" in c["argv"]], [])
        self.assertIn("posted 0,", res.stdout)
        self.assertIn("skipped 3 already on the PR", res.stdout)
        self.assertIn("resolved 0,", res.stdout)
        self.assertIn("updated 0,", res.stdout)

    def test_partial_rerun_posts_only_missing(self):
        h = Harness(self, fail=["reply"])
        rec = record([finding(events=[ev("verdict", verdict="confirm"), ev("counter", by="codex")])])
        first = h.post(rec)
        self.assertEqual(first.returncode, 1)
        state = h.state()
        state["fail"] = []
        h.state_path.write_text(json.dumps(state))
        second = h.post(rec)
        self.assertEqual(second.returncode, 0, second.stderr)
        bodies = [c["body"] for c in h.state()["comments"] if c["in_reply_to_id"]]
        self.assertEqual(len(bodies), 2)
        self.assertEqual(len(h.posted("thread")), 1)

    def test_partial_failure_exits_1_and_names_the_finding(self):
        h = Harness(self, fail=["reply"])
        rec = record([finding(events=[ev("verdict", verdict="confirm")])])
        res = h.post(rec)
        self.assertEqual(res.returncode, 1)
        self.assertIn("FAILED X-001 reply 1.1", res.stderr)
        self.assertIn("failed 1,", res.stdout)
        self.assertIn("Posting failures: 1", h.posted("review")[0]["input"]["body"])

    def test_secret_is_redacted_everywhere(self):
        h = Harness(self)
        rec = record([finding(rationale=f"leaked {FAKE_GH}",
                              events=[ev("verdict", verdict="confirm", text=f"saw {FAKE_GH}")])])
        res = h.post(rec)
        self.assertEqual(res.returncode, 0, res.stderr)
        for c in h.calls():
            self.assertNotIn(FAKE_GH, json.dumps(c))
        self.assertIn("Redacted: 2", h.posted("review")[0]["input"]["body"])

    def test_oversize_rationale_is_truncated(self):
        h = Harness(self)
        res = h.post(record([finding(rationale="x" * 70000)]))
        self.assertEqual(res.returncode, 0, res.stderr)
        body = h.posted("thread")[0]["input"]["body"]
        self.assertLessEqual(len(body), 60000)
        self.assertIn("truncated", body)
        self.assertTrue(body.endswith("event=1.0 -->"))

    def test_other_run_ids_open_new_threads(self):
        h = Harness(self)
        h.post(record([finding()]))
        h.post(record([finding()], run_id="ar-test-2"), "other.json")
        self.assertEqual(len(h.posted("thread")), 2)

    def test_post_without_fallback_flag_writes_nothing_outside_a_repo(self):
        # post --pr run outside a git repo used to invent an
        # unknown-branch.adversarial-review.md and look recorded (#266).
        h = Harness(self, fail=["read"])
        res = h.run("post", "--pr", "7", "--repo", "octo/demo",
                    "--record", h.write(record([finding()])))
        self.assertEqual(res.returncode, 1)
        self.assertIn("could not read PR #7", res.stderr)
        self.assertIn("pass --fallback-out", res.stderr)
        self.assertEqual(list(h.dir.glob("*.adversarial-review.md")), [])

    def test_unauthenticated_gh_without_fallback_flag_writes_nothing(self):
        # The gh_ready failure path in cmd_post, with no --fallback-out (#266).
        h = Harness(self, auth=False)
        res = h.run("post", "--pr", "7", "--repo", "octo/demo",
                    "--record", h.write(record([finding()])))
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn("pass --fallback-out", res.stderr)
        self.assertEqual(list(h.dir.glob("*.adversarial-review.md")), [])

    def test_unknown_pr_exits_1_cleanly(self):
        h = Harness(self, fail=["read"])
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 1)
        self.assertIn("could not read PR #7", res.stderr)
        self.assertNotIn("Traceback", res.stderr)

    def test_unreadable_pr_writes_fallback(self):
        h = Harness(self, fail=["read"])
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 1)
        self.assertTrue(h.fallback.exists(), "fallback file was not written")
        self.assertIn("Retry loop never resets the backoff", h.fallback.read_text())
        self.assertIn(f"writing the audit trail to {h.fallback} instead", res.stderr)

    def test_garbage_json_on_read_falls_back(self):
        h = Harness(self, garbage=["read"])
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn("could not read PR #7", res.stderr)
        self.assertNotIn("Traceback", res.stderr)
        self.assertTrue(h.fallback.exists(), "fallback file was not written")

    def test_unexpected_crash_exits_3_without_traceback(self):
        # A missing parent is an I/O error outside the unsafe-path recovery.
        h = Harness(self, auth=False)
        h.fallback = h.dir / "missing" / "fallback.md"
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 3, res.stderr)
        self.assertNotIn("Traceback", res.stderr)
        last = res.stderr.strip().splitlines()[-1]
        self.assertTrue(last.startswith("pr-audit: unexpected error: FileNotFoundError: "), last)
        self.assertIn("audit trail may be partial", last)
        self.assertNotIn("no audit trail", res.stderr)

    def test_garbage_reply_is_a_failure_not_a_crash(self):
        h = Harness(self, garbage=["reply"])
        rec = record([finding(events=[ev("verdict", verdict="confirm")]),
                      finding("X-002", path="src/b.py")])
        res = h.post(rec)
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertNotIn("unexpected error", res.stderr)
        self.assertIn("FAILED X-001 reply 1.1", res.stderr)
        # The loop kept going after the bad reply: X-002 got its thread and the
        # summary was posted with the failure counted.
        self.assertEqual(len(h.posted("thread")), 2)
        self.assertIn("Posting failures: 1", h.state()["reviews"][0]["body"])

    def test_garbage_thread_opener_is_a_failure_not_a_crash(self):
        h = Harness(self, garbage=["comment"])
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertNotIn("unexpected error", res.stderr)
        self.assertIn("FAILED X-001 open thread", res.stderr)
        self.assertEqual(len(h.state()["reviews"]), 1)

    def test_wrong_shape_thread_query_is_a_failure_not_a_crash(self):
        h = Harness(self, garbage=["graphql"])
        res = h.post(record([finding(status="rejected", events=[ev("verdict", verdict="refute")])]))
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertNotIn("unexpected error", res.stderr)
        self.assertIn("FAILED X-001 resolve thread", res.stderr)
        self.assertEqual(len(h.state()["reviews"]), 1)

    def test_garbage_summary_response_is_a_failure_not_a_crash(self):
        h = Harness(self, garbage=["review"])
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertNotIn("unexpected error", res.stderr)
        self.assertIn("FAILED summary part 1", res.stderr)

    def test_failed_summary_update_on_rerun_exits_1(self):
        h = Harness(self, fail=["comment"])
        rec = record([finding()])
        self.assertEqual(h.post(rec).returncode, 1)
        h.set_state(fail=["review_update"])
        res = h.post(rec)
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn("FAILED summary part 1", res.stderr)
        self.assertIn("updated 0,", res.stdout)
        self.assertIn("Posting failures: 1", h.state()["reviews"][0]["body"])

    def test_open_thread_failure_is_reported(self):
        h = Harness(self, fail=["comment"])
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn("FAILED X-001 open thread", res.stderr)
        summary = h.posted("review")[0]["input"]["body"]
        self.assertIn("| X-001 | important | codex | confirmed | no thread: posting failed |", summary)

    def test_resolve_failure_is_reported(self):
        h = Harness(self, fail=["resolve"])
        res = h.post(record([finding(status="rejected", events=[ev("verdict", verdict="refute")])]))
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn("FAILED X-001 resolve thread", res.stderr)
        self.assertEqual(h.state()["resolved"], [])

    def test_thread_missing_from_graphql_is_reported(self):
        h = Harness(self, thread_missing=[1001])
        res = h.post(record([finding(status="rejected", events=[ev("verdict", verdict="refute")])]))
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn("FAILED X-001 resolve thread: thread not found", res.stderr)

    def test_thread_query_failure_is_reported(self):
        h = Harness(self, fail=["graphql"])
        res = h.post(record([finding(status="rejected", events=[ev("verdict", verdict="refute")])]))
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn("FAILED X-001 resolve thread", res.stderr)
        self.assertEqual(h.resolves(), [])

    def test_threads_are_read_across_pages(self):
        h = Harness(self, thread_page_size=2)
        rec = record([finding(f"X-00{i}", status="rejected", events=[ev("verdict", verdict="refute")])
                      for i in range(1, 6)])
        res = h.post(rec)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("resolved 5,", res.stdout)
        queries = [c for c in h.calls() if c["argv"][:2] == ["api", "graphql"]
                   and not any("resolveReviewThread" in a for a in c["argv"])]
        self.assertEqual(len(queries), 3)

    def test_rerun_updates_a_stale_summary_in_place(self):
        h = Harness(self, fail=["comment"])
        rec = record([finding()])
        first = h.post(rec)
        self.assertEqual(first.returncode, 1, first.stderr)
        self.assertIn("Posting failures: 1", h.state()["reviews"][0]["body"])
        h.set_state(fail=[])
        second = h.post(rec)
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertIn("updated 1,", second.stdout)
        reviews = h.state()["reviews"]
        self.assertEqual(len(reviews), 1)
        self.assertIn("Posting failures: 0", reviews[0]["body"])
        self.assertIn("| X-001 | important | codex | confirmed | [thread](", reviews[0]["body"])
        puts = [c for c in h.calls() if "PUT" in c["argv"]]
        self.assertEqual(len(puts), 1)
        self.assertIn(f"repos/octo/demo/pulls/7/reviews/{reviews[0]['id']}", puts[0]["argv"])

    def test_every_refuted_thread_is_resolved(self):
        h = Harness(self)
        rec = record([
            finding("X-001", status="rejected", events=[ev("verdict", verdict="refute")]),
            finding("X-002", status="rejected", events=[ev("verdict", verdict="refute")]),
            finding("X-003", status="rejected", events=[ev("verdict", verdict="refute")]),
        ])
        res = h.post(rec)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(len(h.resolves()), 3)
        opener_ids = [c["id"] for c in h.state()["comments"] if c["in_reply_to_id"] is None]
        self.assertEqual(sorted(h.state()["resolved"]), sorted(opener_ids))
        self.assertIn("resolved 3,", res.stdout)


class SummaryPostTests(unittest.TestCase):
    def test_default_creates_skips_and_updates_one_review(self):
        h = Harness(self)
        f = finding(status="rejected", events=[ev("verdict", verdict="refute")])
        rec = record([f])
        first = h.run("post", "--pr", 7, "--record", h.write(rec))
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assertIn("posted 1, updated 0, skipped 0", first.stdout)
        self.assertIn("style summary", first.stdout)
        review, = h.posted("review")
        self.assertEqual(h.writes(), [review])
        self.assertIn("POST", review["argv"])
        self.assertEqual(review["input"]["commit_id"], SHA1)
        self.assertIn("1 findings: 1 new", review["input"]["body"])
        self.assertIn("**[Claude] verdict: refute**", review["input"]["body"])

        original, = h.state()["reviews"]
        h.set_state(reviews=[dict(original, body=original["body"] + "\n")])
        again = h.post(rec, style="summary")
        self.assertEqual(again.returncode, 0, again.stderr)
        self.assertIn("posted 0, updated 0, skipped 1", again.stdout)
        self.assertEqual(h.writes(), [review])

        f["rationale"] = "Updated explanation"
        changed = h.post(rec, style="summary")
        self.assertEqual(changed.returncode, 0, changed.stderr)
        self.assertIn("posted 0, updated 1, skipped 0", changed.stdout)
        _, update = h.writes()
        self.assertIn("PUT", update["argv"])
        self.assertIn(f"repos/octo/demo/pulls/7/reviews/{original['id']}", update["argv"])
        stored, = h.state()["reviews"]
        self.assertEqual(stored["id"], original["id"])
        self.assertIn(f["rationale"], stored["body"])
        self.assertTrue(stored["body"].endswith(ar.summary_marker(rec["run_id"], 1, 1)))
        for call in h.calls():
            self.assertNotIn("graphql", call["argv"])
            self.assertFalse(any("/comments" in arg for arg in call["argv"]), call)

    def test_only_own_earlier_summaries_for_this_run_supply_listed_ids(self):
        run = "ar-test-1"

        def review(key, rnd, fid, user="audit-bot", listed_run=run, marker_run=run):
            return {"id": key, "user": user, "body": ar.listed_marker(listed_run, [fid]) + "\n"
                    + ar.summary_marker(marker_run, rnd, 1)}

        h = Harness(self, reviews=[review(1, 1, "X-001"), review(2, 2, "X-002"),
                                   review(3, 1, "X-003", user="other"),
                                   review(4, 4, "X-004"), review(5, 3, "X-005"),
                                   review(6, 1, "X-006", marker_run="other"),
                                   review(7, 1, "X-007", listed_run="other")])
        findings = [finding(f"X-{n:03}", rationale=f"reason number {n}") for n in range(1, 8)]
        res = h.post(record(findings, rnd=3), style="summary")
        self.assertEqual(res.returncode, 0, res.stderr)
        update, = h.writes()
        self.assertIn("PUT", update["argv"])
        self.assertIn("repos/octo/demo/pulls/7/reviews/5", update["argv"])
        body = update["input"]["body"]
        self.assertIn("7 findings: 5 new", body)
        self.assertEqual(body.count("rationale: see an earlier round"), 2)
        for f in findings[:2]:
            self.assertNotIn(f["rationale"], body)
        for f in findings[2:]:
            self.assertIn(f["rationale"], body)

    def test_only_public_fields_reach_the_review(self):
        h = Harness(self, pr_author="other")
        withheld = finding(title="private title", rationale="private rationale", path="private/path",
                           category="private category", events=[ev("counter", text="private event")])
        public = finding("C-001", origin="claude", rationale=FAKE_GH,
                         events=[ev("counter", by="codex", text="private adversary text")])
        res = h.post(record([withheld, public], phase=FAKE_GH), style="summary")
        self.assertEqual(res.returncode, 0, res.stderr)
        review, = h.writes()
        body = review["input"]["body"]
        self.assertNotIn("private", json.dumps(review))
        self.assertNotIn(FAKE_GH, body)
        self.assertIn("Redacted: 2", body)
        self.assertIn("| X-001 | important | codex | withheld: not confirmed by Claude |", body)
        self.assertIn("(adversary text not posted on a PR you did not write)", body)
        self.assertEqual(ar.parse_listed(body), ("ar-test-1", {"C-001"}))

    def test_unreadable_reviews_write_only_the_local_fallback(self):
        h = Harness(self, fail=["read"])
        res = h.post(record([finding()]), style="summary")
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn("could not read PR #7", res.stderr)
        self.assertIn(finding()["rationale"], h.fallback.read_text())
        self.assertIn("repos/octo/demo/pulls/7/reviews?per_page=100", h.calls()[-1]["argv"])
        self.assertEqual(h.writes(), [])

    def test_cut_ids_reported_and_table_overflow_fails_without_posting(self):
        h = Harness(self)
        res = h.post(record([finding(rationale="word " * 14000)]), style="summary")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("pr-audit: cut to fit: X-001", res.stdout.splitlines())
        review, = h.writes()
        self.assertEqual(ar.parse_listed(review["input"]["body"]), ("ar-test-1", set()))

        oversized = record([], rnd=2, phase="phase " * 11000)
        res = h.post(oversized, style="summary")
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn("FAILED summary part 1: round summary table and footer exceed the body limit", res.stderr)
        self.assertIn("failed 1", res.stdout)
        self.assertEqual(h.writes(), [review])


class RateLimitTests(unittest.TestCase):
    def limit(self, form="secondary", kind="comment", times=1, retry_after=None):
        return {"kind": kind, "times": times, "form": form, "retry_after": retry_after}

    def assert_spaced(self, calls, gap):
        times = sorted(c["t"] for c in calls)
        self.assertGreaterEqual(len(times), 2)
        for first, second in zip(times, times[1:]):
            self.assertGreaterEqual(second - first, gap - 0.02, times)

    def test_writes_are_spaced_and_reads_are_unpaced(self):
        h = Harness(self, reviews=[{"id": 7, "body": ar.summary_marker("ar-test-1", 1, 1)}])
        h.env.update(PR_AUDIT_WRITE_GAP="0.3", PR_AUDIT_RETRY_BUDGET="0")
        rec = record([finding(status="rejected", events=[ev("verdict", verdict="refute")])])
        res = h.run("post", "--style", "threads", "--pr", "7", "--record", h.write(rec))
        self.assertEqual(res.returncode, 0, res.stderr)
        writes = h.writes()
        self.assertEqual(len(writes), 4)  # opener, reply, resolve, summary update
        self.assert_spaced(writes, 0.3)
        self.assertTrue(all(c["argv"][:2] == ["api", "-i"] for c in writes))

    def test_reads_before_the_first_write_are_not_paced(self):
        h = Harness(self)
        h.env["PR_AUDIT_WRITE_GAP"] = "1.5"
        started = time.time()
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 0, res.stderr)
        # No hidden delay before the first read: only interpreter start-up separates them.
        self.assertLess(h.calls()[0]["t"] - started, 1.0)
        writes = h.writes()
        self.assertEqual(len(writes), 2)  # opener, summary
        reads = [c for c in h.calls() if c["t"] < writes[0]["t"]]
        self.assertGreaterEqual(len(reads), 3, h.calls())  # login, comments, reviews
        self.assertTrue(all("-i" not in c["argv"] for c in reads))
        # Pacing any one read would put a 1.5 s gap here; 1.0 s leaves 0.5 s for load.
        for first, second in zip(reads, reads[1:]):
            self.assertLess(second["t"] - first["t"], 1.0, reads)

    def test_thread_lookup_is_not_paced(self):
        h = Harness(self)
        h.env["PR_AUDIT_WRITE_GAP"] = "1.5"
        res = h.post(record([finding(status="rejected", events=[ev("verdict", verdict="refute")])]))
        self.assertEqual(res.returncode, 0, res.stderr)
        reply = h.posted("reply")[0]
        lookups = [c for c in h.calls() if "graphql" in c["argv"]
                   and not any("resolveReviewThread" in a for a in c["argv"])]
        self.assertEqual(len(lookups), 1)
        self.assertGreaterEqual(lookups[0]["t"], reply["t"])
        # Pacing the lookup would put a 1.5 s gap after the reply.
        self.assertLess(lookups[0]["t"] - reply["t"], 1.0)
        self.assertEqual(len(h.resolves()), 1)

    def test_plain_422_with_spent_quota_keeps_its_file_level_fallback(self):
        h = Harness(self, rate_limit=[self.limit("validation_422_exhausted")])
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 0, res.stderr)
        attempts = h.posted("thread")
        self.assertEqual([c["input"].get("subject_type") for c in attempts], [None, "file"])
        self.assertEqual([c["subject_type"] for c in h.state()["comments"]], ["file"])
        self.assertNotIn("rate limit", res.stderr)
        pace = json.loads((h.dir / "pace" / "write-pace.json").read_text())
        self.assertEqual(pace["blocked_until"], 0)

    def test_run_limit_stops_writes_before_the_tool_cap(self):
        h = Harness(self)
        h.env.update(PR_AUDIT_RUN_LIMIT="0.5", PR_AUDIT_WRITE_GAP="0.4")
        start = time.monotonic()
        res = h.post(record([finding(), finding("X-002"), finding("X-003")]))
        self.assertLess(time.monotonic() - start, 3)
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertLess(len(h.writes()), 4)  # three openers and a summary are needed
        self.assertIn("not attempted: run time limit reached", res.stderr)
        self.assertIn("were not attempted because the run reached PR_AUDIT_RUN_LIMIT; rerun the same "
                      "command", res.stderr)
        self.assertNotIn("hit GitHub's rate limit", res.stderr)

    def test_run_limit_zero_means_no_limit(self):
        h = Harness(self)
        h.env.update(PR_AUDIT_RUN_LIMIT="0", PR_AUDIT_WRITE_GAP="0.2")
        res = h.post(record([finding(), finding("X-002")]))
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(len(h.writes()), 3)

    def test_run_limit_does_not_overrun_while_waiting_for_the_next_write(self):
        h = Harness(self)
        # The limit sits just above the gap, so the second write cannot fit however fast the
        # first one ran, and the first has about 0.8 s of start-up room.
        h.env.update(PR_AUDIT_WRITE_GAP="1.0", PR_AUDIT_RUN_LIMIT="1.05")
        res = h.post(record([finding(), finding("X-002")]))
        exited = time.time()
        self.assertEqual(res.returncode, 1, res.stderr)
        writes = h.writes()
        self.assertGreaterEqual(len(writes), 1, res.stderr)
        # Without the wait in the check, the second write sleeps 1.0 s first and then runs.
        self.assertLess(exited - writes[0]["t"], 0.7)
        self.assertEqual(len(writes), 1)
        self.assertIn("not attempted: run time limit reached", res.stderr)

    def pacer_with(self, **env):
        spec = importlib.util.spec_from_file_location("pr_audit_pacer", PR_AUDIT)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        with mock.patch.dict(os.environ, env):
            return mod.WritePacer()

    def test_run_limit_zero_is_never_out_of_time(self):
        pacer = self.pacer_with(PR_AUDIT_RUN_LIMIT="0")
        self.assertEqual(pacer.run_limit, 0)
        pacer.started -= 10_000
        self.assertFalse(pacer.out_of_time())
        # Control: the same elapsed time is out of time under a real limit.
        limited = self.pacer_with(PR_AUDIT_RUN_LIMIT="1")
        self.assertFalse(limited.out_of_time())
        limited.started -= 10_000
        self.assertTrue(limited.out_of_time())

    def test_run_limit_bounds_the_wait_for_the_shared_lock(self):
        h = Harness(self)
        h.env["PR_AUDIT_RUN_LIMIT"] = "1"
        pace = Path(h.env["PR_AUDIT_STATE_DIR"])
        pace.mkdir()
        with open(pace / "write-pace.lock", "a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            start = time.monotonic()
            # A run that waits on the lock with no bound would hang here; the timeout fails it.
            res = h.post(record([finding()]), timeout=20)
            elapsed = time.monotonic() - start
        self.assertLess(elapsed, 4)
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertEqual(h.writes(), [])
        self.assertIn("not attempted: run time limit reached", res.stderr)
        self.assertIn("because the run reached PR_AUDIT_RUN_LIMIT", res.stderr)
        self.assertNotIn("hit GitHub's rate limit", res.stderr)

    def test_out_of_time_run_skips_the_thread_lookup(self):
        h = Harness(self)
        h.env.update(PR_AUDIT_WRITE_GAP="1.5", PR_AUDIT_RUN_LIMIT="1.5")
        res = h.post(record([finding(status="rejected", events=[ev("verdict", verdict="refute")])]))
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertEqual(len(h.posted("thread")), 1, res.stderr)  # the opener got in; the reply did not
        self.assertEqual(h.posted("reply"), [])
        self.assertFalse([c for c in h.calls() if "graphql" in c["argv"]], h.calls())
        self.assertIn("FAILED X-001 resolve thread: not attempted: run time limit reached", res.stderr)

    def test_run_limit_keeps_githubs_error_when_its_retry_cannot_fit(self):
        h = Harness(self, rate_limit=[self.limit(retry_after=5)])
        h.env["PR_AUDIT_RUN_LIMIT"] = "2"
        start = time.monotonic()
        res = h.post(record([finding()]))
        self.assertLess(time.monotonic() - start, 4)
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertEqual(len(h.posted("thread")), 1)
        self.assertIn("FAILED X-001 open thread: gh: You have exceeded a secondary rate limit", res.stderr)
        self.assertIn("hit GitHub's rate limit", res.stderr)
        self.assertNotIn("run time limit", res.stderr)
        self.assertNotIn("PR_AUDIT_RUN_LIMIT", res.stderr)

    def test_bad_run_limit_makes_no_gh_calls(self):
        for value in ("abc", "-1", "nan"):
            with self.subTest(value=value):
                h = Harness(self)
                h.env["PR_AUDIT_RUN_LIMIT"] = value
                res = h.post(record([finding()]))
                self.assertEqual(res.returncode, 2, res.stderr)
                self.assertIn("pr-audit: PR_AUDIT_RUN_LIMIT must be ", res.stderr)
                self.assertEqual(h.calls(), [])

    def test_concurrent_posts_share_the_gap(self):
        first, second = Harness(self), Harness(self)
        processes = []
        for h in (first, second):
            h.env.update(PR_AUDIT_STATE_DIR=first.env["PR_AUDIT_STATE_DIR"], PR_AUDIT_WRITE_GAP="0.3")
            proc = subprocess.Popen([sys.executable, str(PR_AUDIT), "post", "--style", "threads", "--pr", "7",
                                     "--repo", "octo/demo", "--record", h.write(record([finding()]))],
                                    env=h.env, cwd=h.dir, stdout=subprocess.PIPE,
                                    stderr=subprocess.PIPE, text=True)
            self.addCleanup(proc.wait)
            self.addCleanup(proc.kill)
            processes.append(proc)
        for proc in processes:
            _, err = proc.communicate(timeout=15)
            self.assertEqual(proc.returncode, 0, err)
        self.assertEqual([len(first.writes()), len(second.writes())], [2, 2])
        self.assert_spaced(first.writes() + second.writes(), 0.3)

    def test_secondary_honors_retry_after(self):
        h = Harness(self, rate_limit=[self.limit(retry_after=1)])
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 0, res.stderr)
        first, retry = h.posted("thread")
        self.assertGreaterEqual(retry["t"] - first["t"], 1)
        self.assertLess(retry["t"] - first["t"], 1.9)  # a doubled header would wait 2.0 s
        self.assertEqual(len(h.state()["comments"]), 1)

    def test_each_rate_limit_form_is_retried(self):
        for form, kind in (("secondary", "reply"), ("too_quickly", "review"),
                           ("too_quickly_422", "resolve"), ("primary", "review_update")):
            with self.subTest(form=form, kind=kind):
                h = Harness(self, rate_limit=[self.limit(form, kind)])
                if kind == "review_update":
                    h.set_state(reviews=[{"id": 8, "body": ar.summary_marker("ar-test-1", 1, 1)}])
                res = h.post(record([finding(status="rejected", events=[ev("verdict", verdict="refute")])]))
                self.assertEqual(res.returncode, 0, res.stderr)
                if kind == "resolve":
                    attempts = h.resolves()
                elif kind == "review_update":
                    attempts = [c for c in h.writes() if "PUT" in c["argv"]]
                else:
                    attempts = h.posted(kind)
                first, retry = attempts
                self.assertEqual(retry["input"], first["input"])
                self.assertGreaterEqual(retry["t"] - first["t"], 1 if form == "primary" else 0.05)
                self.assertEqual(len(h.state()["reviews"]), 1)
                self.assertEqual(len(h.state()["resolved"]), 1)

    def test_too_quickly_422_retries_inline(self):
        h = Harness(self, rate_limit=[self.limit("too_quickly_422")])
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 0, res.stderr)
        attempts = h.posted("thread")
        self.assertEqual([c["input"].get("line") for c in attempts], [41, 41])
        self.assertTrue(all(c["input"].get("subject_type") != "file" for c in attempts))
        self.assertEqual([c["subject_type"] for c in h.state()["comments"]], ["line"])

    def test_secondary_limit_retries_one_summary_once_then_reports(self):
        mod = load_pr_audit()
        message = "You have exceeded a secondary rate limit. Content was submitted too quickly."
        self.assertTrue(mod.is_rate_limited(403, {}, json.dumps({"message": message})))
        for form in ("secondary", "too_quickly"):
            with self.subTest(form=form):
                h = Harness(self, rate_limit=[self.limit(form, "review", times=2)])
                del h.env["PR_AUDIT_BACKOFF_BASE"]
                rec = h.write(record([finding()]))
                err = io.StringIO()
                with mock.patch.dict(os.environ, h.env, clear=True), mock.patch.object(mod, "time") as clock:
                    clock.time.return_value = clock.monotonic.return_value = 1000

                    def advance(seconds):
                        clock.time.return_value += seconds
                        clock.monotonic.return_value += seconds

                    clock.sleep.side_effect = advance
                    with redirect_stderr(err), redirect_stdout(io.StringIO()):
                        rc = mod.run(["post", "--pr", "7", "--record", str(rec)])
                    clock.sleep.assert_called_once_with(300)
                self.assertEqual(rc, 1, err.getvalue())
                self.assertIn("rerun the same command later", err.getvalue())
                first, retry = h.posted("review")
                self.assertEqual(first["input"], retry["input"])
                self.assertEqual(h.writes(), [first, retry])
                self.assertEqual(h.state()["reviews"], [])

    def test_retry_is_spent_across_writes_even_with_budget_remaining(self):
        h = Harness(self, rate_limit=[self.limit(kind="comment"), self.limit(kind="reply")])
        res = h.post(record([finding(events=[ev("verdict", verdict="confirm")])]))
        self.assertEqual(res.returncode, 1, res.stderr)
        first, retry = h.posted("thread")
        reply, = h.posted("reply")
        self.assertEqual(h.writes(), [first, retry, reply])
        self.assertEqual(first["input"], retry["input"])
        self.assertIn("FAILED X-001 reply 1.1: gh: You have exceeded", res.stderr)
        self.assertIn("FAILED summary part 1: not attempted", res.stderr)
        self.assertIn("rerun the same command later", res.stderr)

    def test_retry_defaults_and_usage_error(self):
        with mock.patch.dict(os.environ, {}, clear=True):
            pacer = load_pr_audit().WritePacer()
        self.assertEqual((pacer.retries, pacer.base, pacer.budget), (1, 300, 360))
        h = Harness(self)
        h.env["PR_AUDIT_RETRIES"] = "2"
        res = h.post(record([finding()]), style="summary")
        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertIn("PR_AUDIT_RETRIES must be 0 or 1", res.stderr)
        self.assertEqual(h.calls(), [])

    def test_exhausted_retries_block_later_writes(self):
        h = Harness(self, rate_limit=[self.limit(times=10)])
        h.env["PR_AUDIT_RETRIES"] = "1"
        res = h.post(record([finding(), finding("X-002")]))
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertEqual(len(h.writes()), 2)
        self.assertEqual(h.writes(), h.posted("thread"))
        self.assertEqual(h.state()["comments"], [])
        self.assertIn("posted 0,", res.stdout)
        self.assertIn("failed 3,", res.stdout)
        self.assertIn("FAILED X-001 open thread: gh: You have exceeded", res.stderr)
        self.assertIn("FAILED X-002 open thread: not attempted: GitHub's secondary rate limit", res.stderr)
        self.assertIn("FAILED summary part 1: not attempted: GitHub's secondary rate limit", res.stderr)
        self.assertIn("pr-audit: 3 of 3 failed posts hit GitHub's rate limit; "
                      "rerun the same command later and it posts only what is missing", res.stderr.splitlines())

    def test_wait_over_budget_fails_without_sleeping(self):
        h = Harness(self, rate_limit=[self.limit(retry_after=5)])
        h.env["PR_AUDIT_RETRY_BUDGET"] = "0.1"
        start = time.monotonic()
        res = h.post(record([finding()]))
        self.assertLess(time.monotonic() - start, 3)
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn("hit GitHub's rate limit", res.stderr)
        self.assertEqual(len(h.writes()), 1)
        pace = json.loads((h.dir / "pace" / "write-pace.json").read_text())
        self.assertGreaterEqual(pace["blocked_until"], h.writes()[0]["t"] + 5)

    def test_retry_budget_is_shared_across_writes(self):
        h = Harness(self, fail=["reply"], rate_limit=[self.limit(retry_after=0.4),
                                                      self.limit(kind="review", retry_after=0.4)])
        h.env["PR_AUDIT_RETRY_BUDGET"] = "0.6"
        res = h.post(record([finding(events=[ev("verdict", verdict="confirm")])]))
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn("FAILED summary part 1: gh:", res.stderr)
        self.assertIn("1 of 2 failed posts hit GitHub's rate limit", res.stderr)
        self.assertEqual(len(h.posted("thread")), 2)
        self.assertEqual(len(h.posted("reply")), 1)
        self.assertEqual(len(h.posted("review")), 1)

    def gaps(self, attempts):
        return [b["t"] - a["t"] for a, b in zip(attempts, attempts[1:])]

    def test_exhausted_retry_leaves_doubled_backoff_for_the_next_run(self):
        h = Harness(self, rate_limit=[self.limit(times=3)])
        h.env.update(PR_AUDIT_BACKOFF_BASE="0.2", PR_AUDIT_BACKOFF_CAP="10", PR_AUDIT_RETRY_BUDGET="5")
        stopped = h.post(record([finding()]))
        self.assertEqual(stopped.returncode, 1, stopped.stderr)
        self.assertEqual(len(h.writes()), 2)
        # The next run inherits the doubled cooldown, then uses its own configured base.
        h.env["PR_AUDIT_BACKOFF_BASE"] = "0.8"
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 0, res.stderr)
        attempts = h.posted("thread")
        self.assertEqual(len(attempts), 4)
        first, second, third = self.gaps(attempts)
        self.assertGreaterEqual(first, 0.2)
        self.assertGreaterEqual(second, 0.4)
        self.assertGreaterEqual(third, 0.8)
        # The shared cooldown is 0.4 s and the fresh retry waits 0.8 s.
        self.assertLess(second, 0.58)
        self.assertLess(third, 1.5)

    def test_backoff_is_capped_by_backoff_cap(self):
        h = Harness(self, rate_limit=[self.limit(times=3)])
        h.env.update(PR_AUDIT_BACKOFF_BASE="0.15", PR_AUDIT_BACKOFF_CAP="0.25", PR_AUDIT_RETRY_BUDGET="1")
        stopped = h.post(record([finding()]))
        self.assertEqual(stopped.returncode, 1, stopped.stderr)
        self.assertEqual(len(h.writes()), 2)
        # The cap applies to both the shared cooldown and the next run's first retry.
        h.env["PR_AUDIT_BACKOFF_BASE"] = "0.6"
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 0, res.stderr)
        attempts = h.posted("thread")
        self.assertEqual(len(attempts), 4)
        first, second, third = self.gaps(attempts)
        self.assertGreaterEqual(first, 0.15)
        self.assertGreaterEqual(second, 0.25)
        self.assertGreaterEqual(third, 0.25)
        self.assertLess(third, 0.5)  # uncapped, the third wait would be 0.6 s

    def test_retry_after_is_never_cut_by_backoff_cap(self):
        h = Harness(self, rate_limit=[self.limit(retry_after=60)])
        h.env.update(PR_AUDIT_BACKOFF_CAP="0.25", PR_AUDIT_RETRY_BUDGET="1")
        start = time.monotonic()
        res = h.post(record([finding()]))
        self.assertLess(time.monotonic() - start, 3)
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertEqual(len(h.writes()), 1)
        pace = json.loads((h.dir / "pace" / "write-pace.json").read_text())
        self.assertGreaterEqual(pace["blocked_until"], h.writes()[0]["t"] + 59)

    def test_shared_cooldown_over_budget_stops_without_a_write(self):
        h = Harness(self)
        pace = Path(h.env["PR_AUDIT_STATE_DIR"])
        pace.mkdir()
        (pace / "write-pace.json").write_text(
            json.dumps({"last_write": 0, "blocked_until": time.time() + 100}))
        h.env["PR_AUDIT_RETRY_BUDGET"] = "1"
        start = time.monotonic()
        res = h.post(record([finding()]))
        self.assertLess(time.monotonic() - start, 3)
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertEqual(h.writes(), [])
        self.assertIn("hit GitHub's rate limit", res.stderr)

    def test_primary_limit_on_a_graphql_200_is_retried(self):
        h = Harness(self, rate_limit=[self.limit("graphql_primary", "resolve")])
        res = h.post(record([finding(status="rejected", events=[ev("verdict", verdict="refute")])]))
        self.assertEqual(res.returncode, 0, res.stderr)
        first, retry = h.resolves()
        self.assertGreaterEqual(retry["t"] - first["t"], 0.9)
        self.assertEqual(len(h.state()["resolved"]), 1)

    def test_a_422_that_only_mentions_a_rate_limit_keeps_its_file_level_fallback(self):
        for form in ("path_rate_limited_422", "path_too_quickly_422"):
            with self.subTest(form=form):
                h = Harness(self, rate_limit=[self.limit(form)])
                res = h.post(record([finding()]))
                self.assertEqual(res.returncode, 0, res.stderr)
                attempts = h.posted("thread")
                self.assertEqual([c["input"].get("subject_type") for c in attempts], [None, "file"])
                self.assertEqual([c["subject_type"] for c in h.state()["comments"]], ["file"])
                self.assertNotIn("rate limit", res.stderr)
                pace = json.loads((h.dir / "pace" / "write-pace.json").read_text())
                self.assertEqual(pace["blocked_until"], 0)

    def test_graphql_error_that_is_not_rate_limited_is_not_retried(self):
        h = Harness(self, rate_limit=[self.limit("graphql_forbidden", "resolve", times=5)])
        res = h.post(record([finding(status="rejected", events=[ev("verdict", verdict="refute")])]))
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertEqual(len(h.resolves()), 1)
        self.assertIn("FAILED X-001 resolve thread: gh: rate_limited is not a valid field", res.stderr)
        self.assertNotIn("hit GitHub's rate limit", res.stderr)

    def test_permission_403_is_not_retried(self):
        h = Harness(self, rate_limit=[self.limit("plain_403", times=5)])
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertEqual(len(h.posted("thread")), 1)
        self.assertIn("FAILED X-001 open thread: gh: Resource not accessible by integration", res.stderr)
        self.assertNotIn("rate limit", res.stderr)

    def test_429_and_abuse_detection_are_retried(self):
        for form in ("429", "abuse"):
            with self.subTest(form=form):
                h = Harness(self, rate_limit=[self.limit(form)])
                res = h.post(record([finding()]))
                self.assertEqual(res.returncode, 0, res.stderr)
                self.assertEqual(len(h.posted("thread")), 2)
                self.assertEqual(len(h.state()["comments"]), 1)

    def test_negative_retry_after_falls_back_to_the_reset_header(self):
        h = Harness(self, rate_limit=[self.limit("primary", retry_after="-5")])
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 0, res.stderr)
        first, retry = h.posted("thread")
        self.assertGreaterEqual(retry["t"] - first["t"], 0.9)

    def test_shared_blocked_until_delays_first_write(self):
        h = Harness(self)
        pace = Path(h.env["PR_AUDIT_STATE_DIR"])
        pace.mkdir()
        start = time.time()
        (pace / "write-pace.json").write_text(json.dumps({"last_write": 0, "blocked_until": start + 0.6}))
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertGreaterEqual(h.writes()[0]["t"] - start, 0.5)

    def test_corrupt_state_is_replaced_and_writes_are_paced(self):
        h = Harness(self)
        h.env["PR_AUDIT_WRITE_GAP"] = "0.3"
        pace = Path(h.env["PR_AUDIT_STATE_DIR"])
        pace.mkdir()
        state = pace / "write-pace.json"
        state.write_bytes(b"{not json")
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assert_spaced(h.writes(), 0.3)
        self.assertGreaterEqual(json.loads(state.read_text())["last_write"], h.writes()[-1]["t"])

    def test_pacing_refuses_symlinks_in_repo_state_dir(self):
        for name in ("write-pace.lock", "write-pace.tmp", "write-pace.json"):
            with self.subTest(name=name):
                h = Harness(self)
                pace = h.make_repo() / "pace"
                pace.mkdir()
                h.env["PR_AUDIT_STATE_DIR"] = str(pace)
                sentinel = h.dir / "sentinel"
                sentinel.write_bytes(b"sentinel")
                path = pace / name
                path.symlink_to(sentinel)
                res = h.post(record([finding()]))
                self.assertEqual(res.returncode, 0, res.stderr)
                self.assertIn(f"refusing to write through a symlink or non-regular file: {path}",
                              res.stderr)
                self.assertEqual(sentinel.read_bytes(), b"sentinel")
                self.assertTrue(path.is_symlink())
                self.assertEqual(len(h.posted("review")), 1)

    def test_regular_file_as_state_dir_falls_back_to_local_pacing(self):
        h = Harness(self, rate_limit=[self.limit(retry_after=0.4)])
        h.env["PR_AUDIT_WRITE_GAP"] = "0.2"
        Path(h.env["PR_AUDIT_STATE_DIR"]).touch()
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(res.stderr.count("pr-audit: note: write pacing is not shared"), 1)
        self.assert_spaced(h.writes(), 0.2)
        self.assert_spaced(h.posted("thread"), 0.4)

    def test_bad_env_values_make_no_gh_calls(self):
        for name, value in (("PR_AUDIT_WRITE_GAP", "abc"), ("PR_AUDIT_RETRIES", "-1")):
            with self.subTest(name=name):
                h = Harness(self)
                h.env[name] = value
                res = h.post(record([finding()]))
                self.assertEqual(res.returncode, 2, res.stderr)
                self.assertIn(f"pr-audit: {name} must be ", res.stderr)
                self.assertEqual(h.calls(), [])

    def test_http_date_retry_after_uses_backoff(self):
        h = Harness(self, rate_limit=[self.limit(retry_after="Fri, 01 Jan 2100 00:00:00 GMT")])
        h.env.update(PR_AUDIT_BACKOFF_BASE="0.3", PR_AUDIT_RETRY_BUDGET="1")
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 0, res.stderr)
        first, retry = h.posted("thread")
        self.assertGreaterEqual(retry["t"] - first["t"], 0.3)


class ForgeryTests(unittest.TestCase):
    def test_forged_opener_from_other_user_is_ignored(self):
        h = Harness(self, comments=[{"id": 5, "body": "planted\n" + ar.marker("ar-test-1", "X-001", 1, 0),
                                     "user": "mallory", "html_url": "https://x/5", "in_reply_to_id": None,
                                     "path": "src/a.py", "line": 41}])
        res = h.post(record([finding(events=[ev("verdict", verdict="confirm")])]))
        self.assertEqual(res.returncode, 0, res.stderr)
        threads = h.posted("thread")
        self.assertEqual(len(threads), 1)
        replies = h.posted("reply")
        self.assertEqual(len(replies), 1)
        self.assertIn("/comments/1001/replies", " ".join(replies[0]["argv"]))

    def test_forged_summary_from_other_user_does_not_suppress(self):
        h = Harness(self, reviews=[{"id": 6, "body": ar.summary_marker("ar-test-1", 1, 1), "user": "mallory"}])
        res = h.post(record([finding()]))
        self.assertEqual(res.returncode, 0, res.stderr)
        reviews = h.posted("review")
        self.assertEqual(len(reviews), 1)

    def test_marker_not_on_last_line_is_ignored(self):
        h = Harness(self, comments=[{"id": 7, "body": ar.marker("ar-test-1", "X-001", 1, 0) + "\nedited later",
                                     "user": "audit-bot", "html_url": "https://x/7", "in_reply_to_id": None,
                                     "path": "src/a.py", "line": 41}])
        res = h.post(record([finding(events=[ev("verdict", verdict="confirm")])]))
        self.assertEqual(res.returncode, 0, res.stderr)
        threads = h.posted("thread")
        self.assertEqual(len(threads), 1)


REPORT = {"summary": {}, "findings": [
    {"id": "C-001", "origin": "claude", "path": "src/a.py", "line": 41, "severity": "important",
     "category": "bug", "title": "Off by one", "rationale": "Loop skips the last item.",
     "status": "survivor", "adversary_verdict": "confirm", "claude_verdict": None,
     "verdict_reason": "Reproduced with a 3-item list.", "kill_reason": None},
    {"id": "G-001", "origin": "gemini", "path": "", "line": "12", "severity": "minor",
     "category": "convention", "title": "Name", "rationale": None, "status": "rejected",
     "adversary_verdict": None, "claude_verdict": "refute", "verdict_reason": None,
     "kill_reason": "The name matches the module convention."},
    {"id": "C-002", "origin": "claude", "path": "src/c.py", "line": None, "severity": "minor",
     "category": None, "title": "Unjudged", "rationale": "x", "status": "unconfirmed",
     "adversary_verdict": None, "claude_verdict": None},
]}


class RecordTests(unittest.TestCase):
    def build(self, h, adversary="gemini"):
        report = h.write(json.dumps(REPORT), "report.json")
        out = h.dir / "round-1.json"
        res = h.run("record", "--report-json", report, "--run-id", "ar-20260924-1",
                    "--skill", "adversarial-review", "--phase", "review", "--round", "1",
                    "--adversary", adversary, "--head-sha", SHA1, "--out", out)
        return res, out

    def test_record_maps_verdicts_to_events(self):
        h = Harness(self)
        res, out = self.build(h)
        self.assertEqual(res.returncode, 0, res.stderr)
        rec = json.loads(out.read_text())
        by_id = {f["id"]: f for f in rec["findings"]}
        self.assertEqual(by_id["C-001"]["events"], [
            {"by": "gemini", "kind": "verdict", "verdict": "confirm",
             "text": "Reproduced with a 3-item list."}])
        self.assertEqual(by_id["G-001"]["events"][0]["by"], "claude")
        self.assertEqual(by_id["G-001"]["events"][0]["text"], "The name matches the module convention.")
        self.assertEqual((by_id["G-001"]["path"], by_id["G-001"]["line"]), (None, 12))
        self.assertEqual(by_id["G-001"]["rationale"], "")
        self.assertEqual(by_id["C-002"]["events"], [])
        self.assertEqual(by_id["C-002"]["category"], "other")

    def test_record_takes_new_and_old_skill_values_and_rejects_others(self):
        for skill in ("adversarial", "deep", "adversarial-review", "deep-review"):
            h = Harness(self)
            report = h.write(json.dumps(REPORT), "report.json")
            out = h.dir / "round-1.json"
            res = h.run("record", "--report-json", report, "--run-id", "ar-skill-1",
                        "--skill", skill, "--phase", "review", "--round", "1",
                        "--adversary", "codex", "--head-sha", SHA1, "--out", out)
            self.assertEqual(res.returncode, 0, (skill, res.stderr))
            self.assertEqual(json.loads(out.read_text())["skill"], skill)
        h = Harness(self)
        report = h.write(json.dumps(REPORT), "report.json")
        res = h.run("record", "--report-json", report, "--run-id", "ar-skill-1",
                    "--skill", "review", "--phase", "review", "--round", "1",
                    "--adversary", "codex", "--head-sha", SHA1, "--out", h.dir / "round-1.json")
        self.assertEqual(res.returncode, 2, res.stderr)

    def test_claude_only_writes_no_verdicts(self):
        h = Harness(self)
        res, out = self.build(h, adversary="claude-only")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertTrue(all(f["events"] == [] for f in json.loads(out.read_text())["findings"]))

    def test_record_normalizes_severity(self):
        h = Harness(self)
        report = {"findings": [
            {"id": "C-001", "origin": "claude", "path": "a.py", "line": 1, "severity": "Critical",
             "category": "bug", "title": "t1", "rationale": "r1", "status": "survivor"},
            {"id": "C-002", "origin": "claude", "path": "a.py", "line": 2, "severity": "High",
             "category": "bug", "title": "t2", "rationale": "r2", "status": "survivor"},
            {"id": "C-003", "origin": "claude", "path": "a.py", "line": 3, "severity": "weird",
             "category": "bug", "title": "t3", "rationale": "r3", "status": "survivor"},
        ]}
        report_path = h.write(json.dumps(report), "sev-report.json")
        out = h.dir / "sev-round.json"
        res = h.run("record", "--report-json", report_path, "--run-id", "ar-sev-1",
                    "--skill", "adversarial-review", "--phase", "review", "--round", "1",
                    "--adversary", "claude-only", "--head-sha", SHA1, "--out", out)
        self.assertEqual(res.returncode, 0, res.stderr)
        by_id = {f["id"]: f for f in json.loads(out.read_text())["findings"]}
        self.assertEqual(by_id["C-001"]["severity"], "critical")
        self.assertEqual(by_id["C-001"]["rationale"], "r1")
        self.assertEqual(by_id["C-002"]["severity"], "important")
        self.assertEqual(by_id["C-002"]["rationale"], "r2")
        self.assertEqual(by_id["C-003"]["severity"], "important")
        self.assertEqual(by_id["C-003"]["rationale"], "(severity was 'weird') r3")

    def run_record(self, h, report, adversary="gemini", out=None):
        report_path = h.write(json.dumps(report), "extra-report.json")
        out = out if out is not None else h.dir / "extra-round.json"
        res = h.run("record", "--report-json", report_path, "--run-id", "ar-x-1",
                    "--skill", "adversarial-review", "--phase", "review", "--round", "1",
                    "--adversary", adversary, "--head-sha", SHA1, "--out", out)
        return res, out

    def test_record_sets_confirmation_from_its_own_verdict(self):
        h = Harness(self)
        report = {"findings": [
            finding("X-001", claude_verdict="confirm"),
            finding("X-002", claude_confirmed=True, events=[ev("verdict", verdict="confirm")]),
            finding("X-003", claude_verdict="confirm", status="rejected"),
            finding("C-001", origin="claude", adversary_verdict="confirm", claude_confirmed=True)]}
        res, out = self.run_record(h, report)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual([f["claude_confirmed"] for f in json.loads(out.read_text())["findings"]],
                         [True, False, False, False])

    def test_empty_claude_verdict_reason_cannot_import_adversary_text(self):
        h = Harness(self)
        f = finding(claude_verdict="confirm", verdict_reason="", kill_reason="from the adversary")
        res, out = self.run_record(h, {"findings": [f]})
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(json.loads(out.read_text())["findings"][0]["events"][0]["text"], "")

    def test_confirmed_thread_survives_other_pr_recheck_and_repost(self):
        h = Harness(self, pr_author="someone-else")
        res, prior = self.run_record(h, {"findings": [finding(claude_verdict="confirm")]}, adversary="codex")
        self.assertEqual(res.returncode, 0, res.stderr)
        post = h.run("post", "--style", "threads", "--record", prior, "--pr", 7)
        self.assertEqual(post.returncode, 0, post.stderr)
        self.assertIn("pr-audit: trust=other (author-differs)", post.stdout)
        rechecks = h.write({"adversary": "codex", "rechecks": [
            {"id": "X-001", "result": "partly", "reason": "adversary recheck text"}]}, "recheck.json")
        out = h.dir / "round2.json"
        res = h.run("recheck", "--prior", prior, "--round", 2, "--head-sha", SHA2,
                    "--rechecks", rechecks, "--out", out)
        self.assertEqual(res.returncode, 0, res.stderr)
        post = h.run("post", "--style", "threads", "--record", out, "--pr", 7)
        self.assertEqual(post.returncode, 0, post.stderr)
        self.assertIn("pr-audit: trust=other (author-differs)", post.stdout)
        self.assertEqual(len(h.posted("thread")), 1)
        self.assertEqual(len(h.posted("reply")), 2)
        self.assertIn("[Codex] re-check: partly", h.posted("reply")[-1]["input"]["body"])
        self.assertNotIn("adversary recheck text", json.dumps(h.writes()))
        summary = h.state()["reviews"][-1]["body"]
        self.assertIn("| re-check: partly | [thread]", summary)
        self.assertNotIn("withheld", summary)

    def test_record_rejects_non_canonical_id(self):
        h = Harness(self)
        res, out = self.run_record(h, {"findings": [
            {"id": "BH-1", "origin": "claude", "path": "a.py", "line": 1, "severity": "minor",
             "category": "bug", "title": "t", "rationale": "r", "status": "survivor"}]})
        self.assertEqual(res.returncode, 2)
        self.assertIn("BH-1", res.stderr)
        self.assertFalse(out.exists())

    def test_record_normalizes_verdicts(self):
        h = Harness(self)
        base = {"origin": "claude", "path": "a.py", "line": 1, "severity": "minor",
                "category": "bug", "title": "t", "rationale": "r", "status": "survivor",
                "verdict_reason": "why"}
        res, out = self.run_record(h, {"findings": [
            dict(base, id="C-001", adversary_verdict="Confirmed"),
            dict(base, id="C-002", adversary_verdict="REFUTED", status="rejected"),
            dict(base, id="C-003", adversary_verdict="maybe"),
        ]})
        self.assertEqual(res.returncode, 0, res.stderr)
        by_id = {f["id"]: f for f in json.loads(out.read_text())["findings"]}
        self.assertEqual(by_id["C-001"]["events"][0]["verdict"], "confirm")
        self.assertEqual(by_id["C-002"]["events"][0]["verdict"], "refute")
        self.assertEqual(by_id["C-003"]["events"], [])
        self.assertEqual(by_id["C-003"]["rationale"], "(verdict 'maybe' was not recognised) r")
        self.assertIn("C-003", res.stderr)
        self.assertIn("'maybe'", res.stderr)

    def test_record_notes_a_dropped_line(self):
        h = Harness(self)
        res, out = self.run_record(h, {"findings": [
            {"id": "C-001", "origin": "claude", "path": "a.py", "line": "L12", "severity": "minor",
             "category": "bug", "title": "t", "rationale": "r", "status": "survivor"}]})
        self.assertEqual(res.returncode, 0, res.stderr)
        f = json.loads(out.read_text())["findings"][0]
        self.assertIsNone(f["line"])
        self.assertEqual(f["rationale"], "(line 'L12' was not a line number) r")

    def test_record_rejects_non_object_report(self):
        h = Harness(self)
        report_path = h.write(json.dumps([{"id": "C-001"}]), "list-report.json")
        out = h.dir / "bad-round.json"
        res = h.run("record", "--report-json", report_path, "--run-id", "ar-bad-1",
                    "--skill", "adversarial-review", "--phase", "review", "--round", "1",
                    "--adversary", "claude-only", "--head-sha", SHA1, "--out", out)
        self.assertEqual(res.returncode, 2)
        self.assertIn("is not a JSON object", res.stderr)
        self.assertNotIn("Traceback", res.stderr)
        self.assertFalse(out.exists())

    def test_record_rejects_adversary_mismatch(self):
        h = Harness(self)
        report = dict(REPORT, summary={"adversary": "codex"})
        report_path = h.write(json.dumps(report), "mismatch-report.json")
        out = h.dir / "mismatch-round.json"
        res = h.run("record", "--report-json", report_path, "--run-id", "ar-mismatch-1",
                    "--skill", "adversarial-review", "--phase", "review", "--round", "1",
                    "--adversary", "gemini", "--head-sha", SHA1, "--out", out)
        self.assertEqual(res.returncode, 2)
        self.assertIn("does not match", res.stderr)
        self.assertIn("codex", res.stderr)
        self.assertIn("gemini", res.stderr)
        self.assertFalse(out.exists())

    def test_record_accepts_matching_adversary_summary(self):
        h = Harness(self)
        report = dict(REPORT, summary={"adversary": "gemini"})
        report_path = h.write(json.dumps(report), "match-report.json")
        out = h.dir / "match-round.json"
        res = h.run("record", "--report-json", report_path, "--run-id", "ar-match-1",
                    "--skill", "adversarial-review", "--phase", "review", "--round", "1",
                    "--adversary", "gemini", "--head-sha", SHA1, "--out", out)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertTrue(out.exists())

    def test_record_with_an_unwritable_out_path_exits_2_with_a_message(self):
        h = Harness(self)
        report = h.write(json.dumps(REPORT), "report.json")
        out = h.dir / "missing-dir" / "round-1.json"
        res = h.run("record", "--report-json", report, "--run-id", "ar-20260924-1",
                    "--skill", "adversarial-review", "--phase", "review", "--round", "1",
                    "--adversary", "gemini", "--head-sha", SHA1, "--out", out)
        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertIn("cannot write --out", res.stderr)
        self.assertNotIn("unexpected error", res.stderr)
        self.assertFalse(out.exists())

    def test_record_output_posts_cleanly(self):
        # C-001 opens an inline thread. C-002 has a path but no line, so it opens a
        # file-level thread. G-001 has no path, so it appears in the summary only.
        h = Harness(self)
        _, out = self.build(h)
        res = h.run("post", "--style", "threads", "--pr", "7", "--repo", "octo/demo", "--record", out)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(len(h.posted("thread")), 2)
        self.assertEqual(len(h.posted("review")), 1)

    def test_record_refuses_symlinked_out(self):
        h = Harness(self)
        out = h.make_repo() / "round.json"
        sentinel = h.dir / "sentinel"
        sentinel.write_bytes(b"sentinel")
        out.symlink_to(sentinel)
        res, _ = self.run_record(h, REPORT, out=out)
        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertIn(f"cannot write --out {out}", res.stderr)
        self.assertIn("refusing to write through a symlink", res.stderr)
        self.assertEqual(sentinel.read_bytes(), b"sentinel")
        self.assertTrue(out.is_symlink())

        out.unlink()
        out.write_bytes(b"old record")
        res, _ = self.run_record(h, REPORT, out=out)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(json.loads(out.read_text())["schema"], "audit-round/v1")


class GitignoreTests(unittest.TestCase):
    """write_local (used by `local` and the post-fallback path) must gitignore its
    own output in whatever git repo it lands in. Uses a throwaway `git init` repo,
    never this repo's own .gitignore."""

    def test_local_write_adds_gitignore_pattern_in_its_own_repo(self):
        h = Harness(self)
        repo = Path(tempfile.mkdtemp(prefix="pr-audit-gitignore-"))
        self.addCleanup(shutil.rmtree, repo, True)
        subprocess.run(["git", "init", "-q"], cwd=repo, check=True)
        out = repo / "branch.adversarial-review.md"
        res = h.run("local", "--record", h.write(record([finding()])), "--out", out)
        self.assertEqual(res.returncode, 0, res.stderr)
        gitignore = repo / ".gitignore"
        self.assertTrue(gitignore.exists())
        self.assertIn("*.adversarial-review.md", gitignore.read_text())
        self.assertIn("added '*.adversarial-review.md'", res.stdout)

    def test_second_write_does_not_duplicate_the_pattern(self):
        h = Harness(self)
        repo = Path(tempfile.mkdtemp(prefix="pr-audit-gitignore-"))
        self.addCleanup(shutil.rmtree, repo, True)
        subprocess.run(["git", "init", "-q"], cwd=repo, check=True)
        out = repo / "branch.adversarial-review.md"
        h.run("local", "--record", h.write(record([finding()]), "r1.json"), "--out", out)
        res2 = h.run("local", "--record", h.write(record([finding()]), "r2.json"), "--out", out)
        self.assertEqual(res2.returncode, 0, res2.stderr)
        self.assertNotIn("added '*.adversarial-review.md'", res2.stdout)
        gitignore = (repo / ".gitignore").read_text()
        self.assertEqual(gitignore.count("*.adversarial-review.md"), 1)

    def test_unreadable_gitignore_is_reported_not_fatal(self):
        h = Harness(self)
        repo = Path(tempfile.mkdtemp(prefix="pr-audit-gitignore-"))
        self.addCleanup(shutil.rmtree, repo, True)
        subprocess.run(["git", "init", "-q"], cwd=repo, check=True)
        (repo / ".gitignore").mkdir()
        out = repo / "branch.adversarial-review.md"
        res = h.run("local", "--record", h.write(record([finding()])), "--out", out)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertNotIn("Traceback", res.stderr)
        self.assertIn("could not update", res.stderr)
        self.assertTrue(out.exists())

    def test_symlinked_gitignore_is_reported_not_fatal(self):
        h = Harness(self)
        repo = h.make_repo()
        gitignore = repo / ".gitignore"
        sentinel = h.dir / "sentinel"
        sentinel.write_bytes(b"node_modules")
        gitignore.symlink_to(sentinel)
        out = repo / "branch.adversarial-review.md"
        res = h.run("local", "--record", h.write(record([finding()])), "--out", out)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn(f"could not update {gitignore}", res.stderr)
        self.assertEqual(sentinel.read_bytes(), b"node_modules")
        self.assertTrue(gitignore.is_symlink())
        self.assertTrue(out.exists())

        gitignore.unlink()
        gitignore.write_bytes(b"node_modules")
        res = h.run("local", "--record", h.write(record([finding()])), "--out", out)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(gitignore.read_bytes(), b"node_modules\n*.adversarial-review.md\n")

    def test_no_gitignore_write_outside_a_git_repo(self):
        h = Harness(self)
        plain_dir = Path(tempfile.mkdtemp(prefix="pr-audit-no-git-"))
        self.addCleanup(shutil.rmtree, plain_dir, True)
        out = plain_dir / "branch.adversarial-review.md"
        res = h.run("local", "--record", h.write(record([finding()])), "--out", out)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertFalse((plain_dir / ".gitignore").exists())
        self.assertIn("not in a git repo", res.stderr)

    def _repo_with_gitignore(self, content):
        repo = Path(tempfile.mkdtemp(prefix="pr-audit-gitignore-"))
        self.addCleanup(shutil.rmtree, repo, True)
        subprocess.run(["git", "init", "-q"], cwd=repo, check=True)
        (repo / ".gitignore").write_bytes(content)
        return repo

    def test_pattern_goes_on_its_own_line_when_file_lacks_final_newline(self):
        h = Harness(self)
        repo = self._repo_with_gitignore(b"node_modules")
        out = repo / "branch.adversarial-review.md"
        res = h.run("local", "--record", h.write(record([finding()])), "--out", out)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual((repo / ".gitignore").read_bytes(),
                         b"node_modules\n*.adversarial-review.md\n")

    def test_crlf_line_counts_as_present(self):
        h = Harness(self)
        repo = self._repo_with_gitignore(b"node_modules\r\n*.adversarial-review.md\r\n")
        out = repo / "branch.adversarial-review.md"
        res = h.run("local", "--record", h.write(record([finding()])), "--out", out)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertNotIn("added", res.stdout)
        self.assertEqual((repo / ".gitignore").read_bytes(),
                         b"node_modules\r\n*.adversarial-review.md\r\n")


def load_pr_audit():
    spec = importlib.util.spec_from_file_location("pr_audit", PR_AUDIT)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class HelperTests(unittest.TestCase):
    def setUp(self):
        self.mod = load_pr_audit()

    def test_post_trust_requires_success_and_an_exact_self_line(self):
        cases = [(subprocess.CompletedProcess([], 3, "TRUST=self\nREASON=fork-head\n"), "fork-head"),
                 (subprocess.CompletedProcess([], 0, "prefix TRUST=self\n"), "pr_trust failed"),
                 (subprocess.TimeoutExpired([], 60), "pr_trust failed"),
                 (OSError("missing"), "pr_trust failed")]
        for result, reason in cases:
            kw = {"side_effect": result} if isinstance(result, Exception) else {"return_value": result}
            with self.subTest(result=result), mock.patch.object(self.mod.subprocess, "run", **kw) as run:
                with mock.patch("builtins.print") as output:
                    self.assertFalse(self.mod.post_trust("octo/demo", 7))
                    output.assert_called_once_with(f"pr-audit: trust=other ({reason})")
                self.assertEqual(run.call_args.args[0], [sys.executable, "-I", str(HERE / "pr_trust.py"),
                                                        "post", "--pr", "7", "--repo", "octo/demo"])
                self.assertEqual(run.call_args.kwargs["timeout"], 60)
                self.assertIsNone(run.call_args.kwargs.get("env"))


    def test_anchor_note_without_subject_type_uses_the_opener_line(self):
        note = self.mod.anchor_note
        self.assertIsNone(note(finding(), {"id": 1, "line": 41}))
        self.assertEqual(note(finding(), {"id": 1, "line": None}),
                         "inline rejected (422); file-level")
        self.assertEqual(note(finding(line=None), {"id": 1}), "file-level (no line)")

    def test_anchor_note_with_subject_type(self):
        note = self.mod.anchor_note
        self.assertIsNone(note(finding(), {"subject_type": "line", "line": 41}))
        self.assertEqual(note(finding(), {"subject_type": "file"}),
                         "inline rejected (422); file-level")

    def test_default_local_out_when_git_is_missing(self):
        with mock.patch.object(self.mod.subprocess, "run", side_effect=OSError("no git")):
            out = self.mod.default_local_out()
        self.assertEqual(out, str(Path(".") / "unknown-branch.adversarial-review.md"))

    def test_default_local_out_outside_a_repo(self):
        failed = subprocess.CompletedProcess([], 128, stdout="", stderr="fatal: not a git repository")
        with mock.patch.object(self.mod.subprocess, "run", return_value=failed):
            out = self.mod.default_local_out()
        self.assertEqual(out, str(Path(".") / "unknown-branch.adversarial-review.md"))

    def test_default_local_out_uses_root_and_branch(self):
        answers = {"--show-toplevel": "/repo", "--abbrev-ref": "feature/x"}

        def fake(argv, **_):
            key = next(k for k in answers if k in argv)
            return subprocess.CompletedProcess(argv, 0, stdout=answers[key] + "\n", stderr="")
        with mock.patch.object(self.mod.subprocess, "run", side_effect=fake):
            out = self.mod.default_local_out()
        self.assertEqual(out, str(Path("/repo") / "feature-x.adversarial-review.md"))


if __name__ == "__main__":
    unittest.main()
