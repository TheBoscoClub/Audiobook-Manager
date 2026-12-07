"""The duplicates API deletes a file only when an identical copy survives (bd Audiobook-Manager-bd38.9).

delete-by-path deleted whatever paths the client sent; its "never the keeper"
promise lived only in the UI. The server now re-reads each file and requires
another file, listed under the same checksum in the index and not in the
request, whose size and first-1 MiB MD5 match it right now. Otherwise the path
is refused (CLAUDE.md source protection: verified checksum duplicates only, and
always keep one copy).
"""

from __future__ import annotations

import os
from pathlib import Path
from unittest.mock import patch

import pytest

MIB = 1048576


@pytest.fixture
def tree(tmp_path: Path):
    data = tmp_path / "data"
    sources = data / "Sources"
    sources.mkdir(parents=True)
    (data / ".index").mkdir()
    env = {"AUDIOBOOKS_DATA": str(data), "AUDIOBOOKS_SOURCES": str(sources)}
    with patch.dict(os.environ, env):
        yield sources, data / ".index" / "source_checksums.idx"


def _index(sources: Path, idx: Path) -> None:
    from backend.api_modular.duplicates import _generate_checksums
    from scanner.utils.canonical import SOURCE_FILE_PATTERNS

    assert _generate_checksums(str(sources), str(idx), SOURCE_FILE_PATTERNS)["success"]


def _delete(flask_app, *paths: Path) -> dict:
    with flask_app.test_client() as client:
        r = client.post(
            "/api/duplicates/delete-by-path",
            json={"paths": [str(p) for p in paths], "type": "sources"},
        )
    assert r.status_code == 200
    return r.get_json()


def test_a_copy_with_an_identical_survivor_is_deleted(flask_app, tree):
    sources, idx = tree
    a, b = sources / "B000000001_Mort.aaxc", sources / "Mort.aaxc"
    a.write_bytes(b"x" * 5000)
    b.write_bytes(b"x" * 5000)
    _index(sources, idx)
    out = _delete(flask_app, b)
    assert out["deleted_count"] == 1
    assert a.exists() and not b.exists()


def test_every_copy_in_one_request_is_refused(flask_app, tree):
    sources, idx = tree
    a, b = sources / "A.aaxc", sources / "B.aaxc"
    a.write_bytes(b"x" * 5000)
    b.write_bytes(b"x" * 5000)
    _index(sources, idx)
    out = _delete(flask_app, a, b)
    assert out["deleted_count"] == 0
    assert a.exists() and b.exists()
    assert sorted(out["skipped_no_surviving_copy"]) == sorted([str(a), str(b)])


def test_a_stale_index_group_is_refused(flask_app, tree):
    # the index says the two match; their content no longer does
    sources, idx = tree
    a, b = sources / "A.aax", sources / "B.aax"
    a.write_bytes(b"edition-one" * 100)
    b.write_bytes(b"edition-two" * 100)
    idx.write_text(f"deadbeef|{a}\ndeadbeef|{b}\n")
    out = _delete(flask_app, b)
    assert out["deleted_count"] == 0 and b.exists()


def test_same_first_mib_but_different_size_is_refused(flask_app, tree):
    sources, idx = tree
    a, b = sources / "A.aaxc", sources / "B.aaxc"
    a.write_bytes(b"x" * MIB + b"tail-one")
    b.write_bytes(b"x" * MIB + b"a-longer-tail")
    _index(sources, idx)
    out = _delete(flask_app, b)
    assert out["deleted_count"] == 0 and b.exists()


def test_a_survivor_that_is_gone_does_not_count(flask_app, tree):
    sources, idx = tree
    a, b = sources / "A.aaxc", sources / "B.aaxc"
    a.write_bytes(b"x" * 5000)
    b.write_bytes(b"x" * 5000)
    _index(sources, idx)
    a.unlink()
    out = _delete(flask_app, b)
    assert out["deleted_count"] == 0 and b.exists()


def test_an_unreadable_file_is_not_indexed(tree):
    if os.geteuid() == 0:
        pytest.skip("root reads unreadable files")
    sources, idx = tree
    (sources / "ok.aaxc").write_bytes(b"x")
    locked = sources / "locked.aaxc"
    locked.write_bytes(b"y")
    locked.chmod(0)
    try:
        _index(sources, idx)
    finally:
        locked.chmod(0o644)
    assert [line.rsplit("/", 1)[1] for line in idx.read_text().splitlines()] == ["ok.aaxc"]
