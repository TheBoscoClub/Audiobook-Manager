"""A fresh install ships no dev artifacts (bd Audiobook-Manager-b0my.13).

install.sh copied library/, lib/ and converter/ with cp -r, so an install from
a working checkout shipped library/venv, dev databases, the dev TLS key in
library/certs, .claude-* session files under the served web-v2/ and coverage
output. It now copies with the same never-ship list upgrade.sh uses (read from
upgrade.sh as data, the single canonical copy) plus upgrade's site excludes.

The real functions are cut out of install.sh and run on a seeded tree.
"""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

pytestmark = pytest.mark.requires_repo_source

ROOT = Path(__file__).resolve().parents[2]
INSTALL = (ROOT / "install.sh").read_text()


def _fn(name: str) -> str:
    start = INSTALL.index(f"{name}() {{")
    return INSTALL[start : INSTALL.index("\n}\n", start) + 3]


FORBIDDEN = [
    "library/venv/bin/python",
    "library/backend/audiobooks-dev.db",
    "library/audiobooks.db",
    "library/certs/server.key",
    "library/web-v2/.claude-session-ring.jsonl",
    "library/web-v2/SESSION_RECORD_2026-01-01.md",
    "library/backend/auth.py.backup",
    "library/htmlcov/index.html",
    "library/.coverage",
    "library/backend/__pycache__/x.cpython-314.pyc",
    "lib/.claude-notes.md",
    "converter/AAXtoMP3~",
]
KEPT = [
    "library/backend/api.py",
    "library/web-v2/index.html",
    "library/testdata/Library/.gitkeep",
    "lib/audiobook-config.sh",
    "converter/AAXtoMP3",
]


def _seed(src: Path) -> None:
    for rel in FORBIDDEN + KEPT:
        p = src / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text("x")


def _copy(tmp_path: Path, upgrade_text: str | None = None) -> subprocess.CompletedProcess[str]:
    src = tmp_path / "src"
    dest = tmp_path / "dest"
    dest.mkdir()
    _seed(src)
    (src / "upgrade.sh").write_text(
        upgrade_text if upgrade_text is not None else (ROOT / "upgrade.sh").read_text()
    )
    script = (
        f'SCRIPT_DIR="{src}"\n'
        + _fn("_never_ship_excludes")
        + _fn("_install_copy_tree")
        + f'for d in library lib converter; do _install_copy_tree "$d" "{dest}" || exit 1; done\n'
    )
    return subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=60)


def test_a_fresh_install_ships_no_dev_artifacts(tmp_path: Path):
    proc = _copy(tmp_path)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    dest = tmp_path / "dest"
    shipped = [rel for rel in FORBIDDEN if (dest / rel).exists()]
    assert shipped == []
    for rel in KEPT:
        assert (dest / rel).is_file(), rel


def test_the_list_is_upgrade_sh_never_ship_list(tmp_path: Path):
    src = tmp_path / "src"
    src.mkdir()
    (src / "upgrade.sh").write_text((ROOT / "upgrade.sh").read_text())
    script = f'SCRIPT_DIR="{src}"\n' + _fn("_never_ship_excludes") + "_never_ship_excludes\n"
    out = subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=30)
    pats = out.stdout.split()
    assert ".claude*" in pats and "SESSION_RECORD*" in pats and "*.backup" in pats
    block = ROOT.joinpath("upgrade.sh").read_text().split("_NEVER_SHIP_EXCLUDES=(", 1)[1]
    block = block.split("\n)\n", 1)[0]
    assert len(pats) == block.count("--exclude=")


def test_no_list_found_refuses_to_copy(tmp_path: Path):
    proc = _copy(tmp_path, upgrade_text="#!/bin/bash\n")
    assert proc.returncode != 0
    assert not (tmp_path / "dest" / "library").exists()


def test_an_unreadable_source_fails_the_copy(tmp_path: Path):
    import os

    if os.geteuid() == 0:
        pytest.skip("root reads unreadable files")
    src = tmp_path / "src"
    (src / "library" / "locked").mkdir(parents=True)
    (src / "library" / "locked" / "x.py").write_text("x")
    (src / "library" / "ok.py").write_text("x")
    (src / "library" / "locked").chmod(0)
    (src / "upgrade.sh").write_text((ROOT / "upgrade.sh").read_text())
    dest = tmp_path / "dest"
    dest.mkdir()
    script = (
        f'SCRIPT_DIR="{src}"\n'
        + _fn("_never_ship_excludes")
        + _fn("_install_copy_tree")
        + f'_install_copy_tree library "{dest}" && echo COPIED\n'
    )
    try:
        proc = subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=60)
    finally:
        (src / "library" / "locked").chmod(0o755)
    assert "COPIED" not in proc.stdout, proc.stdout + proc.stderr
    assert "failed" in proc.stderr
