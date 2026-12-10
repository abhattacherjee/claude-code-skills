"""Confirm-rate guard referrals and Opus decisions in the synthesis reports."""
import json
import unittest

from test_synthesize_adversary import Run, by_id, claude_finding


HEADING = "## Reached T3 through the confirm-rate guard"


class GuardTiebreakTests(unittest.TestCase):
    def setUp(self):
        self.fixture = Run(self)
        self.findings = [claude_finding(f"C-{i:03d}", f"Finding {i}") for i in range(1, 7)]
        for finding in self.findings[1:]:
            finding["severity"] = "minor"
        self.verdicts = [
            {"id": f["id"], "adversary_verdict": "refute", "reason": "R2 reason"}
            for f in self.findings
        ]
        self.guard_log = self.fixture.dir / "guard.jsonl"
        self.md = self.fixture.dir / "report.md"

    def synth(self, *flags):
        run = self.fixture
        run.claude = run.put("claude.json", self.findings)
        return run.synth("--adversary", "codex", "--adversary-findings", run.adv,
                         "--adversary-verdicts", run.put("verdicts.json", {"verdicts": self.verdicts}),
                         *flags)

    def guarded(self, *flags):
        res, report = self.synth("--guard-tiebreak", *flags)
        self.assertEqual(res.returncode, 0, res.stderr)
        return res, report

    def decisions(self, name, *entries):
        return self.fixture.put(name, {"decisions": [
            {"id": fid, "status": status, "reason": reason} for fid, status, reason in entries
        ]})

    def test_refuted_important_finding_waits_for_opus(self):
        res, report = self.guarded()
        findings = by_id(report["findings"])
        pending = findings["C-001"]
        self.assertEqual(pending["status"], "unconfirmed")
        self.assertIs(pending["guard_tiebreak"], True)
        self.assertEqual(pending["guard_tiebreak_outcome"], "pending")
        self.assertEqual((pending["killed_by"], pending["kill_reason"]), ("codex", "R2 reason"))
        for fid in ("C-002", "C-003", "C-004", "C-005", "C-006", "X-002"):
            self.assertEqual(findings[fid]["status"], "rejected")
            self.assertNotIn("guard_tiebreak", findings[fid])
        summary = report["summary"]
        self.assertEqual(summary["guard_tiebreak"], {"queued": ["C-001"], "pending": ["C-001"]})
        self.assertEqual((summary["survivors"], summary["unconfirmed"], summary["rejected"]), (1, 1, 6))
        self.assertIn("guard_tiebreak: queued=1 pending=1 (C-001)", res.stdout.splitlines())
        self.assertIn("WARNING: guard tiebreak pending for C-001: run the T3 Opus tiebreak "
                      "and pass --tiebreak", res.stderr)

    def test_tiebreak_resolves_queue_and_reports_outcome(self):
        for status in ("survivor", "rejected"):
            with self.subTest(status=status):
                path = self.decisions("opus.json", ("C-001", status, "Opus reason"))
                res, report = self.guarded("--tiebreak", path)
                finding = by_id(report["findings"])["C-001"]
                self.assertEqual(finding["status"], status)
                self.assertIs(finding["guard_tiebreak"], True)
                self.assertEqual(finding["guard_tiebreak_outcome"], status)
                self.assertEqual((finding["decided_by"], finding["decision_reason"]), ("r3", "Opus reason"))
                self.assertEqual(report["summary"]["guard_tiebreak"], {"queued": ["C-001"], "pending": []})
                self.assertIn("guard_tiebreak: queued=1 pending=0", res.stdout.splitlines())
                self.assertNotIn("guard tiebreak pending", res.stderr)
                self.assertIn(f"\n\n---\n\n{HEADING}\n\n- C-001 [IMPORTANT] Finding 1: {status}"
                              "\n\n---\n\n## Rejected Findings\n", self.md.read_text())

    def test_concession_cannot_decide_queued_finding(self):
        path = self.decisions("decisions.json", ("C-001", "rejected", "conceded"),
                              ("X-002", "survivor", "defended"))
        res, report = self.guarded("--decisions", path)
        self.assertRegex(res.stderr, r"WARNING: .*C-001.*queued for the guard tiebreak; "
                                     "only --tiebreak can decide it")
        findings = by_id(report["findings"])
        self.assertEqual(findings["C-001"]["status"], "unconfirmed")
        self.assertEqual(findings["C-001"]["guard_tiebreak_outcome"], "pending")
        self.assertNotIn("decided_by", findings["C-001"])
        self.assertEqual(findings["X-002"]["status"], "survivor")
        self.assertEqual(report["summary"]["decided"], 1)

    def test_opus_can_also_decide_defended_findings(self):
        regular = self.decisions("decisions.json", ("C-001", "rejected", "conceded"),
                                 ("X-002", "survivor", "defended"))
        opus = self.decisions("opus.json", ("C-001", "survivor", "upheld"), ("X-002", "rejected", "final"))
        res, report = self.guarded("--decisions", regular, "--tiebreak", opus)
        findings = by_id(report["findings"])
        self.assertIn("queued for the guard tiebreak; only --tiebreak can decide it", res.stderr)
        self.assertEqual(findings["C-001"]["guard_tiebreak_outcome"], "survivor")
        self.assertEqual(findings["X-002"]["status"], "rejected")
        self.assertEqual(findings["X-002"]["decision_reason"], "final")
        self.assertNotIn("guard_tiebreak_outcome", findings["X-002"])
        self.assertEqual(report["summary"]["decided"], 2)

    def test_balanced_judge_leaves_refutation_in_force(self):
        for verdict in self.verdicts[1:4]:
            verdict["adversary_verdict"] = "confirm"
        res, report = self.guarded()
        self.assertEqual(report["summary"]["guard_tiebreak"], {"queued": [], "pending": []})
        self.assertEqual(by_id(report["findings"])["C-001"]["status"], "rejected")
        self.assertIn("guard_tiebreak: queued=0 pending=0", res.stdout.splitlines())
        self.assertNotIn(HEADING, self.md.read_text())

    def test_historical_direction_must_match_exactly(self):
        self.findings = self.findings[:2]
        self.verdicts = self.verdicts[:2]
        for direction in ("codex_on_claude ", "gemini_on_claude", "codex_on_claude"):
            with self.subTest(direction=direction):
                self.guard_log.write_text(json.dumps({"direction": direction, "judged": 6, "confirm_rate": 0}))
                _, report = self.guarded("--guard-log", self.guard_log)
                self.assertFalse(report["summary"]["confirm_rate_guard"]["codex_on_claude"]["fired"])
                expected = ["C-001"] if direction == "codex_on_claude" else []
                self.assertEqual(report["summary"]["guard_tiebreak"]["queued"], expected)

    def test_confirmed_finding_in_fired_direction_is_not_queued(self):
        self.guard_log.write_text(json.dumps({
            "direction": "codex_on_claude", "judged": 6, "confirm_rate": 0,
        }) + "\n")
        self.verdicts[0]["adversary_verdict"] = "confirm"
        self.findings.append(claude_finding("C-007", "Finding 7"))
        self.verdicts.append({"id": "C-007", "adversary_verdict": "refute", "reason": "R2 reason"})

        _, report = self.guarded("--guard-log", self.guard_log)

        self.assertEqual(report["summary"]["guard_tiebreak"], {"queued": ["C-007"], "pending": ["C-007"]})
        finding = by_id(report["findings"])["C-001"]
        self.assertEqual(finding["status"], "survivor")
        self.assertNotIn("guard_tiebreak", finding)
        self.assertNotIn("guard_tiebreak_outcome", finding)

    def test_bad_log_lines_warn_individually_and_keep_valid_history(self):
        self.verdicts = self.verdicts[:2]
        self.guard_log.write_bytes(b'bad\n[]\n{}\n{"direction":7}\n\xff\n{"direction":"codex_on_claude"}\n')
        res, report = self.guarded("--guard-log", self.guard_log)
        self.assertEqual(report["summary"]["guard_tiebreak"]["pending"], ["C-001"])
        warnings = [line for line in res.stderr.splitlines() if "WARNING:" in line and "guard log" in line]
        self.assertEqual(len(warnings), 5, res.stderr)

    def test_missing_log_starts_empty(self):
        self.verdicts = self.verdicts[:2]
        res, report = self.guarded("--guard-log", self.guard_log)
        self.assertEqual(report["summary"]["guard_tiebreak"]["queued"], [])
        self.assertNotIn("WARNING:", res.stderr)
        self.assertFalse(self.guard_log.exists())

    def test_append_after_unterminated_record_preserves_both_directions(self):
        self.guard_log.write_text('{"direction":"claude_on_codex"}')
        self.guarded("--guard-log", self.guard_log)
        self.assertEqual([json.loads(line)["direction"] for line in self.guard_log.read_text().splitlines()],
                         ["claude_on_codex", "codex_on_claude"])

    def test_only_normalized_minor_skips_the_queue(self):
        for finding, severity in zip(self.findings, ("Important ", "HIGH", "", None, " Minor ")):
            finding["severity"] = severity
        del self.findings[-1]["severity"]
        self.findings.reverse()
        res, report = self.guarded()
        ids = ["C-006", "C-004", "C-003", "C-002", "C-001"]
        self.assertEqual(report["summary"]["guard_tiebreak"], {"queued": ids, "pending": ids})
        self.assertIn("guard_tiebreak: queued=5 pending=5 (" + ", ".join(ids) + ")", res.stdout.splitlines())
        section = self.md.read_text().split(HEADING)[1].split("---")[0]
        self.assertEqual([line.split()[1] for line in section.splitlines() if line.startswith("- ")], ids)

    def test_claude_refuting_the_adversary_uses_its_own_direction(self):
        self.verdicts = self.verdicts[:2]
        findings = [dict(f, id="X" + f["id"][1:]) for f in self.findings]
        self.fixture.adv = self.fixture.put("adversary.json", findings)
        self.fixture.claude_verdicts = self.fixture.put("claude-verdicts.json", {"verdicts": [
            {"id": f["id"], "claude_verdict": "refute"} for f in findings
        ]})
        _, report = self.guarded()
        self.assertEqual(report["summary"]["guard_tiebreak"], {"queued": ["X-001"], "pending": ["X-001"]})
        self.assertEqual(by_id(report["findings"])["C-001"]["status"], "rejected")

    def test_r2_inputs_determine_queue_even_with_stale_finding_fields(self):
        self.verdicts.pop()
        self.findings[0].update(origin="reviewer", decided_by="r3", decision_reason="old")
        self.findings[-1].update(severity="important", guard_tiebreak=True,
                                 guard_tiebreak_outcome="rejected", adversary_verdict="refute")
        _, report = self.guarded()
        self.assertEqual(report["summary"]["guard_tiebreak"]["pending"], ["C-001"])
        findings = by_id(report["findings"])
        self.assertNotIn("decided_by", findings["C-001"])
        self.assertNotIn("decision_reason", findings["C-001"])
        self.assertNotIn("guard_tiebreak", findings["C-006"])
        self.assertNotIn("guard_tiebreak_outcome", findings["C-006"])

    def test_tiebreak_requires_opt_in(self):
        res, _ = self.synth("--tiebreak", self.decisions("opus.json"))
        self.assertEqual(res.returncode, 2)
        self.assertIn("--tiebreak requires --guard-tiebreak", res.stderr)

    def test_guard_log_without_the_flag_still_appends_and_queues_nothing(self):
        res, report = self.synth("--guard-log", self.guard_log)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertNotIn("guard_tiebreak", report["summary"])
        self.assertEqual(json.loads(self.guard_log.read_text())["direction"], "codex_on_claude")

    def test_bad_tiebreak_has_same_exit_as_bad_decisions(self):
        bad = self.decisions("invalid.json", ("C-001", "confirmed", "invalid"))
        for path, code in ((bad, 5), (self.fixture.dir / "missing.json", 1)):
            with self.subTest(path=path):
                self.guarded()
                res, _ = self.synth("--guard-tiebreak", "--tiebreak", path)
                self.assertEqual(res.returncode, code, res.stderr)
                self.assertFalse(self.md.exists())
                self.assertFalse((self.fixture.dir / "report.json").exists())

    def test_tiebreak_can_share_a_report_path_like_decisions(self):
        path = self.decisions("report.json", ("C-001", "survivor", "from report path"))
        _, report = self.guarded("--tiebreak", path)
        self.assertEqual(by_id(report["findings"])["C-001"]["decision_reason"], "from report path")

    def test_legacy_output_and_opt_in_are_distinct(self):
        self.guard_log.write_text("malformed history\n")
        res, report = self.synth("--guard-log", self.guard_log)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertNotIn("guard_tiebreak", report["summary"])
        finding = by_id(report["findings"])["C-001"]
        self.assertNotIn("guard_tiebreak", finding)
        self.assertEqual(finding["status"], "rejected")
        self.assertNotIn("guard_tiebreak:", res.stdout)
        self.assertNotIn(HEADING, self.md.read_text())
        _, opted_in = self.guarded("--guard-log", self.guard_log)
        self.assertEqual(by_id(opted_in["findings"])["C-001"]["status"], "unconfirmed")


if __name__ == "__main__":
    unittest.main()
