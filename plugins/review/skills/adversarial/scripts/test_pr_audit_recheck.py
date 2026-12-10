"""Tests for `pr-audit.py recheck`: the adversary's re-checks become recheck events."""
import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import audit_record as ar  # noqa: E402
from test_pr_audit import SHA2, SHA3, Harness, ev, finding, record  # noqa: E402


def fix_round(adversary="codex"):
    return record([finding("X-003", events=[ev("resolution", resolution="fixed", sha=SHA2,
                                                 text="added a cap")]),
                   finding("X-004", events=[ev("resolution", resolution="fixed", sha=SHA2,
                                                 text="guarded")])],
                  rnd=4, head=SHA2, phase="phase2-fix", adversary=adversary)


def carried(f):
    """The shape recheck gives a finding it carries over with no events."""
    out = {k: f.get(k) for k in ("id", "origin", "path", "line", "severity", "category", "title",
                                 "rationale", "status")}
    out["claude_confirmed"] = ar.claude_confirmed(f)
    out["events"] = []
    return out


NEW = {"id": "X-005", "origin": "codex", "path": "src/b.py", "line": 7, "severity": "minor",
       "category": "perf", "title": "Scan twice", "rationale": "Loop in a loop."}


GEMINI_NEW = {"id": "G-006", "origin": "gemini", "path": "src/c.py", "line": 3, "severity": "important",
              "category": "bug", "title": "Off by one", "rationale": "Range end."}


class GeminiSweepTests(unittest.TestCase):
    """#171: Codex refused the re-check, so Gemini swept the fix range. Its new
    findings are recorded with origin gemini; no Codex thread is closed."""

    def setUp(self):
        self.h = Harness(self)
        self.prior = self.h.write(fix_round(), "round-4.json")
        self.out = self.h.dir / "round-5.json"

    def sweep(self, data, *extra):
        path = self.h.write(data, "recheck-gemini.json")
        res = self.h.run("recheck", "--gemini-sweep", "--prior", self.prior, "--rechecks", path,
                         "--round", 5, "--head-sha", SHA3, "--out", self.out, *extra)
        rec = json.loads(self.out.read_text()) if res.returncode == 0 else None
        return res, rec

    def test_no_codex_thread_is_closed(self):
        prior = json.loads(Path(self.prior).read_text())
        res, rec = self.sweep({"findings": [GEMINI_NEW]})
        self.assertEqual(res.returncode, 0, res.stderr)
        old = rec["findings"][:2]
        self.assertEqual([f["id"] for f in old], ["X-003", "X-004"])
        self.assertEqual([f["events"] for f in old], [[], []])
        self.assertEqual([f["status"] for f in old], [f["status"] for f in prior["findings"]])
        self.assertIn("unchecked=2 (X-003, X-004)", res.stderr)
        self.assertIn("Codex refused the re-check", res.stderr)
        self.assertIn("not closed", res.stderr)
        self.assertEqual(rec["adversary"], "codex")

    def test_new_findings_are_gemini_origin_and_unconfirmed(self):
        res, rec = self.sweep({"findings": [GEMINI_NEW]})
        self.assertEqual(res.returncode, 0, res.stderr)
        f = rec["findings"][-1]
        self.assertEqual((f["id"], f["origin"], f["status"], f["events"]),
                         ("G-006", "gemini", "unconfirmed", []))

    def test_an_empty_sweep_still_writes_the_round(self):
        res, rec = self.sweep({"findings": []})
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(len(rec["findings"]), 2)

    def test_a_codex_recheck_file_is_refused(self):
        for data in ({"adversary": "codex", "findings": [], "rechecks": []},
                     {"findings": [], "rechecks": [{"id": "X-003", "result": "resolved"}]}):
            with self.subTest(data=data):
                res, _ = self.sweep(data)
                self.assertEqual(res.returncode, 2, res.stderr)
                self.assertIn("gemini-review.sh", res.stderr)
                self.assertFalse(self.out.exists())

    def test_a_non_gemini_finding_is_refused(self):
        res, _ = self.sweep({"findings": [dict(GEMINI_NEW, origin="codex")]})
        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertIn("origin", res.stderr)

    def test_a_reused_id_exits_2(self):
        res, _ = self.sweep({"findings": [dict(GEMINI_NEW, id="X-003")]})
        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertIn("--id-start", res.stderr)

    def test_any_severity_spelling_is_normalized(self):
        # Gemini runs with no output schema, so its severity is free text. One
        # odd spelling must not fail the whole sweep round (code I1, errors I1).
        cases = [("high", "important", False), ("major", "important", True),
                 ("Important", "important", False), ("Critical", "critical", False),
                 ("LOW", "minor", False), ("", "important", True), (None, "important", True),
                 (3, "important", True), ("missing", "important", True)]
        for raw, want, noted in cases:
            with self.subTest(severity=raw):
                nf = dict(GEMINI_NEW)
                if raw == "missing":
                    del nf["severity"]
                else:
                    nf["severity"] = raw
                res, rec = self.sweep({"findings": [nf]})
                self.assertEqual(res.returncode, 0, res.stderr)
                f = rec["findings"][-1]
                self.assertEqual(f["severity"], want)
                self.assertEqual(f["rationale"].startswith("(severity was "), noted, f["rationale"])

    def test_non_string_text_fields_do_not_fail_the_sweep(self):
        nf = dict(GEMINI_NEW, category=["bug"], title={"t": 1}, rationale=7, path=12)
        res, rec = self.sweep({"findings": [nf, dict(GEMINI_NEW, id="G-007", category=None,
                                                     title="  ", path="")]})
        self.assertEqual(res.returncode, 0, res.stderr)
        a, b = rec["findings"][-2:]
        self.assertEqual((a["category"], a["path"]), ("other", None))
        self.assertIsInstance(a["title"], str)
        self.assertTrue(a["title"].strip())
        self.assertIsInstance(a["rationale"], str)
        self.assertEqual((b["category"], b["title"], b["path"]), ("other", "(no title)", None))

    def test_an_adversary_key_alone_is_refused(self):
        res, _ = self.sweep({"adversary": "codex", "findings": [GEMINI_NEW]})
        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertIn("gemini-review.sh", res.stderr)

    def test_malformed_sweep_files_are_refused(self):
        for data in ("[]", {"findings": "x"}, {"findings": ["str"]}):
            with self.subTest(data=data):
                res, _ = self.sweep(data)
                self.assertEqual(res.returncode, 2, res.stderr)
                self.assertFalse(self.out.exists())

    def test_without_the_flag_a_gemini_file_is_still_refused(self):
        path = self.h.write({"findings": [GEMINI_NEW]}, "recheck-gemini.json")
        res = self.h.run("recheck", "--prior", self.prior, "--rechecks", path, "--round", 5,
                         "--head-sha", SHA3, "--out", self.out)
        self.assertEqual(res.returncode, 2, res.stderr)


