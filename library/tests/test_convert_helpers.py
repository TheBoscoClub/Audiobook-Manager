"""Converter helpers for .aax sources (bd Audiobook-Manager-xpql).

Audible refuses .aaxc licences for some purchases, so the downloader falls
back to .aax. Those files need the account's activation bytes, and before
this fix they also never woke the converter's queue rebuild. The helpers in
scripts/convert-helpers.sh are sourced here with no config loaded: audible
and the AAXtoMP3 converter are stub scripts in a temp dir, so no test reaches
Audible, production paths or the real decoder.
"""

from __future__ import annotations

import os
import subprocess
import time
from pathlib import Path

import pytest

pytestmark = pytest.mark.requires_repo_source

REPO = Path(__file__).resolve().parents[2]
HELPERS = REPO / "scripts" / "convert-helpers.sh"
FAKE_BYTES = "1a2b3c4d"  # shape of activation bytes; not anyone's real value


def run(script: str, env: dict[str, str], cwd: Path | None = None) -> subprocess.CompletedProcess:
    full_env = {"PATH": os.environ["PATH"], **env}
    return subprocess.run(
        ["bash", "-c", f'source "{HELPERS}"\n{script}'],
        env=full_env,
        cwd=cwd,
        capture_output=True,
        text=True,
        timeout=60,
    )


def age(path: Path, seconds: int) -> None:
    then = time.time() - seconds
    os.utime(path, (then, then))


# --- queue rebuild trigger ---------------------------------------------------


@pytest.fixture
def sources(tmp_path: Path) -> tuple[Path, Path]:
    src = tmp_path / "Sources"
    src.mkdir()
    queue = tmp_path / "queue.txt"
    queue.write_text("")
    age(queue, 3600)
    return src, queue


@pytest.mark.parametrize(
    "name", ["B0TEST0001_Book-LC_128_44100_stereo.aax", "B0TEST0002_Book-AAX_44_128.aaxc"]
)
def test_new_drm_source_after_empty_queue_triggers_rebuild(sources, name):
    src, queue = sources
    (src / name).write_bytes(b"x")
    proc = run(f'queue_needs_rebuild "{src}" "{queue}"', {})
    assert proc.returncode == 0, "a new .aax or .aaxc must wake the queue builder"


def test_new_source_triggers_rebuild_even_when_queue_has_held_files(sources):
    src, queue = sources
    queue.write_text("/s/held-back.aax\n")
    age(queue, 3600)
    (src / "B0TEST0008_New-LC_128_44100_stereo.aax").write_bytes(b"x")
    proc = run(f'queue_needs_rebuild "{src}" "{queue}"', {})
    assert proc.returncode == 0, "new books must not wait behind files held after a failure"


def test_no_new_source_keeps_empty_queue(sources):
    src, queue = sources
    old = src / "B0TEST0003_Old-LC_128_44100_stereo.aax"
    old.write_bytes(b"x")
    age(old, 7200)
    proc = run(f'queue_needs_rebuild "{src}" "{queue}"', {})
    assert proc.returncode == 1


def test_missing_queue_triggers_rebuild(sources, tmp_path):
    src, _ = sources
    proc = run(f'queue_needs_rebuild "{src}" "{tmp_path}/absent.txt"', {})
    assert proc.returncode == 0


def test_non_drm_file_does_not_trigger_rebuild(sources):
    src, queue = sources
    (src / "notes.txt").write_text("x")
    proc = run(f'queue_needs_rebuild "{src}" "{queue}"', {})
    assert proc.returncode == 1


# --- activation bytes --------------------------------------------------------


def stub_audible(tmp_path: Path, body: str) -> Path:
    stub = tmp_path / "audible"
    stub.write_text(f"#!/bin/bash\n{body}\n")
    stub.chmod(0o755)
    return stub


def test_activation_bytes_returned_when_audible_gives_eight_hex(tmp_path):
    stub = stub_audible(tmp_path, f'echo "some warning" >&2; echo "{FAKE_BYTES}"')
    proc = run(f'fetch_activation_bytes "{stub}"', {})
    assert proc.returncode == 0
    assert proc.stdout.strip() == FAKE_BYTES


@pytest.mark.parametrize(
    "body",
    ["echo 'Error: not logged in'", "exit 3", "echo zzzzzzzz", "echo 1a2b3c4d5e"],
)
def test_activation_bytes_refused_unless_well_formed(tmp_path, body):
    stub = stub_audible(tmp_path, body)
    proc = run(f'fetch_activation_bytes "{stub}"', {})
    assert proc.returncode != 0
    assert proc.stdout == "", "nothing but a valid value may reach the caller"


def test_activation_bytes_missing_command_fails_quietly(tmp_path):
    proc = run(f'fetch_activation_bytes "{tmp_path}/no-such-audible"', {})
    assert proc.returncode != 0
    assert proc.stdout == ""


@pytest.mark.parametrize(
    ("name", "needs"),
    [("a.aax", True), ("a.aa", True), ("a.aaxc", False), ("a.mp3", False)],
)
def test_needs_activation_bytes(name, needs):
    proc = run(f'needs_activation_bytes "/x/{name}"', {})
    assert (proc.returncode == 0) is needs


def test_drop_aax_sources_keeps_aaxc():
    listing = "/s/a.aax\n/s/b.aaxc\n/s/c.aa\n/s/d.aaxc\n"
    proc = run(f"printf '{listing}' | drop_activation_sources", {})
    assert proc.stdout.split() == ["/s/b.aaxc", "/s/d.aaxc"]


