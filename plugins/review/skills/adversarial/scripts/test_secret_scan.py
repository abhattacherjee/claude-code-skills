"""Tests for secret_scan.py. Every fake secret is built by concatenation so the
repo's own pre-commit secret scan does not flag this file."""
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPT = HERE / "secret_scan.py"
sys.path.insert(0, str(HERE))

FAKE_AWS = "AKIA" + "EXAMPLEEXAMPLE12"
FAKE_GH = "ghp_" + "A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8"
FAKE_PAT = "github_" + "pat_" + "11ABCDEFG0123456789_abcdefghijklmnopqrstuvwxyz"
FAKE_ANT = "sk-" + "ant-" + "api03-EXAMPLEexampleEXAMPLEexample"
FAKE_OAI = "sk-" + "proj-EXAMPLEexampleEXAMPLEexample"
FAKE_SLACK = "xox" + "b-" + "123456789012-EXAMPLEexample"
FAKE_JWT = "eyJ" + "hbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N"
FAKE_GOOGLE = "AI" + "za" + "SyEXAMPLEexampleEXAMPLEexample12345"
FAKE_STRIPE = "sk" + "_live_" + "EXAMPLEexample1234"
FAKE_URL = "postgres" + "://admin:" + "hunter2pass@db.internal/app"
PROVIDER_TOKENS = {
    "gitlab-token": "glpat-" + "A" * 20,
    "npm-token": "npm_" + "a" * 36,
    "huggingface-token": "hf_" + "A" * 34,
    "pypi-token": "pypi-" + "AgEIcHlwaS5vcmc" + "_" * 50,
    "sendgrid-key": "SG." + "B" * 22 + "." + "-" * 43,
}
PASS_WORD = "pass" + "word"
D = "$"
KW_TOKEN = "tok" + "en"
KW_TOKEN_UP = "TOK" + "EN"
KW_SECRET = "sec" + "ret"
KW_API = "api_" + "key"
PEM_HEAD = "-----BEGIN RSA " + "PRIVATE" + " KEY-----"
PEM_TAIL = "-----END RSA " + "PRIVATE" + " KEY-----"

# (assignment keyword, raw value, exempt)
SHELL_VAR_CASES = (
    (KW_TOKEN_UP, D + "HOME/.strava-sync/token.json", True),
    (KW_TOKEN, D + "HOME/.x/token.json", True),
    (KW_TOKEN, D + "HOME/.config/app2/v1/data3.json", True),
    (KW_TOKEN, D + "HOME/.local/lib/python3/x86_64/f.so", True),
    (KW_TOKEN, D + "{HOME}/.config/app/token.json", True),
    (KW_TOKEN_UP, D + "{TOKEN_FILE:-" + D + "HOME/.x/token.json}", True),
    (KW_TOKEN, D + "{X:-/opt/app/key.txt}", True),
    (KW_TOKEN, D + "{X:-" + D + "token_file}", True),
    (KW_TOKEN, D + "{X:-" + D + "{Mixed9}}", True),
    (PASS_WORD, D + "{var.db_" + PASS_WORD + "}", True),
    (KW_API, D + "{API_KEY}/x/y", True),
    (KW_SECRET, D + "XDG_CONFIG_HOME/app/secret.txt", True),
    (KW_TOKEN, D + "token_file/x", True),
    (KW_TOKEN_UP, "/tmp/.preflight-token-" + D + "hash", True),
    (PASS_WORD, D + "admin-letmein-now", True),  # accepted gap: lower-case name and short path pieces
    (KW_TOKEN, D + "HOME/Tr0ubador", True),  # accepted gap: nine characters, two transitions
    (KW_TOKEN, D + "HOME/" + "a" * 23, True),  # accepted gap: 23 letters
    (KW_TOKEN, D + "HOME/" + "a" * 10 + "1_" + "b" * 23, True),  # accepted gap: short separated runs
    (KW_TOKEN, D + "HOME/" + "7" * 23, True),  # accepted gap: 23 digits
    (KW_TOKEN, D + "HOME/" + "abcdefgh/" * 7 + "abc", True),  # accepted gap: 63 letters in short pieces
    (KW_API, D + "{App.dir:+" + D + "{Base}/pre-" + D + "DIR2}", True),
    (KW_TOKEN, D + "{base}" + D + "leaf." + D + "_1", True),
    # tightening: develop skipped every value containing a dollar-brace
    (KW_TOKEN, D + "{env:X}/abc", False),
    (KW_TOKEN, D + "{VAR#prefix}/x", False),
    (KW_TOKEN, D + "{VAR:0:8}xyz", False),
    (KW_SECRET, D + "{SECRET:-ghp_" + "realtokenvalue1234}", False),
    (KW_SECRET, D + "{SECRET:-" + FAKE_GH + "}", False),
    (KW_TOKEN, D + "{X:-abc" + D + "HOME}", False),
    (KW_API, D + "{App.dir:+" + D + "{Base}/pre" + D + "MixedCase}", False),
    (KW_TOKEN, D + "{X:-" + D + "MixedCase}", False),
    (KW_TOKEN, D + "{X:-" + D + "hunter22}", False),
    (PASS_WORD, D + "{PASS" + "WORD:-hunter22}", False),
    (KW_TOKEN, D + "{X:-literal}/" + D + "HOME", False),
    (PASS_WORD, D + "(pass)abcd" + "1234efgh", False),
    (KW_TOKEN, D + "HOME/x;sk-live-" + "abc123def456ghi789", False),
    (KW_TOKEN, D + "HOME/abcd1234" + "efgh5678", False),
    (KW_TOKEN, D + "HOME/" + "a" * 26, False),
    (KW_TOKEN, D + "HOME/" + "a" * 11 + "1", False),
    (KW_TOKEN, D + "HOME/" + "7" * 24, False),
    (KW_TOKEN, D + "HOME/Tr0ub4dor", False),
    (KW_TOKEN, D + "ARCH2X6/file", False),  # three transitions in the variable name alone
    (KW_TOKEN, "k9f8a7d6s5/a4b3c2d1e0/f9g8h7i6j5/" + D + "X", False),
    (KW_TOKEN, D + "k9f8_a7d6_s5a4_b3c2_d1e0_f9g8", False),
    (KW_TOKEN, "ab12/cd34/ef56/gh78/" + D + "X", False),
    (KW_TOKEN, D + "HOME/" + "/".join(["abcdefgh"] * 8), False),
    (KW_TOKEN, D + "HOME/" + "abcdefgh/" * 7 + "abcd", False),  # exactly 64 including HOME
    # A known token format, even though each alphanumeric run passes the length checks.
    (KW_TOKEN, D + "HOME/" + PROVIDER_TOKENS["gitlab-token"], False),
    (PASS_WORD, D + "uperSecret" + "123", False),
    (PASS_WORD, D + "hunter22", False),
    (PASS_WORD, D + "Welcome" + "2024", False),
    (PASS_WORD, D + "apr1" + D + "saltsalt" + D + "Xy7" + "Q" * 19, False),
    (PASS_WORD, D + "argon2id" + D + "v=19" + D + "m=65536,t=3,p=4"
     + D + "c2FsdA" + D + "aGFzaA" + "1" * 10, False),
    (PASS_WORD, D + "y" + D + "j9T" + D + "saltsalt" + D + "hash" + "AB12" * 5, False),
    (PASS_WORD, D + "2b" + D + "12" + D + "R9h/cIPz0gi.URNNX3kh2O"
     + "PST9/PgBkqquzi.Ss7KIUgO2t0jWMUW", False),
    (PASS_WORD, D + "6" + D + "saltsalt" + D + "hashhash" + "x1" * 6, False),
    (PASS_WORD, D + "pbkdf2-sha256" + D + "29000" + D + "salt", False),
    (PASS_WORD, "Hunter2" + "Hunter2xyz", False),
    (KW_TOKEN, FAKE_GH, False),
)


