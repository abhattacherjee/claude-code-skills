"""Unit tests for audit_record.py (pure functions, no I/O)."""
import copy
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import audit_record as ar  # noqa: E402

SHA1 = "1" * 40
SHA2 = "2" * 40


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


def record(findings=None, rnd=1, head=SHA1, prev=None, **over):
    r = {
        "schema": "audit-round/v1", "run_id": "ar-test-1", "skill": "deep-review",
        "phase": "phase2", "round": rnd, "adversary": "codex",
        "head_sha": head, "prev_head_sha": prev,
        "findings": [finding()] if findings is None else findings,
    }
    r.update(over)
    return r


class SkillValueTests(unittest.TestCase):
    """The review plugin writes `deep` and `adversarial`. Round-record files written by
    the old skills (for example a round-N.json reused with `recheck --prior`, or a
    Step 5 rerun) carry `deep-review` and `adversarial-review`, so those stay valid."""

    def test_new_and_old_skill_values_validate(self):
        for skill in ("deep", "adversarial", "deep-review", "adversarial-review"):
            ar.validate(record(skill=skill))

    def test_other_skill_values_are_rejected(self):
        for skill in ("review", "deep-reviewer", "", None):
            with self.assertRaises(ar.RecordError, msg=repr(skill)) as cm:
                ar.validate(record(skill=skill))
            self.assertIn("skill", str(cm.exception))

    def test_the_label_follows_the_value(self):
        for skill in ("deep", "adversarial", "deep-review", "adversarial-review"):
            rec = record(skill=skill)
            rows = [{"id": "X-001", "severity": "important", "origin": "codex", "outcome": "confirmed",
                     "new": True, "thread": None, "note": None}]
            body = ar.summary_bodies(rec, rows, redacted=0, failures=0)[0]
            self.assertIn("**%s · phase2 · Round 1**" % skill, body)
            md, _ = ar.markdown(rec)
            self.assertIn("## %s · phase2 · Round 1" % skill, md)


class ValidateTests(unittest.TestCase):
    def test_confirmation_is_optional_but_must_be_boolean(self):
        ar.validate(record())
        for value in (True, False):
            ar.validate(record([finding(claude_confirmed=value)]))
        for value in (0, 1, None, "true", []):
            with self.subTest(value=value), self.assertRaisesRegex(ar.RecordError, "claude_confirmed"):
                ar.validate(record([finding(claude_confirmed=value)]))

    def test_valid_record_passes(self):
        ar.validate(record())

    def test_short_head_sha_is_rejected(self):
        with self.assertRaises(ar.RecordError) as cm:
            ar.validate(record(head="abc1234"))
        self.assertIn("head_sha", str(cm.exception))

    def test_every_problem_is_listed(self):
        bad = record(findings=[finding(fid="bad", severity="huge", status="maybe")])
        del bad["phase"]
        with self.assertRaises(ar.RecordError) as cm:
            ar.validate(bad)
        msg = str(cm.exception)
        for needle in ("phase", ".id", ".severity", ".status"):
            self.assertIn(needle, msg)

    def test_duplicate_finding_ids_are_rejected(self):
        with self.assertRaises(ar.RecordError) as cm:
            ar.validate(record(findings=[finding(), finding()]))
        self.assertIn("duplicated", str(cm.exception))

    def test_event_kinds_are_checked(self):
        f = finding(events=[{"by": "claude", "kind": "shrug", "text": ""}])
        with self.assertRaises(ar.RecordError) as cm:
            ar.validate(record(findings=[f]))
        self.assertIn("findings[0].events[0].kind", str(cm.exception))

    def test_bad_finding_id_is_named_in_the_error(self):
        with self.assertRaises(ar.RecordError) as cm:
            ar.validate(record(findings=[finding(fid="BH-1")]))
        self.assertIn("'BH-1'", str(cm.exception))

    def test_fixed_without_sha_is_allowed_but_bad_sha_is_not(self):
        ok = finding(events=[{"by": "claude", "kind": "resolution", "resolution": "fixed", "text": "done"}])
        ar.validate(record(findings=[ok]))
        bad = copy.deepcopy(ok)
        bad["events"][0]["sha"] = "abc"
        with self.assertRaises(ar.RecordError):
            ar.validate(record(findings=[bad]))

    def test_phase1_ids_are_accepted(self):
        ar.validate(record(findings=[finding(fid="R-001")]))

    def test_bool_round_is_rejected(self):
        with self.assertRaises(ar.RecordError):
            ar.validate(record(rnd=True))