# --- convert_file with a stub converter --------------------------------------


@pytest.fixture
def converter_env(tmp_path: Path) -> dict[str, str]:
    conv_dir = tmp_path / "converter"
    conv_dir.mkdir()
    argv_log = tmp_path / "argv.txt"
    stub = conv_dir / "AAXtoMP3"
    # Records its argv, then succeeds (writes a >100 KB opus) or fails per STUB_OK.
    stub.write_text(
        "#!/bin/bash\n"
        f'printf "%s\\n" "$@" > "{argv_log}"\n'
        '[[ "$STUB_OK" == 1 ]] || exit 1\n'
        'while [[ $# -gt 0 ]]; do [[ "$1" == --target_dir ]] && t="$2"; shift; done\n'
        'mkdir -p "$t/Author" && head -c 200000 /dev/zero > "$t/Author/Book.opus"\n'
    )
    stub.chmod(0o755)
    out = tmp_path / "staging"
    out.mkdir()
    logs = tmp_path / "logs"
    logs.mkdir()
    retry = tmp_path / "retry"
    return {
        "CONVERTER_PATH": str(stub),
        "OUTPUT_DIR": str(out),
        "LOG_DIR": str(logs),
        "OPUS_LEVEL": "10",
        "QUEUE_BUILDER": "",
        "CONVERSION_RETRY_DIR": str(retry),
        "ARGV_LOG": str(argv_log),
    }


def source_file(tmp_path: Path, name: str) -> Path:
    path = tmp_path / name
    path.write_bytes(b"\0" * 1024)
    age(path, 3600)
    return path


def test_aax_conversion_is_given_the_activation_bytes(tmp_path, converter_env):
    src = source_file(tmp_path, "B0TEST0004_Book-LC_128_44100_stereo.aax")
    env = {**converter_env, "STUB_OK": "1", "AUDIOBOOKS_AAX_AUTHCODE": FAKE_BYTES}
    proc = run(f'convert_file "{src}"', env)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    argv = Path(converter_env["ARGV_LOG"]).read_text().splitlines()
    assert argv[argv.index("--authcode") + 1] == FAKE_BYTES
    assert FAKE_BYTES not in proc.stdout + proc.stderr, "the value must never be echoed"


def test_aaxc_conversion_gets_no_authcode(tmp_path, converter_env):
    src = source_file(tmp_path, "B0TEST0005_Book-AAX_44_128.aaxc")
    env = {**converter_env, "STUB_OK": "1", "AUDIOBOOKS_AAX_AUTHCODE": FAKE_BYTES}
    proc = run(f'convert_file "{src}"', env)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert "--authcode" not in Path(converter_env["ARGV_LOG"]).read_text().splitlines()


def test_failure_is_recorded_and_success_clears_it(tmp_path, converter_env):
    src = source_file(tmp_path, "B0TEST0006_Book-LC_128_44100_stereo.aax")
    retry = Path(converter_env["CONVERSION_RETRY_DIR"])
    env = {**converter_env, "AUDIOBOOKS_AAX_AUTHCODE": FAKE_BYTES}
    proc = run(f'convert_file "{src}"', {**env, "STUB_OK": "0"})
    assert proc.returncode != 0
    assert (retry / f"{src.name}.failed").exists()
    proc = run(f'convert_file "{src}"', {**env, "STUB_OK": "1"})
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert not (retry / f"{src.name}.failed").exists()


# --- retry pacing --------------------------------------------------------------


def test_aax_without_activation_bytes_fails_and_is_recorded(tmp_path, converter_env):
    src = source_file(tmp_path, "B0TEST0007_Book-LC_128_44100_stereo.aax")
    proc = run(f'convert_file "{src}"', {**converter_env, "STUB_OK": "1"})
    assert proc.returncode != 0
    assert "activation bytes unavailable" in proc.stdout
    assert not Path(converter_env["ARGV_LOG"]).exists(), "the converter must not run"
    assert (Path(converter_env["CONVERSION_RETRY_DIR"]) / f"{src.name}.failed").exists()


def test_recent_failure_is_held_back_and_old_failure_is_due(tmp_path):
    retry = tmp_path / "retry"
    retry.mkdir()
    (retry / "recent.aax.failed").write_text("")
    old = retry / "old.aax.failed"
    old.write_text("")
    age(old, 25 * 3600)
    listing = "/s/recent.aax\n/s/old.aax\n/s/fresh.aax\n"
    proc = run(f"printf '{listing}' | filter_due_sources", {"CONVERSION_RETRY_DIR": str(retry)})
    assert proc.stdout.split() == ["/s/old.aax", "/s/fresh.aax"]


# --- AAXtoMP3 never prints decryption keys -------------------------------------

AAXTOMP3 = Path(os.environ.get("AAXTOMP3_UNDER_TEST", REPO / "converter" / "AAXtoMP3"))


def test_aaxtomp3_debug_output_hides_the_authcode(tmp_path):
    proc = subprocess.run(
        [
            "bash",
            str(AAXTOMP3),
            "--loglevel",
            "3",
            "--authcode",
            FAKE_BYTES,
            str(tmp_path / "absent.aax"),
        ],
        env={"PATH": os.environ["PATH"], "HOME": str(tmp_path)},
        cwd=tmp_path,
        capture_output=True,
        text=True,
        timeout=60,
    )
    out = proc.stdout + proc.stderr
    assert "auth_code" in out, "debug dump did not run; the test proves nothing"
    assert FAKE_BYTES not in out