def diff(path, *added, start=1):
    body = "".join("+%s\n" % line for line in added)
    return ("diff --git a/%s b/%s\nnew file mode 100644\nindex 0000000..1111111\n--- /dev/null\n"
            "+++ b/%s\n@@ -0,0 +%d,%d @@\n%s" % (path, path, path, start, len(added), body))


class Base(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp(prefix="secret-scan-test-"))
        self.addCleanup(shutil.rmtree, str(self.dir), True)

    def put(self, name, text):
        path = self.dir / name
        path.write_text(text, encoding="utf-8")
        return str(path)

    def run_scan(self, *args):
        return subprocess.run([sys.executable, str(SCRIPT)] + [str(a) for a in args],
                              capture_output=True, text=True, timeout=30,
                              env=dict(os.environ, PYTHONDONTWRITEBYTECODE="1"))


class ExitCodeTests(Base):
    def test_clean_diff_exits_0_and_prints_nothing(self):
        res = self.run_scan(self.put("c.diff", diff("src/a.py", "x = 1", "print(x)")))
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(res.stdout, "")

    def test_a_match_exits_4(self):
        res = self.run_scan(self.put("d.diff", diff("src/a.py", "key = '%s'" % FAKE_AWS)))
        self.assertEqual(res.returncode, 4)

    def test_no_files_is_a_usage_error(self):
        self.assertEqual(self.run_scan().returncode, 2)

    def test_a_missing_file_fails_closed(self):
        res = self.run_scan(self.dir / "nope.diff")
        self.assertEqual(res.returncode, 2)
        self.assertIn("nope.diff", res.stderr)

    def test_a_directory_fails_closed(self):
        self.assertEqual(self.run_scan(self.dir).returncode, 2)

    @unittest.skipIf(os.geteuid() == 0, "root reads any file")
    def test_an_unreadable_file_fails_closed_even_next_to_a_clean_one(self):
        clean = self.put("clean.diff", diff("a.py", "x"))
        locked = self.put("locked.diff", diff("a.py", "y"))
        os.chmod(locked, 0)
        self.addCleanup(os.chmod, locked, 0o600)
        self.assertEqual(self.run_scan(clean, locked).returncode, 2)

    def test_help_exits_0(self):
        res = self.run_scan("--help")
        self.assertEqual(res.returncode, 0)
        self.assertIn("Exit codes", res.stdout)