class GeminiRecheckTests(unittest.TestCase):
    def setUp(self):
        self.h = Harness(self)
        self.out = self.h.dir / "round-5.json"

    def recheck(self, origin, *extra, prior_status="resolved"):
        fid = {"gemini": "G-001", "claude": "C-001"}.get(origin, "X-001")
        prior = record([finding(fid, origin=origin)], rnd=4, head=SHA2,
                       phase="phase2-fix", adversary="gemini")
        path = self.h.write(prior, "round-4.json")
        checks = self.h.write({"findings": [], "prior_status": {fid: prior_status}},
                              "recheck-gemini.json")
        res = self.h.run("recheck", "--adversary", "gemini", "--prior", path,
                         "--rechecks", checks, "--round", 5, "--head-sha", SHA3,
                         "--out", self.out, *extra)
        rec = json.loads(self.out.read_text()) if res.returncode == 0 else None
        return res, rec

    def test_recheck_gemini_legacy_resolved_is_unchecked(self):
        # #388: A legacy status string supplies no reason, so the thread stays open.
        res, rec = self.recheck("gemini")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(rec["findings"][0]["events"], [])
        self.assertIn("pr-audit: unchecked=1 (G-001)", res.stderr)
        self.assertIn("pr-audit: no_reason=1 (G-001)", res.stderr)

    def test_recheck_gemini_unresolved_becomes_a_missed_event_in_both_forms(self):
        # #388 review C-004: unresolved maps to missed, and keeps its reason when it has one.
        for value, text in (("unresolved", ""),
                            ({"status": "unresolved", "reason": "x.py:3 still unguarded"},
                             "x.py:3 still unguarded")):
            with self.subTest(value=value):
                res, rec = self.recheck("gemini", prior_status=value)
                self.assertEqual(res.returncode, 0, res.stderr)
                self.assertEqual(rec["findings"][0]["events"], [
                    {"by": "gemini", "kind": "recheck", "result": "missed", "text": text}])
                self.assertIn("pr-audit: no_reason=0\n", res.stderr)

    def test_recheck_gemini_object_with_reason_closes_resolved_gemini_thread(self):
        reason = "fixed at x.py:3"
        res, rec = self.recheck("gemini", prior_status={"status": "resolved", "reason": reason})
        self.assertEqual(res.returncode, 0, res.stderr)
        f = rec["findings"][0]
        self.assertTrue(ar.should_resolve(f, rec))
        self.assertEqual(f["events"], [{"by": "gemini", "kind": "recheck", "result": "resolved",
                                        "text": reason}])

    def test_recheck_gemini_object_without_usable_reason_is_unchecked(self):
        for reason in ("", 123):
            with self.subTest(reason=reason):
                res, rec = self.recheck("gemini", prior_status={"status": "resolved", "reason": reason})
                self.assertEqual(res.returncode, 0, res.stderr)
                self.assertEqual(rec["findings"][0]["events"], [])
                self.assertIn("pr-audit: unchecked=1 (G-001)", res.stderr)
                self.assertIn("pr-audit: no_reason=1 (G-001)", res.stderr)

    def test_recheck_gemini_invalid_prior_status_exits_2(self):
        for value in ("partly", ["resolved"], {}, {"status": "missed", "reason": "still present"}):
            with self.subTest(value=value):
                res, _ = self.recheck("gemini", prior_status=value)
                self.assertEqual(res.returncode, 2, res.stderr)
                self.assertIn("pr-audit: invalid prior_status for G-001", res.stderr)

    def test_recheck_gemini_closes_resolved_claude_threads(self):
        # Gemini sign-off needs Claude's fixed findings closed too.
        res, rec = self.recheck("claude", prior_status={"status": "resolved", "reason": "added a guard"})
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertTrue(ar.should_resolve(rec["findings"][0], rec))
        self.assertEqual(rec["findings"][0]["events"][0]["by"], "gemini")

    def test_recheck_gemini_never_closes_codex_threads(self):
        res, rec = self.recheck("codex", prior_status={"status": "resolved", "reason": "added a guard"})
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertFalse(ar.should_resolve(rec["findings"][0], rec))
        self.assertEqual(rec["findings"][0]["events"], [])
        self.assertIn("X-001 is codex's finding, which Gemini cannot close", res.stderr)

    def test_recheck_gemini_bad_value_on_a_skipped_id_does_not_stop_the_recheck(self):
        # An unknown id, or an id Gemini cannot close, is skipped with a warning before its
        # status is checked. The valid entry beside it is still recorded.
        prior = record([finding("G-001", origin="gemini"), finding("X-001", origin="codex")],
                       rnd=4, head=SHA2, phase="phase2-fix", adversary="gemini")
        path = self.h.write(prior, "round-4.json")
        for skipped in ("Z-999", "X-001"):
            with self.subTest(skipped=skipped):
                checks = self.h.write(
                    {"findings": [],
                     "prior_status": {skipped: {"status": "maybe"},
                                      "G-001": {"status": "resolved", "reason": "fixed at x.py:3"}}},
                    "recheck-gemini.json")
                res = self.h.run("recheck", "--adversary", "gemini", "--prior", path,
                                 "--rechecks", checks, "--round", 5, "--head-sha", SHA3,
                                 "--out", self.out)
                self.assertEqual(res.returncode, 0, res.stderr)
                rec = json.loads(self.out.read_text())
                g = [f for f in rec["findings"] if f["id"] == "G-001"][0]
                self.assertEqual(g["events"][0]["result"], "resolved")
                self.assertNotIn("invalid prior_status", res.stderr)

    def test_recheck_gemini_sweep_and_adversary_gemini_conflict(self):
        res, _ = self.recheck("gemini", "--gemini-sweep")
        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertIn("--gemini-sweep", res.stderr)
        self.assertIn("--adversary gemini", res.stderr)
        self.assertFalse(self.out.exists())