class MarkerTests(unittest.TestCase):
    def test_marker_round_trips(self):
        m = ar.marker("ar-test-1", "X-003", 2, 4)
        self.assertEqual(m, "<!-- audit:v1 run=ar-test-1 finding=X-003 event=2.4 -->")
        parsed = ar.parse_marker("some text\n" + m)
        self.assertEqual(parsed["run"], "ar-test-1")
        self.assertEqual(parsed["finding"], "X-003")
        self.assertEqual((parsed["round"], parsed["index"]), (2, 4))
        self.assertEqual(parsed["marker"], m)

    def test_no_marker_returns_none(self):
        self.assertIsNone(ar.parse_marker("plain comment"))
        self.assertIsNone(ar.parse_marker(None))

    def test_summary_marker_is_not_a_finding_marker(self):
        self.assertIsNone(ar.parse_marker(ar.summary_marker("ar-test-1", 2, 1)))

    def test_listed_marker_round_trips_sorted_unique_ids_and_empty_ids(self):
        run_id = "ar-test-1"
        summary = ar.summary_marker(run_id, 2, 1)
        marker = ar.listed_marker(run_id, ["X-003", "R-002", "X-003"])
        self.assertEqual(marker, "<!-- audit:v1 run=ar-test-1 listed=R-002,X-003 -->")
        self.assertEqual(ar.parse_listed(f"body\n{marker}\n\n{summary}\n\n"),
                         (run_id, {"R-002", "X-003"}))
        marker = ar.listed_marker(run_id, [])
        self.assertEqual(marker, "<!-- audit:v1 run=ar-test-1 listed= -->")
        self.assertEqual(ar.parse_listed(f"{marker}\n{summary}"), (run_id, set()))

    def test_listed_marker_requires_exact_line_and_valid_ids(self):
        summary = ar.summary_marker("ar-test-1", 2, 1)
        for marker in (ar.listed_marker("ar-test-1", ["X-001", "bad"]),
                       ar.listed_marker("ar-test-1", ["X-001", ""]),
                       " " + ar.listed_marker("ar-test-1", ["X-001"])):
            with self.subTest(marker=marker):
                self.assertIsNone(ar.parse_listed(f"{marker}\n{summary}"))


FAKE_GH = "ghp_" + "A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8"


