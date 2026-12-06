"""Browser rescue route for books the Audible API no longer serves (bd Audiobook-Manager-b0my.9).

``scripts/audible-browser-download.py`` fetches one book through a signed-in
browser profile. Its pure parts (file naming, page classification) are tested
here directly; the downloader's third fallback (aaxc -> aax -> browser) runs
the real ``download-new-audiobooks`` against a stub ``audible`` and a stub
browser command. No browser, no network.
"""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

import pytest

from tests.test_download_retry import REPO, run_downloader

pytestmark = pytest.mark.requires_repo_source

HELPER = REPO / "scripts" / "audible-browser-download.py"


def load_helper():
    spec = importlib.util.spec_from_file_location("audible_browser_download", HELPER)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


# ---------------------------------------------------------------------------
# Pure parts of the helper
# ---------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("title", "expected"),
    [
        ("Moving Pictures", "B09M8W3939_Moving_Pictures-LC_128_44100_stereo.aax"),
        (
            "Wyrd Sisters: Discworld, Book 6",
            "B09M8W3939_Wyrd_Sisters_Discworld_Book_6-LC_128_44100_stereo.aax",
        ),
        ("Café “Noir” / Part 2", "B09M8W3939_Cafe_Noir_Part_2-LC_128_44100_stereo.aax"),
        ("", "B09M8W3939-LC_128_44100_stereo.aax"),
        ("../../etc/passwd", "B09M8W3939_etc_passwd-LC_128_44100_stereo.aax"),
    ],
)
def test_file_name_matches_the_audible_cli_aax_shape(title: str, expected: str):
    assert load_helper().target_name("B09M8W3939", title) == expected


def test_file_name_title_is_bounded():
    name = load_helper().target_name("B09M8W3939", "x" * 500)
    assert len(name) < 200 and name.startswith("B09M8W3939_x")


def test_queue_builder_reads_the_same_title_and_asin():
    import subprocess

    name = load_helper().target_name("B09M8W3939", "Wyrd Sisters: Discworld, Book 6")
    script = (
        f'source <(sed -n "/^strip_source_extension()/,/^}}/p;/^strip_format_suffix()/,/^}}/p;'
        f'/^get_filename_title()/,/^}}/p" "{REPO}/scripts/build-conversion-queue")\n'
        f'get_filename_title "{name}"'
    )
    out = subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=10)
    assert out.stdout.strip() == "Wyrd Sisters Discworld Book 6", out.stderr


@pytest.mark.parametrize(
    ("url", "body", "verdict"),
    [
        (
            "https://cds.audible.com/download?asin=B009ZJ416G",
            "<Errors><Error><Code>AUDIBLE_KINDLE_DOWNLOAD_ERROR</Code>"
            "<Message>No Library Record Found for user.</Message></Error></Errors>",
            "refused",
        ),
        ("https://www.amazon.com/ap/signin?openid.return_to=x", "Sign in", "signin"),
        ("https://www.amazon.com/ap/mfa?arb=x", "Two-Step Verification", "signin"),
        ("https://www.audible.com/library/titles", "Your library", "signin"),
        ("https://www.audible.com/errors/captcha", "Enter the characters", "signin"),
    ],
)
def test_page_without_a_download_is_classified(url: str, body: str, verdict: str):
    kind, _detail = load_helper().classify_page(url, body)
    assert kind == verdict


def test_refusal_detail_names_audibles_error_code():
    _kind, detail = load_helper().classify_page(
        "https://cds.audible.com/download",
        "<Errors><Error><Code>AUDIBLE_KINDLE_DOWNLOAD_ERROR</Code>"
        "<Message>No Library Record Found for user.</Message></Error></Errors>",
    )
    assert "AUDIBLE_KINDLE_DOWNLOAD_ERROR" in detail and "No Library Record" in detail


