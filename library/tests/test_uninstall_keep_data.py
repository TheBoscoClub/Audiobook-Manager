"""Tests for uninstall.sh --keep-data user-state preservation.

These exercise the bash `stage_preserved_state` / `restore_preserved_state`
helpers end-to-end by running uninstall.sh in --user mode against a scratch
$HOME. User mode is chosen because:

  * It needs no sudo and mutates nothing outside $HOME.
  * It exercises the same staging helpers the system path uses.
  * systemctl is a call-recording stub on PATH (``systemctl_stub``): user-mode
    uninstall would otherwise stop and disable every audiobook* unit of the
    live ``systemctl --user`` manager of whoever runs the suite.

The bug this guards against (v8.1.0.1): `--keep-data` used to only preserve
/srv/audiobooks/{Library,Sources,Supplements} and happily wiped
/var/lib/audiobooks — losing the SQLite DB, auth.db, covers cache, and the
user's audiobooks.conf. The fix stages those items before the wipe and
restores them after. These tests fail loudly if any of those items goes
missing again.
"""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

import pytest

# As root the uninstaller puts /usr/bin ahead of the systemctl stub: the real
# system manager would answer. Never run these as root.
pytestmark = [
    pytest.mark.requires_repo_source,
    pytest.mark.skipif(os.geteuid() == 0, reason="uninstall tests never run as root"),
]

PROJECT_ROOT = Path(__file__).resolve().parents[2]
UNINSTALL = PROJECT_ROOT / "uninstall.sh"


def runtime_root(fake_home: Path) -> Path:
    """Stand-in for /tmp that the uninstaller's /tmp/audiobook* sweep uses."""
    root = fake_home.parent / "runtime-tmp"
    root.mkdir(exist_ok=True)
    return root


SYSTEMCTL_STUB = """#!/bin/bash
# Test stand-in for systemctl: records each call and never runs the real one, so a
# test cannot reach a live systemd manager. List queries print nothing (no units).
# SYSTEMCTL_STUB_UNIT_FILES: lines printed for list-unit-files.
# SYSTEMCTL_STUB_ACTIVE=1: is-active succeeds. SYSTEMCTL_STUB_RELOAD_RC: reload's exit code.
printf '%s\\n' "$*" >>"__LOG__"
for arg in "$@"; do
    case "$arg" in
        list-unit-files)
            [[ -n "${SYSTEMCTL_STUB_UNIT_FILES:-}" ]] && printf '%s\\n' "$SYSTEMCTL_STUB_UNIT_FILES"
            exit 0
            ;;
        is-active) [[ "${SYSTEMCTL_STUB_ACTIVE:-0}" == "1" ]] && exit 0 || exit 3 ;;
        reload) exit "${SYSTEMCTL_STUB_RELOAD_RC:-0}" ;;
    esac
done
exit 0
"""


def systemctl_stub(base: Path) -> tuple[Path, Path]:
    """Create <base>/stub-bin/systemctl (see SYSTEMCTL_STUB); return (bin dir, call log)."""
    bindir = base / "stub-bin"
    bindir.mkdir(exist_ok=True)
    log = base / "systemctl-calls.log"
    stub = bindir / "systemctl"
    stub.write_text(SYSTEMCTL_STUB.replace("__LOG__", str(log)))
    stub.chmod(0o755)
    return bindir, log


def stubbed_path(bindir: Path) -> str:
    return f"{bindir}{os.pathsep}{os.environ.get('PATH', '')}"


def systemctl_log(fake_home: Path) -> Path:
    """The call log of the systemctl stub _run_uninstall put on PATH for fake_home."""
    return fake_home.parent / "systemctl-calls.log"


def _no_user_bus(env: dict, tmp: Path) -> None:
    """Second fence behind the stub: no real ``systemctl --user`` can reach a user manager."""
    env.pop("DBUS_SESSION_BUS_ADDRESS", None)
    run = tmp / "xdg-runtime-empty"
    run.mkdir(mode=0o700, exist_ok=True)
    env["XDG_RUNTIME_DIR"] = str(run)


