"""Which in-tree TLS key the proxy may read after an upgrade (bd Audiobook-Manager-ur75.5).

The install tree is root:root. The proxy runs as the service account and loads
the key from AUDIOBOOKS_CERTS, which defaults to library/certs inside the
tree. The key it uses must be root:audiobooks 0640; a key left in library/certs
when AUDIOBOOKS_CERTS points elsewhere is stale and becomes root:root 0600. If
the cert dir cannot be resolved, the in-tree key stays readable (fail safe for
the proxy). A symlinked key or certs dir is never touched.

The real functions are cut out of upgrade.sh. A stub sudo runs `env` (the
resolution) and records every other command instead of running it; the
installed config library is a fixture that sets AUDIOBOOKS_CERTS.
"""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

import pytest

pytestmark = pytest.mark.requires_repo_source

UPGRADE = Path(__file__).resolve().parents[2] / "upgrade.sh"

SUDO_STUB = """#!/bin/bash
if [[ "$1" == env ]]; then exec "$@"; fi
echo "$*" >>"$SUDO_LOG"
"""


def _fn(name: str) -> str:
    text = UPGRADE.read_text()
    start = text.index(f"{name}() {{")
    return text[start : text.index("\n}\n", start) + 3]


def _run(tmp_path: Path, certs: str | None) -> list[str]:
    target = tmp_path / "opt"
    (target / "lib").mkdir(parents=True)
    (target / "library" / "certs").mkdir(parents=True)
    (target / "library" / "certs" / "server.key").write_text("k")
    lib = "" if certs is None else f'AUDIOBOOKS_CERTS="{certs}"\n'
    if certs == "FAIL":
        lib = "exit 1\n"
    (target / "lib" / "audiobook-config.sh").write_text(lib)
    bindir = tmp_path / "bin"
    bindir.mkdir()
    (bindir / "sudo").write_text(SUDO_STUB)
    (bindir / "sudo").chmod(0o755)
    log = tmp_path / "sudo.log"
    log.touch()
    script = (
        _fn("_live_cert_dir")
        + _fn("_tree_key_readable_by_proxy")
        + (f'_tree_key_readable_by_proxy "{target}"\n')
    )
    env = {**os.environ, "PATH": f"{bindir}:{os.environ['PATH']}", "SUDO_LOG": str(log)}
    subprocess.run(["bash", "-c", script], env=env, check=True, timeout=30)
    return [ln.replace(str(target), "T") for ln in log.read_text().splitlines()]


def test_the_default_in_tree_key_is_readable_to_the_proxy(tmp_path: Path):
    ops = _run(tmp_path, str(tmp_path / "opt" / "library" / "certs"))
    assert ops == [
        "chgrp audiobooks T/library/certs/server.key",
        "chmod 640 T/library/certs/server.key",
    ]


def test_a_stale_in_tree_key_is_locked_to_root(tmp_path: Path):
    live = tmp_path / "etc-certs"
    live.mkdir()
    ops = _run(tmp_path, str(live))
    assert ops == [
        "chown root:root T/library/certs/server.key",
        "chmod 600 T/library/certs/server.key",
    ]


def test_an_unresolvable_cert_dir_keeps_the_in_tree_key_readable(tmp_path: Path):
    ops = _run(tmp_path, "FAIL")
    assert ops == [
        "chgrp audiobooks T/library/certs/server.key",
        "chmod 640 T/library/certs/server.key",
    ]


def test_a_live_key_elsewhere_in_the_tree_is_readable_too(tmp_path: Path):
    other = tmp_path / "opt" / "certs"
    other.mkdir(parents=True)
    (other / "server.key").write_text("k")
    ops = _run(tmp_path, str(other))
    assert "chgrp audiobooks T/certs/server.key" in ops
    assert "chmod 600 T/library/certs/server.key" in ops


def test_a_symlinked_key_is_not_touched(tmp_path: Path):
    target = tmp_path / "opt"
    victim = tmp_path / "victim"
    victim.write_text("v")
    key = target / "library" / "certs" / "server.key"
    key.parent.mkdir(parents=True)
    key.symlink_to(victim)
    (target / "lib").mkdir()
    (target / "lib" / "audiobook-config.sh").write_text(f'AUDIOBOOKS_CERTS="{key.parent}"\n')
    bindir = tmp_path / "bin"
    bindir.mkdir()
    (bindir / "sudo").write_text(SUDO_STUB)
    (bindir / "sudo").chmod(0o755)
    log = tmp_path / "sudo.log"
    log.touch()
    script = _fn("_live_cert_dir") + _fn("_tree_key_readable_by_proxy")
    script += f'_tree_key_readable_by_proxy "{target}"\n'
    env = {**os.environ, "PATH": f"{bindir}:{os.environ['PATH']}", "SUDO_LOG": str(log)}
    subprocess.run(["bash", "-c", script], env=env, check=True, timeout=30)
    assert log.read_text() == ""


def test_converter_scripts_get_their_execute_bit():
    # AAXtoMP3 was installed 644: the shebang rule only covered scripts/
    install = (UPGRADE.parent / "install.sh").read_text()
    assert (
        'for _exec_dir in "$target_dir/scripts" "$target_dir/converter"; do' in UPGRADE.read_text()
    )
    assert 'for _exec_dir in "$APP_DIR/scripts" "$APP_DIR/converter"; do' in install


def test_old_full_tree_leftovers_are_obsolete_root_paths():
    manifest = (UPGRADE.parent / "scripts" / "install-manifest.sh").read_text()
    block = manifest[manifest.index("OBSOLETE_ROOT_PATHS=(") :]
    block = block[: block.index("\n)\n")]
    for rel in (
        "CLAUDE.md",
        "AUDIT_REPORT_2026-02-20.md",
        ".playwright-mcp",
        "coverage.json",
        "dist",
    ):
        assert f'"{rel}"' in block, rel
    # never anything an install or upgrade still ships or reads
    for kept in ("reference-system.yml", "migrate-api.sh", "docker-entrypoint.sh", "data", "auth"):
        assert f'"{kept}"' not in block, kept
