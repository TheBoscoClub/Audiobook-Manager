"""bd Audiobook-Manager-ur75.7: lib/audiobook-config.sh exported every
identifier key from a config file, LD_PRELOAD and BASH_ENV included, into
root processes that source it (upgrade helper, operator sudo commands)."""

import subprocess
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]


def _load(tmp_path: Path, lines: str) -> dict[str, str]:
    conf_dir = tmp_path / ".config" / "audiobooks"
    conf_dir.mkdir(parents=True)
    (conf_dir / "audiobooks.conf").write_text(lines)
    script = f"""
        source "{REPO}/lib/audiobook-config.sh" 2>/dev/null
        for k in LD_PRELOAD LD_LIBRARY_PATH BASH_ENV PYTHONPATH PROMPT_COMMAND AUDIOBOOKS_TEST_KEY; do
            printf '%s=%s\\n' "$k" "${{!k-<unset>}}"
        done
    """
    proc = subprocess.run(
        ["env", "-i", f"HOME={tmp_path}", "PATH=/usr/bin:/bin", "bash", "-c", script],
        capture_output=True,
        text=True,
        check=False,
        timeout=60,
    )
    return dict(line.split("=", 1) for line in proc.stdout.splitlines() if "=" in line)


def test_loader_never_exports_loader_or_shell_hook_variables(tmp_path):
    got = _load(
        tmp_path,
        "LD_PRELOAD=/tmp/evil.so\nLD_LIBRARY_PATH=/tmp/evil\nBASH_ENV=/tmp/evil.sh\n"
        "PYTHONPATH=/tmp/evil\nPROMPT_COMMAND=touch /tmp/evil\nAUDIOBOOKS_TEST_KEY=kept\n",
    )
    assert got["AUDIOBOOKS_TEST_KEY"] == "kept"
    for k in ("LD_PRELOAD", "LD_LIBRARY_PATH", "BASH_ENV", "PYTHONPATH", "PROMPT_COMMAND"):
        assert got[k] == "<unset>", (k, got[k])
