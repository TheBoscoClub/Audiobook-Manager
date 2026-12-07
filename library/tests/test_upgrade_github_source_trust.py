"""A GitHub upgrade installs only a verified release from the expected repository (bd Audiobook-Manager-ur75.3).

The root upgrade helper runs upgrade.sh --from-github. The repository came
from .release-info in the install tree, which the service account can write,
and the downloaded tarball was extracted with no check, so redirecting the
source made root install code of the account's choosing. Now .release-info
counts only when root owns it and its directory and no one else can write
either; the API URL is built from a validated repo name; the download URL
must be that repo's release download; and the tarball's sha256 must match the
release asset's digest (or its .sha256 file) before anything is extracted.

The real functions are cut out of upgrade.sh; a stub curl on PATH serves
fixture files keyed by URL, so no network is used.
"""

from __future__ import annotations

import hashlib
import io
import json
import os
import subprocess
import tarfile
from pathlib import Path

import pytest

pytestmark = pytest.mark.requires_repo_source

UPGRADE_SH = Path(__file__).resolve().parents[2] / "upgrade.sh"
REPO = "TheBoscoClub/Audiobook-Manager"
API = f"https://api.github.com/repos/{REPO}"
DL = f"https://github.com/{REPO}/releases/download"

CURL_STUB = r"""#!/bin/bash
# Serve $FIXTURES/<sha1 of url>; -f makes a missing one fail like curl -f on 404.
out=""; fail=false; wfmt=""; url=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        -o) out="$2"; shift 2 ;;
        -w) wfmt="$2"; shift 2 ;;
        --connect-timeout|--max-time) shift 2 ;;
        -*) [[ "$1" == *f* && "$1" != --* ]] && fail=true; shift ;;
        *) url="$1"; shift ;;
    esac
done
echo "$url" >>"$FIXTURES/requested.log"
key=$(printf '%s' "$url" | sha1sum | cut -c1-40)
if [[ -f "$FIXTURES/$key" ]]; then
    if [[ -n "$out" ]]; then cp "$FIXTURES/$key" "$out"; else cat "$FIXTURES/$key"; fi
    [[ -n "$wfmt" ]] && printf 200
    exit 0
fi
$fail && exit 22
[[ -n "$out" ]] && echo '{"message":"Not Found"}' >"$out"
[[ -n "$wfmt" ]] && printf 404
exit 0
"""


def _functions() -> str:
    text = UPGRADE_SH.read_text()
    start = text.index("# GitHub Release Functions")
    end = text.index("do_github_upgrade() {")
    return text[start:end]


def _tarball(version: str, payload: str) -> bytes:
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as tf:
        data = payload.encode()
        info = tarfile.TarInfo(f"audiobook-manager-{version}/VERSION")
        info.size = len(data)
        tf.addfile(info, io.BytesIO(data))
    return buf.getvalue()


class Env:
    def __init__(self, tmp_path: Path):
        self.root = tmp_path
        self.fix = tmp_path / "fixtures"
        self.fix.mkdir()
        self.bin = tmp_path / "bin"
        self.bin.mkdir()
        (self.bin / "curl").write_text(CURL_STUB)
        (self.bin / "curl").chmod(0o755)
        self.target = tmp_path / "target"
        self.target.mkdir()

    def serve(self, url: str, body: bytes | str) -> None:
        key = hashlib.sha1(url.encode(), usedforsecurity=False).hexdigest()
        (self.fix / key).write_bytes(body if isinstance(body, bytes) else body.encode())

    def release(
        self, version: str, tarball: bytes, digest: str | None, url: str | None = None
    ) -> str:
        url = url or f"{DL}/v{version}/audiobook-manager-{version}.tar.gz"
        asset = {"name": f"audiobook-manager-{version}.tar.gz", "browser_download_url": url}
        if digest is not None:
            asset["digest"] = digest
        self.serve(
            f"{API}/releases/tags/v{version}",
            json.dumps({"tag_name": f"v{version}", "assets": [asset]}),
        )
        self.serve(url, tarball)
        return url

    def run(self, body: str) -> subprocess.CompletedProcess[str]:
        script = (
            "RED=''; GREEN=''; YELLOW=''; BLUE=''; NC=''; DIM=''\n"
            f'GITHUB_REPO="{REPO}"\nGITHUB_API="{API}"\n' + _functions() + body
        )
        env = {**os.environ, "PATH": f"{self.bin}:{os.environ['PATH']}", "FIXTURES": str(self.fix)}
        return subprocess.run(
            ["bash", "-c", script], capture_output=True, text=True, env=env, timeout=60
        )

    def install(self, version: str) -> subprocess.CompletedProcess[str]:
        work = self.root / "work"
        work.mkdir(exist_ok=True)
        return self.run(
            f'load_release_info "{self.target}"\n'
            f'read -r url digest < <(get_release_asset "{version}") || {{ echo "NO-ASSET"; exit 1; }}\n'
            f'dir=$(download_and_extract_release "$url" "{work}" "$digest") || {{ echo "REFUSED"; exit 1; }}\n'
            'echo "EXTRACTED=$dir"; cat "$dir/VERSION"\n'
        )