class PatternTests(Base):
    CASES = [("aws-key-id", FAKE_AWS), ("github-token", FAKE_GH), ("github-token", FAKE_PAT),
             ("anthropic-key", FAKE_ANT), ("openai-key", FAKE_OAI), ("slack-token", FAKE_SLACK),
             ("jwt", FAKE_JWT), ("private-key", PEM_HEAD), ("google-api-key", FAKE_GOOGLE),
             ("stripe-key", FAKE_STRIPE), ("url-credentials", FAKE_URL)]

    def test_each_pattern_is_found_and_named_without_its_value(self):
        for name, value in self.CASES:
            with self.subTest(name=name):
                res = self.run_scan(self.put("p.diff", diff("src/conf.py", "a = 1", "v = '%s'" % value)))
                self.assertEqual(res.returncode, 4, res.stdout + res.stderr)
                self.assertIn("src/conf.py:2 %s" % name, res.stdout)
                self.assertNotIn(value, res.stdout + res.stderr)

    def test_new_provider_tokens_and_near_misses(self):
        import audit_record
        for name, token in PROVIDER_TOKENS.items():
            with self.subTest(name=name):
                res = self.run_scan(self.put("tokens.diff", diff("tokens", token, token[:-1], "x" + token)))
                self.assertEqual(res.returncode, 4)
                self.assertEqual(res.stdout.splitlines(), ["tokens:1 " + name])
                self.assertEqual(audit_record.redact(token)[0], "[REDACTED:%s]" % name)

    def test_placeholder_words_need_alphanumeric_boundaries(self):
        for word in ("test", "sample", "mock", "fake", "stub", "dummy"):
            for value, code in (("X" + word + "9abcdefgh", 4), (word + "_value_123", 0),
                                (word + "-token", 0), ("a." + word + "/abcdef", 0)):
                with self.subTest(value=value):
                    res = self.run_scan(self.put("config", PASS_WORD + ' = "' + value + '"'))
                    self.assertEqual(res.returncode, code, res.stdout)

    def test_a_quoted_or_env_style_secret_assignment_is_found(self):
        # Split so this file passes its own scan (test_self_scan.py).
        for line in (PASS_WORD + ' = "Hunter2Hunter2"', '"' + KW_API + '": "k9f8a7d6s5a4"',
                     "DB_%s=s3cr3tP4ssw0rd" % PASS_WORD.upper(), "export GITHUB_" + "TOKEN=abcd1234efgh5678"):
            with self.subTest(line=line):
                res = self.run_scan(self.put("g.diff", diff("conf/app.cfg", line)))
                self.assertIn("conf/app.cfg:1 secret-assignment", res.stdout)
                self.assertEqual(res.returncode, 4)

    def test_code_and_placeholders_are_not_secret_assignments(self):
        for line in ("tokens = _tokenize(cleaned)", "%s = os.environ['DB_PASS']" % PASS_WORD,
                     KW_TOKEN + ' = "CANARY-SKILL-"', '"' + KW_TOKEN + '": "ya29.fake-oauth-token"',
                     KW_API.upper() + '="stub-value"', "API_KEY=${API_KEY}", PASS_WORD + ' = "changeme"',
                     "API_KEY=<your-key>", KW_SECRET + ' = "short"', "_DISTINCTIVE_TOKEN_RE = re.compile("):
            with self.subTest(line=line):
                res = self.run_scan(self.put("c.diff", diff("conf/app.py", line)))
                self.assertEqual(res.returncode, 0, res.stdout)

    def test_the_assignment_rule_is_scan_only(self):
        import audit_record
        text = PASS_WORD + ' = "Hunter2Hunter2"'
        self.assertEqual(audit_record.redact(text)[0], text)

    def test_a_pem_block_is_reported_at_its_first_line(self):
        res = self.run_scan(self.put("k.diff", diff("k.txt", "x", PEM_HEAD, "MIIEexample", PEM_TAIL)))
        self.assertEqual(res.stdout.strip().splitlines(), ["k.txt:2 private-key"])

    def test_kebab_case_words_ending_in_sk_are_not_openai_keys(self):
        # Split so the repo's pre-commit scan, which has this false positive, passes.
        text = diff("a.md", "see ta" + "sk-" + "a" * 30, "ri" + "sk-" + "assessment-for-the-new-module-today")
        res = self.run_scan(self.put("k.diff", text))
        self.assertEqual(res.returncode, 0, res.stdout)

    def test_a_key_after_equals_or_a_quote_is_still_found(self):
        for line in ("OPENAI_API_KEY=" + FAKE_OAI, 'k="%s"' % FAKE_OAI, "Bearer " + FAKE_OAI):
            with self.subTest(line=line):
                res = self.run_scan(self.put("e.diff", diff("a.sh", line)))
                self.assertIn("a.sh:1 openai-key", res.stdout)


