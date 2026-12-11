#!/usr/bin/env python3
"""Print the current TOTP code for the QA login (QA module 6c).

Reads the multi-environment secrets file named by $QA_TOTP_SECRET_FILE
(default .claude/secrets/totp-secret) and picks only the block whose header
names QA, TOTP and $AUDIOBOOKS_QA_USER as whole words; the same rule as
playwright_ios_repro.py. The secret stays inside this process: it is never
taken from or handed to a command line, and only the six-digit code is printed.

Dev-only helper: not installed, not part of the application.
"""

import base64
import hashlib
import hmac
import os
import re
import struct
import sys
import time
from pathlib import Path


def find_secret(text: str, user: str) -> str | None:
    lines = text.splitlines()
    for i, line in enumerate(lines):
        if line.lstrip().startswith("#") and {"QA", "TOTP", user} <= set(
            re.findall(r"[A-Za-z0-9._-]+", line)
        ):
            for nxt in lines[i + 1 :]:
                cand = nxt.strip()
                if not cand:
                    continue
                if cand.startswith("#"):
                    break
                if re.fullmatch(r"[A-Z2-7]+", cand):
                    return cand
                break
    return None


def totp(secret: str, now: float | None = None) -> str:
    key = base64.b32decode(secret + "=" * (-len(secret) % 8), casefold=True)
    counter = int((time.time() if now is None else now) // 30)
    digest = hmac.new(key, struct.pack(">Q", counter), hashlib.sha1).digest()
    off = digest[-1] & 0x0F
    value = (struct.unpack(">I", digest[off : off + 4])[0] & 0x7FFFFFFF) % 1_000_000
    return f"{value:06d}"


def main() -> int:
    user = os.environ.get("AUDIOBOOKS_QA_USER", "")
    path = Path(os.environ.get("QA_TOTP_SECRET_FILE", ".claude/secrets/totp-secret"))
    if not user:
        print("AUDIOBOOKS_QA_USER not set", file=sys.stderr)
        return 2
    try:
        text = path.read_text()
    except OSError as exc:
        print(f"cannot read secrets file: {exc.strerror}", file=sys.stderr)
        return 2
    secret = find_secret(text, user)
    if secret is None:
        print(f"no 'QA {user} TOTP' block with a base32 secret in {path}", file=sys.stderr)
        return 1
    print(totp(secret))
    return 0


if __name__ == "__main__":
    sys.exit(main())
