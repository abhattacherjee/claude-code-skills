"""Inventory must verify the board's item count before printing results."""

import json
import os
import shutil
import subprocess
from pathlib import Path

import pytest

INVENTORY = (Path(__file__).resolve().parent.parent / "skills" / "promote-shipped"
             / "scripts" / "inventory-board.sh")

pytestmark = pytest.mark.skipif(shutil.which("jq") is None, reason="needs jq")

_GH = r'''#!/bin/bash
case "$1 $2" in
  "auth status") echo "  - Token scopes: 'project', 'read:project', 'repo'"; exit 0 ;;
  "api graphql")
    case "$*" in
      *"fields(first:50)"*) cat "$META_FILE" ;;
      *)
        # totalCount must be a selection on its own line, not a comment or substring.
        if ! printf '%s\n' "$@" | grep -Eq '^[[:space:]]*totalCount[[:space:]]*$'; then
          echo "stub: query without a totalCount selection" >&2; exit 1
        fi
        has_cursor=0; cursor_ok=0
        for a in "$@"; do
          case "$a" in
            cursor=*) has_cursor=1; [ "$a" = "cursor=$EXPECTED_CURSOR" ] && cursor_ok=1 ;;
          esac
        done
        if [ "$has_cursor" = 0 ]; then cat "$FIRST_PAGE_FILE"
        elif [ "$cursor_ok" = 1 ]; then cat "$SECOND_PAGE_FILE"
        else echo "stub: bad cursor" >&2; exit 1
        fi ;;
    esac
    exit $? ;;
esac
exit 1
'''

CURSOR = "Y3Vyc29yOjEwMA=="

_META = {"data": {"node": {"id": "PVT_1", "title": "Board", "number": 1, "fields": {"nodes": [
    {"id": "F1", "name": "Status", "options": [{"id": "D1", "name": "Done"}]},
]}}}}


def _page(*item_ids, has_next=False, **count):
    items = {
        "nodes": [{"id": item_id} for item_id in item_ids],
        "pageInfo": {"hasNextPage": has_next, "endCursor": CURSOR if has_next else None},
        **count,
    }
    return {"data": {"node": {"items": items}}}


def _run(tmp_path, first_page, second_page=None, *, human=False):
    meta_file = tmp_path / "meta.json"
    first_page_file = tmp_path / "first.json"
    second_page_file = tmp_path / "second.json"
    meta_file.write_text(json.dumps(_META))
    first_page_file.write_text(json.dumps(first_page))
    if second_page is not None:
        second_page_file.write_text(json.dumps(second_page))
    gh = tmp_path / "gh"
    fd = os.open(gh, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o700)
    with os.fdopen(fd, "w") as stub:
        stub.write(_GH)
    node = (first_page.get("data") or {}).get("node") or {}
    expected_cursor = (node.get("items") or {}).get("pageInfo", {}).get("endCursor") or ""
    env = dict(os.environ, EXPECTED_CURSOR=expected_cursor, PATH=f"{tmp_path}:{os.environ['PATH']}",
               META_FILE=str(meta_file), FIRST_PAGE_FILE=str(first_page_file),
               SECOND_PAGE_FILE=str(second_page_file), XDG_CACHE_HOME=str(tmp_path / "cache"))
    args = ["/bin/bash", str(INVENTORY), "--board-id", "PVT_1"]
    if human:
        args.append("--human")
    return subprocess.run(args, capture_output=True, text=True, env=env, timeout=30)


def _assert_incomplete(result, message):
    assert result.returncode == 6, result.stderr
    assert result.stdout == ""
    assert result.stderr == f"{message}\n"


@pytest.mark.parametrize("human", [False, True], ids=["json", "human"])
def test_short_read_exits_six(tmp_path, human):
    result = _run(tmp_path, _page("I1", "I2", totalCount=3), human=human)
    _assert_incomplete(
        result,
        "ERROR: collected 2 distinct items in 2 rows but board 'PVT_1' reports totalCount 3; the inventory is incomplete.",
    )