def _run_uninstall(fake_home: Path, *extra_args: str) -> subprocess.CompletedProcess:
    # Without the runtime-root seam a user-mode uninstall sweeps the HOST's
    # /tmp/audiobook* entries owned by the test user (another run's test tree,
    # a dev staging dir). Refuse to run an uninstall.sh that lacks it rather
    # than delete them (Audiobook-Manager-b49).
    if "AUDIOBOOKS_UNINSTALL_TMP_ROOT" not in UNINSTALL.read_text():
        pytest.fail("uninstall.sh lacks AUDIOBOOKS_UNINSTALL_TMP_ROOT; refusing to sweep real /tmp")
    env = os.environ.copy()
    # Scrub any AUDIOBOOKS_* vars that may have been set during test-suite
    # runs; they would leak into uninstall.sh and cause it to touch real
    # host paths. User-mode uninstall must be hermetic under $HOME.
    for key in list(env):
        if key.startswith("AUDIOBOOKS_"):
            del env[key]
    env["HOME"] = str(fake_home)
    env["AUDIOBOOKS_UNINSTALL_TMP_ROOT"] = str(runtime_root(fake_home))
    # remove_systemd_units queries `systemctl --user` and stops/disables every
    # audiobook* unit it finds: in a test that must be a stub, never the live
    # user manager of whoever runs the suite.
    bindir, _log = systemctl_stub(fake_home.parent)
    env["PATH"] = stubbed_path(bindir)
    _no_user_bus(env, fake_home.parent)
    return subprocess.run(
        ["bash", str(UNINSTALL), "--user", "--force", *extra_args],
        capture_output=True,
        text=True,
        env=env,
        check=False,
        timeout=120,
    )


def _populate_fake_user_install(home: Path) -> dict[str, Path]:
    """Create the files uninstall.sh should preserve under --keep-data."""
    cfg = home / ".config" / "audiobooks"
    state = home / ".local" / "var" / "lib" / "audiobooks"
    applib = home / ".local" / "lib" / "audiobooks"

    for d in (cfg, state / "db", state / "covers", applib):
        d.mkdir(parents=True, exist_ok=True)

    paths = {
        "db": state / "db" / "audiobooks.db",
        "db_wal": state / "db" / "audiobooks.db-wal",
        "auth_db": state / "auth.db",
        "auth_key": cfg / "auth.key",
        "cover": state / "covers" / "asin123.jpg",
        "conf": cfg / "audiobooks.conf",
        "applib_marker": applib / "marker",
    }
    paths["db"].write_bytes(b"SQLITE_FAKE_DB")
    paths["db_wal"].write_bytes(b"WAL")
    paths["auth_db"].write_bytes(b"AUTH_FAKE")
    paths["auth_key"].write_text("deadbeef" * 8)
    paths["auth_key"].chmod(0o600)
    paths["cover"].write_bytes(b"\x89PNG\r\n\x1a\nFAKE")
    paths["conf"].write_text('CUSTOM_KEY="mine"\nAUDIOBOOKS_PARALLEL_JOBS="4"\n')
    paths["applib_marker"].write_text("app installed")

    return paths


@pytest.fixture()
def fake_home(tmp_path: Path):  # Generator[Path, None, None]
    home = tmp_path / "home"
    home.mkdir()
    yield home
    # tmp_path cleans itself up; nothing to restore


def test_keep_data_preserves_db_auth_covers_config(fake_home: Path) -> None:
    paths = _populate_fake_user_install(fake_home)
    original_contents = {k: p.read_bytes() for k, p in paths.items() if p.is_file()}

    result = _run_uninstall(fake_home, "--keep-data")
    assert result.returncode == 0, (
        f"uninstall.sh exited {result.returncode}\n"
        f"stdout:\n{result.stdout}\nstderr:\n{result.stderr}"
    )

    # The app directory SHOULD have been wiped
    assert not paths["applib_marker"].exists(), (
        "applib marker should have been removed (it's installed code, not state)"
    )

    # Every preserved item must still exist with the same content
    missing = [k for k, p in paths.items() if k != "applib_marker" and not p.exists()]
    assert not missing, f"--keep-data lost these preserved files: {missing}"

    for key, expected in original_contents.items():
        if key == "applib_marker":
            continue
        actual = paths[key].read_bytes()
        assert actual == expected, f"content mismatch for {key}: {paths[key]}"

    # auth.key must remain 0600 after restore (restore_preserved_state chmods it)
    mode = paths["auth_key"].stat().st_mode & 0o777
    assert mode == 0o600, f"auth.key mode drifted to {oct(mode)}"


