"""bd Audiobook-Manager-3ymd: the installed duplicate-removal scripts opened
SQLite with foreign_keys off (the per-connection default), so deleting a book
left its subtitle, translation and streaming rows behind."""

import importlib.util
import sqlite3
from pathlib import Path

import pytest

LIB = Path(__file__).resolve().parents[1]
SCHEMA = LIB / "backend" / "schema.sql"


def _load(name: str):
    spec = importlib.util.spec_from_file_location(name, LIB / "scripts" / f"{name}.py")
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


@pytest.mark.parametrize("script", ["find_duplicates", "cleanup_audiobook_duplicates"])
def test_deleting_a_book_removes_its_dependent_rows(tmp_path, script):
    db = tmp_path / "audiobooks.db"
    setup = sqlite3.connect(db)
    setup.executescript(SCHEMA.read_text())
    setup.execute(
        "INSERT INTO audiobooks (id, title, file_path) VALUES (7, 'Kept', '/lib/a.opus'),"
        " (8, 'Gone', '/lib/b.opus')"
    )
    setup.execute(
        "INSERT INTO chapter_subtitles (audiobook_id, chapter_index, locale, vtt_path)"
        " VALUES (7, 0, 'zh-Hans', '/s/7.vtt'), (8, 0, 'zh-Hans', '/s/8.vtt')"
    )
    setup.commit()
    setup.close()

    mod = _load(script)
    conn = mod._connect(db)
    mod._delete_audiobook_entry(conn.cursor(), 8)
    conn.commit()
    conn.close()

    check = sqlite3.connect(db)
    left = check.execute("SELECT audiobook_id FROM chapter_subtitles ORDER BY 1").fetchall()
    assert left == [(7,)]