def test_aax_header_check(tmp_path: Path):
    helper = load_helper()
    good = tmp_path / "good"
    good.write_bytes(b"\x00\x00\x00\x24ftypaax " + b"\x00" * 200_000)
    html = tmp_path / "html"
    html.write_bytes(b"<!DOCTYPE html>" + b"\x00" * 200_000)
    small = tmp_path / "small"
    small.write_bytes(b"\x00\x00\x00\x24ftypaax ")
    assert helper.looks_like_aax(good)
    assert not helper.looks_like_aax(html)
    assert not helper.looks_like_aax(small)


def test_missing_profile_means_route_unavailable(tmp_path: Path):
    import subprocess

    proc = subprocess.run(
        [
            "python3",
            "-I",
            str(HELPER),
            "--profile",
            str(tmp_path / "nope"),
            "--out-dir",
            str(tmp_path),
            "B09M8W3939",
            "Title",
        ],
        capture_output=True,
        text=True,
        timeout=30,
    )
    assert proc.returncode == 30, proc.stdout + proc.stderr


# ---------------------------------------------------------------------------
# The downloader's third fallback
# ---------------------------------------------------------------------------

BROWSER_STUB = """#!/bin/bash
# stub browser command: args --profile P --out-dir D ASIN TITLE
out=""; prev=""
for x in "$@"; do [ "$prev" = "--out-dir" ] && out="$x"; prev="$x"; done
asin="${@: -2:1}"
echo "$asin" >>"$BROWSER_CALLS"
case "$BROWSER_MODE" in
  save) head -c 200000 /dev/zero >"$out/${asin}_Book-LC_128_44100_stereo.aax"; echo "$out/${asin}_Book-LC_128_44100_stereo.aax"; exit 0 ;;
  refused) echo "refused: AUDIBLE_KINDLE_DOWNLOAD_ERROR No Library Record Found for user."; exit 10 ;;
  signin) echo "sign-in page: www.amazon.com/ap/signin"; exit 20 ;;
esac
exit 1
"""


def run_with_browser(tmp: Path, library, fail, mode: str, profile: bool = True):
    bindir = tmp / "bin"
    bindir.mkdir(exist_ok=True)
    stub = bindir / "browser-stub"
    stub.write_text(BROWSER_STUB)
    stub.chmod(0o755)
    prof = tmp / "profile"
    if profile:
        prof.mkdir(exist_ok=True)
    env = {
        "AUDIOBOOKS_BROWSER_PROFILE": str(prof),
        "AUDIOBOOKS_BROWSER_DOWNLOAD_CMD": str(stub),
        "BROWSER_MODE": mode,
        "BROWSER_CALLS": str(tmp / "browser-calls.txt"),
    }
    return run_downloader(tmp, library, fail, env)


def browser_calls(tmp: Path) -> list[str]:
    p = tmp / "browser-calls.txt"
    return p.read_text().split() if p.exists() else []


def state(tmp: Path) -> dict[str, list[str]]:
    p = tmp / "var" / "audiobook-download-retry.tsv"
    if not p.exists():
        return {}
    return {r.split("\t")[0]: r.split("\t") for r in p.read_text().splitlines()}


def log(tmp: Path) -> str:
    return (tmp / "data" / "logs" / "audiobook_downloader.log").read_text()


def test_browser_rescues_a_book_the_api_refuses(tmp_path: Path):
    proc = run_with_browser(tmp_path, ["B000000001"], ["B000000001"], "save")
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert browser_calls(tmp_path) == ["B000000001"]
    assert list((tmp_path / "data" / "Sources").glob("B000000001_*.aax"))
    assert "B000000001" not in state(tmp_path)
    assert "Downloaded (browser)" in log(tmp_path)


def test_browser_is_not_used_when_the_api_works(tmp_path: Path):
    proc = run_with_browser(tmp_path, ["B000000001"], [], "save")
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert browser_calls(tmp_path) == []


