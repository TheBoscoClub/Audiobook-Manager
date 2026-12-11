"""Offer selection in scripts/gpu-node.sh (Audiobook-Manager-535).

``curl`` is replaced by a stub on PATH that records every request body and
answers POST /bundles/ from a canned per-GPU table; nothing contacts Vast.ai.
The stub is a standalone script that never invokes its own name.
"""

from __future__ import annotations

import json
import os
import subprocess
from pathlib import Path

import pytest

pytestmark = pytest.mark.requires_repo_source

REPO = Path(__file__).resolve().parents[2]
GPU_NODE = REPO / "scripts" / "gpu-node.sh"

CURL_STUB = r"""#!/bin/bash
# Test stub for curl: log the request, answer from $STUB_OFFERS (JSON map of
# gpu_name -> offers array). Never calls the network.
body="" url=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --data-raw) body="$2"; shift 2 ;;
        -K|-X|--max-time) shift 2 ;;
        -*) shift ;;
        *) url="$1"; shift ;;
    esac
done
compact="$(/usr/bin/jq -c . <<<"${body:-null}")"
printf '%s\t%s\n' "$url" "$compact" >>"$STUB_LOG"
case "$url" in
    */bundles/)
        gpu="$(/usr/bin/jq -r '.gpu_name.eq // .gpu_name.in[0] // ""' <<<"$body")"
        /usr/bin/jq -c --arg g "$gpu" '{offers: (.[$g] // [])}' "$STUB_OFFERS" ;;
    */instances/) echo '{"instances": []}' ;;
    *) echo '{}' ;;
esac
"""


def _offer(oid: int, price: float, down: float, gpu: str) -> dict:
    return {"id": oid, "dph_total": price, "inet_down": down, "reliability2": 0.99, "gpu_name": gpu}


class Rig:
    def __init__(self, tmp_path: Path, offers: dict):
        self.tmp = tmp_path
        bindir = tmp_path / "bin"
        bindir.mkdir()
        stub = bindir / "curl"
        stub.write_text(CURL_STUB)
        stub.chmod(0o755)
        (tmp_path / "offers.json").write_text(json.dumps(offers))
        self.log = tmp_path / "requests.log"
        self.log.write_text("")
        self.bindir = bindir

    def run(self, *args: str, **env: str) -> subprocess.CompletedProcess:
        e = {
            "PATH": f"{self.bindir}:{os.environ['PATH']}",
            "HOME": str(self.tmp),
            "TMPDIR": str(self.tmp),
            "VAST_API_KEY": "dummy",
            "STUB_LOG": str(self.log),
            "STUB_OFFERS": str(self.tmp / "offers.json"),
        }
        e.update(env)
        return subprocess.run(
            ["bash", str(GPU_NODE), *args], env=e, capture_output=True, text=True, timeout=60
        )

    def bundle_bodies(self) -> list[dict]:
        out = []
        for line in self.log.read_text().splitlines():
            url, _, body = line.partition("\t")
            if url.endswith("/bundles/"):
                out.append(json.loads(body))
        return out


def test_search_filters_on_download_bandwidth_by_default(tmp_path: Path):
    rig = Rig(tmp_path, {"A100 SXM4": [_offer(1, 0.54, 2500, "A100 SXM4")]})
    proc = rig.run("search", GPU_NODE_GPU="A100 SXM4")
    assert proc.returncode == 0, proc.stderr
    body = rig.bundle_bodies()[0]
    assert body["inet_down"] == {"gte": 2000}, body


def test_min_inet_down_is_configurable_and_zero_disables(tmp_path: Path):
    rig = Rig(tmp_path, {"A100 SXM4": [_offer(1, 0.54, 500, "A100 SXM4")]})
    rig.run("search", GPU_NODE_GPU="A100 SXM4", GPU_NODE_MIN_INET_DOWN="800")
    assert rig.bundle_bodies()[-1]["inet_down"] == {"gte": 800}
    rig.run("search", GPU_NODE_GPU="A100 SXM4", GPU_NODE_MIN_INET_DOWN="0")
    assert "inet_down" not in rig.bundle_bodies()[-1]
    proc = rig.run("search", GPU_NODE_GPU="A100 SXM4", GPU_NODE_MIN_INET_DOWN="fast")
    assert proc.returncode != 0
    assert "GPU_NODE_MIN_INET_DOWN" in proc.stderr


def test_search_option_overrides_min_down(tmp_path: Path):
    rig = Rig(tmp_path, {"A100 SXM4": []})
    rig.run("search", "--min-down", "1234", GPU_NODE_GPU="A100 SXM4")
    assert rig.bundle_bodies()[0]["inet_down"] == {"gte": 1234}


def test_up_tries_the_gpu_list_in_order_and_takes_the_first_with_an_offer(tmp_path: Path):
    offers = {
        "H100 SXM": [],
        "A100 SXM4": [],
        "L40S": [_offer(777, 0.60, 3000, "L40S")],
        "RTX 6000Ada": [_offer(888, 0.63, 3000, "RTX 6000Ada")],
    }
    rig = Rig(tmp_path, offers)
    proc = rig.run("up", "--dry-run", GPU_NODE_GPU="H100 SXM,A100 SXM4,L40S,RTX 6000Ada")
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert [b["gpu_name"]["eq"] for b in rig.bundle_bodies()] == ["H100 SXM", "A100 SXM4", "L40S"]
    assert "offer 777" in proc.stdout + proc.stderr or "/asks/777/" in proc.stdout


def test_up_dies_when_no_listed_gpu_has_a_fast_enough_offer(tmp_path: Path):
    rig = Rig(tmp_path, {"A100 SXM4": [], "L40S": []})
    proc = rig.run("up", "--dry-run", GPU_NODE_GPU="A100 SXM4,L40S")
    assert proc.returncode != 0
    assert "no matching offer" in proc.stderr
    assert len(rig.bundle_bodies()) == 2


def test_default_preference_list_starts_with_a_verified_available_gpu(tmp_path: Path):
    """The old default 'H100 SXM' had no offers at any price (2026-10-13)."""
    rig = Rig(tmp_path, {})
    rig.run("up", "--dry-run")
    names = [b["gpu_name"]["eq"] for b in rig.bundle_bodies()]
    assert names[0] == "A100 SXM4", names
    assert "H100 SXM" in names


def test_max_price_still_applies_to_every_gpu_query(tmp_path: Path):
    rig = Rig(tmp_path, {})
    rig.run("up", "--dry-run", GPU_NODE_GPU="A100 SXM4,L40S", GPU_NODE_MAX_PRICE="1.5")
    assert all(b["dph_total"] == {"lte": 1.5} for b in rig.bundle_bodies())
