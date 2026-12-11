"""AAXtoMP3 --no-clobber skip path and errexit toggles (bd Audiobook-Manager-q8e).

The converter runs here against stub ffprobe/ffmpeg scripts in a temp dir and a
fake .aax file, so no real audio, library or installed app is touched.
"""

from __future__ import annotations

import os
import re
import subprocess
from pathlib import Path

import pytest

pytestmark = pytest.mark.requires_repo_source

REPO = Path(__file__).resolve().parents[2]
CONVERTER = REPO / "converter" / "AAXtoMP3"

FFPROBE_STUB = """#!/bin/bash
cat >&2 <<'OUT'
  Metadata:
    title           : Quiet Harbour
    artist          : An Author
    album_artist    : An Author
    genre           : Fiction
  Stream #0:0: Audio: aac, 44100 Hz, stereo, fltp, 64 kb/s
    bitrate         : 64 kb/s
OUT
"""


def run_converter(tmp_path: Path, output_exists: bool) -> subprocess.CompletedProcess:
    bindir = tmp_path / "bin"
    bindir.mkdir()
    for name, body in (("ffprobe", FFPROBE_STUB), ("ffmpeg", "#!/bin/bash\nexit 1\n")):
        stub = bindir / name
        stub.write_text(body)
        stub.chmod(0o755)
    target = tmp_path / "target"
    (target / "Fiction" / "An Author" / "Quiet Harbour").parent.mkdir(parents=True)
    if output_exists:
        (target / "Fiction" / "An Author" / "Quiet Harbour").mkdir()
    source = tmp_path / "B0TEST0001_Quiet_Harbour-LC_128_44100_stereo.aax"
    source.write_bytes(b"\0" * 64)
    env = {
        "PATH": f"{bindir}:{os.environ['PATH']}",
        "HOME": str(tmp_path / "home"),
        "AUDIOBOOKS_VENV_PYTHON": "python3",
    }
    (tmp_path / "home").mkdir()
    return subprocess.run(
        ["bash", str(CONVERTER), "-A", "0123abcd", "-n", "-t", str(target), str(source)],
        env=env,
        cwd=tmp_path,
        capture_output=True,
        text=True,
        timeout=60,
    )


def test_noclobber_skips_an_existing_output_directory(tmp_path):
    proc = run_converter(tmp_path, output_exists=True)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert "Skipping to avoid overwriting" in proc.stdout
    assert "unbound variable" not in proc.stderr


def test_errexit_toggles_do_not_set_positional_parameters():
    # `set +e errexit` is not `set +o errexit`: it sets $1 to the word "errexit".
    text = CONVERTER.read_text()
    offenders = [
        n
        for n, line in enumerate(text.splitlines(), 1)
        if re.match(r"\s*set [+-]e errexit\b", line)
    ]
    assert not offenders, f"set -e/+e followed by a bare word on lines {offenders}"
