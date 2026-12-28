#!/usr/bin/env python3
"""List the Audible library and download books through a signed-in browser profile.

Audible ended downloads through its API, so the website is the only source
(bd Audiobook-Manager-b0my.9, bb90.5). ``download-new-audiobooks`` calls this
once for the library list, then once per book.

The browser profile is a live Audible/Amazon login made once by the operator.
This script never signs in: it holds no credentials, and on any sign-in,
verification or unknown page it stops and reports, so the caller can tell
the operator to sign in again.

Usage:
    audible-browser-download.py --profile DIR --list FILE [--chromium PATH]
    audible-browser-download.py --profile DIR --out-dir DIR [--chromium PATH] ASIN TITLE

Exit codes:
    0   saved; prints the final path (--list: FILE holds the whole library,
        one "ASIN<TAB>book|podcast<TAB>title" line per item)
    10  Audible offered no download for this book (prints Audible's error)
    20  sign-in or verification page: the profile needs the operator
    30  route unavailable here (no profile, no Playwright, no Chromium)
    40  a download came but is not an AAX file; nothing kept
    1   any other error (--list: nothing written; a partial list never is)

Run it with the Python that has Playwright (the audible-cli venv).
"""

from __future__ import annotations

import argparse
import os
import re
import shutil
import sys
import unicodedata
import urllib.parse
from pathlib import Path

EXIT_SAVED = 0
EXIT_REFUSED = 10
EXIT_SIGNIN = 20
EXIT_UNAVAILABLE = 30
EXIT_NOT_AAX = 40

# AAX, 44.1 kHz, 128 kbit/s: the top format, decrypted with the account's
# activation bytes like any API-downloaded .aax
CODEC = "AAX_44_128"
# The suffix audible-cli gives the same format, so the queue builder's
# ASIN and title parsing reads browser files like API files
FORMAT_SUFFIX = "-LC_128_44100_stereo"
DOWNLOAD_URL = "https://www.audible.com/library/download?asin={asin}&codec=" + CODEC
LIBRARY_URL = "https://www.audible.com/library/titles?pageSize=50&page={page}"
ROW = '[id^="adbl-library-content-row-"]'
MAX_PAGES = 400  # a stop for a page that never repeats, far above any real library
# Per library row: ASIN, whether it links to a podcast page, title
ROWS_JS = """() => [...document.querySelectorAll('[id^="adbl-library-content-row-"]')].map(r => {
  const t = r.querySelector('.bc-size-headline3');
  return {
    asin: r.id.slice('adbl-library-content-row-'.length),
    podcast: !!r.querySelector('a[href*="/podcast/"]'),
    title: (t ? t.innerText : '') || r.innerText.trim().split('\\n')[0],
  };
})"""
MIN_BYTES = 102400  # the downloader treats anything smaller as corrupt
START_TIMEOUT_MS = 60_000
ASIN_RE = re.compile(r"^[0-9A-Z]{10}$")
ERROR_CODE_RE = re.compile(r"<Code>\s*([^<]+?)\s*</Code>")
ERROR_MSG_RE = re.compile(r"<Message>\s*([^<]+?)\s*</Message>")


def target_name(asin: str, title: str) -> str:
    """``<ASIN>_<Title>-LC_128_44100_stereo.aax``, ASCII, no path characters."""
    ascii_title = unicodedata.normalize("NFKD", title).encode("ascii", "ignore").decode()
    words = re.sub(r"[^A-Za-z0-9]+", "_", ascii_title).strip("_")[:120].rstrip("_")
    stem = f"{asin}_{words}" if words else asin
    return f"{stem}{FORMAT_SUFFIX}.aax"


def classify_page(url: str, body: str) -> tuple[str, str]:
    """Why a page gave no download: "refused", "signin" or "error", and a detail.

    Audible's own download-error document is a refusal of this one book. A page
    on Amazon, or Audible's sign-in, means the profile needs the operator.
    Anything else counts against this book only: treated as a sign-out it would
    stop every run at the same book and starve the ones after it.
    """
    parts = urllib.parse.urlsplit(url)
    where = f"{parts.hostname or '?'}{parts.path}"
    code = ERROR_CODE_RE.search(body)
    if code and (parts.hostname or "").endswith("audible.com"):
        msg = ERROR_MSG_RE.search(body)
        return "refused", f"{code.group(1)} {msg.group(1) if msg else ''}".strip()
    if (parts.hostname or "").endswith("amazon.com") or "signin" in parts.path:
        return "signin", f"no download, page {where}"
    return "error", f"no download, page {where}"


def looks_like_aax(path: Path) -> bool:
    """An MP4-family file of plausible size (AAX starts with an ftyp box)."""
    try:
        if path.stat().st_size < MIN_BYTES:
            return False
        with path.open("rb") as fh:
            head = fh.read(12)
    except OSError:
        return False
    return head[4:8] == b"ftyp"


def collect_library(fetch_page) -> dict[str, tuple[str, str]]:
    """Every library item as ``{asin: (kind, title)}``; ``fetch_page(n)`` gives page n's rows.

    Past its end the library repeats the last page, so the end is a page with
    nothing new on it. Page numbers and page sizes are not trusted: a changed
    layout must fail here, not pass off a part of the library as all of it.
    """
    items: dict[str, tuple[str, str]] = {}
    for number in range(1, MAX_PAGES + 1):
        rows = fetch_page(number)
        if not rows:
            raise ValueError(f"library page {number} has no titles")
        fresh = [row for row in rows if row["asin"] not in items]
        if not fresh:
            return items
        for row in fresh:
            if not ASIN_RE.match(row["asin"]):
                raise ValueError(f"library page {number} has a row without an ASIN")
            kind = "podcast" if row["podcast"] else "book"
            items[row["asin"]] = (kind, " ".join(row["title"].split()))
    raise ValueError(f"library did not end after {MAX_PAGES} pages")


