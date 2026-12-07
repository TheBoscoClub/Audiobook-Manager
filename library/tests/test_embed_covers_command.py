"""The installed audiobook-embed-covers command works without mutagen in system Python (bd Audiobook-Manager-b0my.11).

A system install links /usr/local/bin/audiobook-embed-covers straight to
scripts/embed-cover-art.py, whose shebang is the system python3; mutagen
lives only in the app's venv (<app>/library/venv). The script must find that
venv beside itself and run there.
"""

from __future__ import annotations

import shutil
import subprocess
import sys
from pathlib import Path

import pytest

pytestmark = pytest.mark.requires_repo_source

REPO = Path(__file__).resolve().parents[2]
SYSTEM_PY = Path("/usr/bin/python3")


def _system_python_lacks_mutagen() -> bool:
    if not SYSTEM_PY.exists():
        return False
    proc = subprocess.run([str(SYSTEM_PY), "-I", "-c", "import mutagen"], capture_output=True)
    return proc.returncode != 0


needs_bare_python = pytest.mark.skipif(
    not _system_python_lacks_mutagen(), reason="system python3 has mutagen: nothing to reproduce"
)


def _app_tree(tmp: Path, with_venv: bool) -> Path:
    """A copy of the installed layout: <app>/scripts/embed-cover-art.py, <app>/library/venv/bin/python."""
    app = tmp / "app"
    (app / "scripts").mkdir(parents=True)
    shutil.copy2(REPO / "scripts" / "embed-cover-art.py", app / "scripts" / "embed-cover-art.py")
    shutil.copytree(REPO / "library" / "scanner", app / "library" / "scanner")
    shutil.copy2(REPO / "library" / "config.py", app / "library" / "config.py")
    if with_venv:
        vbin = app / "library" / "venv" / "bin"
        vbin.mkdir(parents=True)
        py = vbin / "python"
        # stands in for the app venv: the project venv's interpreter, which has mutagen
        py.write_text(f'#!/bin/bash\nexec "{sys.executable}" "$@"\n')
        py.chmod(0o755)
    return app


@needs_bare_python
def test_help_runs_under_the_app_venv_when_system_python_lacks_mutagen(tmp_path: Path):
    app = _app_tree(tmp_path, with_venv=True)
    proc = subprocess.run(
        [str(SYSTEM_PY), str(app / "scripts" / "embed-cover-art.py"), "--help"],
        capture_output=True,
        text=True,
        timeout=60,
        env={"PATH": "/usr/bin:/bin", "AUDIOBOOKS_SKIP_USER_GATE": "1"},
    )
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert proc.stdout.startswith("usage:"), proc.stdout


@needs_bare_python
def test_without_a_venv_it_still_says_mutagen_is_missing(tmp_path: Path):
    app = _app_tree(tmp_path, with_venv=False)
    proc = subprocess.run(
        [str(SYSTEM_PY), str(app / "scripts" / "embed-cover-art.py"), "--help"],
        capture_output=True,
        text=True,
        timeout=60,
        env={"PATH": "/usr/bin:/bin", "AUDIOBOOKS_SKIP_USER_GATE": "1"},
    )
    assert proc.returncode == 1
    assert "mutagen is required" in proc.stdout + proc.stderr


def test_user_install_wrapper_uses_the_same_command_name():
    text = (REPO / "install.sh").read_text()
    assert '["embed-cover-art.py"]="audiobook-embed-covers"' in text
    assert 'audiobook-embed-cover"' not in text and "audiobook-embed-cover " not in text


def test_library_path_comes_from_the_installation_config(tmp_path: Path):
    # The command once read only the environment, so run by hand it looked in
    # the built-in /srv/audiobooks/Library, not the configured library.
    app = _app_tree(tmp_path, with_venv=False)
    conf = tmp_path / "home" / ".config" / "audiobooks"
    conf.mkdir(parents=True)
    lib = tmp_path / "configured-library"
    (conf / "audiobooks.conf").write_text(f"AUDIOBOOKS_LIBRARY={lib}\n")
    proc = subprocess.run(
        [sys.executable, str(app / "scripts" / "embed-cover-art.py"), "--help"],
        capture_output=True,
        text=True,
        timeout=60,
        env={
            "PATH": "/usr/bin:/bin",
            "HOME": str(tmp_path / "home"),
            "COLUMNS": "1000",  # argparse must not wrap the path
            "AUDIOBOOKS_SKIP_USER_GATE": "1",
        },
    )
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert f"(default: {lib})" in proc.stdout, proc.stdout