class ShellVarTests(Base):
    def test_shell_var_value(self):
        import secret_scan
        for _, value, exempt in SHELL_VAR_CASES:
            with self.subTest(value=value):
                self.assertEqual(secret_scan.shell_var_value(value), exempt)

    def test_quoted_assignments(self):
        for keyword, value, exempt in SHELL_VAR_CASES:
            with self.subTest(keyword=keyword, value=value):
                line = keyword + '="' + value + '"'
                res = self.run_scan(self.put("v.diff", diff("conf.sh", line)))
                self.assertEqual(res.returncode, 0 if exempt else 4, res.stderr)
                if exempt:
                    self.assertEqual(res.stdout, "")
                else:
                    self.assertIn("conf.sh:1 secret-assignment", res.stdout.splitlines())

    def test_parameter_operators_allow_an_empty_word(self):
        import secret_scan
        for op in (":-", "-", ":=", "=", ":?", "?", ":+", "+"):
            with self.subTest(op=op):
                self.assertTrue(secret_scan.shell_var_value(D + "{Mixed.name" + op + "}"))

    def test_incomplete_or_unexpected_tokens(self):
        import secret_scan
        for value in ("", "/a/path", D, D + "HOME/" + D, D + "{HOME", D + "{HOME:-word",
                      D + "{1NAME}", D + "{a..b}", D + "{HOME:" + D + "dir}", D + "{HOME:-" + D + "{a.b}}",
                      D + "{HOME:-" + D + "{a:-b}}", D + "{HOME:-" + D + "(pwd)}", D + "{HOME:-~}",
                      "prefix" + D + "HOME", "prefix_" + D + "HOME", D + "HOME/" + D + "MiXeD"):
            with self.subTest(value=value):
                self.assertFalse(secret_scan.shell_var_value(value))

    def test_only_path_characters_outside_references(self):
        import secret_scan
        for char in "{}:=+?;(),@%#!*^&\\|~'\" \né９":
            with self.subTest(char=char):
                self.assertFalse(secret_scan.shell_var_value(D + "HOME/" + char + "tail"))

    def test_env_rule_never_matches_a_dollar_value(self):
        # This pins the env rule's value class (no dollar sign), independently of shell_var_value.
        line = KW_TOKEN_UP + "=" + D + "HOME/.x/token.json"
        res = self.run_scan(self.put("env.diff", diff("conf.sh", line)))
        self.assertEqual((res.returncode, res.stdout), (0, ""), res.stderr)


class LineMappingTests(Base):
    def test_line_numbers_follow_the_hunk_header(self):
        text = ("diff --git a/src/b.py b/src/b.py\nindex 1..2 100644\n--- a/src/b.py\n+++ b/src/b.py\n"
                "@@ -10,3 +40,4 @@ def f():\n ctx\n-old\n+new\n+t = '%s'\n ctx2\n" % FAKE_GH)
        res = self.run_scan(self.put("m.diff", text))
        self.assertEqual(res.stdout.strip(), "src/b.py:42 github-token")

    def test_a_removed_line_reports_the_old_path_and_line(self):
        text = ("diff --git a/old.py b/old.py\nindex 1..2 100644\n--- a/old.py\n+++ b/old.py\n"
                "@@ -5,2 +5,1 @@\n-t = '%s'\n ctx\n" % FAKE_AWS)
        res = self.run_scan(self.put("r.diff", text))
        self.assertEqual(res.stdout.strip(), "old.py:5 aws-key-id (removed line)")

    def test_a_hunk_line_that_looks_like_a_header_stays_in_its_file(self):
        # "-- x" removed shows as "--- x"; "++ y" added shows as "+++ y". Hunk counts,
        # not prefixes, decide where the hunk ends.
        text = ("diff --git a/doc.md b/doc.md\nindex 1..2 100644\n--- a/doc.md\n+++ b/doc.md\n"
                "@@ -1,1 +1,2 @@\n--- x\n+++ y\n+t = '%s'\n" % FAKE_AWS)
        res = self.run_scan(self.put("h.diff", text))
        self.assertEqual(res.stdout.strip(), "doc.md:2 aws-key-id")

    def test_text_outside_any_diff_reports_the_input_file_and_line(self):
        path = self.put("findings.json", '{\n "rationale": "token %s"\n}\n' % FAKE_GH)
        res = self.run_scan(path)
        self.assertEqual(res.stdout.strip(), "%s:2 github-token" % path)

    def test_two_files_in_one_diff(self):
        text = diff("a.py", "x") + diff("b/c.py", "y", "z = '%s'" % FAKE_SLACK)
        res = self.run_scan(self.put("two.diff", text))
        self.assertEqual(res.stdout.strip(), "b/c.py:2 slack-token")

    def test_a_quoted_path_is_unquoted(self):
        text = ('diff --git "a/sp ace.py" "b/sp ace.py"\nnew file mode 100644\n--- /dev/null\n'
                '+++ "b/sp ace.py"\n@@ -0,0 +1,1 @@\n+k = \'%s\'\n' % FAKE_AWS)
        res = self.run_scan(self.put("q.diff", text))
        self.assertEqual(res.stdout.strip(), "sp ace.py:1 aws-key-id")


