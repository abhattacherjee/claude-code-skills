"""Week field reads and replacement mutations against recorded GitHub responses."""
import copy
import datetime
import json
import re
from pathlib import Path

import pytest

from test_weekly_focus import _load


FIXTURE = Path(__file__).parent / "fixtures" / "week_field_wire.json"
NOV_30 = datetime.date(2026, 11, 30)
OLD_IDS = ["96cd0de9", "7f6300da", "6e7e2c7a", "783a8048"]


def _nodes(fields):
    return fields["data"]["user"]["projectV2"]["fields"]["nodes"]


def _week_node(fields):
    return next(node for node in _nodes(fields) if node["name"] == "Week")


def _week(start, **extra):
    return dict(startDate=start, duration=7, title=f"Week of {start}", **extra)


def _query(call):
    return next(arg[len("query="):] for arg in call if arg.startswith("query="))


def _inputs(query):
    """Read the inline iteration array, whose GraphQL object keys are unquoted."""
    array = re.search(r'\biterations\s*:\s*(\[.*\])', query).group(1)
    return json.loads(re.sub(r'([{,]\s*)(id|startDate|duration|title)\s*:', r'\1"\2":', array))


class WeekAPI:
    def __init__(self, owner):
        self.owner = owner
        self.wire = json.loads(FIXTURE.read_text())
        self.fields = self.wire["fields"]
        self.after = None
        self.calls = []

    def __call__(self, *args):
        self.calls.append(args)
        assert args[:2] == ("api", "graphql")
        query = _query(args)
        if "fields(first:100)" in query:
            assert args == ("api", "graphql", "-f", "query=" + query)
            assert f'user(login:"{self.owner}")' in query and "projectV2(number:36)" in query
            assert "completedIterations{id startDate duration title}" in query
            return self.fields
        for operation in ("create", "update"):
            if operation + "ProjectV2Field" in query:
                assert self.after is not None, f"unexpected mutation: {query}"
                self.fields = self.after
                return self.wire[operation]
        pytest.fail(f"unexpected query: {query}")

    @property
    def mutations(self):
        return [call for call in self.calls if _query(call).startswith("mutation")]


@pytest.fixture
def wf():
    return _load()


@pytest.fixture
def api(wf, monkeypatch):
    fake = WeekAPI(wf.OWNER)
    monkeypatch.setattr(wf, "gh", fake)
    return fake


def test_create_then_ensure_again(wf, api, monkeypatch):
    monkeypatch.setattr(wf, "WEEK_AHEAD", 1)
    monkeypatch.setattr(wf, "WEEK_MIN_AHEAD", 1)
    _nodes(api.fields).remove(_week_node(api.fields))
    created = api.wire["create"]["data"]["createProjectV2Field"]["projectV2Field"]
    api.after = copy.deepcopy(api.fields)
    _nodes(api.after).append(created)

    field, action = wf.ensure_week_field(36, "PID", NOV_30, today=NOV_30)
    assert action == "created" and field["id"] == created["id"]
    assert [(it["start"], it["id"]) for it in field["iterations"]] == [
        ("2026-11-30", "7f6300da"), ("2026-12-07", "6e7e2c7a")]
    create, = api.mutations
    query = _query(create)
    assert "createProjectV2Field" in query and "projectId:$projectId" in query
    assert 'name:"Week"' in query and "dataType:ITERATION" in query
    assert 'iterationConfiguration:{startDate:"2026-11-30",duration:7,' in query
    assert ("-f", "projectId=PID") in zip(create, create[1:])
    assert _inputs(query) == [_week("2026-11-30"), _week("2026-12-07")]
    assert len(api.calls) == 3 and api.calls[0] == api.calls[2]

    assert wf.ensure_week_field(36, "PID", NOV_30, today=NOV_30) == (field, "unchanged")
    assert api.mutations == [create]


def test_extend_into_past_resends_every_id_and_preserves_titles(wf, api, monkeypatch):
    monkeypatch.setattr(wf, "WEEK_AHEAD", 2)
    config = _week_node(api.fields)["configuration"]
    config["completedIterations"][0]["title"] = 'Holiday "freeze"'
    existing = sorted(config["iterations"] + config["completedIterations"], key=lambda it: it["startDate"])
    api.after = copy.deepcopy(api.fields)
    added = _week("2026-11-16", id="new-server-id")
    _week_node(api.after)["configuration"]["completedIterations"].append(added)

    field, action = wf.ensure_week_field(36, "PID", datetime.date(2026, 11, 16), today=NOV_30)
    assert action == "extended"
    assert [it["id"] for it in field["iterations"]] == [added["id"]] + OLD_IDS
    update, = api.mutations
    query = _query(update)
    assert "updateProjectV2Field" in query and "fieldId:$fieldId" in query
    assert ("-f", "fieldId=" + field["id"]) in zip(update, update[1:])
    assert 'iterationConfiguration:{startDate:"2026-11-16",duration:7,' in query
    assert _inputs(query) == [_week("2026-11-16")] + existing


@pytest.mark.parametrize("damage", ["removed", "moved"])
def test_extension_reports_old_ids_lost_on_readback(wf, api, damage):
    api.after = copy.deepcopy(api.fields)
    completed = _week_node(api.after)["configuration"]["completedIterations"]
    old_id = completed[0]["id"]
    if damage == "removed":
        completed.pop(0)
    else:
        completed[0]["startDate"] = "2026-11-16"
    with pytest.raises(wf.BoardSetupError, match="stamps may be lost") as exc:
        wf.ensure_week_field(36, "PID", datetime.date(2026, 11, 16), today=NOV_30)
    assert old_id in str(exc.value)
    assert len(api.mutations) == 1


