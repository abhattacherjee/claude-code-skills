"""Exercise the re-check cap helper through its command-line interface."""

import os
from pathlib import Path
import subprocess
import sys
import unittest


SCRIPT = Path(__file__).with_name("recheck_cap.py")


class RecheckCapTests(unittest.TestCase):
    def run_script(self, *args, stdin=""):
        return subprocess.run(
            [sys.executable, SCRIPT, *args], input=stdin, text=True, capture_output=True
        )

    def assert_success(self, result, output):
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, output + "\n")
        self.assertEqual(result.stderr, "")

    def assert_invalid(self, result):
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertEqual(result.stdout, "")

    def test_parse_default(self):
        self.assert_success(self.run_script("parse"), "RECHECK_CAP=3")

    def test_parse_valid_values(self):
        for value in ("5", "1", "6"):
            with self.subTest(value=value):
                self.assert_success(self.run_script("parse", value), f"RECHECK_CAP={value}")

    def test_parse_invalid_values(self):
        values = (" 5", "05", "+5", "5.0", "5\n", "", "0", "7", "-1", "abc", "٥")
        for value in values:
            with self.subTest(value=value):
                result = self.run_script("parse", value)
                self.assert_invalid(result)
                self.assertEqual(
                    result.stderr,
                    "recheck_cap: --recheck-cap must be a whole number "
                    f"from 1 to 6 (got {value!r})\n",
                )

    def test_next_with_cap_three(self):
        for round_number, decision in (("1", "continue"), ("2", "continue"), ("3", "stop cap")):
            with self.subTest(round_number=round_number):
                self.assert_success(
                    self.run_script("next", "--round", round_number, "--cap", "3"), decision
                )

    def test_next_with_cap_five(self):
        for round_number, decision in (("3", "continue"), ("4", "continue"), ("5", "stop cap")):
            with self.subTest(round_number=round_number):
                self.assert_success(
                    self.run_script("next", "--round", round_number, "--cap", "5"), decision
                )

    def test_next_round_past_cap_stops(self):
        for round_number, cap in (("4", "3"), ("6", "5")):
            with self.subTest(round_number=round_number, cap=cap):
                self.assert_success(
                    self.run_script("next", "--round", round_number, "--cap", cap), "stop cap"
                )

    def test_next_redesign_wins(self):
        for round_number in ("2", "5"):
            with self.subTest(round_number=round_number):
                result = self.run_script(
                    "next", "--round", round_number, "--cap", "5", "--redesign-tripped"
                )
                self.assert_success(result, "stop redesign")

    def test_next_invalid_arguments(self):
        for round_number, cap in (("1", "7"), ("0", "3"), ("x", "3"), ("-x", "3")):
            with self.subTest(round_number=round_number, cap=cap):
                result = self.run_script("next", "--round", round_number, "--cap", cap)
                self.assert_invalid(result)
                self.assertTrue(result.stderr.startswith("recheck_cap:"), result.stderr)
        self.assert_invalid(self.run_script("next", "--round", "1"))
        self.assert_invalid(self.run_script("next", "--cap", "3"))

    def test_next_multi_digit_round_stops(self):
        for round_number, cap in (("10", "6"), ("12", "3")):
            with self.subTest(round_number=round_number, cap=cap):
                self.assert_success(
                    self.run_script("next", "--round", round_number, "--cap", cap), "stop cap"
                )

    def test_next_with_large_round(self):
        result = self.run_script("next", "--round", "9" * 5000, "--cap", "6")
        self.assert_success(result, "stop cap")

    def assert_reason(self, first_line, token):
        self.assert_success(self.run_script("reason", stdin=first_line), f"Unsigned reason: {token}")

    def test_reason_cap_reached(self):
        self.assert_reason("Not signed off: re-check cap reached (5 rounds)", "cap")

    def test_reason_no_cross_model_pass(self):
        self.assert_reason("Not signed off: no cross-model pass (quota)", "claude-only")

    def test_reason_redesign_needed(self):
        self.assert_reason("Not signed off: redesign needed (secret scan)", "stopped")

    def test_reason_codex_unavailable(self):
        self.assert_reason("Not signed off: Codex unavailable during the re-check (login)", "stopped")

    def test_reason_codex_refused(self):
        self.assert_reason("Not signed off: Codex refused the re-check", "stopped")

    def test_reason_recheck_stopped(self):
        self.assert_reason("Not signed off: re-check stopped (pr-audit exit 2)", "stopped")

    def test_reason_report_only(self):
        self.assert_reason("Not signed off: report only (bob's change, no code run)", "other")

    def test_reason_recheck_gave_no_reasons(self):
        self.assert_reason("Not signed off: re-check gave no reasons", "other")

    def test_reason_unknown(self):
        self.assert_reason("Not signed off: something new", "other")

    def test_reason_empty(self):
        self.assert_reason("Not signed off:", "other")

    def assert_no_reason(self, stdin):
        result = self.run_script("reason", stdin=stdin)
        self.assertEqual(result.returncode, 3, result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertEqual(result.stderr, "")

    def test_reason_signed_off(self):
        self.assert_no_reason("Signed off by Codex at abc1234")

    def test_reason_ignores_later_lines(self):
        self.assert_no_reason("Signed off by Codex\nNot signed off: re-check cap reached (3 rounds)\n")

    def test_reason_crlf(self):
        self.assert_reason("Not signed off: no cross-model pass (quota)\r\n", "claude-only")

    def test_reason_rejects_extra_arguments(self):
        self.assert_invalid(self.run_script("reason", "extra"))

    def test_missing_and_unknown_subcommands_print_usage(self):
        for args in ((), ("unknown",)):
            with self.subTest(args=args):
                result = self.run_script(*args)
                self.assert_invalid(result)
                self.assertIn("usage:", result.stderr)

    def test_help(self):
        result = self.run_script("--help")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("usage:", result.stdout)
        self.assertEqual(result.stderr, "")

    def test_script_is_executable(self):
        self.assertTrue(os.access(SCRIPT, os.X_OK))


if __name__ == "__main__":
    unittest.main()