class RecheckTests(unittest.TestCase):
    def setUp(self):
        self.h = Harness(self)
        self.prior = self.h.write(fix_round(), "round-4.json")
        self.out = self.h.dir / "round-5.json"

    def recheck(self, data, rnd=5, prior=None):
        path = self.h.write(data, "recheck.json")
        res = self.h.run("recheck", "--prior", prior or self.prior, "--rechecks", path,
                         "--round", rnd, "--head-sha", SHA3, "--out", self.out)
        rec = json.loads(self.out.read_text()) if res.returncode == 0 else None
        return res, rec

    def raw_recheck(self, path_or_dict, rnd=5, prior=None):
        """Like recheck(), but skips writing through self.h.write when a raw path is
        already on disk (for a non-JSON or missing --rechecks file)."""
        path = self.h.write(path_or_dict, "recheck.json") if isinstance(path_or_dict, dict) \
            else path_or_dict
        return self.h.run("recheck", "--prior", prior or self.prior, "--rechecks", path,
                          "--round", rnd, "--head-sha", SHA3, "--out", self.out)

    def test_recheck_default_adversary_unchanged(self):
        data = {"adversary": "codex", "findings": [NEW], "rechecks": [
            {"id": "X-003", "result": "resolved", "reason": "cap is there"}]}
        default, rec = self.recheck(data)
        self.assertEqual(default.returncode, 0, default.stderr)
        explicit = self.h.run("recheck", "--prior", self.prior, "--rechecks",
                              self.h.dir / "recheck.json", "--round", 5,
                              "--head-sha", SHA3, "--out", self.out, "--adversary", "codex")
        self.assertEqual(explicit.returncode, 0, explicit.stderr)
        self.assertEqual(json.loads(self.out.read_text()), rec)
        self.assertEqual((explicit.stdout, explicit.stderr), (default.stdout, default.stderr))

    def test_rechecks_become_adversary_events_on_the_earlier_findings(self):
        res, rec = self.recheck({"adversary": "codex", "findings": [], "rechecks": [
            {"id": "X-003", "result": "resolved", "reason": "fixed at x.py:3"}]})
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual((rec["phase"], rec["round"], rec["run_id"]), ("phase2-recheck", 5, "ar-test-1"))
        self.assertEqual((rec["prev_head_sha"], rec["head_sha"], rec["adversary"]), (SHA2, SHA3, "codex"))
        f = rec["findings"][0]
        self.assertEqual((f["id"], f["title"], f["status"]), ("X-003", "Retry loop never resets the backoff", "survivor"))
        self.assertEqual(f["events"], [{"by": "codex", "kind": "recheck", "result": "resolved",
                                        "text": "fixed at x.py:3"}])
        self.assertIn("no re-check for X-004", res.stderr)

    def test_resolved_rechecks_with_blank_reasons_are_unchecked(self):
        res, rec = self.recheck({"adversary": "codex", "findings": [], "rechecks": [
            {"id": "X-004", "result": "resolved", "reason": ""},
            {"id": "X-003", "result": "resolved", "reason": "   "}]})
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual([(f["id"], f["events"]) for f in rec["findings"]],
                         [("X-003", []), ("X-004", [])])
        self.assertIn("pr-audit: unchecked=2 (X-003, X-004)\n"
                      "pr-audit: no_reason=2 (X-004, X-003)\n", res.stderr)
        for fid in ("X-004", "X-003"):
            self.assertIn(f"pr-audit: warning: {fid} was marked resolved with no reason; "
                          "counted as unchecked, so its thread stays open", res.stderr)
        self.assertNotIn("no re-check for", res.stderr)

    def test_all_resolved_rechecks_with_empty_reasons_must_not_produce_signed_off_verdict(self):
        prior = fix_round()
        prior["findings"].append(finding("X-005", events=[
            ev("resolution", resolution="fixed", sha=SHA2, text="corrected the range")]))
        res, rec = self.recheck({"adversary": "codex", "findings": [], "rechecks": [
            {"id": f["id"], "result": "resolved", "reason": ""} for f in prior["findings"]]},
            prior=self.h.write(prior))
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("pr-audit: unchecked=3 (X-003, X-004, X-005)", res.stderr)
        self.assertIn("pr-audit: no_reason=3 (X-003, X-004, X-005)", res.stderr)
        self.assertEqual([f["events"] for f in rec["findings"]], [[], [], []])
        self.assertFalse(any(ar.should_resolve(f, rec) for f in rec["findings"]))

    def test_missed_and_partly_rechecks_with_empty_reasons_still_record_events(self):
        res, rec = self.recheck({"adversary": "codex", "findings": [], "rechecks": [
            {"id": "X-003", "result": "missed", "reason": ""},
            {"id": "X-004", "result": "partly", "reason": ""}]})
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual([f["events"] for f in rec["findings"]], [
            [{"by": "codex", "kind": "recheck", "result": result, "text": ""}]
            for result in ("missed", "partly")])
        self.assertIn("pr-audit: unchecked=0\npr-audit: no_reason=0\n", res.stderr)

    def test_a_non_string_reason_is_never_copied_into_the_event_text(self):
        res, rec = self.recheck({"adversary": "codex", "findings": [], "rechecks": [
            {"id": "X-003", "result": "missed", "reason": {"x": 1}},
            {"id": "X-004", "result": "resolved", "reason": ["fixed"]}]})
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual([f["events"] for f in rec["findings"]],
                         [[{"by": "codex", "kind": "recheck", "result": "missed", "text": ""}], []])
        self.assertIn("pr-audit: no_reason=1 (X-004)", res.stderr)

    def test_a_repeat_after_a_no_reason_resolve_cannot_close_the_thread(self):
        # #388 review C-007: the first entry for X-003 had no reason; a second entry for the same
        # id is a repeat and is skipped, so it cannot sneak a closing event in.
        res, rec = self.recheck({"adversary": "codex", "findings": [], "rechecks": [
            {"id": "X-003", "result": "resolved", "reason": ""},
            {"id": "X-003", "result": "resolved", "reason": "fixed at x.py:3"}]})
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual({f["id"]: f for f in rec["findings"]}["X-003"]["events"], [])
        self.assertIn("skipped a re-check for unknown or repeated id 'X-003'", res.stderr)
        self.assertIn("pr-audit: no_reason=1 (X-003)", res.stderr)

    def test_unknown_repeated_and_unhashable_ids_are_skipped(self):
        res, rec = self.recheck({"adversary": "codex", "findings": [], "rechecks": [
            {"id": "X-003", "result": "partly", "reason": "one path left"},
            {"id": "X-003", "result": "resolved", "reason": "repeat"},
            {"id": "X-404", "result": "resolved", "reason": "made up"},
            {"id": ["X-004"], "result": "resolved", "reason": "unhashable"}]})
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual([(f["id"], [e["result"] for e in f["events"]]) for f in rec["findings"]],
                         [("X-003", ["partly"]), ("X-004", [])])
        self.assertIn("X-404", res.stderr)
        self.assertIn("unchecked=1", res.stderr)

    def test_new_codex_finding_cannot_claim_claude_origin_or_confirmation(self):
        nf = dict(NEW, origin="claude", claude_confirmed=True)
        res, rec = self.recheck({"adversary": "codex", "findings": [nf], "rechecks": []})
        self.assertEqual(res.returncode, 0, res.stderr)
        f = rec["findings"][-1]
        self.assertEqual(f["origin"], "codex")
        self.assertIs(f["claude_confirmed"], False)

    def test_legacy_confirm_event_survives_recheck(self):
        prior = fix_round()
        prior["findings"][0]["events"] = [
            {"by": "claude", "kind": "verdict", "verdict": "confirm", "text": "verified"}]
        res, rec = self.recheck({"adversary": "codex", "findings": [], "rechecks": []},
                                prior=self.h.write(prior))
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIs(rec["findings"][0]["claude_confirmed"], True)
        self.assertEqual(rec["findings"][0]["events"], [])

    def test_new_findings_are_added_unconfirmed(self):
        res, rec = self.recheck({"adversary": "codex", "findings": [NEW], "rechecks": []})
        self.assertEqual(res.returncode, 0, res.stderr)
        f = rec["findings"][-1]
        self.assertEqual((f["id"], f["origin"], f["status"], f["events"]), ("X-005", "codex", "unconfirmed", []))
        self.assertEqual([g["id"] for g in rec["findings"]], ["X-003", "X-004", "X-005"])

    def test_new_finding_reusing_an_earlier_id_exits_2(self):
        clash = dict(NEW, id="X-003")
        res, _ = self.recheck({"adversary": "codex", "findings": [clash], "rechecks": []})
        self.assertEqual(res.returncode, 2)
        self.assertIn("--id-start", res.stderr)

    def test_round_must_come_after_the_prior_round(self):
        res, _ = self.recheck({"adversary": "codex", "findings": [], "rechecks": []}, rnd=4)
        self.assertEqual(res.returncode, 2)
        self.assertIn("must come after", res.stderr)

    def test_missing_rechecks_list_exits_2(self):
        res, _ = self.recheck({"findings": []})
        self.assertEqual(res.returncode, 2)
        self.assertIn("rechecks", res.stderr)

    def test_resolved_recheck_closes_only_that_thread_on_the_pr(self):
        self.assertEqual(self.h.post(fix_round(), "round-4.json").returncode, 0)
        self.assertEqual(self.h.resolves(), [])
        replies_before = len(self.h.posted("reply"))
        res, rec = self.recheck({"adversary": "codex", "findings": [], "rechecks": [
            {"id": "X-003", "result": "resolved", "reason": "cap is there"},
            {"id": "X-004", "result": "partly", "reason": "one path left"}]})
        self.assertEqual(res.returncode, 0, res.stderr)
        post = self.h.post(rec, "round-5.json")
        self.assertEqual(post.returncode, 0, post.stderr)
        self.assertEqual(len(self.h.resolves()), 1)
        self.assertEqual(len(self.h.posted("reply")), replies_before + 2)

    # --- fix round 1: recheck rounds are Codex-only, and the rechecks file must
    # name the same adversary as the prior it re-checks (review Important 1) ---

    def test_gemini_prior_is_rejected(self):
        # The rechecks file's own "adversary" matches the prior's, so only the
        # Codex-only guard (not the provenance guard) can reject this.
        prior = self.h.write(fix_round("gemini"), "round-4-gemini.json")
        res, _ = self.recheck({"adversary": "gemini", "findings": [], "rechecks": [
            {"id": "X-003", "result": "resolved", "reason": "cap is there"}]}, prior=prior)
        self.assertEqual(res.returncode, 2)
        self.assertIn("Codex-only", res.stderr)
        self.assertIn("gemini", res.stderr)
        self.assertFalse(self.out.exists())

    def test_claude_only_prior_is_rejected(self):
        # Same as above: the rechecks file's "adversary" matches the prior's
        # "claude-only", so only the Codex-only guard can reject this.
        prior = self.h.write(fix_round("claude-only"), "round-4-claude.json")
        res, _ = self.recheck({"adversary": "claude-only", "findings": [], "rechecks": [
            {"id": "X-003", "result": "resolved", "reason": "ok"}]}, prior=prior)
        self.assertEqual(res.returncode, 2)
        self.assertIn("Codex-only", res.stderr)
        self.assertIn("claude-only", res.stderr)
        self.assertFalse(self.out.exists())

    def test_reviewers_hand_written_probe_on_a_gemini_prior_is_rejected(self):
        # The exact probe from the review: a hand-written {"rechecks": [...]} file
        # with no provenance, run against a gemini prior, must not be trusted as a
        # Codex re-check and must not close any thread Gemini never agreed to close.
        prior = self.h.write(fix_round("gemini"), "round-4-gemini-probe.json")
        path = self.h.write({"rechecks": [{"id": "X-003", "result": "resolved"}]}, "probe.json")
        res = self.h.run("recheck", "--prior", prior, "--rechecks", path,
                         "--round", "5", "--head-sha", SHA3, "--out", self.out)
        self.assertEqual(res.returncode, 2)
        self.assertFalse(self.out.exists())

    def test_rechecks_file_adversary_mismatch_is_rejected(self):
        res, _ = self.recheck({"adversary": "gemini", "findings": [], "rechecks": [
            {"id": "X-003", "result": "resolved", "reason": "cap is there"}]})
        self.assertEqual(res.returncode, 2)
        self.assertIn("does not match", res.stderr)
        self.assertIn("codex", res.stderr)
        self.assertIn("gemini", res.stderr)
        self.assertFalse(self.out.exists())

    def test_rechecks_file_missing_adversary_is_rejected(self):
        res, _ = self.recheck({"findings": [], "rechecks": [
            {"id": "X-003", "result": "resolved", "reason": "cap is there"}]})
        self.assertEqual(res.returncode, 2)
        self.assertIn("does not match", res.stderr)
        self.assertFalse(self.out.exists())

    # --- Minor 4: an unreadable/non-JSON --rechecks file, and an invalid re-check
    # `result` value, both exit 2 ---

    def test_non_json_rechecks_file_exits_2(self):
        path = self.h.dir / "bad.json"
        path.write_text("not json")
        res = self.raw_recheck(path)
        self.assertEqual(res.returncode, 2)
        self.assertIn("cannot read", res.stderr)
        self.assertFalse(self.out.exists())

    def test_unreadable_rechecks_file_exits_2(self):
        path = self.h.dir / "does-not-exist.json"
        res = self.raw_recheck(path)
        self.assertEqual(res.returncode, 2)
        self.assertIn("cannot read", res.stderr)
        self.assertFalse(self.out.exists())

    def test_invalid_recheck_result_exits_2(self):
        res, _ = self.recheck({"adversary": "codex", "findings": [], "rechecks": [
            {"id": "X-003", "result": "kinda", "reason": "eh"}]})
        self.assertEqual(res.returncode, 2)
        self.assertIn("does not make a valid record", res.stderr)
        self.assertFalse(self.out.exists())

    def test_an_unwritable_out_path_exits_2_with_a_message(self):
        # Final review, minor 5: open(--out) was unguarded, so a bad path crashed
        # into run()'s catch-all (exit 3) instead of saying what went wrong.
        self.out = self.h.dir / "missing-dir" / "round-5.json"
        res, _ = self.recheck({"adversary": "codex", "findings": [], "rechecks": [
            {"id": "X-003", "result": "resolved", "reason": "cap is there"}]})
        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertIn("cannot write --out", res.stderr)
        self.assertIn("missing-dir", res.stderr)
        self.assertNotIn("unexpected error", res.stderr)
        self.assertFalse(self.out.exists())

    # --- deep-review X-001: a prior finding Codex did not re-check must stay in the
    # record (so Step 2.6 cannot converge without it) and be counted as unchecked ---

    def test_an_omitted_prior_finding_is_carried_over_with_no_events(self):
        prior = json.loads(Path(self.prior).read_text())
        res, rec = self.recheck({"adversary": "codex", "findings": [], "rechecks": [
            {"id": "X-003", "result": "resolved", "reason": "cap is there"}]})
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual([f["id"] for f in rec["findings"]], ["X-003", "X-004"])
        carried = rec["findings"][1]
        expected = dict(prior["findings"][1], events=[], claude_confirmed=False)
        self.assertEqual(carried, expected)
        self.assertIn("unchecked=1", res.stderr)
        self.assertIn("X-004", res.stderr.split("unchecked=1", 1)[1].splitlines()[0])
        self.assertIn("1 unchecked", res.stdout)

    def test_every_omitted_prior_finding_is_counted(self):
        res, rec = self.recheck({"adversary": "codex", "findings": [], "rechecks": []})
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual([(f["id"], f["events"]) for f in rec["findings"]],
                         [("X-003", []), ("X-004", [])])
        line = [ln for ln in res.stderr.splitlines() if "unchecked=" in ln]
        self.assertEqual(len(line), 1, res.stderr)
        self.assertIn("unchecked=2", line[0])
        self.assertIn("X-003", line[0])
        self.assertIn("X-004", line[0])

    def test_a_full_recheck_reports_unchecked_0_and_carries_nothing(self):
        # Negative control: when Codex re-checks every prior finding, nothing is
        # carried over and the count is 0.
        res, rec = self.recheck({"adversary": "codex", "findings": [], "rechecks": [
            {"id": "X-003", "result": "resolved", "reason": "cap is there"},
            {"id": "X-004", "result": "missed", "reason": "no guard"}]})
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertTrue(all(f["events"] for f in rec["findings"]))
        self.assertIn("unchecked=0", res.stderr)
        self.assertNotIn("unchecked=1", res.stderr)
        self.assertIn("0 unchecked", res.stdout)

    def test_a_carried_over_finding_keeps_its_thread_open_on_the_pr(self):
        self.assertEqual(self.h.post(fix_round(), "round-4.json").returncode, 0)
        replies_before = len(self.h.posted("reply"))
        res, rec = self.recheck({"adversary": "codex", "findings": [], "rechecks": [
            {"id": "X-003", "result": "resolved", "reason": "cap is there"}]})
        self.assertEqual(res.returncode, 0, res.stderr)
        post = self.h.post(rec, "round-5.json")
        self.assertEqual(post.returncode, 0, post.stderr)
        self.assertEqual(len(self.h.resolves()), 1)  # X-003 only
        self.assertEqual(len(self.h.posted("reply")), replies_before + 1)  # no reply on X-004


