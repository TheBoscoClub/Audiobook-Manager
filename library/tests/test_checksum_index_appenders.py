"""Shell index appenders must not index an unreadable file (bd Audiobook-Manager-8wne).

``head | md5sum`` without pipefail hashed empty input for a file head could not
read, filing it under the empty-input MD5 and creating false duplicate groups.
The function is extracted from each script and run in isolation.
"""

import os
import re
import subprocess
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).parent.parent.parent / "scripts"
EMPTY_MD5 = "d41d8cd98f00b204e9800998ecf8427e"

CASES = [
    ("move-staged-audiobooks", "generate_library_checksum", "library_checksums.idx"),
    ("download-new-audiobooks", "generate_source_checksum", "source_checksums.idx"),
]


def _run(script, func, tmp_path, target):
    text = (SCRIPTS / script).read_text()
    body = re.search(rf"^{func}\(\) \{{\n.*?^\}}\n", text, re.S | re.M)
    assert body, func
    harness = (
        'log() { echo "$1" >&2; }\n'
        + body.group(0)
        + f'AUDIOBOOKS_DATA="{tmp_path}"\n{func} "{target}"\n'
    )
    return subprocess.run(["bash", "-c", harness], capture_output=True, text=True, check=False)


@pytest.mark.skipif(os.geteuid() == 0, reason="root reads mode-000 files")
@pytest.mark.parametrize("script,func,idx", CASES)
def test_unreadable_file_is_not_indexed(tmp_path, script, func, idx):
    target = tmp_path / "locked.aaxc"
    target.write_bytes(b"data" * 10)
    target.chmod(0)
    try:
        _run(script, func, tmp_path, target)
    finally:
        target.chmod(0o600)
    index = tmp_path / ".index" / idx
    assert EMPTY_MD5 not in (index.read_text() if index.exists() else "")


@pytest.mark.parametrize("script,func,idx", CASES)
def test_readable_file_is_indexed(tmp_path, script, func, idx):
    target = tmp_path / "ok.aaxc"
    target.write_bytes(b"data" * 10)
    _run(script, func, tmp_path, target)
    assert f"|{target}" in (tmp_path / ".index" / idx).read_text()