def test_overlapping_pages_exit_six(tmp_path):
    """A card read twice must not cover for one that was skipped."""
    result = _run(tmp_path, _page("I1", "I2", has_next=True, totalCount=3),
                  _page("I2", totalCount=3))
    assert result.returncode == 6, result.stderr
    assert result.stdout == ""
    assert "2 distinct items in 3 rows" in result.stderr


def test_duplicate_rows_with_every_card_found_exits_six(tmp_path):
    """Distinct ids equal totalCount, but a repeated row means the paging overlapped."""
    result = _run(tmp_path, _page("I1", "I2", has_next=True, totalCount=2),
                  _page("I2", totalCount=2))
    assert result.returncode == 6, result.stderr
    assert result.stdout == ""
    assert "2 distinct items in 3 rows" in result.stderr


def test_duplicate_row_on_one_page_exits_six(tmp_path):
    """Row count matches totalCount but one id repeats, so another card is missing."""
    result = _run(tmp_path, _page("I1", "I1", totalCount=2))
    assert result.returncode == 6, result.stderr
    assert result.stdout == ""
    assert "1 distinct items in 2 rows" in result.stderr


def test_missing_total_count_exits_six(tmp_path):
    result = _run(tmp_path, _page("I1"))
    _assert_incomplete(
        result,
        "ERROR: board 'PVT_1' items page 1 has no totalCount; cannot verify the inventory is complete.",
    )


def test_null_total_count_exits_six(tmp_path):
    result = _run(tmp_path, _page("I1", totalCount=None))
    _assert_incomplete(
        result,
        "ERROR: board 'PVT_1' items page 1 has no totalCount; cannot verify the inventory is complete.",
    )


@pytest.mark.parametrize("count", [-1, 2.5, "2", True])
def test_invalid_total_count_on_first_page_exits_six(tmp_path, count):
    result = _run(tmp_path, _page("I1", totalCount=count))
    _assert_incomplete(
        result,
        "ERROR: board 'PVT_1' items page 1 has no totalCount; cannot verify the inventory is complete.",
    )


@pytest.mark.parametrize("count", [-1, 2.5, "2", True])
def test_invalid_total_count_on_second_page_exits_six(tmp_path, count):
    result = _run(tmp_path, _page("I1", has_next=True, totalCount=2),
                  _page("I2", totalCount=count))
    _assert_incomplete(
        result,
        "ERROR: board 'PVT_1' items page 2 has no totalCount; cannot verify the inventory is complete.",
    )


def test_total_count_changed_between_pages_exits_six(tmp_path):
    result = _run(tmp_path, _page("I1", has_next=True, totalCount=2), _page("I2", totalCount=3))
    _assert_incomplete(
        result, "ERROR: board 'PVT_1' item count changed while paging (2 then 3); re-run.",
    )


def test_two_pages_matching_count_exits_zero(tmp_path):
    result = _run(tmp_path, _page("I1", has_next=True, totalCount=2), _page("I2", totalCount=2))
    assert result.returncode == 0, result.stderr
    assert [item["itemId"] for item in json.loads(result.stdout)["items"]] == ["I1", "I2"]


def test_matching_count_exits_zero_and_output_has_no_total_count(tmp_path):
    result = _run(tmp_path, _page("I1", "I2", totalCount=2))
    assert result.returncode == 0, result.stderr
    assert len(json.loads(result.stdout)["items"]) == 2
    assert '"totalCount"' not in result.stdout


def test_empty_board_with_zero_total_count_exits_zero(tmp_path):
    result = _run(tmp_path, _page(totalCount=0))
    assert result.returncode == 0, result.stderr
    assert json.loads(result.stdout)["items"] == []


def test_a_null_node_page_still_exits_four_not_six(tmp_path):
    """The API-error check runs before the count check, so a null node keeps exit 4."""
    result = _run(tmp_path, {"data": {"node": None}})
    assert result.returncode == 4, result.stderr
    assert result.stdout == ""
    assert "returned no node" in result.stderr