class RedactTests(unittest.TestCase):
    def test_encoded_runs_masked_and_counted(self):
        mixed = "Ab9" * 16
        runs = [mixed, mixed + "=", mixed + "==", "a/" + mixed + "+b==",
                mixed + "_-more", "A0c" * 14, "A" * 41]
        for run in runs:
            with self.subTest(run=run):
                self.assertEqual(ar.redact("x: " + run), ("x: [REDACTED:encoded]", {"encoded": 1}))

    def test_base64_slash_rule_and_thresholds(self):
        segment = "G7z" * 10 + "xy"
        self.assertEqual(ar.redact("a/" + segment + "/" + "n" * 13)[0], "[REDACTED:encoded]")
        urlsafe = ("q_" * 12) + ("W-" * 11) + "0q"
        self.assertEqual(ar.redact(urlsafe)[0], "[REDACTED:encoded]")
        for run in ("Q7z" * 15 + "gf", "a/" + segment[:-1] + "/" + "n" * 14,
                    ("pQ/" * 20) + "5", "q" * 48 + "G", "Q" * 48 + "5"):
            with self.subTest(run=run):
                self.assertEqual(ar.redact(run), (run, {}))

    def test_ordinary_paths_identifiers_run_ids_and_sha_survive(self):
        for value in ("abcdef0123" * 4, "ar-20261129-012345",
                      "plugins/review/skills/adversarial/scripts/test_synthesize_decisions.py",
                      "src/main/java/com/example/service/UserAccountServiceV2Impl",
                      "a_long_snake_case_identifier_" * 3):
            self.assertEqual(ar.redact(value), (value, {}))

    def test_encoded_run_ids_survive_in_generated_markers_only(self):
        for run_id in ("abc0" * 16, "Mix3" * 16):
            mark = ar.marker(run_id, "X-003", 2, 0)
            body, red = ar.finalize(run_id, mark)
            self.assertEqual(body, "[REDACTED:encoded]\n" + mark)
            self.assertEqual(red["encoded"], 1)
            self.assertEqual(ar.parse_marker(body)["run"], run_id)
            summary, = ar.summary_bodies(record(run_id=run_id), [], 0, 0)
            self.assertEqual(ar.trailing_line(summary), ar.summary_marker(run_id, 1, 1))

    def test_github_token_is_redacted(self):
        text, counts = ar.redact(f"token is {FAKE_GH} here")
        self.assertNotIn(FAKE_GH, text)
        self.assertIn("[REDACTED:github-token]", text)
        self.assertEqual(counts["github-token"], 1)

    def test_token_inside_url_is_redacted(self):
        text, _ = ar.redact("https:/" + f"/x:{FAKE_GH}@github.com/o/r.git")  # split: test_self_scan
        self.assertNotIn(FAKE_GH, text)

    def test_anthropic_key_is_not_counted_as_openai(self):
        _, counts = ar.redact("sk-ant-" + "a" * 30)
        self.assertEqual(counts["anthropic-key"], 1)
        self.assertEqual(counts["openai-key"], 0)

    def test_pem_key_block_is_redacted(self):
        pk = "PRIVATE" + " KEY"
        block = f"-----BEGIN RSA {pk}-----\nMIIEow\n-----END RSA {pk}-----"
        text, counts = ar.redact(f"x\n{block}\ny")
        self.assertNotIn("MIIEow", text)
        self.assertEqual(counts["private-key"], 1)

    def test_aws_and_jwt_are_redacted(self):
        jwt = "eyJhbGciOiJIUzI1NiJ9" + ".eyJzdWIiOiIxMjM0NTYifQ.c2lnbmF0dXJlLXZhbHVl"  # split: test_self_scan
        text, counts = ar.redact(f'{"AKIA" + "ABCDEFGHIJKLMNOP"} {jwt}')
        self.assertEqual(counts["aws-key-id"], 1)
        self.assertEqual(counts["jwt"], 1)
        self.assertNotIn(jwt, text)

    def test_ordinary_text_is_untouched(self):
        text, counts = ar.redact("skip-list sk- is fine; eyJ alone too")
        self.assertEqual(text, "skip-list sk- is fine; eyJ alone too")
        self.assertEqual(sum(counts.values()), 0)


class TruncateTests(unittest.TestCase):
    def test_short_text_is_unchanged(self):
        self.assertEqual(ar.truncate("abc", 100), "abc")

    def test_long_text_is_cut_at_a_line_and_noted(self):
        text = ("line of text\n" * 1000)
        out = ar.truncate(text, 500)
        self.assertLessEqual(len(out), 500)
        self.assertIn("truncated", out)
        self.assertTrue(out.split("\n\n… truncated")[0].endswith("line of text"))

    def test_finalize_keeps_marker_and_fits(self):
        mark = ar.marker("ar-test-1", "X-001", 1, 0)
        body, _ = ar.finalize("x" * 70000, mark)
        self.assertLessEqual(len(body), ar.MAX_BODY)
        self.assertTrue(body.endswith(mark))
        self.assertIn("truncated", body)


