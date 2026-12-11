"""QA module 6c: the TOTP helper selects one environment's secret and keeps it off argv.

Every secret in this file is a made-up base32 string built here; no real value is read.
"""

import base64
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / ".claude" / "diagnostics" / "qa_totp_code.py"
DOC = ROOT / "test-audiobook-manager-qa-app.md"

FAKE_QA = base64.b32encode(b"fake-qa-secret-0001").decode().rstrip("=")
FAKE_PROD = base64.b32encode(b"fake-prod-secret-02").decode().rstrip("=")
FAKE_OTHER = base64.b32encode(b"fake-other-user-003").decode().rstrip("=")
USER = "qauser"


def _file(tmp_path: Path, text: str) -> Path:
    path = tmp_path / "totp-secret"
    path.write_text(text)
    return path


def _run(path: Path, user: str = USER, extra_env: dict | None = None):
    env = {"PATH": os.environ["PATH"], "QA_TOTP_SECRET_FILE": str(path)}
    if user:
        env["AUDIOBOOKS_QA_USER"] = user
    env.update(extra_env or {})
    return subprocess.run(
        [sys.executable, "-I", str(HELPER)], env=env, capture_output=True, text=True, timeout=30
    )


def _multi(tmp_path: Path) -> Path:
    return _file(
        tmp_path,
        f"## PROD {USER} TOTP\n{FAKE_PROD}\n\n"
        f"## QA otheruser TOTP\n{FAKE_OTHER}\n\n"
        f"## QA {USER} TOTP (qa vm)\n\n{FAKE_QA}\n",
    )


def _code(secret: str, step: int = 0) -> str:
    import hashlib
    import hmac
    import struct
    import time

    key = base64.b32decode(secret + "=" * (-len(secret) % 8))
    h = hmac.new(key, struct.pack(">Q", int(time.time()) // 30 + step), hashlib.sha1).digest()
    off = h[-1] & 0x0F
    return f"{(struct.unpack('>I', h[off : off + 4])[0] & 0x7FFFFFFF) % 1000000:06d}"


def test_selects_the_qa_blocks_secret(tmp_path):
    r = _run(_multi(tmp_path))
    assert r.returncode == 0, r.stderr
    # the 30 s window may roll between the run and the check; accept the previous step too
    assert r.stdout.strip() in {_code(FAKE_QA), _code(FAKE_QA, -1)}
    assert r.stdout.strip() not in {_code(FAKE_PROD), _code(FAKE_OTHER)}


def test_near_miss_login_refused(tmp_path):
    # "qauser2" is not the whole word "qauser"; only a header naming it exactly counts
    r = _run(_multi(tmp_path), user="qauser2")
    assert r.returncode != 0
    assert r.stdout.strip() == ""


def test_missing_user_refused(tmp_path):
    r = _run(_multi(tmp_path), user="")
    assert r.returncode != 0


def test_no_secret_in_output(tmp_path):
    r = _run(_multi(tmp_path), user="nobody")
    for secret in (FAKE_QA, FAKE_PROD, FAKE_OTHER):
        assert secret not in r.stdout + r.stderr


def test_doc_step_has_no_secret_in_any_command_line():
    text = DOC.read_text()
    start = text.index("### 6c. Auth Flow Test")
    block = text[start : text.index("### 6d.", start)]
    assert "TOTP_SECRET=$(" not in block
    assert "b32decode('$" not in block
    assert "python3 -c" not in block.split("# Login")[0]
    assert "qa_totp_code.py" in block


def test_doc_login_request_is_fed_a_body():
    # Review of 7ec4e09d: `-d @-` with nothing on stdin posted an empty body,
    # so step 6c reported "login rejected" on every run.
    text = DOC.read_text()
    start = text.index("### 6c. Auth Flow Test")
    block = text[start : text.index("### 6d.", start)]
    login = block.split("# Login", 1)[1].split("LOGIN_STATUS=$?", 1)[0]
    assert "-d @-" in login
    assert '<<<"$(jq -n' in login
    assert "$TOTP_CODE" in login