class FixWaveScopeTests(unittest.TestCase):
    def setUp(self):
        self.h = Harness(self)
        self.out = self.h.dir / "out.json"
        self.fixed = ev("resolution", resolution="fixed", sha=SHA2)
        self.resolved = ev("recheck", by="gemini", result="resolved", text="guarded at a.py:41")
        self.missed = ev("recheck", by="gemini", result="missed")

    def scope(self, fix, *extra):
        return self.h.run("scope-prior", "--record", self.h.write(fix), "--out", self.out, *extra)

    def recheck(self, prior, checks, *extra):
        return self.h.run("recheck", "--prior", self.h.write(prior),
                          "--rechecks", self.h.write(checks, "checks.json"),
                          "--round", prior["round"] + 1, "--head-sha", SHA3, "--out", self.out, *extra)

    def second_fix_wave(self):
        # #455: Gemini verified the first fix. The next wave fixed two rejected findings.
        c004 = finding("C-004", origin="claude")
        c001, c006, c007 = [finding(fid, origin="claude", status="rejected")
                            for fid in ("C-001", "C-006", "C-007")]
        self.h.write(record([dict(c004, events=[self.fixed]), c001, c006, c007], rnd=4,
                            phase="phase2-fix", adversary="gemini"), "round-4.json")
        self.h.write(record([dict(c004, events=[self.resolved])] +
                            [dict(f, events=[self.missed]) for f in (c001, c006, c007)],
                            rnd=5, phase="phase2-recheck", adversary="gemini"), "round-5.json")
        return record([c004, dict(c006, events=[self.fixed]), dict(c007, events=[self.fixed]), c001],
                      rnd=6, phase="phase2-fix", adversary="gemini")

    def test_scope_prior_includes_only_the_two_new_fixes_in_455(self):
        fix = self.second_fix_wave()
        res = self.scope(fix, "--run-dir", self.h.dir)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(json.loads(self.out.read_text()), dict(fix, findings=fix["findings"][1:3]))
        self.assertEqual(res.stderr.splitlines(), ["pr-audit: scope=2 (C-006, C-007) out=2"])

    def test_recheck_ignores_entries_for_a_verified_fix_and_a_never_fixed_rejection(self):
        fix = self.second_fix_wave()
        for adversary, checks in (
            ("codex", {"adversary": "codex", "rechecks": [
                {"id": "C-004", "result": "missed"}, {"id": "C-001", "result": "resolved"},
                {"id": "C-006", "result": "resolved", "reason": "added guard"}]}),
            ("gemini", {"prior_status": {"C-004": "unresolved", "C-001": "resolved",
                                         "C-006": {"status": "resolved", "reason": "added guard"}}}),
        ):
            with self.subTest(adversary=adversary):
                res = self.recheck(dict(fix, adversary=adversary), checks, "--adversary", adversary,
                                   "--run-dir", self.h.dir)
                self.assertEqual(res.returncode, 0, res.stderr)
                old = json.loads(self.out.read_text())["findings"]
                self.assertEqual([f["id"] for f in old], ["C-004", "C-006", "C-007", "C-001"])
                self.assertEqual((old[0], old[3]),
                                 (carried(fix["findings"][0]), carried(fix["findings"][3])))
                self.assertEqual(old[1]["events"], [ev("recheck", by=adversary, result="resolved",
                                                      text="added guard")])
                lines = res.stderr.splitlines()
                self.assertIn("pr-audit: unchecked=1 (C-007)", lines)
                self.assertIn("pr-audit: no_reason=0", lines)
                self.assertIn("pr-audit: out_of_scope=2 (C-004, C-001)", lines)
                for fid in ("C-004", "C-001"):
                    self.assertIn(f"pr-audit: warning: {fid} is outside this fix wave's scope; "
                                  "its re-check is ignored", lines)

    def test_never_fixed_rejection_is_carried_in_the_recheck_shape_with_no_events(self):
        # Out of scope, a finding is carried like any other: the RECHECK_KEEP fields,
        # claude_confirmed and no events. A stray key such as "extra" is not copied.
        rejection = finding(status="rejected", events=[ev("verdict", verdict="refute")], extra="kept")
        fix = record([rejection], phase="phase2-fix")
        for checks in ([], [{"id": "X-001", "result": "missed"}]):
            with self.subTest(checks=checks):
                res = self.recheck(fix, {"adversary": "codex", "rechecks": checks})
                self.assertEqual(res.returncode, 0, res.stderr)
                self.assertEqual(json.loads(self.out.read_text())["findings"], [carried(rejection)])
                self.assertIn("pr-audit: unchecked=0", res.stderr.splitlines())
                self.assertNotIn("no re-check for", res.stderr)

    def test_an_earlier_unchecked_fix_is_still_owed_a_recheck(self):
        x = finding(status="rejected")
        self.h.write(record([dict(x, events=[self.fixed])], rnd=1, phase="phase2-fix"), "round-1.json")
        self.h.write(record([x], rnd=2, phase="phase2-recheck"), "round-2.json")
        fix = record([x], rnd=3, phase="phase2-fix")
        res = self.recheck(fix, {"adversary": "codex", "rechecks": []}, "--run-dir", self.h.dir)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("pr-audit: unchecked=1 (X-001)", res.stderr.splitlines())
        self.assertEqual(json.loads(self.out.read_text())["findings"][0]["events"], [])

    def test_without_history_survivors_and_current_fixes_stay_in_scope(self):
        fix = record([finding("X-002", status="rejected", events=[self.fixed]), finding("X-001"),
                      finding("X-003", status="unconfirmed")], phase="phase2-fix")
        res = self.scope(fix)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(json.loads(self.out.read_text()), dict(fix, findings=fix["findings"][:2]))

    def test_history_uses_numeric_order_and_only_earlier_numbered_records(self):
        x = finding()
        self.h.write(record([dict(x, events=[self.resolved])], rnd=10, adversary="gemini"),
                     "round-10.json")
        self.h.write(record([dict(x, events=[self.fixed])], rnd=2), "round-2.json")
        for rnd in (11, 12):
            self.h.write(record([dict(x, events=[self.missed])], rnd=rnd), f"round-{rnd}.json")
        self.h.write("not a record", "round-6-scope.json")
        fix = record([x], rnd=11, phase="phase2-fix")
        res = self.scope(fix, "--run-dir", self.h.dir)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(json.loads(self.out.read_text()), dict(fix, findings=[]))
        self.assertEqual(res.stderr.splitlines(), ["pr-audit: scope=0 () out=1"])

    def test_event_order_and_adversary_determine_verification_even_on_a_rejection(self):
        rejected = [finding(f"X-{i:03}", status="rejected") for i in range(1, 6)]
        for_round = [
            [self.fixed, self.resolved],                    # later missed in the fix record
            [self.fixed, self.resolved, self.fixed],       # fixed again after verification
            [self.fixed, dict(self.resolved, by="codex")],  # rejected status cannot verify a fix
            [self.fixed, self.missed, self.resolved],      # verified last
            [self.fixed, self.resolved],                   # fixed again in the current wave
        ]
        self.h.write(record([dict(f, events=events) for f, events in zip(rejected, for_round)],
                            rnd=1, adversary="gemini"), "round-1.json")
        fix = record([dict(rejected[0], events=[self.missed]), *rejected[1:4],
                      dict(rejected[4], events=[self.fixed, self.resolved])],
                     rnd=2, phase="phase2-fix", adversary="gemini")
        res = self.scope(fix, "--run-dir", self.h.dir)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual([f["id"] for f in json.loads(self.out.read_text())["findings"]],
                         ["X-001", "X-002", "X-003", "X-005"])

    def assert_scope_error(self, res, message):
        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertEqual(len(res.stderr.splitlines()), 1, res.stderr)
        self.assertIn(message, res.stderr)
        self.assertFalse(self.out.exists())

    def test_duplicate_history_round_exits_2(self):
        for name in ("round-3.json", "round-03.json"):
            self.h.write(record([], rnd=3), name)
        res = self.scope(fix_round(), "--run-dir", self.h.dir)
        self.assert_scope_error(res, "duplicate")
        self.assertRegex(res.stderr, r"round-0?3\.json")

    def test_mismatched_history_filename_exits_2(self):
        self.h.write(record([], rnd=7), "round-5.json")
        res = self.scope(record([], rnd=6, phase="phase2-fix"), "--run-dir", self.h.dir)
        self.assert_scope_error(res, "round-5.json")

    def test_unreadable_or_invalid_history_record_exits_2(self):
        path = self.h.dir / "round-1.json"
        path.symlink_to(self.h.dir / "missing.json")
        self.assert_scope_error(self.scope(fix_round(), "--run-dir", self.h.dir), path.name)
        path.unlink()
        for bad in ("not json", record([finding(events=[{}])])):
            with self.subTest(bad=bad):
                self.h.write(bad, path.name)
                res = self.scope(fix_round(), "--run-dir", self.h.dir)
                self.assert_scope_error(res, path.name)

    def test_missing_or_non_directory_run_dir_exits_2(self):
        for path in (self.h.dir / "missing", self.h.write({}, "file.json")):
            with self.subTest(path=path):
                res = self.recheck(fix_round(), {"adversary": "codex", "rechecks": []},
                                   "--run-dir", path)
                self.assert_scope_error(res, str(path))

    def test_scope_prior_requires_fix_phase(self):
        self.assert_scope_error(self.scope(record([], phase="phase2-recheck")), "phase2-fix")

    def test_phase2_recheck_prior_keeps_every_finding_eligible(self):
        prior = record([finding(status="rejected"), finding("X-002")], phase="phase2-recheck")
        res = self.recheck(prior, {"adversary": "codex", "rechecks": [
            {"id": "X-001", "result": "missed", "reason": "still here"}]},
            "--run-dir", self.h.dir / "unused")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(json.loads(self.out.read_text())["findings"][0]["events"],
                         [ev("recheck", by="codex", result="missed", text="still here")])
        self.assertIn("pr-audit: unchecked=1 (X-002)", res.stderr.splitlines())
        self.assertNotIn("out_of_scope=", res.stderr)

    def test_gemini_sweep_keeps_every_finding_unchecked(self):
        prior = record([finding(status="rejected"), finding("X-002")], phase="phase2-fix")
        res = self.recheck(prior, {"findings": []}, "--gemini-sweep", "--run-dir", self.h.dir / "unused")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual([f["events"] for f in json.loads(self.out.read_text())["findings"]], [[], []])
        self.assertIn("pr-audit: unchecked=2 (X-001, X-002)", res.stderr.splitlines())
        self.assertNotIn("out_of_scope=", res.stderr)


if __name__ == "__main__":
    unittest.main()
