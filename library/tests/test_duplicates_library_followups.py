"""Library delete-by-path follow-ups (bd Audiobook-Manager-8wne).

1. A path whose file is already gone must not drop its DB row (a stale UI group
   could otherwise hide a moved book until the next rescan).
2. When the surviving identical copy has no DB row, the row of the deleted copy
   is repointed to the survivor instead of being dropped (the book stays listed).
"""

from __future__ import annotations

import os
import sqlite3
from pathlib import Path
from unittest.mock import patch


def _insert(db_path, path: Path, title: str) -> None:
    conn = sqlite3.connect(db_path)
    conn.execute(
        "INSERT INTO audiobooks (title, author, file_path, duration_hours, file_size_mb, format)"
        " VALUES (?, ?, ?, ?, ?, ?)",
        (title, "Author", str(path), 5.0, 50.0, "opus"),
    )
    conn.commit()
    conn.close()


def _rows(db_path, title: str) -> list[str]:
    conn = sqlite3.connect(db_path)
    out = [r[0] for r in conn.execute("SELECT file_path FROM audiobooks WHERE title = ?", (title,))]
    conn.close()
    return out


def _post(flask_app, tmp_path: Path, *paths: Path, extra_env: dict | None = None) -> dict:
    env = {"AUDIOBOOKS_LIBRARY": str(tmp_path), **(extra_env or {})}
    with patch.dict(os.environ, env):
        with flask_app.test_client() as client:
            r = client.post(
                "/api/duplicates/delete-by-path",
                json={"paths": [str(p) for p in paths], "type": "library"},
            )
    assert r.status_code == 200
    return r.get_json()


def test_missing_file_keeps_its_db_row(flask_app, tmp_path):
    db_path = flask_app.config.get("DATABASE_PATH")
    gone = tmp_path / "moved_away.opus"
    _insert(db_path, gone, "Moved Book")
    out = _post(flask_app, tmp_path, gone)
    assert out["deleted_count"] == 0
    assert out["skipped_not_found"] == [str(gone)]
    assert _rows(db_path, "Moved Book") == [str(gone)]


def test_row_is_repointed_to_a_survivor_that_has_no_row(flask_app, tmp_path):
    from backend.api_modular.duplicates import _generate_checksums

    db_path = flask_app.config.get("DATABASE_PATH")
    doomed, keeper = tmp_path / "a_dup.opus", tmp_path / "b_keep.opus"
    doomed.write_bytes(b"same-bytes" * 50)
    keeper.write_bytes(b"same-bytes" * 50)
    data = tmp_path / "data"
    (data / ".index").mkdir(parents=True)
    _generate_checksums(str(tmp_path), str(data / ".index" / "library_checksums.idx"), ("*.opus",))
    _insert(db_path, doomed, "Survivor Has No Row")

    out = _post(flask_app, tmp_path, doomed, extra_env={"AUDIOBOOKS_DATA": str(data)})

    assert out["deleted_count"] == 1
    assert not doomed.exists() and keeper.exists()
    assert _rows(db_path, "Survivor Has No Row") == [str(keeper)]


def test_row_is_dropped_when_the_survivor_already_has_its_own_row(flask_app, tmp_path):
    from backend.api_modular.duplicates import _generate_checksums

    db_path = flask_app.config.get("DATABASE_PATH")
    doomed, keeper = tmp_path / "c_dup.opus", tmp_path / "d_keep.opus"
    doomed.write_bytes(b"other-bytes" * 50)
    keeper.write_bytes(b"other-bytes" * 50)
    data = tmp_path / "data"
    (data / ".index").mkdir(parents=True)
    _generate_checksums(str(tmp_path), str(data / ".index" / "library_checksums.idx"), ("*.opus",))
    _insert(db_path, doomed, "Both Rows")
    _insert(db_path, keeper, "Both Rows Keeper")

    out = _post(flask_app, tmp_path, doomed, extra_env={"AUDIOBOOKS_DATA": str(data)})

    assert out["deleted_count"] == 1
    assert _rows(db_path, "Both Rows") == []
    assert _rows(db_path, "Both Rows Keeper") == [str(keeper)]
