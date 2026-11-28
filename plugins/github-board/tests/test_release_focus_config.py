"""Release-focus config and the shared milestone helpers."""
import json

import pytest

from gbtest import cfg_copy, load_lib, write_config


def test_max_numbered_open_defaults_to_two(gb_config):
    gbc = load_lib()
    assert gbc.max_numbered_open(None) == 2
    assert gbc.max_numbered_open(gbc.load()) == 2

    cfg = cfg_copy()
    cfg["milestones"] = {"next_release": {"octo-user/season-repo": "v1.6"}}
    write_config(gb_config.parent.parent, cfg)
    assert gbc.max_numbered_open(gbc.load()) == 2


@pytest.mark.parametrize("limit", [1, 3])
def test_max_numbered_open_returns_configured_limit(gb_config, limit):
    cfg = cfg_copy()
    cfg["milestones"] = {"max_numbered_open": limit}
    write_config(gb_config.parent.parent, cfg)
    gbc = load_lib()
    assert gbc.max_numbered_open(gbc.load()) == limit


@pytest.mark.parametrize("limit", [0, -1, "2", True, 1.5])
def test_invalid_max_numbered_open_is_refused_with_next_release(gb_config, limit):
    cfg = cfg_copy()
    cfg["milestones"] = {
        "next_release": {"octo-user/season-repo": "v1.6"},
        "max_numbered_open": limit,
    }
    write_config(gb_config.parent.parent, cfg)
    gbc = load_lib()
    with pytest.raises(gbc.ConfigError, match=r"milestones\.max_numbered_open") as exc:
        gbc.load()
    assert exc.value.key == "milestones.max_numbered_open"


def test_invalid_max_numbered_open_exits_two_without_next_release(gb_config, capsys):
    cfg = cfg_copy()
    cfg["milestones"] = {"max_numbered_open": 0}
    write_config(gb_config.parent.parent, cfg)
    assert load_lib().main(["get", "milestones.max_numbered_open", "--optional"]) == 2
    captured = capsys.readouterr()
    assert captured.out == ""
    assert "milestones.max_numbered_open" in captured.err


@pytest.mark.parametrize("title, expected", [
    ("v1.6", (1, 6, 0)),
    ("1.6", (1, 6, 0)),
    ("v1.6.2", (1, 6, 2)),
    ("v1.6 — Fitness", (1, 6, 0)),
    ("1.6.2\tFitness", (1, 6, 2)),
    ("v1.6: Fitness", None),
    ("v1.6, Fitness", None),
    ("v1.6—Fitness", None),
    ("V1.6", None),
    ("v1.6\n", (1, 6, 0)),
    ("v1.6-rc", None),
    ("v1.6.2-rc", None),
    ("v1.6.2.3", None),
    ("Superseded — v0.3 (never shipped)", None),
    ("Backlog", None),
    (" v1.6", None),
    (None, None),
    (1.6, None),
])
def test_numbered_key_requires_a_version_prefix(title, expected):
    assert load_lib().numbered_key(title) == expected


def test_numbered_key_sorts_versions_numerically():
    gbc = load_lib()
    assert gbc.numbered_key("v1.10") > gbc.numbered_key("v1.9")


def test_fetch_milestone_rows_keeps_fields_from_all_pages(monkeypatch):
    gbc = load_lib()
    repo = "octo-user/season-repo"
    rows = [
        {"title": "v1.6", "number": 3, "state": "open", "description": "Fitness",
         "open_issues": 4, "closed_issues": 7, "due_on": "2026-11-30T00:00:00Z"},
        {"title": "v1.5", "number": 2, "state": "closed", "description": None,
         "open_issues": 0, "closed_issues": 8, "due_on": None},
    ]

    def gh_pages(path, what, name):
        assert (path, what, name) == (f"repos/{repo}/milestones?state=all&per_page=100",
                                      "milestones", repo)
        return "\n".join(json.dumps([dict(row, id=row["number"])]) for row in rows)

    monkeypatch.setattr(gbc, "_gh_pages", gh_pages)
    assert gbc.fetch_milestone_rows(repo) == rows


def test_fetch_milestone_rows_propagates_gh_failure(monkeypatch):
    gbc = load_lib()
    error = gbc.MilestoneListError("could not list milestones for octo-user/season-repo")

    def gh_pages(path, what, repo):
        raise error

    monkeypatch.setattr(gbc, "_gh_pages", gh_pages)
    with pytest.raises(gbc.MilestoneListError) as exc:
        gbc.fetch_milestone_rows("octo-user/season-repo")
    assert exc.value is error


@pytest.mark.parametrize("reply", ["", '[{"title": "v1.6"}]\n['])
def test_fetch_milestone_rows_rejects_unreadable_pages(monkeypatch, reply):
    gbc = load_lib()
    monkeypatch.setattr(gbc, "_gh_pages", lambda *args: reply)
    with pytest.raises(gbc.MilestoneListError, match="could not list milestones"):
        gbc.fetch_milestone_rows("octo-user/season-repo")