def test_extend_into_future_only_below_threshold(wf, api, monkeypatch):
    monkeypatch.setattr(wf, "WEEK_AHEAD", 3)
    _, action = wf.ensure_week_field(36, "PID", NOV_30, today=NOV_30)
    assert action == "unchanged" and api.mutations == []

    api.after = copy.deepcopy(api.fields)
    future = [_week("2026-12-21", id="dec21"), _week("2026-12-28", id="dec28")]
    _week_node(api.after)["configuration"]["iterations"].extend(future)
    field, action = wf.ensure_week_field(36, "PID", NOV_30, today=datetime.date(2026, 12, 9))
    assert action == "extended" and field["iterations"][-1]["start"] == "2026-12-28"
    update, = api.mutations
    inputs = _inputs(_query(update))
    assert [it["id"] for it in inputs[:-2]] == OLD_IDS
    assert inputs[-2:] == [_week("2026-12-21"), _week("2026-12-28")]


@pytest.mark.parametrize("invalid", ["type", "field duration", "iteration duration", "start date"])
def test_invalid_week_field_requires_board_repair(wf, api, invalid):
    node = _week_node(api.fields)
    config = node["configuration"]
    if invalid == "type":
        node.update(__typename="ProjectV2SingleSelectField", dataType="SINGLE_SELECT")
        del node["configuration"]
    elif invalid == "field duration":
        config["duration"] = 14
    elif invalid == "iteration duration":
        config["completedIterations"][0]["duration"] = 14
    else:
        config["iterations"][0]["startDate"] = "2026-12-08"
    with pytest.raises(wf.BoardSetupError, match=r"(?i)delete or fix .* on the board"):
        wf.ensure_week_field(36, "PID", NOV_30, today=NOV_30)
    assert api.mutations == []


def test_dry_run_missing_field_returns_virtual_ids(wf, api):
    _nodes(api.fields).remove(_week_node(api.fields))
    field, action = wf.ensure_week_field(36, "PID", NOV_30, today=NOV_30, dry_run=True)
    assert action == "would-create" and api.mutations == []
    weeks = field["iterations"]
    assert len(weeks) == 9 and weeks[-1]["start"] == "2027-01-25"
    assert all(it["id"] == "new:" + it["start"] for it in weeks)


def test_dry_run_extension_keeps_ids_and_fills_missing_mondays(wf, api, monkeypatch):
    monkeypatch.setattr(wf, "WEEK_AHEAD", 2)
    _week_node(api.fields)["configuration"]["iterations"].pop(0)  # a gap on December 7
    field, action = wf.ensure_week_field(36, "PID", datetime.date(2026, 11, 19), today=NOV_30, dry_run=True)
    assert action == "would-extend" and api.mutations == []
    assert [it["id"] for it in field["iterations"]] == [
        "new:2026-11-16", "96cd0de9", "7f6300da", "new:2026-12-07", "783a8048"]


def test_existing_empty_field_is_filled_when_the_range_has_weeks(wf, api, monkeypatch):
    monkeypatch.setattr(wf, "WEEK_AHEAD", 1)
    node = _week_node(api.fields)
    node["configuration"].update(iterations=[], completedIterations=[])
    field, action = wf.ensure_week_field(36, "PID", datetime.date(2027, 1, 4), today=NOV_30)
    assert action == "unchanged" and field["iterations"] == [] and api.mutations == []

    api.after = copy.deepcopy(api.fields)
    created = api.wire["create"]["data"]["createProjectV2Field"]["projectV2Field"]
    _week_node(api.after)["configuration"] = created["configuration"]
    field, action = wf.ensure_week_field(36, "PID", NOV_30, today=NOV_30)
    assert action == "extended" and field["id"] == node["id"]
    update, = api.mutations
    assert "updateProjectV2Field" in _query(update)
    assert _inputs(_query(update)) == [_week("2026-11-30"), _week("2026-12-07")]


@pytest.mark.parametrize("day,expected", [("2026-12-06", "2026-11-30"), ("2026-11-30", "2026-11-30"),
                                          ("2027-01-01", "2026-12-28")])
def test_monday_and_week_title(wf, day, expected):
    start = wf.monday(datetime.date.fromisoformat(day))
    assert start == datetime.date.fromisoformat(expected)
    assert wf.week_title(start) == "Week of " + expected


@pytest.mark.parametrize("value", ["2026-13-01", "20261130", "2026-W49-1"])
def test_cli_bad_since_exits_two(wf, value, capsys):
    with pytest.raises(SystemExit) as exc:
        wf.main(["ensure-week-field", "--since", value])
    assert exc.value.code == 2
    assert "--since YYYY-MM-DD" in capsys.readouterr().err


def test_cli_previews_default_range_even_without_a_board(wf, monkeypatch, gb_config, capsys):
    class FixedDate(datetime.date):
        @classmethod
        def today(cls):
            return cls(2026, 12, 9)

    monkeypatch.setattr(wf.datetime, "date", FixedDate)
    monkeypatch.setattr(wf, "list_projects", lambda: [])
    wf.main(["ensure-week-field", "--dry-run", "--json"])
    assert json.loads(capsys.readouterr().out) == {
        "action": "would-create", "id": None, "first": "2026-11-30", "last": "2027-02-01", "weeks": 10}
    wf.main(["ensure-week-field", "--since", "2026-12-09", "--dry-run"])
    assert capsys.readouterr().out == "week field: would-create (2026-12-07 .. 2027-02-01, 9 weeks)\n"
