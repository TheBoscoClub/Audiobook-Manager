#!/usr/bin/env python3
"""Download one Audible book through a signed-in browser profile.

The rescue route for books the Audible API will no longer serve
(bd Audiobook-Manager-b0my.9). ``download-new-audiobooks`` calls this as its
third fallback, after the API's AAXC and AAX attempts, one book at a time.

The browser profile is a live Audible/Amazon login made once by the operator.
This script never signs in: it holds no credentials, and on any sign-in,
verification or unknown page it stops and reports, so the caller can switch
the route off until the operator signs in again.

Usage:
    audible-browser-download.py --profile DIR --out-dir DIR [--chromium PATH] ASIN TITLE

Exit codes:
    0   saved; prints the final path
    10  Audible offered no download for this book (prints Audible's error)
    20  sign-in, verification or unknown page: the profile needs the operator
    30  route unavailable here (no profile, no Playwright, no Chromium)
    40  a download came but is not an AAX file; nothing kept
    1   any other error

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
    """Why a page gave no download: ("refused", detail) or ("signin", detail).

    Only Audible's own download-error document counts as a refusal of this
    one book. Everything else (sign-in, two-step verification, captcha, an
    unexpected page) means the profile needs the operator.
    """
    parts = urllib.parse.urlsplit(url)
    where = f"{parts.hostname or '?'}{parts.path}"
    code = ERROR_CODE_RE.search(body)
    if code and (parts.hostname or "").endswith("audible.com"):
        msg = ERROR_MSG_RE.search(body)
        return "refused", f"{code.group(1)} {msg.group(1) if msg else ''}".strip()
    return "signin", f"no download, page {where}"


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
                return EXIT_REFUSED if kind == "refused" else EXIT_SIGNIN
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
        description="Download one Audible book through a signed-in browser profile."
    )
    ap.add_argument("--profile", required=True, type=Path)
    ap.add_argument("--out-dir", required=True, type=Path)
    ap.add_argument("--chromium", default="/usr/bin/chromium")
    ap.add_argument("asin")
    ap.add_argument("title")
    args = ap.parse_args(argv)

    if not ASIN_RE.match(args.asin):
        print(f"error: not an ASIN: {args.asin!r}")
        return 1
    if not args.profile.is_dir():
        print(f"unavailable: no browser profile at {args.profile}")
        return EXIT_UNAVAILABLE
    chromium = shutil.which(args.chromium)
    if not chromium:
        print(f"unavailable: no Chromium at {args.chromium}")
        return EXIT_UNAVAILABLE
    if not args.out_dir.is_dir():
        print(f"error: no output directory {args.out_dir}")
        return 1
    return download(args.asin, args.title, args.profile, args.out_dir, chromium)


if __name__ == "__main__":
    sys.exit(main())