class SecretFileNameTests(Base):
    def test_each_secret_looking_name_is_flagged(self):
        for path in (".env", "app/.env.production", "certs/server.pem", "tls.key", ".ssh/id_rsa",
                     "id_ed25519.pub", "credentials", "aws/credentials", "my-credentials.json",
                     "aws-credentials.json", "my credentials.txt", "credentials.db",
                     "gcp-credentials.yaml", "service.credentials", "prod-credentials.properties",
                     "credentials_test.go", "golden/.env.stdout", "id_rsa.stderr",
                     ".env.exit", "store.p12",
                     "store.pfx", "App/.ENV", "prod.env", ".envrc", ".ssh/id_ecdsa", "id_dsa",
                     ".netrc", ".npmrc", ".pypirc", ".pgpass"):
            with self.subTest(path=path):
                res = self.run_scan(self.put("n.diff", diff(path, "harmless")))
                self.assertEqual(res.returncode, 4, path)
                self.assertIn("%s:0 secret-file-name" % path, res.stdout)

    def test_ordinary_names_are_not_flagged(self):
        for path in ("src/env.py", "keys.md", "docs/environment.md", "monkey.py",
                     "fixtures/extra-no-credentials.exit", "extra-no-credentials.stderr",
                     "extra-no-credentials.stdout", "aws-credentials.json.stdout"):
            with self.subTest(path=path):
                self.assertEqual(self.run_scan(self.put("o.diff", diff(path, "x"))).returncode, 0)

    def test_a_fixture_output_file_is_still_scanned_by_content(self):
        # The fixture-output exemption covers the name only: a key inside is still found.
        res = self.run_scan(self.put("fx.diff", diff("extra-no-credentials.stderr",
                                                     "k = '%s'" % FAKE_AWS)))
        self.assertEqual(res.returncode, 4)
        self.assertEqual(res.stdout.strip().splitlines(),
                         ["extra-no-credentials.stderr:1 aws-key-id"])

    def test_a_deleted_secret_file_is_flagged(self):
        text = ("diff --git a/.env b/.env\ndeleted file mode 100644\nindex 1..0\n--- a/.env\n"
                "+++ /dev/null\n@@ -1 +0,0 @@\n-A=1\n")
        res = self.run_scan(self.put("del.diff", text))
        self.assertIn(".env:0 secret-file-name", res.stdout)

    def test_a_binary_secret_file_is_flagged(self):
        text = ("diff --git a/store.p12 b/store.p12\nnew file mode 100644\nindex 0..1\n"
                "Binary files /dev/null and b/store.p12 differ\n")
        res = self.run_scan(self.put("bin.diff", text))
        self.assertIn("store.p12:0 secret-file-name", res.stdout)

    def test_an_unquoted_path_with_spaces_is_flagged(self):
        # Exactly what git 2.x prints: no quotes for a space, a tab after the +++ name.
        text = ("diff --git a/my credentials.txt b/my credentials.txt\nnew file mode 100644\n"
                "index 0000000..b68fde2\n--- /dev/null\n+++ b/my credentials.txt\t\n@@ -0,0 +1 @@\n"
                "+k = '%s'\n" % FAKE_AWS)
        res = self.run_scan(self.put("sp.diff", text))
        self.assertEqual(res.stdout.strip().splitlines(),
                         ["my credentials.txt:0 secret-file-name", "my credentials.txt:1 aws-key-id"])

    def test_new_side_paths_handle_spaces_and_deletions(self):
        import secret_scan
        text = ("diff --git a/sp ace.py b/sp ace.py\nindex 1..2 100644\n--- a/sp ace.py\t\n"
                "+++ b/sp ace.py\t\n@@ -1 +1 @@\n-a\n+b\n"
                "diff --git a/x b/y.py b/x b/y.py\ndeleted file mode 100644\n--- a/x b/y.py\t\n"
                "+++ /dev/null\n@@ -1 +0,0 @@\n-a\n")
        self.assertEqual(secret_scan.new_side_paths(text), {"sp ace.py"})

    def test_a_rename_onto_a_secret_name_is_flagged(self):
        text = ("diff --git a/notes.txt b/.env\nsimilarity index 100%\nrename from notes.txt\n"
                "rename to .env\n")
        res = self.run_scan(self.put("ren.diff", text))
        self.assertIn(".env:0 secret-file-name", res.stdout)

    def test_a_colored_diff_still_finds_names_and_lines(self):
        # What `git diff` writes with color.ui=always in the user's config.
        text = ("\x1b[1mdiff --git a/.env b/.env\x1b[m\n\x1b[1mindex 1..2 100644\x1b[m\n"
                "\x1b[1m--- a/.env\x1b[m\n\x1b[1m+++ b/.env\x1b[m\n\x1b[36m@@ -1 +1,2 @@\x1b[m\n"
                " A=1\n\x1b[32m+K=%s\x1b[m\n" % FAKE_AWS)
        res = self.run_scan(self.put("color.diff", text))
        self.assertEqual(res.stdout.strip().splitlines(), [".env:0 secret-file-name", ".env:2 aws-key-id"])

    def test_a_path_with_control_characters_is_printed_escaped(self):
        # A newline in a path could forge or hide a hit line; a tab or ESC could hide text.
        text = ('diff --git "a/x\\nfake.py:9 aws-key-id\\tb.pem" "b/x\\nfake.py:9 aws-key-id\\tb.pem"\n'
                'new file mode 100644\n--- /dev/null\n+++ "b/x\\nfake.py:9 aws-key-id\\tb.pem"\n'
                '@@ -0,0 +1 @@\n+x\n')
        res = self.run_scan(self.put("ctl.diff", text))
        self.assertEqual(res.returncode, 4)
        self.assertEqual(res.stdout.splitlines(), ["x\\nfake.py:9 aws-key-id\\tb.pem:0 secret-file-name"])

    def test_the_name_list_matches_detect_mode(self):
        import secret_scan
        src = (HERE / "detect-mode.sh").read_text(encoding="utf-8")
        line = re.search(r"^SECRET_NAME_GLOBS=\((.*)\)$", src, re.M).group(1)
        self.assertEqual(list(secret_scan.SECRET_NAME_GLOBS), re.findall(r"'([^']*)'", line))


