"""Downloads through a signed-in browser (bd Audiobook-Manager-b0my.9, bb90.5).

``scripts/audible-browser-download.py`` lists the library and fetches one book
at a time. Its pure parts (file naming, page classification, paging) are tested
here directly; the real ``download-new-audiobooks`` runs against a stub browser
command and a local mail server. No browser, no outside network.
"""

from __future__ import annotations

import importlib.util
import socketserver
import threading
from pathlib import Path

import pytest

from tests.test_download_retry import REPO, calls, run_downloader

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
        ("https://www.audible.com/library/titles", "Your library", "error"),
        ("https://www.audible.com/errors/captcha", "Enter the characters", "error"),
        ("https://www.audible.com/library/download?asin=B009ZJ416G", "", "error"),
        ("https://www.audible.com/signin", "Sign in", "signin"),
        ("chrome-error://chromewebdata/", "No internet", "error"),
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
# Reading the library list
# ---------------------------------------------------------------------------


def rows(*asins: str, podcast: bool = False) -> list[dict]:
    return [{"asin": a, "podcast": podcast, "title": f"Book\n {a}"} for a in asins]


def pages(*content: list[dict]):
    """Audible's paging: past the end, the last page again."""
    return lambda n: content[min(n, len(content)) - 1]


def test_library_is_read_to_the_page_that_repeats():
    got = load_helper().collect_library(
        pages(
            rows("B000000001", "B000000002"), rows("B000000003"), rows("B000000004", podcast=True)
        )
    )
    assert list(got) == ["B000000001", "B000000002", "B000000003", "B000000004"]
    assert got["B000000004"][0] == "podcast" and got["B000000001"] == ("book", "Book B000000001")


@pytest.mark.parametrize(
    "content",
    [[[]], [rows("B000000001"), []], [rows("B000000001"), rows("")]],
    ids=["empty library", "empty later page", "row without an ASIN"],
)
def test_a_library_page_that_does_not_read_is_an_error_not_a_short_list(content):
    with pytest.raises(ValueError):
        load_helper().collect_library(pages(*content))


class FakePage:
    """A library page that shows no titles and ends up at ``final_url``."""

    def __init__(self, final_url: str) -> None:
        self.url = ""
        self.final_url = final_url

    def goto(self, url: str, **_kw) -> None:
        self.url = url

    def wait_for_selector(self, *_a, **_kw) -> None:
        self.url = self.final_url
        raise TimeoutError("no titles")


def test_a_library_page_that_moves_on_to_sign_in_is_a_sign_out():
    # 2026-12-28: signed out, the library page loads first and redirects after
    helper = load_helper()
    with pytest.raises(helper.SignInNeeded):
        helper.read_library_page(FakePage("https://www.amazon.com/ap/signin?x=1"), 1)
    with pytest.raises(TimeoutError):
        helper.read_library_page(FakePage("https://www.audible.com/library/titles"), 1)


def test_a_library_that_never_ends_is_an_error():
    with pytest.raises(ValueError, match="did not end"):
        load_helper().collect_library(lambda n: rows(f"B{n:09d}"))


# ---------------------------------------------------------------------------
# The downloader
# ---------------------------------------------------------------------------


def state(tmp: Path) -> dict[str, list[str]]:
    p = tmp / "var" / "audiobook-download-retry.tsv"
    if not p.exists():
        return {}
    return {r.split("\t")[0]: r.split("\t") for r in p.read_text().splitlines()}


def log(tmp: Path) -> str:
    return (tmp / "data" / "logs" / "audiobook_downloader.log").read_text()


class Mailbox:
    """A one-connection-at-a-time SMTP server that keeps what it is sent."""

    def __init__(self) -> None:
        self.messages: list[str] = []
        box = self

        class Handler(socketserver.StreamRequestHandler):
            def handle(self) -> None:
                self.wfile.write(b"220 test\r\n")
                while line := self.rfile.readline():
                    verb = line[:4].upper()
                    if verb == b"DATA":
                        self.wfile.write(b"354 go\r\n")
                        body = b""
                        while (part := self.rfile.readline()) not in (b".\r\n", b""):
                            body += part
                        box.messages.append(body.decode())
                    self.wfile.write(b"221 bye\r\n" if verb == b"QUIT" else b"250 ok\r\n")
                    if verb == b"QUIT":
                        return

        self.server = socketserver.TCPServer(("127.0.0.1", 0), Handler)
        self.env = {"SMTP_PORT": str(self.server.server_address[1])}
        threading.Thread(target=self.server.serve_forever, daemon=True).start()


@pytest.fixture
def mailbox():
    box = Mailbox()
    yield box
    box.server.shutdown()
    box.server.server_close()


