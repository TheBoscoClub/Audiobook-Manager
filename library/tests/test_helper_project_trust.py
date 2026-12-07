"""The root upgrade helper uses a project tree only if the service account cannot write it (bd Audiobook-Manager-ur75.2).

The API (service account) writes the helper's request file, so a compromised
service account could name any directory; root then sources its migrations and
copies its scripts into the install. The helper's own check is the boundary:
nothing in the tree, and no directory above it, may be writable by the
service account. The function is cut out of the helper and called with this
test's own stand-in for the service account.
"""

from __future__ import annotations

import grp
import os
import pwd
import subprocess
from pathlib import Path

import pytest

pytestmark = [
    pytest.mark.requires_repo_source,
    pytest.mark.skipif(os.geteuid() == 0, reason="ownership stand-ins need a non-root runner"),
]

HELPER = Path(__file__).resolve().parents[2] / "scripts" / "upgrade-helper-process"
ME = pwd.getpwuid(os.getuid()).pw_name
MY_GROUP = grp.getgrgid(os.getgid()).gr_name
# A group no file here belongs to, valid on every runner: find -group takes a
# numeric GID even with no such group ("nobody" has no group on Ubuntu, and
# root's group owns the group-writable /tmp).
OTHER_GROUP = "65533"


def _function() -> str:
    text = HELPER.read_text()
    start = text.index("_project_tree_trusted() {")
    end = text.index("\n}\n", start) + 3
    return text[start:end]


def _trusted(path: Path, user: str, group: str) -> subprocess.CompletedProcess[str]:
    script = _function() + '_project_tree_trusted "$1" "$2" "$3"; echo "RC=$?"\n'
    return subprocess.run(
        ["bash", "-c", script, "t", str(path), user, group],
        capture_output=True,
        text=True,
        timeout=60,
    )


def _tree(tmp_path: Path) -> Path:
    p = tmp_path / "proj"
    (p / "config-migrations").mkdir(parents=True)
    (p / "config-migrations" / "001.sh").write_text("echo hi\n")
    (p / "VERSION").write_text("9.9.9\n")
    for f in [p, *p.rglob("*")]:
        f.chmod(0o755 if f.is_dir() else 0o644)
    return p


def test_a_tree_the_service_account_cannot_write_is_trusted(tmp_path: Path):
    proc = _trusted(_tree(tmp_path), "nobody", OTHER_GROUP)
    assert "RC=0" in proc.stdout, proc.stdout + proc.stderr


def test_a_tree_owned_by_the_service_account_is_refused(tmp_path: Path):
    proc = _trusted(_tree(tmp_path), ME, OTHER_GROUP)
    assert "RC=1" in proc.stdout, proc.stdout + proc.stderr
    assert "writable by" in proc.stdout


def test_a_group_writable_file_of_the_service_group_is_refused(tmp_path: Path):
    p = _tree(tmp_path)
    (p / "config-migrations" / "001.sh").chmod(0o664)
    proc = _trusted(p, "nobody", MY_GROUP)
    assert "RC=1" in proc.stdout, proc.stdout + proc.stderr


def test_a_world_writable_file_is_refused(tmp_path: Path):
    p = _tree(tmp_path)
    (p / "config-migrations" / "001.sh").chmod(0o666)
    proc = _trusted(p, "nobody", OTHER_GROUP)
    assert "RC=1" in proc.stdout, proc.stdout + proc.stderr


def test_a_symlink_into_a_writable_place_is_refused(tmp_path: Path):
    p = _tree(tmp_path)
    outside = tmp_path / "drop"
    outside.mkdir()
    outside.chmod(0o777)  # world-writable, no sticky bit
    (p / "data-migrations").symlink_to(outside)
    try:
        proc = _trusted(p, "nobody", OTHER_GROUP)
    finally:
        outside.chmod(0o755)
    assert "RC=1" in proc.stdout, proc.stdout + proc.stderr


def test_a_writable_directory_above_the_tree_is_refused(tmp_path: Path):
    p = _tree(tmp_path)
    tmp_path.chmod(0o777)  # the service account could swap the tree out
    try:
        proc = _trusted(p, "nobody", OTHER_GROUP)
    finally:
        tmp_path.chmod(0o755)
    assert "RC=1" in proc.stdout, proc.stdout + proc.stderr


def test_skipped_directories_do_not_count(tmp_path: Path):
    # the issue tracker's database writes world-writable files; no upgrade reads them
    p = _tree(tmp_path)
    beads = p / ".beads" / "db"
    beads.mkdir(parents=True)
    (beads / "repo_state.json").write_text("{}")
    (beads / "repo_state.json").chmod(0o777)
    proc = _trusted(p, "nobody", OTHER_GROUP)
    assert "RC=0" in proc.stdout, proc.stdout + proc.stderr


def test_a_path_through_a_symlink_is_refused(tmp_path: Path):
    # The check resolves the path but upgrade.sh gets the path as given: a
    # symlink the service account controls could be repointed in between.
    p = _tree(tmp_path)
    link = tmp_path / "link"
    link.symlink_to(p)
    proc = _trusted(link, "nobody", OTHER_GROUP)
    assert "RC=1" in proc.stdout, proc.stdout + proc.stderr
    assert "canonical" in proc.stdout


def test_a_dangling_link_inside_the_tree_is_trusted(tmp_path: Path):
    # a fresh checkout has library/web-v2/covers -> ../covers with no target yet;
    # creating the target needs write access the check already refuses
    p = _tree(tmp_path)
    (p / "web").mkdir()
    (p / "web" / "covers").symlink_to("../covers")
    proc = _trusted(p, "nobody", OTHER_GROUP)
    assert "RC=0" in proc.stdout, proc.stdout + proc.stderr


def test_a_dangling_link_out_of_the_tree_is_refused(tmp_path: Path):
    # its target could later be created where the service account can write
    p = _tree(tmp_path)
    (p / "data-migrations").symlink_to(tmp_path / "not-yet")
    proc = _trusted(p, "nobody", OTHER_GROUP)
    assert "RC=1" in proc.stdout, proc.stdout + proc.stderr
    assert "points outside" in proc.stdout


def test_a_dangling_link_into_an_unscanned_directory_is_refused(tmp_path: Path):
    p = _tree(tmp_path)
    (p / ".beads").mkdir()
    (p / "data-migrations").symlink_to(".beads/later")
    proc = _trusted(p, "nobody", OTHER_GROUP)
    assert "RC=1" in proc.stdout, proc.stdout + proc.stderr
    assert "unscanned" in proc.stdout


def test_a_missing_or_relative_path_is_refused(tmp_path: Path):
    assert "RC=1" in _trusted(tmp_path / "nope", "nobody", OTHER_GROUP).stdout
    assert "RC=1" in _trusted(Path("relative/proj"), "nobody", OTHER_GROUP).stdout


def test_both_upgrade_paths_call_the_check_with_the_literal_service_account():
    text = HELPER.read_text()
    calls = [line.strip() for line in text.splitlines() if "$(_project_tree_trusted " in line]
    assert len(calls) == 2, calls
    assert all('"$project_path" audiobooks audiobooks' in c for c in calls), calls
