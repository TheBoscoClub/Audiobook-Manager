"""scripts/build-stamp.sh: the build stamp an install records (bd Audiobook-Manager-51b)."""

from __future__ import annotations

import json
import subprocess
from pathlib import Path

import pytest

pytestmark = pytest.mark.requires_repo_source

PROJECT_ROOT = Path(__file__).resolve().parents[2]
STAMP = PROJECT_ROOT / "scripts" / "build-stamp.sh"
UPGRADE_SH = PROJECT_ROOT / "upgrade.sh"


def _stamp(src: Path) -> dict:
    r = subprocess.run(["bash", str(STAMP), str(src)], capture_output=True, text=True, check=True)
    return json.loads(r.stdout)


def _git(repo: Path, *args: str) -> str:
    return subprocess.run(
        ["git", "-C", str(repo), *args], capture_output=True, text=True, check=True
    ).stdout.strip()


@pytest.fixture
def repo(tmp_path):
    r = tmp_path / "src"
    r.mkdir()
    _git(r, "init", "-q")
    _git(r, "config", "user.email", "t@example.org")
    _git(r, "config", "user.name", "t")
    _git(r, "config", "commit.gpgsign", "false")
    (r / "VERSION").write_text("1.2.3\n")
    _git(r, "add", "VERSION")
    _git(r, "commit", "-q", "-m", "init")
    return r


def test_clean_checkout_stamps_head(repo):
    s = _stamp(repo)
    assert s["commit"] == _git(repo, "rev-parse", "HEAD")
    assert s["dirty"] is False
    assert s["built"]


def test_modified_tracked_file_is_dirty(repo):
    (repo / "VERSION").write_text("1.2.4\n")
    assert _stamp(repo)["dirty"] is True


def test_untracked_file_is_not_dirty(repo):
    (repo / "scratch.txt").write_text("x")
    assert _stamp(repo)["dirty"] is False


def test_carried_stamp_used_without_git(tmp_path):
    d = tmp_path / "copy"
    d.mkdir()
    carried = {"commit": "b" * 40, "dirty": False, "built": "2026-01-01T00:00:00+00:00"}
    (d / "BUILD_INFO").write_text(json.dumps(carried))
    assert _stamp(d) == carried


def test_git_wins_over_a_stray_carried_stamp(repo):
    (repo / "BUILD_INFO").write_text(json.dumps({"commit": "b" * 40}))
    assert _stamp(repo)["commit"] == _git(repo, "rev-parse", "HEAD")


def test_no_git_no_stamp_is_unknown(tmp_path):
    d = tmp_path / "plain"
    d.mkdir()
    assert _stamp(d)["commit"] == "unknown"


def _target(tmp_path: Path, commit: str) -> Path:
    t = tmp_path / "target"
    (t / "library").mkdir(parents=True)
    (t / "scripts").mkdir()
    (t / "VERSION").write_text((PROJECT_ROOT / "VERSION").read_text())
    (t / "BUILD_INFO").write_text(json.dumps({"commit": commit, "dirty": False, "built": "x"}))
    return t


def _check(target: Path) -> str:
    r = subprocess.run(
        [
            "bash",
            str(UPGRADE_SH),
            "--from-project",
            str(PROJECT_ROOT),
            "--target",
            str(target),
            "--check",
        ],
        capture_output=True,
        text=True,
        cwd=str(PROJECT_ROOT),
        check=False,
    )
    return r.stdout + r.stderr


def test_check_same_version_other_commit_offers_upgrade(tmp_path):
    out = _check(_target(tmp_path, "0" * 40))
    assert "different build" in out.lower(), out
    assert "no upgrade needed" not in out.lower(), out


def test_check_same_version_same_commit_is_identical(tmp_path):
    out = _check(_target(tmp_path, _git(PROJECT_ROOT, "rev-parse", "HEAD")))
    assert "no upgrade needed" in out.lower(), out