def test_delete_data_wipes_state_dir(fake_home: Path) -> None:
    paths = _populate_fake_user_install(fake_home)

    result = _run_uninstall(fake_home, "--delete-data")
    assert result.returncode == 0, (
        f"uninstall.sh exited {result.returncode}\n"
        f"stdout:\n{result.stdout}\nstderr:\n{result.stderr}"
    )

    # --delete-data should NOT preserve any of the staged items
    should_be_gone = ("db", "db_wal", "auth_db", "auth_key", "cover", "conf")
    survivors = [k for k in should_be_gone if paths[k].exists()]
    assert not survivors, f"--delete-data should have wiped these, but they survived: {survivors}"


def test_keep_data_restores_even_when_some_items_missing(fake_home: Path) -> None:
    """Preservation must tolerate absent items (e.g. first-install with no auth.db yet)."""
    paths = _populate_fake_user_install(fake_home)

    # Simulate a user who never enabled auth: no auth.db, no auth.key
    paths["auth_db"].unlink()
    paths["auth_key"].unlink()

    result = _run_uninstall(fake_home, "--keep-data")
    assert result.returncode == 0, result.stderr

    # DB and config must still come back
    assert paths["db"].exists(), "db was lost when auth files were absent"
    assert paths["conf"].exists(), "config was lost when auth files were absent"
    assert paths["cover"].exists(), "covers were lost when auth files were absent"
    # Absent items must remain absent (don't fabricate)
    assert not paths["auth_db"].exists()
    assert not paths["auth_key"].exists()


def test_uninstall_harness_never_reaches_a_real_systemctl(fake_home: Path) -> None:
    """The uninstall's systemd step ran, and every systemctl call it made hit the stub."""
    _populate_fake_user_install(fake_home)
    log = systemctl_log(fake_home)
    result = _run_uninstall(fake_home, "--keep-data")
    assert result.returncode == 0, result.stdout + result.stderr
    assert "=== Systemd Units ===" in result.stdout
    calls = log.read_text().splitlines() if log.exists() else []
    assert calls, (
        "uninstall.sh ran systemctl, but not the stub: a real systemd manager was reachable"
    )
    assert (
        "--user list-units --type=service,timer,path,target,socket --all audiobook* --no-legend"
        in calls
    )
    assert "--user daemon-reload" in calls


def test_uninstaller_path_setup_keeps_the_stub_first(tmp_path: Path) -> None:
    """uninstall.sh adds missing system dirs to PATH without moving them ahead of the
    caller's: a prepend would put /usr/sbin/systemctl in front of the harness stub.
    Only sources the script (UNINSTALL_SH_SOURCE_ONLY) and resolves names; runs nothing."""
    bindir, log = systemctl_stub(tmp_path)
    script = (
        f'UNINSTALL_SH_SOURCE_ONLY=1 source "{UNINSTALL}"\n'
        'command -v systemctl\necho "PATH=$PATH"\n'
    )
    env = {"HOME": str(tmp_path), "PATH": f"{bindir}:/usr/bin"}
    proc = subprocess.run(
        ["/bin/bash", "-c", script], capture_output=True, text=True, env=env, check=False
    )
    lines = proc.stdout.splitlines()
    assert lines and lines[0] == str(bindir / "systemctl"), proc.stdout + proc.stderr
    path = lines[-1].removeprefix("PATH=").split(":")
    assert path[:2] == [str(bindir), "/usr/bin"], path
    assert {"/usr/sbin", "/usr/local/bin", "/bin"} <= set(path), (
        "a missing system dir was not added"
    )
    assert not log.exists(), "sourcing uninstall.sh ran systemctl"


def test_uninstall_script_is_executable() -> None:
    """Guard against accidental chmod -x on uninstall.sh."""
    assert UNINSTALL.exists(), f"{UNINSTALL} missing"
    assert os.access(UNINSTALL, os.X_OK), f"{UNINSTALL} not executable"


@pytest.fixture(autouse=True)
def _skip_if_bash_missing() -> None:
    if shutil.which("bash") is None:
        pytest.skip("bash not available")