class JsonEscapeTests(Base):
    """A key written with JSON escapes is the same key once a reader decodes it."""
    ESCAPED = ["\\u0041KIA" + "EXAMPLEEXAMPLE12", "AKIA" + "\\u0045XAMPLEEXAMPLE12"]

    def test_an_escaped_key_in_a_json_string_is_found(self):
        for value in self.ESCAPED:
            with self.subTest(value=value):
                path = self.put("f.json", '{"findings":[{"id":"C-001","rationale":"key %s"}]}' % value)
                res = self.run_scan(path)
                self.assertEqual(res.returncode, 4, res.stdout)
                self.assertIn("aws-key-id", res.stdout)

    def test_an_escaped_key_in_a_json_key_is_found(self):
        path = self.put("k.json", '{"\\u0041KIA%s": 1}' % "EXAMPLEEXAMPLE12")
        self.assertEqual(self.run_scan(path).returncode, 4)

    def test_clean_json_stays_clean(self):
        path = self.put("c.json", '{"findings":[{"id":"C-001","rationale":"caf\\u00e9 \\u0040scope"}]}')
        self.assertEqual(self.run_scan(path).returncode, 0)


class StrictJsonTests(unittest.TestCase):
    """The review scripts parse findings with this, refuse what it rejects, and send
    a re-serialized copy, so the text scanned is the text sent."""

    def test_valid_json_loads(self):
        import secret_scan
        self.assertEqual(secret_scan.load_strict_json('{"a": [1, "\\u0041"]}'), {"a": [1, "A"]})

    def test_rejects_what_json_loads_would_quietly_accept_or_drop(self):
        import secret_scan
        for text in ('{"k": "first", "k": "second"}', '{"a": NaN}', '[Infinity]', '[-Infinity]',
                     '{"a": 1,}', 'not json', '', '[1e999]'):
            with self.subTest(text=text):
                with self.assertRaises(ValueError):
                    secret_scan.load_strict_json(text)

    def test_reserialized_text_has_no_escapes_for_a_secret_to_hide_in(self):
        import secret_scan
        value = secret_scan.load_strict_json('{"r": "\\u0041KIA%s caf\\u00e9"}' % "EXAMPLEEXAMPLE12")
        text = secret_scan.dump_json(value)
        self.assertNotIn("\\u", text)
        self.assertEqual(secret_scan.scan_text(text, "x")[0].rsplit(" ", 1)[1], "aws-key-id")


class LinearTimeTests(unittest.TestCase):
    """A diff can hold one multi-MB line (minified code). Every pattern must scan it
    in linear time. Each case runs in its own process with a timeout, so a
    quadratic pattern fails here in seconds instead of hanging for hours."""
    SIZE = 2 * 1024 * 1024
    LIMIT = 5  # seconds; a linear scan of 2 MB takes well under 1 s
    PK = "PRIVATE" + " KEY"
    # name -> (unit repeated to SIZE, prefix); each is a near-match for one pattern
    CASES = {
        "assignment quoted": ("token:", ""),
        "assignment quoted, open value": ("a", "token='"),
        "assignment env name": ("PASSWORD_", ""),
        "assignment env value": ("a", "API_KEY="),
        "jwt run": ("eyJ", ""),
        "jwt segments": ("eyJ" + "a" * 8 + ".", ""),
        "url dots": ("a.", ""),
        "url schemes": ("a://b:", ""),
        "url long user": ("a", "x://"),
        "private-key header": ("A ", "-----BEGIN "),
        "private-key lines": ("-----BEGIN RSA " + "PRIVATE" + " KEY-----\n", ""),
        **{name: (token[:-1] + "!", "") for name, token in PROVIDER_TOKENS.items()},
        "github": ("ghp_" + "a" * 35 + "_", ""),
        "github pat": ("github_" + "pat_", ""),
        "aws": ("AKIA", ""),
        "anthropic": ("sk-" + "ant-", ""),
        "openai": ("sk-", ""),
        "slack": ("xox" + "b-", ""),
        "google": ("AI" + "za", ""),
        "stripe": ("sk" + "_live_", ""),
    }

    def test_every_pattern_scans_a_2_mb_near_match_line_in_linear_time(self):
        code = ("import sys; sys.path.insert(0, sys.argv[1]); import secret_scan as s; "
                "unit, prefix = sys.argv[2], sys.argv[3]; n = int(sys.argv[4]); "
                "line = prefix + unit * (n // len(unit)); "
                "s.scan_text('diff --git a/m.js b/m.js\\n--- a/m.js\\n+++ b/m.js\\n@@ -1 +1 @@\\n+' + line + '\\n', 'x'); "
                "s.scan_strings([line], 'y')")
        for name, (unit, prefix) in self.CASES.items():
            with self.subTest(case=name):
                try:
                    subprocess.run([sys.executable, "-c", code, str(HERE), unit, prefix, str(self.SIZE)],
                                   check=True, timeout=self.LIMIT, capture_output=True)
                except subprocess.TimeoutExpired:
                    self.fail("%s: scanning a 2 MB line took over %d s" % (name, self.LIMIT))

    def test_encoded_callbacks_scan_a_2_mb_line(self):
        code = ("import sys; sys.path.insert(0, sys.argv[1]); import audit_record as a; "
                "unit = sys.argv[2]; line = unit * (int(sys.argv[3]) // len(unit)); "
                "a.redact(line)")
        for unit in ("q1Z", "a", "m/", "q1Z_", "Xy+8/"):
            with self.subTest(unit=unit):
                subprocess.run([sys.executable, "-c", code, str(HERE), unit, str(self.SIZE)],
                               check=True, timeout=self.LIMIT)

    def test_the_env_rule_still_needs_a_secret_word_in_the_name(self):
        import secret_scan
        names = [n for _, n in secret_scan.find_secrets("+DB_" + "PASS" + "WORD=s3cr3tP4ssw0rd\n")]
        self.assertEqual(names, ["secret-assignment"])
        self.assertEqual(secret_scan.find_secrets("+LOG_LEVEL=verbose-and-more\n"), [])

    def test_a_jwt_or_url_inside_a_longer_word_still_matches_where_it_starts(self):
        import secret_scan
        jwt = "eyJ" + "hbGciOiJIUzI1NiJ9" + ".eyJzdWIiOiIxMjM0NTYifQ.c2lnbmF0dXJlLXZhbHVl"
        for text in ("Bearer " + jwt, "t=" + jwt, '"%s"' % jwt):
            self.assertIn("jwt", [n for _, n in secret_scan.find_secrets(text)])
        url = "post" + "gres://admin:" + "hunter2pass@db/x"
        for text in ("DATABASE_URL=" + url, "(" + url + ")", url):
            self.assertIn("url-credentials", [n for _, n in secret_scan.find_secrets(text)])