def test_browser_refusal_is_a_retryable_failure_with_its_reason(tmp_path: Path):
    proc = run_with_browser(tmp_path, ["B000000001"], ["B000000001"], "refused")
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert state(tmp_path)["B000000001"][3] == "AUDIBLE_KINDLE_DOWNLOAD_ERROR"
    assert not (tmp_path / "var" / "audible-browser.signin-needed").exists()


def test_sign_in_page_latches_the_route_off_until_cleared(tmp_path: Path):
    lib = ["B000000001", "B000000002"]
    proc = run_with_browser(tmp_path, lib, lib, "signin")
    assert proc.returncode == 0, proc.stdout + proc.stderr
    # stopped at the first sign-in page: the second book never reached the browser
    assert browser_calls(tmp_path) == ["B000000001"]
    latch = tmp_path / "var" / "audible-browser.signin-needed"
    assert latch.exists()
    assert state(tmp_path)["B000000001"][3] == "browser sign-in needed"

    # a later run (new books, same day) does not touch the browser while latched
    (tmp_path / "browser-calls.txt").unlink()
    proc = run_with_browser(tmp_path, lib + ["B000000003"], lib + ["B000000003"], "save")
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert browser_calls(tmp_path) == []
    assert "sign-in needed" in log(tmp_path)
    # a book skipped while the route is off keeps the API's own refusal reason
    assert state(tmp_path)["B000000003"][3] == "LicenseDenied"


def _host_sets_profile() -> bool:
    # An empty setting falls through to the system config, so on a host whose
    # installation enables the route this case cannot be staged
    try:
        text = Path("/etc/audiobooks/audiobooks.conf").read_text()
    except OSError:
        return False
    for line in text.splitlines():
        if "=" in line and not line.lstrip().startswith("#"):
            key, value = line.split("=", 1)
            if key.strip() == "AUDIOBOOKS_BROWSER_PROFILE" and value.strip().strip("'\""):
                return True
    return False


@pytest.mark.skipif(_host_sets_profile(), reason="this host's config enables the browser route")
def test_route_is_off_without_a_configured_profile(tmp_path: Path):
    stub = tmp_path / "bin" / "browser-stub"
    stub.parent.mkdir(exist_ok=True)
    stub.write_text(BROWSER_STUB)
    stub.chmod(0o755)
    proc = run_downloader(
        tmp_path,
        ["B000000001"],
        ["B000000001"],
        {
            "AUDIOBOOKS_BROWSER_PROFILE": "",
            "AUDIOBOOKS_BROWSER_DOWNLOAD_CMD": str(stub),
            "BROWSER_MODE": "save",
            "BROWSER_CALLS": str(tmp_path / "browser-calls.txt"),
        },
    )
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert browser_calls(tmp_path) == []
    assert state(tmp_path)["B000000001"][3] == "LicenseDenied"


def test_route_is_off_when_the_profile_directory_is_missing(tmp_path: Path):
    proc = run_with_browser(tmp_path, ["B000000001"], ["B000000001"], "save", profile=False)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert browser_calls(tmp_path) == []


def test_title_starting_with_a_dash_reaches_the_helper_as_a_title(tmp_path: Path):
    # the real helper, so its argument parsing is what is tested; no Chromium
    # at the configured path makes it answer "unavailable" before any browser
    (tmp_path / "profile").mkdir()
    proc = run_downloader(
        tmp_path,
        ["B000000001"],
        ["B000000001"],
        {
            "AUDIOBOOKS_BROWSER_PROFILE": str(tmp_path / "profile"),
            "AUDIOBOOKS_BROWSER_DOWNLOAD_CMD": "",
            "AUDIOBOOKS_AUDIBLE_VENV": str(Path(sys.executable).parent.parent),
            "AUDIOBOOKS_BROWSER_CHROMIUM": str(tmp_path / "no-chromium"),
            "STUB_TITLE": "-Foo",
        },
    )
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert "Browser route unavailable: unavailable: no Chromium" in log(tmp_path)
    assert "rc=2" not in log(tmp_path)
