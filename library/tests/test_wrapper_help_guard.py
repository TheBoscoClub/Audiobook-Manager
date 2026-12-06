"""Every installed command answers -h/--help before it does anything (bd Audiobook-Manager-h6e).

``audiobook-convert --help`` once ignored the flag and started a second
converter loop; the post-upgrade check in ``.claude/rules/testing.md`` runs
every wrapper with ``--help``, so a command that ignores it acts on the host.

The installed command set is what install.sh links: every ``scripts/audiobook-*``
plus the keys of ``SCRIPT_ALIASES``. Each must either open with the help guard
as its first statement, or be listed in ``PARSES_HELP_ITSELF`` (read and
confirmed to parse ``--help`` before any work). No script is executed here:
only the guard block, cut out of the file, is run.
"""

from __future__ import annotations

import re
import subprocess
from pathlib import Path

import pytest

pytestmark = pytest.mark.requires_repo_source

REPO = Path(__file__).resolve().parents[2]
SCRIPTS = REPO / "scripts"

# Commands whose own parser handles --help before any work (read 2026-12-06)
PARSES_HELP_ITSELF = {
    "audiobook-maintenance",  # maintenance_cli.py argparse
    "audiobook-user",  # library/auth/cli.py argparse
    "audiobook-migrate",  # migrate-api.sh parses --help first
    "audiobook-upgrade",  # upgrade.sh parses --help first
    "audiobook-translations",  # its command dispatch answers -h/--help
    "embed-cover-art.py",  # argparse
    "sampler-reconcile.py",  # argparse
    "sampler-burst.sh",  # parses -h/--help first
}

GUARD_OPEN = 'case "${1:-}" in'


def alias_map(path: Path) -> dict[str, str]:
    text = path.read_text()
    block = re.search(r"declare -A SCRIPT_ALIASES=\((.*?)\n\)", text, re.S)
    assert block, f"no SCRIPT_ALIASES in {path.name}"
    return dict(re.findall(r'\["([^"]+)"\]="([^"]+)"', block.group(1)))


def installed_commands() -> list[str]:
    names = set(alias_map(REPO / "install.sh"))
    names |= {p.name for p in SCRIPTS.glob("audiobook-*") if p.is_file()}
    return sorted(names)


def first_statement_lines(path: Path) -> list[str]:
    """Lines from the first statement on (shebang, comments, blanks skipped)."""
    lines = path.read_text().splitlines()
    for i, line in enumerate(lines):
        s = line.strip()
        if i == 0 and s.startswith("#!"):
            continue
        if not s or s.startswith("#"):
            continue
        return lines[i:]
    return []


def guard_block(path: Path) -> str | None:
    body = first_statement_lines(path)
    if not body or body[0].strip() != GUARD_OPEN:
        return None
    for j, line in enumerate(body):
        if line.strip() == "esac":
            return "\n".join(body[: j + 1])
    return None


def test_installer_and_upgrader_agree_on_the_command_names():
    assert alias_map(REPO / "install.sh") == alias_map(REPO / "upgrade.sh")


def test_every_installed_command_has_a_source_file():
    missing = [n for n in installed_commands() if not (SCRIPTS / n).is_file()]
    assert missing == []


def test_every_installed_command_opens_with_the_help_guard():
    unguarded = [
        n
        for n in installed_commands()
        if n not in PARSES_HELP_ITSELF and guard_block(SCRIPTS / n) is None
    ]
    assert unguarded == [], f"commands that would act on --help: {unguarded}"


@pytest.mark.parametrize("name", [n for n in installed_commands() if n not in PARSES_HELP_ITSELF])
@pytest.mark.parametrize("flag", ["-h", "--help"])
def test_guard_prints_usage_and_exits_zero(name: str, flag: str, tmp_path: Path):
    block = guard_block(SCRIPTS / name)
    if block is None:
        pytest.fail(f"{name} has no help guard")
    proc = subprocess.run(
        ["bash", "-c", block, name, flag],
        capture_output=True,
        text=True,
        timeout=10,
        cwd=tmp_path,
        env={"PATH": "/usr/bin:/bin"},
    )
    assert proc.returncode == 0, proc.stderr
    assert proc.stdout.startswith("Usage: "), proc.stdout


def test_guard_lets_other_arguments_through(tmp_path: Path):
    block = guard_block(SCRIPTS / "build-conversion-queue")
    assert block is not None
    proc = subprocess.run(
        ["bash", "-c", block + "\necho passed-through", "x", "--rebuild"],
        capture_output=True,
        text=True,
        timeout=10,
        cwd=tmp_path,
        env={"PATH": "/usr/bin:/bin"},
    )
    assert proc.stdout.strip() == "passed-through"