def _sha(b: bytes) -> str:
    return "sha256:" + hashlib.sha256(b).hexdigest()


def test_a_release_matching_its_digest_is_extracted(tmp_path: Path):
    e = Env(tmp_path)
    tb = _tarball("9.9.9", "9.9.9\n")
    e.release("9.9.9", tb, _sha(tb))
    proc = e.install("9.9.9")
    assert "EXTRACTED=" in proc.stdout, proc.stdout + proc.stderr
    assert "9.9.9" in proc.stdout


def test_a_tarball_not_matching_its_digest_is_refused_before_extraction(tmp_path: Path):
    e = Env(tmp_path)
    good = _tarball("9.9.9", "9.9.9\n")
    e.release("9.9.9", _tarball("9.9.9", "EVIL\n"), _sha(good))
    proc = e.install("9.9.9")
    assert "REFUSED" in proc.stdout, proc.stdout + proc.stderr
    assert not (tmp_path / "work" / "audiobook-manager-9.9.9").exists()


def test_the_sha256_file_is_used_when_the_api_gives_no_digest(tmp_path: Path):
    e = Env(tmp_path)
    tb = _tarball("9.9.9", "9.9.9\n")
    url = e.release("9.9.9", tb, None)
    e.serve(url + ".sha256", f"{hashlib.sha256(tb).hexdigest()}  audiobook-manager-9.9.9.tar.gz\n")
    proc = e.install("9.9.9")
    assert "EXTRACTED=" in proc.stdout, proc.stdout + proc.stderr


def test_no_digest_anywhere_is_refused(tmp_path: Path):
    e = Env(tmp_path)
    e.release("9.9.9", _tarball("9.9.9", "9.9.9\n"), None)
    proc = e.install("9.9.9")
    assert "REFUSED" in proc.stdout, proc.stdout + proc.stderr


def test_a_download_url_outside_the_repository_is_refused(tmp_path: Path):
    e = Env(tmp_path)
    tb = _tarball("9.9.9", "9.9.9\n")
    e.release("9.9.9", tb, _sha(tb), url="https://evil.example.org/audiobook-manager-9.9.9.tar.gz")
    proc = e.install("9.9.9")
    assert "EXTRACTED=" not in proc.stdout, proc.stdout + proc.stderr


def test_release_info_the_runner_owns_is_ignored(tmp_path: Path):
    # owned by a non-root user: anyone who can write it could redirect the source
    e = Env(tmp_path)
    (e.target / ".release-info").write_text(
        json.dumps({"github_repo": "evil/fork", "github_api": "https://evil.example.org/api"})
    )
    proc = e.run(f'load_release_info "{e.target}"\necho "REPO=$GITHUB_REPO API=$GITHUB_API"\n')
    assert f"REPO={REPO} API={API}" in proc.stdout, proc.stdout + proc.stderr


@pytest.mark.parametrize(
    "version", ["1/../../../../evil/repo/releases/tags/v1", "9.9.9/..", "latest", "9.9.9 x"]
)
def test_a_version_that_is_not_a_plain_dotted_number_is_refused(tmp_path: Path, version: str):
    e = Env(tmp_path)
    proc = e.run(f'get_release_asset "{version}" && echo ASSET-OK\n')
    assert "ASSET-OK" not in proc.stdout, proc.stdout + proc.stderr
    assert "Invalid release version" in proc.stderr
    assert not (e.fix / "requested.log").exists()  # nothing was fetched


def test_a_download_url_with_dot_segments_is_refused(tmp_path: Path):
    e = Env(tmp_path)
    tb = _tarball("9.9.9", "9.9.9\n")
    e.release("9.9.9", tb, _sha(tb), url=f"{DL}/../../../evil/repo/releases/download/v1/x.tar.gz")
    proc = e.install("9.9.9")
    assert "EXTRACTED=" not in proc.stdout, proc.stdout + proc.stderr


def test_a_leading_v_in_the_version_is_accepted(tmp_path: Path):
    e = Env(tmp_path)
    tb = _tarball("9.9.9", "9.9.9\n")
    e.release("9.9.9", tb, _sha(tb))
    proc = e.install("v9.9.9")
    assert "EXTRACTED=" in proc.stdout, proc.stdout + proc.stderr