class RenamePathTests(Base):
    def test_a_quoted_rename_into_a_b_directory_keeps_its_path(self):
        import secret_scan
        repo = self.dir / "repo"
        subprocess.run(["git", "init", "-q", str(repo)], check=True)
        (repo / "old.py").write_text("x = 1\n" * 20)
        g = ["git", "-C", str(repo), "-c", "user.email=t@example.com", "-c", "user.name=t"]
        subprocess.run(g + ["add", "-A"], check=True)
        subprocess.run(g + ["commit", "-q", "-m", "i"], check=True)
        (repo / "b").mkdir()
        subprocess.run(g + ["mv", "old.py", "b/caf\u00e9.py"], check=True)
        diff = subprocess.run(g + ["-c", "core.quotePath=true", "diff", "--cached", "-M", "--no-color"],
                              capture_output=True, check=True).stdout.decode()
        self.assertIn('rename to "b/caf', diff)
        self.assertEqual(secret_scan.new_side_paths(diff), {"b/caf\u00e9.py"})

    def test_an_unquoted_rename_into_an_a_directory_keeps_its_path(self):
        import secret_scan
        text = ("diff --git a/old.py b/a/new.py\nsimilarity index 100%\nrename from old.py\n"
                "rename to a/new.py\n")
        self.assertEqual(secret_scan.new_side_paths(text), {"a/new.py"})


class UnescapeAtTests(Base):
    def test_unescape_at_restores_hunk_tracking(self):
        # gemini-review.sh writes every @ as \@, so hunk headers read \@\@. An added
        # line "++ .env" shows as "+++ .env" and must not read as a file header.
        text = ("<diff-0>\ndiff --git a/README.md b/README.md\nindex 1..2 100644\n--- a/README.md\n"
                "+++ b/README.md\n\\@\\@ -1 +1,2 \\@\\@\n x\n+++ .env\n</diff-0>\n")
        path = self.put("assembled.txt", text)
        self.assertEqual(self.run_scan("--unescape-at", path).returncode, 0)
        self.assertEqual(self.run_scan("--unescape-at", self.put("a2.txt", text.replace("README.md", ".env"))
                                       ).returncode, 4)


def diff_header(escaped):
    """A diff entry for one path written C-quoted, as git writes it, with a one-line hunk."""
    return ('diff --git "a/%s" "b/%s"\nnew file mode 100644\n--- /dev/null\n+++ "b/%s"\n@@ -0,0 +1 @@\n+x\n'
            % (escaped, escaped, escaped))


