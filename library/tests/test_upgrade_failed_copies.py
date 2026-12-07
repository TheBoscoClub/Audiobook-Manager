"""A failed copy of an installed file fails the upgrade (bd Audiobook-Manager-so9c).

do_upgrade runs with errexit off, so a cp or rsync that fails returned
nothing to anyone: the upgrade reported complete over stale installed
files. Each copy step now joins failed_steps. The fault goes in through the
input: a read-only target directory makes the real cp/rsync fail.
"""

from __future__ import annotations

import os
import shutil
from pathlib import Path

import pytest

from tests.test_installed_uninstaller_and_dev_dir import (
    UPGRADE_SH,
    _bash,
    _main_caller_block,
    _upgrade_prelude,
)

pytestmark = [
    pytest.mark.requires_repo_source,
    pytest.mark.skipif(os.geteuid() == 0, reason="root writes through a read-only mode"),
]


def _do_upgrade_through(marker: str) -> str:
    """do_upgrade from its start up to ``marker``, joined to its real result block."""
    text = UPGRADE_SH.read_text()
    start = text.index("do_upgrade() {")
    mid = text.index(marker, start)
    tail = text.index("    # Result. Return BEFORE set -e", mid)
    end = text.index("\n}\n", tail)
    return text[start:mid] + text[tail:end] + "\n}\n"


def _trees(tmp_path: Path) -> tuple[Path, Path]:
    project = tmp_path / "release"
    for d in ("scripts", "lib", "library/backend", "converter"):
        (project / d).mkdir(parents=True)
    (project / "scripts" / "audiobook-x").write_text("#!/bin/bash\necho new\n")
    (project / "upgrade.sh").write_text("#!/bin/bash\n")
    (project / "uninstall.sh").write_text("#!/bin/bash\n")
    (project / "lib" / "audiobook-config.sh").write_text("# new cfg\n")
    (project / "library" / "backend" / "api.py").write_text("NEW = 22\n")
    (project / "converter" / "c.py").write_text("NEW = 22\n")
    (project / "VERSION").write_text("9.9.9\n")
    target = tmp_path / "install"
    for d in ("scripts", "lib", "library/backend", "converter"):
        (target / d).mkdir(parents=True)
    (target / "scripts" / "audiobook-x").write_text("#!/bin/bash\necho old\n")
    (target / "lib" / "audiobook-config.sh").write_text("# old cfg\n")
    (target / "library" / "backend" / "api.py").write_text("OLD = 1\n")
    (target / "converter" / "c.py").write_text("OLD = 1\n")
    return project, target


def _run(tmp_path: Path, project: Path, target: Path, marker: str):
    script = (
        "set -e\n"
        + _upgrade_prelude()
        + "DRY_RUN=false\nSKIP_SERVICE_LIFECYCLE=true\n"
        + "prepare_python_environment() { return 0; }\n"
        + _do_upgrade_through(marker)
        + f'PROJECT_DIR="{project}"\nTARGET_DIR="{target}"\n'
        + _main_caller_block()
        + 'echo "CALLER-REPORTED-SUCCESS"\n'
    )
    return _bash(script)


SYSTEMD_MARKER = "    # Upgrade systemd templates (stored in installation)\n"


@pytest.mark.parametrize(
    "fault,where,expect",
    [
        # a read-only directory and file: cp cannot write
        ("readonly", "scripts", "scripts/"),
        ("readonly", "lib", "audiobook-config.sh"),
        # rsync, as owner, makes a read-only directory writable for itself, so
        # its fault is a release missing the tree to sync
        ("no-source", "library", "library/"),
        ("no-source", "converter", "converter/"),
    ],
)
def test_a_failed_copy_fails_the_upgrade(tmp_path: Path, fault: str, where: str, expect: str):
    project, target = _trees(tmp_path)
    ro = target / where
    files: list[Path] = []
    if fault == "no-source":
        shutil.rmtree(project / where)
    else:
        files = [f for f in ro.iterdir() if f.is_file()]
        for f in files:
            f.chmod(0o444)  # overwriting a file needs write on the file, not the directory
        ro.chmod(0o555)
    try:
        proc = _run(tmp_path, project, target, SYSTEMD_MARKER)
    finally:
        ro.chmod(0o755)
        for f in files:
            f.chmod(0o644)
    out = proc.stdout + proc.stderr
    assert proc.returncode == 1, out
    failed = [line for line in proc.stdout.splitlines() if "FAILED: " in line]
    assert any(expect in line for line in failed), out
    assert "CALLER-REPORTED-SUCCESS" not in out


def test_all_copies_succeed_and_the_upgrade_passes(tmp_path: Path):
    project, target = _trees(tmp_path)
    proc = _run(tmp_path, project, target, SYSTEMD_MARKER)
    out = proc.stdout + proc.stderr
    assert "CALLER-REPORTED-SUCCESS" in out, out
    assert "FAILED: " not in out
    assert (target / "lib" / "audiobook-config.sh").read_text() == "# new cfg\n"
    assert (target / "library" / "backend" / "api.py").read_text() == "NEW = 22\n"
    assert (target / "converter" / "c.py").read_text() == "NEW = 22\n"