def test_a_new_book_is_downloaded_with_its_title(tmp_path: Path):
    proc = run_downloader(tmp_path, ["B000000001"], [], {"STUB_TITLE": "-Foo"})
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert calls(tmp_path) == ["B000000001"]
    assert (tmp_path / "calls.txt.titles").read_text() == "-Foo\n"
    assert list((tmp_path / "data" / "Sources").glob("B000000001_*.aax"))
    assert state(tmp_path) == {}


def test_a_refusal_is_a_retryable_failure_with_its_reason(tmp_path: Path):
    proc = run_downloader(tmp_path, ["B000000001"], ["B000000001"])
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert state(tmp_path)["B000000001"][3] == "AUDIBLE_KINDLE_DOWNLOAD_ERROR"


def test_a_failed_list_never_falls_back_to_the_last_runs_list(tmp_path: Path):
    # 2026-12-11: the API's list failed, but the previous run's file was still
    # there and passed for a fresh one
    run_downloader(tmp_path, ["B000000001"], ["B000000001"])
    (tmp_path / "calls.txt").unlink()
    (tmp_path / "var" / "audiobook-download-retry.tsv").unlink()
    proc = run_downloader(tmp_path, ["B000000001"], [], {"STUB_LIST": "error"})
    assert proc.returncode == 1
    assert calls(tmp_path) == []
    assert "library page 1 has no titles" in log(tmp_path)


def test_signed_out_mails_the_operator_once_until_it_works_again(tmp_path: Path, mailbox):
    out = {**mailbox.env, "STUB_LIST": "signin"}
    for _ in range(2):
        proc = run_downloader(tmp_path, ["B000000001"], [], out)
        assert proc.returncode == 0, proc.stdout + proc.stderr
        assert calls(tmp_path) == []
    assert len(mailbox.messages) == 1
    assert "To: admin@example.org" in mailbox.messages[0]
    assert str(tmp_path / "profile") in mailbox.messages[0]

    # signed in again: it resumes by itself, and a later sign-out mails again
    proc = run_downloader(tmp_path, ["B000000001"], [], mailbox.env)
    assert calls(tmp_path) == ["B000000001"], proc.stdout + proc.stderr
    run_downloader(tmp_path, ["B000000001"], [], out)
    assert len(mailbox.messages) == 2


def test_a_passing_sign_in_page_is_waited_out_without_a_mail(tmp_path: Path, mailbox):
    # 2026-12-28: Amazon sent a live session to sign-in for a few minutes
    env = {**mailbox.env, "STUB_LIST_BAD_TRIES": "2"}
    proc = run_downloader(tmp_path, ["B000000001"], [], env)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert calls(tmp_path) == ["B000000001"]
    assert mailbox.messages == []


def test_an_undelivered_alert_fails_the_unit_and_is_sent_next_time(tmp_path: Path, mailbox):
    proc = run_downloader(tmp_path, ["B000000001"], [], {"STUB_LIST": "signin"})
    assert proc.returncode == 1
    assert "could not mail" in log(tmp_path)
    run_downloader(tmp_path, ["B000000001"], [], {**mailbox.env, "STUB_LIST": "signin"})
    assert len(mailbox.messages) == 1


def test_signed_out_between_books_stops_without_blaming_the_books(tmp_path: Path, mailbox):
    env = {**mailbox.env, "STUB_SIGNIN_AT": "B000000002"}
    proc = run_downloader(tmp_path, ["B000000001", "B000000002", "B000000003"], [], env)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    # the second book was tried three times, the third never
    assert calls(tmp_path) == ["B000000001"] + ["B000000002"] * 3
    assert state(tmp_path) == {}
    assert len(mailbox.messages) == 1


def test_missing_profile_directory_is_an_error(tmp_path: Path):
    # the real helper, which is what notices; it stops before any browser
    env = {
        "AUDIOBOOKS_BROWSER_PROFILE": str(tmp_path / "nope"),
        "AUDIOBOOKS_BROWSER_DOWNLOAD_CMD": str(HELPER),
    }
    proc = run_downloader(tmp_path, ["B000000001"], [], env)
    assert proc.returncode == 1
    assert calls(tmp_path) == []
    assert "no browser profile at" in log(tmp_path)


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


@pytest.mark.skipif(_host_sets_profile(), reason="this host's config names a profile")
def test_downloads_are_off_without_a_configured_profile(tmp_path: Path):
    proc = run_downloader(tmp_path, ["B000000001"], [], {"AUDIOBOOKS_BROWSER_PROFILE": ""})
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert calls(tmp_path) == []
