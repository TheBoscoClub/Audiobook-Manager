"""The source-duplicates API removes duplicates when dry_run is false (bd Audiobook-Manager-bd38.8).

Operator decision 2026-12-07: the API's remove option really deletes. It ran
the script without --remove, so it only ever reported. Removal now happens
only for a JSON boolean false (any other value stays a dry run), and the
script itself removes only identical copies (bd38.6). The result counts come
from the script's own summary lines, not from any digit after "duplicate".
These run the real script on a temp tree; only the progress tracker is mocked.
"""

from __future__ import annotations

import os
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest

from tests.helpers import wait_for_thread_completion

pytestmark = pytest.mark.requires_repo_source

HELPERS_MODULE = "backend.api_modular.utilities_ops._helpers"


@pytest.fixture
def sources(tmp_path: Path):
    # a path with digits: a loose regex read them as the duplicate count
    d = tmp_path / "disk1" / "Sources"
    d.mkdir(parents=True)
    body = b"same-bytes" * 1000
    (d / "B000000002_Mort.aaxc").write_bytes(body)
    (d / "Mort.aaxc").write_bytes(body)
    (d / "B000000001_Wyrd_Sisters.aaxc").write_bytes(b"edition-1997" * 100)
    (d / "Wyrd_Sisters.aaxc").write_bytes(b"edition-2022" * 100)
    with patch.dict(os.environ, {"AUDIOBOOKS_SOURCES": str(d)}):
        yield d


def _run(flask_app, body: dict) -> dict:
    tracker = MagicMock()
    tracker.is_operation_running.return_value = None
    tracker.create_operation.return_value = "dup-real"
    with patch(f"{HELPERS_MODULE}.get_tracker", return_value=tracker):
        with flask_app.test_client() as client:
            r = client.post("/api/utilities/find-source-duplicates-async", json=body)
        assert r.status_code == 200
        wait_for_thread_completion(tracker, expect="complete", timeout=60)
    return tracker.complete_operation.call_args[0][1]


def _names(d: Path) -> list[str]:
    return sorted(p.name for p in d.iterdir())


ALL = ["B000000001_Wyrd_Sisters.aaxc", "B000000002_Mort.aaxc", "Mort.aaxc", "Wyrd_Sisters.aaxc"]


def test_dry_run_false_removes_only_the_identical_copy(flask_app, sources):
    result = _run(flask_app, {"dry_run": False})
    assert _names(sources) == [
        "B000000001_Wyrd_Sisters.aaxc",
        "B000000002_Mort.aaxc",
        "Wyrd_Sisters.aaxc",
    ]
    assert result["dry_run"] is False
    assert result["duplicates_found"] == 1
    assert result["removed"] == 1


def test_default_is_a_dry_run(flask_app, sources):
    result = _run(flask_app, {})
    assert _names(sources) == ALL
    assert result["dry_run"] is True
    assert result["duplicates_found"] == 1
    assert result["removed"] == 0


@pytest.mark.parametrize(
    "body", [{"dry_run": "false"}, {"dry_run": 0}, {"dry_run": None}, {"dry_run": "no"}, [False]]
)
def test_only_boolean_false_removes(flask_app, sources, body):
    result = _run(flask_app, body)
    assert _names(sources) == ALL
    assert result["dry_run"] is True
