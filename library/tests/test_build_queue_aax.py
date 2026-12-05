""".aax sources in the conversion queue builder (bd Audiobook-Manager-xpql).

audible-cli names .aax downloads ``<ASIN>_<Title>-LC_128_44100_stereo.aax``;
.aaxc downloads end ``-AAX_44_128.aaxc``. The builder's title matching used to
strip only the .aaxc forms, so an .aax title kept ``lc 128 44100 stereo aax``
and never matched its converted book: an already converted .aax would be
converted again. The builder runs here on temp directories only; every path
variable is set in the environment, which the config loader never overrides.
"""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

import pytest

pytestmark = pytest.mark.requires_repo_source

REPO = Path(__file__).resolve().parents[2]
BUILDER = Path(
    os.environ.get("QUEUE_BUILDER_UNDER_TEST", REPO / "scripts" / "build-conversion-queue")
)


def build_queue(tmp_path: Path, sources: list[str], library_titles: list[str]) -> list[str]:
    src = tmp_path / "Sources"
    lib = tmp_path / "Library"
    data = tmp_path / "data"
    for d in (src, lib, data / ".index", tmp_path / "staging", tmp_path / "home"):
        d.mkdir(parents=True, exist_ok=True)
    for name in sources:
        (src / name).write_bytes(b"\0" * 512)
    for title in library_titles:
        book = lib / "Some Author" / title
        book.mkdir(parents=True)
        (book / f"{title}.opus").write_bytes(b"\0" * 512)
    env = {
        "PATH": os.environ["PATH"],
        "HOME": str(tmp_path / "home"),
        "AUDIOBOOKS_DATA": str(data),
        "AUDIOBOOKS_SOURCES": str(src),
        "AUDIOBOOKS_LIBRARY": str(lib),
        "AUDIOBOOKS_STAGING": str(tmp_path / "staging"),
        "AUDIOBOOKS_DATABASE": str(tmp_path / "absent.db"),
        "AUDIOBOOKS_VAR_DIR": str(tmp_path / "var"),
        "AUDIOBOOKS_LOGS": str(tmp_path / "logs"),
    }
    proc = subprocess.run(
        ["bash", str(BUILDER), "--rebuild"], env=env, capture_output=True, text=True, timeout=120
    )
    assert proc.returncode == 0, proc.stderr
    queue = data / ".index" / "queue.txt"
    return [Path(line).name for line in queue.read_text().splitlines() if line]


def test_converted_aax_is_not_queued_again(tmp_path):
    queued = build_queue(
        tmp_path,
        ["B0TEST0001_Quiet_Harbour-LC_128_44100_stereo.aax"],
        ["Quiet Harbour"],
    )
    assert queued == [], "an .aax whose book is already in the library must not convert twice"


def test_new_aax_is_queued(tmp_path):
    queued = build_queue(
        tmp_path,
        ["B0TEST0002_Distant_Lanterns-LC_128_44100_stereo.aax"],
        ["Quiet Harbour"],
    )
    assert queued == ["B0TEST0002_Distant_Lanterns-LC_128_44100_stereo.aax"]


def test_aaxc_matching_unchanged(tmp_path):
    queued = build_queue(
        tmp_path,
        ["B0TEST0003_Quiet_Harbour-AAX_44_128.aaxc", "B0TEST0004_Distant_Lanterns-AAX_44_128.aaxc"],
        ["Quiet Harbour"],
    )
    assert queued == ["B0TEST0004_Distant_Lanterns-AAX_44_128.aaxc"]


def test_converted_aax_matches_by_word_set(tmp_path):
    # The library title carries the same words in another order (the builder's
    # word-set rule, e.g. "Ep.1: Title (Series)" vs "Series Ep.1: Title").
    queued = build_queue(
        tmp_path,
        ["B0TEST0005_Lanterns_Episode_One_Harbour_Tales-LC_128_44100_stereo.aax"],
        ["Episode One Lanterns (Harbour Tales)"],
    )
    assert queued == [], "format suffix words must not defeat the word-set match"


# --- Title fallback must not call two books the same on two shared words ------
# Seen in production 2026-12-04: "The End of Everything" was skipped because the
# library holds "End of Watch: A Novel", and a Philip K. Dick collection because
# it holds "Collected Stories of William Faulkner". The same book under another
# subtitle still matches on the library title's whole main title.


def test_two_shared_words_do_not_make_two_books_the_same(tmp_path):
    queued = build_queue(
        tmp_path,
        [
            "B0TEST0010_The_End_of_Everything_A_Novel-LC_128_44100_stereo.aax",
            "B0TEST0011_The_Collected_Stories_of_Philip_K._Dick_Volume_4-LC_128_44100_stereo.aax",
        ],
        ["End of Watch: A Novel", "Collected Stories of William Faulkner"],
    )
    assert sorted(queued) == [
        "B0TEST0010_The_End_of_Everything_A_Novel-LC_128_44100_stereo.aax",
        "B0TEST0011_The_Collected_Stories_of_Philip_K._Dick_Volume_4-LC_128_44100_stereo.aax",
    ]


def test_same_book_with_another_subtitle_still_matches(tmp_path):
    queued = build_queue(
        tmp_path,
        ["B0TEST0012_Blue_Belle_Burke_Book_3-AAX_22_64.aaxc"],
        ["Blue Belle: A Burke Novel #3"],
    )
    assert queued == [], "a converted book under another subtitle must not convert again"