class SignInNeeded(Exception):
    """The profile was sent to a sign-in, verification or other foreign page."""


def read_library_page(page, number: int) -> list[dict]:
    """The rows of one library page; ``SignInNeeded`` when it leads elsewhere."""

    def check_place() -> None:
        parts = urllib.parse.urlsplit(page.url)
        if parts.hostname != "www.audible.com" or not parts.path.startswith("/library"):
            raise SignInNeeded(f"{parts.hostname or '?'}{parts.path}")

    page.goto(
        LIBRARY_URL.format(page=number), wait_until="domcontentloaded", timeout=START_TIMEOUT_MS
    )
    check_place()
    try:
        page.wait_for_selector(ROW, state="attached", timeout=START_TIMEOUT_MS)
    except Exception:
        # signed out, the library page can load first and redirect afterwards
        check_place()
        raise
    return page.evaluate(ROWS_JS)


def list_library(profile: Path, out: Path, chromium: str) -> int:
    try:
        from playwright.sync_api import sync_playwright
    except ImportError:
        print("unavailable: Playwright is not installed for this Python")
        return EXIT_UNAVAILABLE

    with sync_playwright() as pw:
        ctx = pw.chromium.launch_persistent_context(
            str(profile), headless=True, executable_path=chromium
        )
        try:
            page = ctx.new_page()

            items = collect_library(lambda number: read_library_page(page, number))
        except SignInNeeded as exc:
            print(f"signin: library page sent to {exc}")
            return EXIT_SIGNIN
        except Exception as exc:  # noqa: BLE001  # reported; no list is written
            print(f"error: library not read: {str(exc).splitlines()[0]}")
            return 1
        finally:
            ctx.close()

    part = out.with_name(out.name + ".part")
    part.write_text("".join(f"{a}\t{kind}\t{title}\n" for a, (kind, title) in items.items()))
    os.replace(part, out)
    print(f"{len(items)} items")
    return EXIT_SAVED


def download(asin: str, title: str, profile: Path, out_dir: Path, chromium: str) -> int:
    try:
        from playwright.sync_api import TimeoutError as PWTimeout
        from playwright.sync_api import sync_playwright
    except ImportError:
        print("unavailable: Playwright is not installed for this Python")
        return EXIT_UNAVAILABLE

    final = out_dir / target_name(asin, title)
    # a hidden name outside the *.aax/*.aaxc globs: nothing picks up a partial file
    part = out_dir / f".{asin}.browser-part"
    with sync_playwright() as pw:
        ctx = pw.chromium.launch_persistent_context(
            str(profile), headless=True, executable_path=chromium, accept_downloads=True
        )
        try:
            page = ctx.new_page()
            try:
                with page.expect_download(timeout=START_TIMEOUT_MS) as info:
                    try:
                        page.goto(DOWNLOAD_URL.format(asin=asin))
                    except Exception:  # noqa: BLE001  # nosec B110 -- a starting download aborts goto
                        pass
            except PWTimeout:
                try:
                    page.wait_for_load_state("domcontentloaded", timeout=15_000)
                    body = page.content()
                except Exception:  # noqa: BLE001  # report the page we are on, whatever it is
                    body = ""
                kind, detail = classify_page(page.url, body)
                print(f"{kind}: {detail}")
                return {"refused": EXIT_REFUSED, "signin": EXIT_SIGNIN}.get(kind, 1)
            dl = info.value
            if dl.failure():
                print(f"error: download failed: {dl.failure()}")
                return 1
            dl.save_as(str(part))
        finally:
            ctx.close()

    if not looks_like_aax(part):
        part.unlink(missing_ok=True)
        print("not-aax: the download is not an AAX file; removed")
        return EXIT_NOT_AAX
    os.replace(part, final)
    print(final)
    return EXIT_SAVED


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(
        description="List the Audible library, or download one book, through a signed-in browser."
    )
    ap.add_argument("--profile", required=True, type=Path)
    ap.add_argument("--list", type=Path, metavar="FILE", help="write the library list to FILE")
    ap.add_argument("--out-dir", type=Path)
    ap.add_argument("--chromium", default="/usr/bin/chromium")
    ap.add_argument("asin", nargs="?")
    ap.add_argument("title", nargs="?")
    args = ap.parse_args(argv)
    if args.list is None and (args.out_dir is None or args.asin is None or args.title is None):
        ap.error("give --list FILE, or --out-dir DIR ASIN TITLE")

    if args.list is None and not ASIN_RE.match(args.asin):
        print(f"error: not an ASIN: {args.asin!r}")
        return 1
    if not args.profile.is_dir():
        print(f"unavailable: no browser profile at {args.profile}")
        return EXIT_UNAVAILABLE
    chromium = shutil.which(args.chromium)
    if not chromium:
        print(f"unavailable: no Chromium at {args.chromium}")
        return EXIT_UNAVAILABLE
    if args.list is not None:
        return list_library(args.profile, args.list, chromium)
    if not args.out_dir.is_dir():
        print(f"error: no output directory {args.out_dir}")
        return 1
    return download(args.asin, args.title, args.profile, args.out_dir, chromium)


if __name__ == "__main__":
    sys.exit(main())
