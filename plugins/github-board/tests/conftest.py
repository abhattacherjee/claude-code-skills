import shlex

import pytest

from gbtest import TEST_CFG, write_config


@pytest.fixture(autouse=True)
def _isolated_xdg(tmp_path, monkeypatch):
    """No test reads or writes the real ~/.config, ~/.cache or ~/.local/share."""
    monkeypatch.setenv("XDG_CONFIG_HOME", str(tmp_path / "xdg-config"))
    monkeypatch.setenv("XDG_CACHE_HOME", str(tmp_path / "xdg-cache"))
    monkeypatch.setenv("GITHUB_BOARD_HOME", str(tmp_path / "share" / "github-board"))
    monkeypatch.setenv("GITHUB_BOARD_LINK", str(tmp_path / "share" / "github-board" / "current"))


@pytest.fixture
def gb_config(tmp_path):
    """TEST_CFG written to the isolated config dir. Returns the file path."""
    return write_config(tmp_path / "xdg-config", TEST_CFG)


DEAD_PROXY = "http://127.0.0.1:9"

_FAKE_SSH = """#!/bin/sh
# Stands in for ssh: runs the git command git asked for against the bare repo in FAKE_SSH_BARE.
# git calls it as: fake-ssh <host> "git-upload-pack '<path>'"
set -eu
case "$2" in
  git-upload-pack*) exec git upload-pack "$FAKE_SSH_BARE" ;;
  git-receive-pack*) exec git receive-pack "$FAKE_SSH_BARE" ;;
esac
echo "fake-ssh: unexpected command: $2" >&2
exit 127
"""


@pytest.fixture(autouse=True)
def _fake_ssh(tmp_path, monkeypatch):
    """git reaches a GitHub-looking scp origin (git@github.com:octo/app.git) through this fake ssh.

    The scp URL is a remote URL (prune-branches refuses a local path), but git still fetches and
    pushes to the bare repo at tmp_path/origin.git. Nothing leaves the machine.
    """
    script = tmp_path / "fake-ssh"
    script.write_text(_FAKE_SSH)
    script.chmod(0o755)
    monkeypatch.setenv("GIT_SSH_COMMAND", shlex.quote(str(script)))
    monkeypatch.setenv("GIT_SSH_VARIANT", "simple")
    # One isolated git environment for every test. No user or system git config reaches a test
    # (a global url.<https>.insteadOf rule could turn a test push into a call to GitHub). The
    # tests need nothing from it: user.name/email go in with -c, branch names are passed as -b.
    gitconfig = tmp_path / "gitconfig-global"
    gitconfig.write_text("")
    monkeypatch.setenv("GIT_CONFIG_GLOBAL", str(gitconfig))
    monkeypatch.setenv("GIT_CONFIG_NOSYSTEM", "1")
    # Config a parent git or shell passes through the environment does not reach a test either.
    for name in ("GIT_CONFIG_COUNT", "GIT_CONFIG_PARAMETERS"):
        monkeypatch.delenv(name, raising=False)
    # Allowlist: only file and ssh (the fake one) can run.
    monkeypatch.setenv("GIT_ALLOW_PROTOCOL", "file:ssh")
    # Backstop if the allowlist were removed: an https attempt dies at once on a dead proxy.
    for name in ("http_proxy", "https_proxy", "HTTPS_PROXY", "ALL_PROXY"):
        monkeypatch.setenv(name, DEAD_PROXY)
    # An inherited proxy exclusion (NO_PROXY=github.com) would send it past the dead proxy.
    for name in ("NO_PROXY", "no_proxy"):
        monkeypatch.delenv(name, raising=False)
    monkeypatch.setenv("GIT_TERMINAL_PROMPT", "0")
    monkeypatch.setenv("FAKE_SSH_BARE", str(tmp_path / "origin.git"))
