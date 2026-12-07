"""The root upgrade helper never follows a path the service account controls (bd Audiobook-Manager-ur75.4).

The control directory belongs to the service account, so any path root opens,
chowns or chmods inside it can be a planted symlink to any file on the host.
Root now touches nothing there by path: status writes and the request read run
as the service account (runuser), the directory is only created if missing
(ownership set without following links), and the Caddy mirror is written only
into a root-owned directory the service account cannot write.
"""

from __future__ import annotations

import os
import re
import subprocess
from pathlib import Path

import pytest

pytestmark = [
    pytest.mark.requires_repo_source,
    pytest.mark.skipif(
        os.geteuid() == 0, reason="non-root runner: _as_service runs commands as-is"
    ),
]

HELPER = Path(__file__).resolve().parents[2] / "scripts" / "upgrade-helper-process"


def _fn(name: str) -> str:
    text = HELPER.read_text()
    start = text.index(f"{name}() {{")
    end = text.index("\n}\n", start) + 3
    return text[start:end]


def _bash(script: str, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["bash", "-c", script, "t", *args], capture_output=True, text=True, timeout=30
    )


def test_write_status_neither_chowns_nor_chmods_the_status_file():
    body = _fn("write_status")
    assert not re.search(
        r'\bch(own|mod)\b[^\n]*STATUS_FILE"', body.replace("CADDY_STATUS_FILE", "")
    ), body
    assert "_as_service" in body


def test_the_request_is_read_as_the_service_account():
    text = HELPER.read_text()
    assert 'REQUEST=$(_as_service cat "$REQUEST_FILE")' in text
    assert 'REQUEST=$(cat "$REQUEST_FILE")' not in text


def test_a_control_dir_that_is_a_symlink_is_refused(tmp_path: Path):
    victim = tmp_path / "victim"
    victim.mkdir()
    victim.chmod(0o700)
    link = tmp_path / ".control"
    link.symlink_to(victim)
    proc = _bash(_fn("_ensure_control_dir") + '_ensure_control_dir "$1"; echo "RC=$?"', str(link))
    assert "RC=1" in proc.stdout, proc.stdout + proc.stderr
    assert (victim.stat().st_mode & 0o777) == 0o700


def test_a_missing_control_dir_is_created(tmp_path: Path):
    d = tmp_path / ".control"
    # chown -h to the service account fails for a non-root runner; creation is what is tested
    script = (
        "chown() { :; }\n" + _fn("_ensure_control_dir") + '_ensure_control_dir "$1"; echo "RC=$?"'
    )
    proc = _bash(script, str(d))
    assert "RC=0" in proc.stdout, proc.stdout + proc.stderr
    assert d.is_dir() and not d.is_symlink()


def test_caddy_mirror_only_into_a_directory_no_one_else_can_write(tmp_path: Path):
    # owned by the helper's own user (root in production; this runner here)
    fn = _fn("_caddy_mirror_dir_ok") + '_caddy_mirror_dir_ok "$1"; echo "RC=$?"'
    mine = tmp_path / "caddy"
    mine.mkdir()
    mine.chmod(0o755)
    assert "RC=0" in _bash(fn, str(mine)).stdout
    mine.chmod(0o775)  # group-writable: the group could plant a symlink
    assert "RC=1" in _bash(fn, str(mine)).stdout
    assert "RC=1" in _bash(fn, "/etc").stdout  # someone else's (root's) directory
    assert "RC=1" in _bash(fn, "/tmp").stdout


def test_upgrade_sh_writes_the_preflight_report_as_the_service_account():
    # upgrade.sh runs as root under the helper; it must not mv/chmod/chown by path in .control
    text = (HELPER.parents[1] / "upgrade.sh").read_text()
    # no path operation on the report anywhere (generate_preflight and the GitHub --check branch)
    assert not re.search(r'\b(chmod|chown|mv)\b[^\n]*"\$preflight_file"', text)
    assert text.count('_write_preflight_report "$control_dir" "$preflight_file" "$tmp_file"') == 2
    start = text.index("_write_preflight_report() {")
    body = text[start : text.index("\n}\n", start)]
    assert 'runuser -u audiobooks -- bash -c "$write"' in body