def ev(kind, by="claude", text="because", **kw):
    e = {"by": by, "kind": kind, "text": text}
    e.update(kw)
    return e


class RenderTests(unittest.TestCase):
    def test_only_exact_claude_origin_or_confirmed_survivor_can_post(self):
        confirm = ev("verdict", verdict="confirm")
        self.assertIsNotNone(ar.postable_finding(finding(origin="claude"), False))
        for origin in ("codex", "gemini", "Claude", None, "future"):
            f = finding(origin=origin)
            if origin is None:
                del f["origin"]
            self.assertIsNone(ar.postable_finding(f, False))
            for status in ("survivor", "unconfirmed", "rejected"):
                for event in (confirm, dict(confirm, by="gemini"), dict(confirm, verdict="refute"),
                              dict(confirm, kind="counter")):
                    for carried in (True, False):
                        f.update(status=status, events=[event], claude_confirmed=carried)
                        allowed = status == "survivor" and (carried or event == confirm)
                        self.assertEqual(ar.postable_finding(f, False) is not None, allowed)

    def test_other_replaces_only_non_claude_event_text(self):
        events = [ev("verdict", by="gemini", verdict="refute"), ev("recheck", by="codex", result="missed"),
                  ev("counter", by="future"), ev("resolution", resolution="deferred")]
        f = finding(origin="claude", events=events)
        original = copy.deepcopy(f)
        rendered = ar.postable_finding(f, False)
        placeholder = "(adversary text not posted on a PR you did not write)"
        self.assertEqual(rendered["events"], [dict(e, text=placeholder) for e in events[:-1]] + events[-1:])
        self.assertEqual(ar.postable_finding(f, True), original)
        self.assertEqual(f, original)

    def test_post_mentions_in_details_summary_and_code(self):
        mentions = "@octocat x.@octocat x/@octocat @github/docs (@2) `@pytest.fixture`\n```\n@team\n```"
        f = finding(path=None, rationale=mentions)
        rec = record([f])
        mark = ar.marker(rec["run_id"], f["id"], 1, 0)
        details, _ = ar.no_thread_details(rec, [f])
        summary, = ar.summary_bodies(rec, [], 0, 0, details=mentions)
        opener, _ = ar.finalize(ar.opener_content(rec, f), mark)
        for body in (opener, details, summary):
            self.assertNotRegex(body, "@[A-Za-z0-9]")
            self.assertIn(mentions.replace("@", "@\u200b"), body)
        for body in (opener, summary):
            self.assertNotIn("\u200b", ar.trailing_line(body))
        self.assertEqual(ar.redact(mentions)[0], mentions)
        self.assertIn(mentions, ar.markdown(rec)[0])

    def test_summary_sizes_details_after_mention_neutralization(self):
        body, = ar.summary_bodies(record(), [], 0, 0, details="@x " * 5000, limit=1000)
        self.assertLessEqual(len(body), 1000)
        self.assertIn("@\u200bx", body)
        self.assertTrue(body.endswith(ar.summary_marker("ar-test-1", 1, 1)))

    def test_truncated_no_thread_details_close_before_marker(self):
        rec = record([finding(path=None, rationale="@x " * 3000)])
        details, _ = ar.no_thread_details(rec, rec["findings"])
        body, = ar.summary_bodies(rec, [], 0, 0, details=details, limit=1500)
        self.assertIn("truncated", body)
        self.assertLessEqual(len(body), 1500)
        self.assertTrue(body.endswith("</details>\n" + ar.summary_marker(rec["run_id"], 1, 1)))


    def test_summary_preserves_github_thread_urls_and_redacts_known_secrets(self):
        url = "https://github.com/" + "Project9" * 7 + "/repo/pull/1#discussion_r12"
        row = {"id": "X-001", "severity": "minor", "origin": "codex", "outcome": "confirmed",
               "new": True, "thread": url, "note": None}
        body, = ar.summary_bodies(record(), [row], 0, 0)
        self.assertIn(f"[thread]({url})", body)
        row["thread"] = url + "?token=" + FAKE_GH
        body, = ar.summary_bodies(record(), [row], 0, 0)
        self.assertNotIn(FAKE_GH, body)


    def test_opener_tags_origin_and_severity(self):
        body = ar.opener_content(record(), finding())
        self.assertTrue(body.startswith("**[Codex] [important] bug** — Retry loop"))
        self.assertIn("Round 1 · phase2 · reviewed at `1111111`", body)

    def test_event_heads(self):
        rec = record()
        cases = [
            (ev("verdict", verdict="refute"), "**[Claude] verdict: refute** — because"),
            (ev("counter", by="codex"), "**[Codex] counter** — because"),
            (ev("resolution", resolution="fixed", sha=SHA2), "**[Claude] fixed in `2222222`**"),
            (ev("resolution", resolution="fixed"), "**[Claude] fixed (not yet committed)**"),
            (ev("resolution", resolution="pushback"), "**[Claude] pushback**"),
            (ev("recheck", by="codex", result="partly"), "**[Codex] re-check: partly**"),
        ]
        for event, head in cases:
            self.assertTrue(ar.event_content(rec, event).startswith(head), head)

    def test_resolution_rules(self):
        rec = record()
        self.assertTrue(ar.should_resolve(finding(status="rejected"), rec))
        fixed = finding(events=[ev("resolution", resolution="fixed", sha=SHA2)])
        self.assertFalse(ar.should_resolve(fixed, rec))
        rechecked = finding(events=[ev("recheck", by="codex", result="resolved")])
        self.assertTrue(ar.should_resolve(rechecked, rec))
        missed = finding(events=[ev("recheck", by="codex", result="missed")])
        self.assertFalse(ar.should_resolve(missed, rec))

    def test_resolution_requires_latest_adversary_recheck(self):
        rec = record()
        rec_claude_only = record(adversary="claude-only")
        self.assertTrue(ar.should_resolve(finding(events=[ev("recheck", by="codex", result="resolved")]), rec))
        self.assertFalse(ar.should_resolve(finding(events=[ev("recheck", by="claude", result="resolved")]), rec))
        self.assertFalse(ar.should_resolve(finding(events=[ev("recheck", by="codex", result="resolved"), ev("recheck", by="codex", result="missed")]), rec))
        self.assertTrue(ar.should_resolve(finding(events=[ev("recheck", by="claude", result="resolved")]), rec_claude_only))
        self.assertFalse(ar.should_resolve(finding(events=[ev("resolution", resolution="pushback")]), rec))

    def test_outcomes(self):
        self.assertEqual(ar.outcome(finding(status="rejected")), "refuted")
        self.assertEqual(ar.outcome(finding()), "confirmed")
        self.assertEqual(ar.outcome(finding(status="unconfirmed")), "unconfirmed")
        f = finding(events=[ev("resolution", resolution="fixed"), ev("recheck", by="codex", result="resolved")])
        self.assertEqual(ar.outcome(f), "re-check: resolved")

    def test_summary_single_part(self):
        rows = [{"id": "X-001", "severity": "important", "origin": "codex", "outcome": "confirmed",
                 "new": True, "thread": "https://t/1", "note": None},
                {"id": "X-002", "severity": "minor", "origin": "codex", "outcome": "refuted",
                 "new": True, "thread": None, "note": "no path"}]
        bodies = ar.summary_bodies(record(prev=SHA2), rows, redacted=1, failures=0)
        self.assertEqual(len(bodies), 1)
        b = bodies[0]
        self.assertIn("**deep-review · phase2 · Round 1** · adversary: codex · reviewed `1111111` (previous `2222222`)", b)
        self.assertIn("2 findings: 2 new · 1 confirmed · 1 refuted", b)
        self.assertIn("| X-001 | important | codex | confirmed | [thread](https://t/1) |", b)
        self.assertIn("| X-002 | minor | codex | refuted | no thread: no path |", b)
        self.assertIn("Redacted: 1 · Posting failures: 0", b)
        self.assertTrue(b.endswith(ar.summary_marker("ar-test-1", 1, 1)))

    def test_summary_shows_the_note_next_to_a_thread_link(self):
        rows = [{"id": "X-001", "severity": "minor", "origin": "codex", "outcome": "confirmed",
                 "new": True, "thread": "https://t/1", "note": "inline rejected (422); file-level"}]
        b = ar.summary_bodies(record(), rows, 0, 0)[0]
        self.assertIn("| [thread](https://t/1) (inline rejected (422); file-level) |", b)

    def test_summary_splits_and_numbers_parts(self):
        rows = [{"id": f"X-{i:03d}", "severity": "minor", "origin": "codex", "outcome": "confirmed",
                 "new": False, "thread": f"https://github.com/o/r/pull/7#discussion_r{i}", "note": None}
                for i in range(1, 101)]
        bodies = ar.summary_bodies(record(), rows, 0, 0, limit=3000)
        self.assertGreater(len(bodies), 1)
        n = len(bodies)
        for i, b in enumerate(bodies, 1):
            self.assertLessEqual(len(b), 3000)
            self.assertIn(f"Round 1 ({i}/{n})**", b)
            self.assertTrue(b.endswith(ar.summary_marker("ar-test-1", 1, i)))
        self.assertEqual(sum(b.count("| X-") for b in bodies), 100)

    def test_pipe_in_title_does_not_break_table(self):
        rows = [{"id": "X-001", "severity": "minor", "origin": "codex", "outcome": "confirmed",
                 "new": True, "thread": None, "note": "a|b"}]
        b = ar.summary_bodies(record(), rows, 0, 0)[0]
        self.assertIn("no thread: a\\|b |", b)

    def test_summary_redacts_notes_before_sizing(self):
        rows = [{"id": "X-001", "severity": "minor", "origin": "codex", "outcome": "confirmed",
                 "new": True, "thread": None, "note": f"secret {FAKE_GH} here"}]
        limit = 3000
        bodies = ar.summary_bodies(record(), rows, 0, 0, limit=limit)
        for b in bodies:
            self.assertNotIn(FAKE_GH, b)
            self.assertLessEqual(len(b), limit)

    def test_no_room_for_details_leaves_a_note_instead_of_silent_drop(self):
        rows = [{"id": "X-001", "severity": "minor", "origin": "codex", "outcome": "confirmed",
                 "new": True, "thread": "https://t/1", "note": None}]
        details = "x" * 5000
        bodies = ar.summary_bodies(record(), rows, 0, 0, details=details, limit=450)
        b = bodies[-1]
        self.assertLessEqual(len(b), 450)
        self.assertIn(
            "Details for findings with no thread were too long to include; they are in the run dir.",
            b)
        self.assertNotIn("x" * 50, b)

    def test_no_thread_details_and_markdown(self):
        f = finding(path=None, events=[ev("verdict", verdict="confirm")])
        details, _ = ar.no_thread_details(record(findings=[f]), [f])
        self.assertIn("<details>", details)
        self.assertIn("**X-001** · **[Codex] [important] bug**", details)
        self.assertIn("> **[Claude] verdict: confirm**", details)
        md, _ = ar.markdown(record(findings=[f]))
        self.assertIn("## deep-review · phase2 · Round 1", md)
        self.assertIn(ar.opener_content(record(findings=[f]), f), md)
        self.assertNotIn("<!-- audit:v1", md)