class ListFilesTests(Base):
    def test_a_spoofed_header_inside_a_hunk_is_not_a_path(self):
        text = ("diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1,1 +1,3 @@\n ctx\n"
                "+++ b/evil\n+diff --git a/z b/z\n")
        res = self.run_scan("--list-files", self.put("spoof.diff", text))
        self.assertEqual((res.returncode, res.stdout), (0, "x\n"), res.stderr)

    def test_a_quoted_path_is_decoded(self):
        text = ('diff --git "a/q\\303\\251" "b/q\\303\\251"\n--- "a/q\\303\\251"\n+++ "b/q\\303\\251"\n'
                "@@ -1 +1 @@\n-a\n+b\n")
        res = self.run_scan("--list-files", self.put("quoted.diff", text))
        self.assertEqual((res.returncode, res.stdout), (0, "q\u00e9\n"), res.stderr)

    def test_a_deletion_lists_the_old_path_and_each_file_once(self):
        text = ("diff --git a/gone b/gone\ndeleted file mode 100644\n--- a/gone\n+++ /dev/null\n"
                "@@ -1,1 +0,0 @@\n-x\n" + diff("src/new.py", "y = 1"))
        res = self.run_scan("--list-files", self.put("del.diff", text))
        self.assertEqual((res.returncode, res.stdout), (0, "gone\nsrc/new.py\n"), res.stderr)

    def list_files(self, name, text):
        res = self.run_scan("--list-files", self.put(name, text))
        self.assertEqual(res.returncode, 0, res.stderr)
        return res.stdout

    def test_a_printable_path_with_a_backslash_is_listed_as_written(self):
        # The header quotes the backslash as two; the list holds the real path so a reader can open it.
        text = diff_header("dir\\\\file.txt")
        self.assertEqual(self.list_files("bs.diff", text), "dir\\file.txt\n")

    def test_a_path_with_a_newline_is_refused_with_exit_3(self):
        # Escaped it would read like a backslash-n path, and neither is a file a reviewer can open.
        # ok.py comes first, so a scanner that prints as it checks would leave it on stdout.
        res = self.run_scan("--list-files", self.put("nl.diff", diff("ok.py", "x") + diff_header("a\\nb")))
        self.assertEqual((res.returncode, res.stdout), (3, ""), res.stderr)
        self.assertIn("a changed file name has a non-printable character: a\\nb; refusing to list files", res.stderr)

    def test_the_refusal_masks_a_key_in_the_file_name(self):
        key = "AKIA" + "ABCDEFGHIJKLMNOP"
        res = self.run_scan("--list-files", self.put("key.diff", diff_header("x\\n" + key + "\\nx.txt")))
        self.assertEqual((res.returncode, res.stdout), (3, ""), res.stderr)
        self.assertNotIn(key, res.stderr)
        self.assertIn("REDACTED", res.stderr)

    def test_a_name_with_a_byte_that_is_not_utf8_is_refused(self):
        # unquote() turns \377 into U+FFFD, which prints and could match a real U+FFFD name.
        res = self.run_scan("--list-files", self.put("ff.diff", diff("ok.py", "x") + diff_header("f\\377.txt")))
        self.assertEqual((res.returncode, res.stdout), (3, ""), res.stderr)

    def test_a_backslash_path_and_a_normal_path_are_listed_as_written(self):
        text = diff_header("dir\\\\file.txt") + diff("ok.py", "x")
        res = self.run_scan("--list-files", self.put("both.diff", text))
        self.assertEqual((res.returncode, res.stdout), (0, "dir\\file.txt\nok.py\n"), res.stderr)

    def test_a_removed_and_an_added_line_that_look_like_headers_are_not_paths(self):
        # The removed line "-- a/evil" shows as "--- a/evil" next to the added "++ b/evil"
        # as "+++ b/evil" in one hunk: the hunk counts keep both inside the hunk.
        text = ("diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1,2 +1,2 @@\n--- a/evil\n+++ b/evil\n ctx\n")
        self.assertEqual(self.list_files("rm.diff", text), "x\n")

    def test_a_pure_rename_lists_the_new_name(self):
        text = "diff --git a/old.py b/new.py\nsimilarity index 100%\nrename from old.py\nrename to new.py\n"
        self.assertEqual(self.list_files("rename.diff", text), "new.py\n")
        # With no usable new side in the header, only the "rename to" line can supply the name.
        text = 'diff --git "a/old.py" "/dev/null"\nsimilarity index 100%\nrename from old.py\nrename to new.py\n'
        self.assertEqual(self.list_files("rename2.diff", text), "new.py\n")

    def test_a_binary_file_is_listed_once(self):
        text = ("diff --git a/img.png b/img.png\nindex 1..2 100644\n"
                "Binary files a/img.png and b/img.png differ\n")
        self.assertEqual(self.list_files("bin.diff", text), "img.png\n")

    def test_a_name_with_a_space_is_listed_whole(self):
        text = "diff --git a/a b b/a b\n--- a/a b\t\n+++ b/a b\t\n@@ -1 +1 @@\n-a\n+b\n"
        self.assertEqual(self.list_files("space.diff", text), "a b\n")

    def test_a_spaced_name_that_only_the_diff_header_carries_is_listed_whole(self):
        # C-010: no ---/+++ and no rename lines, so header_paths is the only source.
        text = ("diff --git a/dir x/a b b/dir x/a b\nold mode 100644\nnew mode 100755\n"
                "diff --git a/img 1.png b/img 1.png\nindex 1..2 100644\n"
                "Binary files a/img 1.png and b/img 1.png differ\n")
        self.assertEqual(self.list_files("space-header.diff", text), "dir x/a b\nimg 1.png\n")

    def test_a_deletion_whose_header_has_no_new_side_lists_the_old_path(self):
        text = ('diff --git "a/gone" "/dev/null"\ndeleted file mode 100644\n--- "a/gone"\n'
                "+++ /dev/null\n@@ -1 +0,0 @@\n-x\n")
        self.assertEqual(self.list_files("gone.diff", text), "gone\n")

    def test_the_same_path_in_two_entries_is_listed_once(self):
        text = diff("src/a.py", "x = 1") + diff("src/b.py", "y = 1") + diff("src/a.py", "z = 1")
        self.assertEqual(self.list_files("dup.diff", text), "src/a.py\nsrc/b.py\n")

    def test_an_unreadable_input_exits_2(self):
        res = self.run_scan("--list-files", self.dir / "missing.diff")
        self.assertEqual(res.returncode, 2)
        self.assertIn("cannot read", res.stderr)


class SharedPatternTests(unittest.TestCase):
    def test_one_pattern_list_shared_with_redaction(self):
        import audit_record
        import secret_scan
        self.assertIs(secret_scan.SECRET_PATTERNS, audit_record.SECRET_PATTERNS)

    def test_redaction_also_catches_slack_tokens(self):
        import audit_record
        text, counts = audit_record.redact("t " + FAKE_SLACK)
        self.assertNotIn(FAKE_SLACK, text)
        self.assertEqual(counts["slack-token"], 1)


if __name__ == "__main__":
    unittest.main()
