"""Compare the audit content delivered to GitHub by both posting styles."""

import json
import re
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import audit_record as ar  # noqa: E402
from test_pr_audit import SHA1, Harness, ev, finding, record  # noqa: E402


def normalized(text):
    text, _ = ar.posted_text(text)
    return re.sub(r"&lt;(/?details)", r"<\1", text, flags=re.IGNORECASE)


def event_unit(event):
    kind = event["kind"]
    if kind == "verdict":
        head = f"verdict: {event['verdict']}"
    elif kind == "resolution":
        head = event["resolution"]
        if head == "fixed":
            sha = event.get("sha")
            head = f"fixed in `{sha[:7]}`" if sha else "fixed (not yet committed)"
    elif kind == "recheck":
        head = f"re-check: {event['result']}"
    else:
        head = "counter"
    return f"**[{event['by'].capitalize()}] {head}** — {event['text']}"


class AuditParityTests(unittest.TestCase):
    def post_round(self, harness, rec, style):
        result = harness.post(rec, style=style)
        self.assertEqual(result.returncode, 0,
                         f"{style}, round {rec['round']}\n{result.stdout}{result.stderr}")

    def post_run(self, harness, records, style):
        writes_by_round = []
        previous = len(harness.writes())
        for rec in records:
            self.post_round(harness, rec, style)
            writes = harness.writes()
            writes_by_round.append(writes[previous:])
            previous = len(writes)
        return writes_by_round

    def summary_bodies(self, harness, records):
        # The stored review is the reader-facing body after any PUT.
        bodies = [review["body"] for review in harness.state()["reviews"]]
        by_round = []
        for rec in records:
            marker = ar.summary_marker(rec["run_id"], rec["round"], 1)
            matches = [body for body in bodies if ar.trailing_line(body) == marker]
            self.assertEqual(len(matches), 1, f"stored summary for round {rec['round']}")
            by_round.append(matches[0])
        return by_round

    def assert_round_parity(self, rec, thread_writes, summary, first_listed, cut_ids=()):
        thread_bodies = [normalized(call["input"]["body"]) for call in thread_writes
                         if isinstance(call["input"], dict) and "body" in call["input"]]
        summary_text = normalized(summary)
        for f in rec["findings"]:
            fid = f["id"]
            with self.subTest(round=rec["round"], finding=fid):
                self.assertRegex(summary, rf"(?m)^\| {re.escape(fid)} \|")
                if rec["round"] < first_listed[fid]:
                    continue
                title_line = ar.opener_content(rec, f).split("\n\n", 1)[0]
                self.assert_body_contains([summary_text], title_line, "summary title")
                if rec["round"] == first_listed[fid]:
                    self.assert_body_contains(thread_bodies, title_line, "threads title")
                    if fid not in cut_ids:
                        self.assert_body_contains(thread_bodies, f["rationale"], "threads rationale")
                        self.assert_body_contains([summary_text], f["rationale"], "summary rationale")
                if fid not in cut_ids:
                    for index, event in enumerate(f["events"], 1):
                        unit = event_unit(event)
                        self.assert_body_contains(thread_bodies, unit, f"threads event {index}")
                        self.assert_body_contains([summary_text], unit, f"summary event {index}")

    def assert_body_contains(self, bodies, unit, label):
        plain = normalized(unit)
        quoted = plain.replace("\n", "\n> ")
        self.assertTrue(any(plain in body or quoted in body for body in bodies),
                        f"missing {label} ({plain[:120]!r})")

    def test_recorded_run_parity_and_write_budget(self):
        fixture = HERE / "fixtures" / "parity-run"
        records = [json.loads((fixture / f"round-{rnd}.json").read_text(encoding="utf-8"))
                   for rnd in range(1, 6)]
        threads, summary = Harness(self), Harness(self)
        thread_writes = self.post_run(threads, records, "threads")
        summary_writes = self.post_run(summary, records, "summary")

        self.assertEqual([len(writes) for writes in summary_writes], [1] * 5)
        creates = summary.posted("review")
        self.assertEqual(summary.writes(), creates)
        for create in creates:
            argv = create["argv"]
            self.assertEqual(argv[argv.index("-X") + 1], "POST")

        first_listed = {}
        for rec, writes, body in zip(records, thread_writes, self.summary_bodies(summary, records)):
            for f in rec["findings"]:
                first_listed.setdefault(f["id"], rec["round"])
            self.assert_round_parity(rec, writes, body, first_listed)

        self.assertEqual(self.post_run(summary, records, "summary"), [[] for _ in records])

    def test_withheld_no_path_and_oversize_findings(self):
        withheld = finding("X-001", status="unconfirmed", title="Late confirmation",
                           rationale="The retry can lose its cursor after <details> @maintainer.")
        confirmed = dict(withheld, status="survivor", events=[
            ev("verdict", verdict="confirm", text="Reproduced the missing cursor after a retry."),
        ])
        no_path = finding("C-001", origin="claude", path=None, line=None, title="Missing run context",
                          rationale="The run context belongs in the report.\nIt applies to every file.",
                          events=[ev("resolution", resolution="pushback",
                                     text="Keep the report format.\nAdd the context to its first line.")])
        oversize = finding("C-002", origin="claude", title="Large audit entry",
                           rationale="Long rationale " + "reason " * 10_000,
                           events=[ev("resolution", resolution="fixed", sha=SHA1,
                                      text="Long event " + "change " * 10_000)])
        ordinary = finding("C-003", origin="claude", title="Follow-up validation",
                           rationale="A separate check should verify an empty response.",
                           events=[ev("resolution", resolution="deferred",
                                      text="Track the empty-response check in a follow-up.")])
        records = [record([withheld, no_path]), record([withheld], rnd=2),
                   record([confirmed, oversize, ordinary], rnd=3)]
        threads = Harness(self, pr_author="other")
        summary = Harness(self, pr_author="other")
        thread_writes = self.post_run(threads, records, "threads")
        self.post_run(summary, records, "summary")
        summary_bodies = self.summary_bodies(summary, records)

        rationale = normalized(withheld["rationale"])
        for rnd, body in enumerate(summary_bodies[:2], 1):
            self.assertNotIn(rationale, normalized(body), f"withheld rationale in round {rnd}")
        threads_review = threads.posted("review")[0]["input"]["body"]
        self.assertIn("Findings with no inline thread", threads_review)
        self.assertIn(no_path["title"], threads_review)

        last_body = summary_bodies[-1]
        self.assertLessEqual(len(last_body), ar.MAX_BODY)
        cut_lines = [line for line in last_body.splitlines() if line.startswith("Cut to fit:")]
        self.assertEqual(cut_lines, [f"Cut to fit: {oversize['id']}"])

        first_listed = {withheld["id"]: 3, no_path["id"]: 1, oversize["id"]: 3, ordinary["id"]: 3}
        for rec, writes, body in zip(records, thread_writes, summary_bodies):
            self.assert_round_parity(rec, writes, body, first_listed, cut_ids={oversize["id"]})


if __name__ == "__main__":
    unittest.main()
