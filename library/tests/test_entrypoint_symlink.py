"""Scripts started through a /usr/local/bin symlink find their helpers.

Production starts the converter and the downloader as
``/usr/local/bin/audiobook-convert`` and ``/usr/local/bin/audiobook-download``,
symlinks into ``/opt/audiobooks/scripts/``. Each script sources a helper that
sits beside its real file (``convert-helpers.sh``, ``download-retry-lib.sh``).
A ``SCRIPT_DIR`` taken from the symlink's directory looks in ``/usr/local/bin``
and misses it: the downloader exits on every run, and the converter keeps
running while converting nothing (bd Audiobook-Manager-xpql, -817n).

The layout here mirrors an install in a temp directory. The helper is a stub
that prints a marker and exits, so neither script gets past loading it; every
path the scripts read comes from the environment and points into the temp tree.
"""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

import pytest

pytestmark = pytest.mark.requires_repo_source

REPO = Path(__file__).resolve().parents[2]
SCRIPTS = Path(os.environ.get("ENTRYPOINT_SCRIPTS_UNDER_TEST", REPO / "scripts"))

CASES = [
    ("convert-audiobooks-opus-parallel", "convert-helpers.sh", "audiobook-convert"),
    ("download-new-audiobooks", "download-retry-lib.sh", "audiobook-download"),
]


@pytest.mark.parametrize(("script", "helper", "link_name"), CASES)
def test_script_run_through_symlink_loads_its_helper(tmp_path, script, helper, link_name):
    inst = tmp_path / "opt" / "audiobooks"
    (inst / "scripts").mkdir(parents=True)
    (inst / "lib").mkdir()
    (inst / "lib" / "audiobook-config.sh").write_text("# stub config\n")
    shutil.copy2(SCRIPTS / script, inst / "scripts" / script)
    (inst / "scripts" / helper).write_text('echo "HELPER-LOADED"\nexit 0\n')
    bindir = tmp_path / "bin"
    bindir.mkdir()
    (bindir / link_name).symlink_to(inst / "scripts" / script)

    data = tmp_path / "data"
    env = {
        "PATH": os.environ["PATH"],
        "HOME": str(tmp_path),
        "AUDIOBOOKS_HOME": str(inst),
        "AUDIOBOOKS_DATA": str(data),
        "AUDIOBOOKS_SOURCES": str(data / "Sources"),
        "AUDIOBOOKS_LIBRARY": str(data / "Library"),
        "AUDIOBOOKS_STAGING": str(tmp_path / "staging"),
        "AUDIOBOOKS_LOGS": str(tmp_path / "logs"),
        "AUDIOBOOKS_VAR_DIR": str(tmp_path / "var"),
        "AUDIOBOOKS_RUN_DIR": str(tmp_path / "run"),
    }
    proc = subprocess.run(
        ["bash", str(bindir / link_name)],
        env=env,
        cwd=tmp_path,
        capture_output=True,
        text=True,
        timeout=30,
    )
    assert "HELPER-LOADED" in proc.stdout, (
        f"{link_name} did not load {helper} beside its real file:\n{proc.stderr[-800:]}"
    )