class RoundSummaryTests(unittest.TestCase):
    def rows(self, findings):
        return [dict(id=f["id"], severity=f["severity"], origin=f["origin"],
                     outcome=ar.outcome(f), new=True, thread="https://example.com/thread", note=None)
                for f in findings]

    def test_public_details_include_titles_rationales_and_events_in_record_order(self):
        findings = [
            finding(title="First title", rationale="First rationale", events=[
                ev("verdict", verdict="confirm", text="Confirmation text"),
                ev("counter", by="codex", text="Counter text"),
            ]),
            finding("R-002", title="Second title", rationale="Second rationale", events=[
                ev("resolution", resolution="fixed", text="Resolution text"),
                ev("recheck", by="codex", result="resolved", text="Recheck text"),
            ]),
        ]
        rec = record(findings, rnd=2, prev=SHA2)
        rows = self.rows(findings)[::-1]
        body, cuts, listed = ar.round_summary(rec, rows, set(), 1, 2)
        self.assertEqual(body.splitlines()[:5], [
            ar.summary_bodies(rec, rows, 1, 2)[0].splitlines()[0],
            "2 findings: 2 new · 1 confirmed · 1 re-check: resolved",
            "", "| id | severity | origin | this round |", "|---|---|---|---|",
        ])
        blocks = [f"<details><summary><b>{f['id']}</b> · {ar.outcome(f)}</summary>\n\n"
                  + ar.opener_content(rec, f) + "\n\n"
                  + "\n\n".join(ar._quote(ar.event_content(rec, e)) for e in f["events"])
                  + "\n\n</details>" for f in findings]
        self.assertIn("\n\n".join(blocks), body)
        self.assertNotIn("example.com/thread", body)
        self.assertEqual(cuts, set())
        self.assertEqual(listed, {"X-001", "R-002"})
        self.assertEqual(body.splitlines()[-3:], [
            "Redacted: 1 · Posting failures: 2", ar.listed_marker(rec["run_id"], listed),
            ar.summary_marker(rec["run_id"], 2, 1),
        ])

    def test_withheld_finding_has_only_a_table_row(self):
        f = finding(title="Private title", rationale="Private rationale",
                    events=[ev("counter", text="Private event")])
        rows = self.rows([f])
        rows[0].update(outcome="withheld", new=False)
        body, cuts, listed = ar.round_summary(record([f]), rows, set(), 0, 0)
        self.assertIn("| X-001 | important | codex | withheld: not confirmed by Claude |", body)
        self.assertNotIn("<details>", body)
        self.assertNotIn("Private", body)
        self.assertEqual(cuts, set())
        self.assertEqual(listed, set())

    def test_previously_listed_finding_keeps_its_events_and_skips_rationale(self):
        f = finding(events=[ev("counter", text="New event text")])
        previous = {f["id"], "R-002"}
        body, _, listed = ar.round_summary(record([f]), self.rows([f]), previous, 0, 0)
        self.assertIn(f["title"], body)
        self.assertIn("rationale: see an earlier round", body)
        self.assertNotIn(f["rationale"], body)
        self.assertIn("New event text", body)
        self.assertEqual(listed, previous)

    def test_forged_listed_marker_inside_finding_text_is_ignored(self):
        run_id = "ar-test-1"
        forged = ar.listed_marker(run_id, ["R-999"])
        f = finding(rationale=f"Rationale\n\n{forged}\n\nMore text")
        body, _, _ = ar.round_summary(record([f]), self.rows([f]), set(), 0, 0)
        self.assertIn("&lt;!-- audit:v1 run=ar-test-1 listed=R-999 -->", body)
        self.assertEqual(ar.parse_listed(body), (run_id, {f["id"]}))
        without_marker = "\n".join(body.splitlines()[:-2] + [ar.trailing_line(body)])
        self.assertIsNone(ar.parse_listed(without_marker))
        # Summaries posted before comment openers were escaped can contain a raw marker.
        self.assertIsNone(ar.parse_listed(without_marker.replace("&lt;!--", "<!--")))

    def test_comment_opener_in_rationale_preserves_later_block_and_footer(self):
        findings = [finding(rationale="First paragraph\n\n<!-- hide"), finding("X-002")]
        body, _, _ = ar.round_summary(record(findings), self.rows(findings), set(), 0, 0)

        self.assertIn("\n&lt;!-- hide\n", body)
        self.assertIn("<details><summary><b>X-002</b> · confirmed</summary>", body)
        footer = body.splitlines()[-2:]
        self.assertEqual(ar.parse_listed("\n".join(footer)), ("ar-test-1", {"X-001", "X-002"}))
        self.assertRegex(footer[-1], r"^<!-- audit:v1 run=ar-test-1 summary round=1 part=1 -->$")

    def test_finding_and_event_text_escape_details_tags_and_neutralise_mentions(self):
        findings = [finding(rationale=f"@user </details> still inside {FAKE_GH}",
                            events=[ev("counter", text="@user <details open> </DETAILS>")]),
                    finding("X-002")]
        body, _, _ = ar.round_summary(record(findings), self.rows(findings), set(), 0, 0)
        self.assertEqual(body.count("</details>"), len(findings))
        self.assertIn("@\u200buser &lt;/details> still inside [REDACTED:github-token]", body)
        self.assertIn("@\u200buser &lt;details open> &lt;/DETAILS>", body)
        self.assertNotIn("@user", body)

    def test_oversize_round_cuts_longest_texts_and_keeps_every_row(self):
        first = finding(rationale="first rationale " * 170, events=[ev("counter", text="long event " * 500)])
        second = finding("X-002", rationale="second rationale " * 60)
        findings = [first, second]
        body, cuts, listed = ar.round_summary(record(findings), self.rows(findings), set(), 0, 0, limit=5000)
        self.assertLessEqual(len(body), 5000)
        self.assertEqual(cuts, {"X-001"})
        self.assertEqual(listed, {"X-002"})
        self.assertIn("\nCut to fit: X-001\n", body)
        self.assertIn(first["events"][0]["text"][:200] + "… cut; full text in the run-dir record", body)
        self.assertIn(first["rationale"], body)
        for f in findings:
            self.assertIn(f"| {f['id']} |", body)
            self.assertIn(f"<details><summary><b>{f['id']}</b>", body)
        self.assertEqual(ar.parse_listed(body), ("ar-test-1", listed))

    def test_drops_details_from_the_end_when_shortening_is_insufficient(self):
        findings = [finding(rationale="long rationale " * 100),
                    finding("X-002", rationale="another long rationale " * 100)]
        body, cuts, listed = ar.round_summary(record(findings), self.rows(findings), {"X-002"}, 0, 0, limit=900)
        self.assertLessEqual(len(body), 900)
        self.assertEqual(cuts, {"X-001", "X-002"})
        self.assertEqual(listed, {"X-002"})
        self.assertIn("<details><summary><b>X-001</b>", body)
        self.assertNotIn("<details><summary><b>X-002</b>", body)
        self.assertIn("| X-002 |", body)
        self.assertIn("\nCut to fit: X-001, X-002\n", body)

    def test_impossible_limit_raises_instead_of_losing_the_table(self):
        rec = record()
        with self.assertRaisesRegex(ValueError, "table and footer exceed"):
            ar.round_summary(rec, self.rows(rec["findings"]), set(), 0, 0, limit=1)


class TrailingLineTests(unittest.TestCase):
    def test_marker_on_last_line(self):
        mark = "<!-- audit:v1 run=ar-test-1 finding=X-001 event=1.0 -->"
        self.assertEqual(ar.trailing_line(f"a\n\n{mark}\n\n"), mark)

    def test_empty_body_returns_empty_string(self):
        self.assertEqual(ar.trailing_line(""), "")

    def test_none_body_returns_empty_string(self):
        self.assertEqual(ar.trailing_line(None), "")

    def test_body_with_only_whitespace_returns_empty_string(self):
        self.assertEqual(ar.trailing_line("  \n\n  \t"), "")


if __name__ == "__main__":
    unittest.main()
