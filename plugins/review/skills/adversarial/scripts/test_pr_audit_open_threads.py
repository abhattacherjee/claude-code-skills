"""CLI tests for opening end-of-run threads against the stateful gh stub."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import audit_record as ar  # noqa: E402
from test_pr_audit import SHA2, SHA3, Harness, ev, finding, record  # noqa: E402


def open_threads(h, *paths, max_threads=None, repo="octo/demo"):
    args = ["open-threads", "--pr", "7"]
    if repo is not None:
        args.extend(["--repo", repo])
    for path in paths:
        args.extend(["--record", path])
    if max_threads is not None:
        args.extend(["--max", str(max_threads)])
    return h.run(*args)


class OpenThreadsTests(unittest.TestCase):
    def test_only_postable_findings_still_open_across_four_rounds(self):
        h = Harness(self, pr_author="someone-else")
        rejected = finding("X-001", status="rejected")
        carried = finding("X-002", claude_confirmed=True)
        missed = finding("X-003", severity="minor", claude_confirmed=True)
        fixed = finding("X-004", claude_confirmed=True)
        unresolved = finding("X-005", severity="minor", claude_confirmed=True)
        pushback = finding("X-006", severity="critical", claude_confirmed=True)
        withheld = finding("X-007", severity="critical", status="unconfirmed",
                           title="Private finding", rationale="Private rationale")
        survivor = finding("X-008", origin="claude")
        fix = ev("resolution", resolution="fixed", sha=SHA2)
        wrong_model = ev("recheck", by="gemini", result="resolved")
        round1 = record([rejected, carried, missed, fixed, unresolved, pushback, withheld, survivor])
        round2 = record([dict(rejected, status="survivor"),
                         dict(pushback, events=[ev("resolution", resolution="pushback")])], rnd=2)
        round3 = record([dict(f, events=[fix]) for f in (carried, missed, fixed)], rnd=3, head=SHA2)
        round4 = record([
            carried, dict(missed, severity="important", title="The retry still doubles",
                          events=[ev("recheck", by="codex", result="missed")]),
            dict(fixed, events=[wrong_model]), dict(unresolved, events=[wrong_model]),
            withheld,
        ], rnd=4, head=SHA3, prev=SHA2, phase="phase2-recheck")
        paths = [h.write(rec, f"round-{rec['round']}.json") for rec in (round1, round2, round3, round4)]

        res = open_threads(h, *paths)

        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("pr-audit: open findings: 4", res.stdout.splitlines())
        self.assertIn("pr-audit: PR #7: opened 4, skipped 0 already on the PR, failed 0", res.stdout.splitlines())
        comments = h.state()["comments"]
        expected = [("X-006", "pushback"), ("X-003", "re-check: missed"),
                    ("X-008", "confirmed"), ("X-005", "re-check: resolved")]
        self.assertEqual(len(comments), len(expected))
        for comment, (fid, outcome) in zip(comments, expected):
            self.assertEqual(comment["commit_id"], SHA3)
            self.assertTrue(comment["body"].endswith(
                f"\n\nState: open at the end of the run (round 4, {outcome})\n"
                + ar.marker(round4["run_id"], fid, 4, 0)))
        self.assertIn("[important] bug** — The retry still doubles", comments[1]["body"])
        self.assertIn("Round 4 · phase2-recheck · reviewed at `3333333`", comments[1]["body"])
        self.assertEqual(h.writes(), h.posted("thread"))

        rerun = open_threads(h, *paths)

        self.assertEqual(rerun.returncode, 0, rerun.stderr)
        self.assertIn("pr-audit: PR #7: opened 0, skipped 4 already on the PR, failed 0",
                      rerun.stdout.splitlines())
        self.assertEqual(len(h.writes()), 4)

    def test_round_numbers_determine_state_and_head(self):
        h = Harness(self)
        round10 = h.write(record([finding(events=[ev("resolution", resolution="deferred")])],
                                 rnd=10, head=SHA3), "round-10.json")
        round2 = h.write(record([finding(events=[ev("resolution", resolution="fixed")])],
                                rnd=2, head=SHA2), "round-2.json")

        res = open_threads(h, round10, round2, repo=None)

        self.assertEqual(res.returncode, 0, res.stderr)
        comment, = h.state()["comments"]
        self.assertIn("State: open at the end of the run (round 10, deferred)", comment["body"])
        self.assertEqual(ar.parse_marker(comment["body"])["round"], 10)
        self.assertEqual(comment["commit_id"], SHA3)

    def test_events_apply_in_order_and_rechecks_use_the_round_adversary(self):
        h = Harness(self)
        resolved = ev("recheck", by="codex", result="resolved")
        partly = ev("recheck", by="codex", result="partly")
        wrong_model = ev("recheck", by="gemini", result="resolved")
        path = h.write(record([
            finding("X-001", events=[partly, resolved, ev("counter")]),
            finding("X-002", events=[resolved, partly, ev("verdict", verdict="refute")]),
            finding("X-003", status="rejected", events=[partly, wrong_model]),
            finding("X-004", events=[wrong_model]),
        ]))
        claude_only = h.write(record([finding("X-004", events=[wrong_model])], rnd=2,
                                     adversary="claude-only"), "round-2.json")

        res = open_threads(h, path, claude_only)

        self.assertEqual(res.returncode, 0, res.stderr)
        ids = [ar.parse_marker(c["body"])["finding"] for c in h.state()["comments"]]
        self.assertEqual(ids, ["X-002", "X-003"])

    def test_only_own_trailing_openers_for_this_run_count(self):
        h = Harness(self, comments=[
            {"id": 1, "body": ar.marker("ar-test-1", "X-001", 1, 0)},
            {"id": 2, "body": ar.marker("ar-test-1", "X-002", 1, 0), "user": "someone-else"},
            {"id": 3, "body": ar.marker("different-run", "X-003", 1, 0)},
            {"id": 4, "body": ar.marker("ar-test-1", "X-004", 1, 1)},
            {"id": 5, "body": ar.marker("ar-test-1", "X-005", 1, 0) + "\nlater text"},
        ])
        path = h.write(record([finding(f"X-{i:03}") for i in range(1, 6)], rnd=2))

        res = open_threads(h, path)

        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("opened 4, skipped 1 already on the PR, failed 0", res.stdout)
        ids = [ar.parse_marker(c["input"]["body"])["finding"] for c in h.posted("thread")]
        self.assertEqual(ids, ["X-002", "X-003", "X-004", "X-005"])

    def test_default_max_opens_ten_threads_and_names_the_omitted_finding(self):
        h = Harness(self)
        ids = [f"X-{i:03}" for i in range(1, 12)]
        path = h.write(record([finding(fid) for fid in ids]))

        res = open_threads(h, path)

        self.assertEqual(res.returncode, 0, res.stderr)
        opened = [ar.parse_marker(c["body"])["finding"] for c in h.state()["comments"]]
        self.assertEqual(opened, ids[:10])
        self.assertIn("pr-audit: not opened (over --max 10): X-011", res.stdout.splitlines())

    def test_max_applies_in_severity_and_id_order_on_each_run(self):
        h = Harness(self)
        path = h.write(record([finding("X-001", severity="minor"),
                               finding("X-004", severity="critical"),
                               finding("X-002"), finding("X-003", severity="critical")]))

        res = open_threads(h, path, max_threads=1)

        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("pr-audit: not opened (over --max 1): X-004, X-002, X-001", res.stdout.splitlines())
        self.assertIn("pr-audit: open findings: 4", res.stdout.splitlines())
        comment, = h.state()["comments"]
        self.assertEqual(ar.parse_marker(comment["body"])["finding"], "X-003")

        rerun = open_threads(h, path, max_threads=1)
        self.assertEqual(rerun.returncode, 0, rerun.stderr)
        self.assertIn("opened 0, skipped 1 already on the PR, failed 0", rerun.stdout)
        zero = open_threads(h, path, max_threads=0)
        self.assertEqual(zero.returncode, 0, zero.stderr)
        self.assertIn("pr-audit: not opened (over --max 0): X-003, X-004, X-002, X-001",
                      zero.stdout.splitlines())
        self.assertEqual(len(h.writes()), 1)

    def test_mixed_run_ids_fail_before_gh(self):
        h = Harness(self)
        first = h.write(record([]), "round-1.json")
        second = h.write(record([], rnd=2, run_id="another-run"), "round-2.json")

        res = open_threads(h, first, second)

        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertEqual(res.stderr.strip(), "pr-audit: records come from different runs")
        self.assertEqual(h.calls(), [])

    def test_duplicate_rounds_fail_before_gh(self):
        h = Harness(self)
        first = h.write(record([finding()]), "round-1.json")
        second = h.write(record([]), "duplicate.json")

        res = open_threads(h, first, second)

        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertIn("duplicate rounds", res.stderr)
        self.assertEqual(h.calls(), [])

    def test_bad_input_and_pacing_fail_before_gh(self):
        h = Harness(self)
        path = h.write(record([]))
        for bad in (h.write("{not json", "bad.json"),
                    h.write(record([finding(status=[])]), "bad-status.json")):
            with self.subTest(bad=bad.name):
                res = open_threads(h, path, bad)
                self.assertEqual(res.returncode, 2, res.stderr)
                self.assertIn("invalid record", res.stderr)
        for res in (open_threads(h), open_threads(h, path, max_threads=-1),
                    open_threads(h, path, max_threads="1.5")):
            self.assertEqual(res.returncode, 2, res.stderr)
        h.env["PR_AUDIT_RETRIES"] = "2"
        res = open_threads(h, path)
        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertIn("PR_AUDIT_RETRIES must be 0 or 1", res.stderr)
        self.assertEqual(h.calls(), [])

    def test_422_falls_back_to_file_level_and_reports_findings_without_threads(self):
        h = Harness(self, reject_inline=[["src/a.py", 41], ["src/b.py", 41]], reject_file=["src/b.py"])
        path = h.write(record([finding(), finding("X-002", path="src/b.py"), finding("X-003", path=None)]))

        res = open_threads(h, path)

        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("opened 1, skipped 0 already on the PR, failed 0", res.stdout)
        self.assertIn("pr-audit: not opened X-002: GitHub rejected the inline and file comment (422)",
                      res.stdout.splitlines())
        self.assertIn("pr-audit: not opened X-003: no path", res.stdout.splitlines())
        inline, fallback, _, _ = [c["input"] for c in h.posted("thread")]
        self.assertEqual(inline["line"], 41)
        self.assertEqual(fallback["subject_type"], "file")
        self.assertEqual(fallback["body"], inline["body"])
        comment, = h.state()["comments"]
        self.assertEqual(comment["subject_type"], "file")

    def test_failed_write_is_reported_and_rerun_opens_the_missing_thread(self):
        h = Harness(self, fail=["comment"])
        path = h.write(record([finding()]))

        res = open_threads(h, path)

        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn("opened 0, skipped 0 already on the PR, failed 1", res.stdout)
        self.assertIn("pr-audit: FAILED X-001 open thread: gh: Server Error (HTTP 500)", res.stderr)
        h.set_state(fail=[])
        rerun = open_threads(h, path)
        self.assertEqual(rerun.returncode, 0, rerun.stderr)
        self.assertIn("opened 1, skipped 0 already on the PR, failed 0", rerun.stdout)

    def test_gh_and_pr_read_errors_exit_1(self):
        for state, reason in [({"auth": False}, "gh is not logged in"),
                              ({"fail": ["read"]}, "could not read PR #7: gh: Not Found (HTTP 404)")]:
            with self.subTest(state=state):
                h = Harness(self, **state)

                res = open_threads(h, h.write(record([finding()])))

                self.assertEqual(res.returncode, 1, res.stderr)
                self.assertIn(reason, res.stderr)
                self.assertEqual(h.writes(), [])
                self.assertEqual(list(h.dir.glob("*.md")), [])


if __name__ == "__main__":
    unittest.main()
