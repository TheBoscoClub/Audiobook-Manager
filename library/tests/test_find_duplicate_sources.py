"""find-duplicate-sources removes only verified duplicates, .aax included (bd Audiobook-Manager-bd38.6).

Source files are never deleted unless they are verified checksum duplicates
(CLAUDE.md source protection). The tool grouped by normalised title alone, so
two different editions with the same title lost one in --remove; and it saw
only .aaxc, while new books arrive as .aax. Now a file is removed only when it
has the same extension, size and partial MD5 (first 1 MiB) as the copy kept.
"""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

import pytest

pytestmark = pytest.mark.requires_repo_source

TOOL = Path(__file__).resolve().parents[2] / "scripts" / "find-duplicate-sources"


def _run(sources: Path, *args: str) -> subprocess.CompletedProcess[str]:
    env = {**os.environ, "AUDIOBOOKS_SOURCES": str(sources)}
    return subprocess.run(
        ["bash", str(TOOL), *args], env=env, capture_output=True, text=True, timeout=60
    )


@pytest.fixture
def sources(tmp_path: Path) -> Path:
    d = tmp_path / "Sources"
    d.mkdir()
    return d


def test_same_title_different_content_keeps_both(sources: Path):
    # two editions of one title (e.g. a 1997 and a 2022 recording)
    (sources / "B000000001_Wyrd_Sisters.aaxc").write_bytes(b"edition-1997" * 100)
    (sources / "Wyrd_Sisters.aaxc").write_bytes(b"edition-2022" * 100)
    proc = _run(sources, "--remove")
    assert proc.returncode == 0, proc.stderr
    assert sorted(p.name for p in sources.iterdir()) == [
        "B000000001_Wyrd_Sisters.aaxc",
        "Wyrd_Sisters.aaxc",
    ]


def test_identical_content_keeps_the_asin_named_copy(sources: Path):
    body = b"same-bytes" * 1000
    (sources / "B000000002_Mort.aaxc").write_bytes(body)
    (sources / "Mort.aaxc").write_bytes(body)
    proc = _run(sources, "--remove")
    assert proc.returncode == 0, proc.stderr
    assert [p.name for p in sources.iterdir()] == ["B000000002_Mort.aaxc"]


def test_an_aax_and_an_aaxc_of_one_book_are_both_kept(sources: Path):
    body = b"same-bytes" * 1000
    (sources / "B000000003_Eric.aaxc").write_bytes(body)
    (sources / "B000000003_Eric.aax").write_bytes(body)
    proc = _run(sources, "--remove")
    assert proc.returncode == 0, proc.stderr
    assert len(list(sources.iterdir())) == 2


def test_aax_duplicates_are_seen(sources: Path):
    body = b"aax-bytes" * 1000
    (sources / "B000000004_Pyramids.aax").write_bytes(body)
    (sources / "Pyramids.aax").write_bytes(body)
    proc = _run(sources, "--remove")
    assert proc.returncode == 0, proc.stderr
    assert [p.name for p in sources.iterdir()] == ["B000000004_Pyramids.aax"]


def test_dry_run_removes_nothing(sources: Path):
    body = b"same-bytes" * 1000
    (sources / "B000000005_Guards.aaxc").write_bytes(body)
    (sources / "Guards.aaxc").write_bytes(body)
    proc = _run(sources)
    assert proc.returncode == 0, proc.stderr
    assert "Guards.aaxc" in proc.stdout
    assert len(list(sources.iterdir())) == 2


def test_regenerated_source_index_covers_aax(sources: Path, tmp_path: Path):
    from backend.api_modular.duplicates import _generate_checksums
    from scanner.utils.canonical import SOURCE_FILE_PATTERNS

    (sources / "A.aaxc").write_bytes(b"a")
    (sources / "B.aax").write_bytes(b"b")
    (sources / "B.voucher").write_text("{}")
    out = tmp_path / "source_checksums.idx"
    result = _generate_checksums(str(sources), str(out), SOURCE_FILE_PATTERNS)
    assert result["success"] and result["count"] == 2
    names = sorted(Path(line.split("|", 1)[1]).name for line in out.read_text().splitlines())
    assert names == ["A.aaxc", "B.aax"]


def test_more_than_30_of_each_list_still_completes(sources: Path):
    # head -30 under pipefail killed the run with SIGPIPE (rc 141) once a
    # list passed 30 names: the dry run failed, and --remove never reached rm
    for i in range(40):
        body = f"book-{i}".encode() * 100
        (sources / f"B{i:09d}_Same_{i}.aaxc").write_bytes(body)
        (sources / f"Same_{i}.aaxc").write_bytes(body)
        (sources / f"B{i:09d}_Diff_{i}.aaxc").write_bytes(b"one" * (100 + i))
        (sources / f"Diff_{i}.aaxc").write_bytes(b"two" * (100 + i))
    dry = _run(sources, "--dry-run")
    assert dry.returncode == 0, dry.stderr
    assert "Duplicates found: 40" in dry.stdout
    assert "... and 10 more" in dry.stdout
    assert len(list(sources.iterdir())) == 160
    rem = _run(sources, "--remove")
    assert rem.returncode == 0, rem.stderr
    assert "Removed 40 duplicate files" in rem.stdout
    assert len(list(sources.iterdir())) == 120
