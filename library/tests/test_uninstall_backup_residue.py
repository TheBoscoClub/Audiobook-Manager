"""bd Audiobook-Manager-b0my.4: upgrade backups (<install root>.backup.<stamp>)
survived an uninstall, even with --delete-data, and the orphan scan said
'Clean' because it never looked for them."""

import subprocess
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]


def _scan(home: Path) -> str:
    script = f"""
        RED="" GREEN="" YELLOW="" BOLD="" DIM="" NC=""
        log_warn() {{ echo "WARN $*"; }}
        _UNINSTALL_TMP_ROOT=/nonexistent
        source <(sed -n '/^scan_for_orphans()/,/^}}/p' "{REPO}/uninstall.sh")
        HOME="{home}" scan_for_orphans ""
    """
    proc = subprocess.run(
        ["bash", "-c", script], capture_output=True, text=True, check=False, timeout=60
    )
    return proc.stdout + proc.stderr


def test_orphan_scan_reports_upgrade_backups(tmp_path):
    backup = tmp_path / ".local" / "lib" / "audiobooks.backup.20261111-154837"
    backup.mkdir(parents=True)
    out = _scan(tmp_path)
    assert str(backup) in out, out
    assert "Clean" not in out, out


def test_orphan_scan_clean_without_backups(tmp_path):
    out = _scan(tmp_path)
    assert "Clean" in out, out
