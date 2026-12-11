"""Provider-agnostic streaming-inference GPU health probe.

Canonical implementation of the per-provider health check used by both
the live API path
(:func:`library.backend.api_modular.streaming_translate._probe_stt_warmth`,
which adds 60-second caching and a tuple-shape adaptation for the
buffer-fill threshold) and the timer-driven translation monitor
(:func:`library.translation_monitor.probe.probe_gpu_instance_health`,
which transforms the result into the
``{"providers": {...}, "any_healthy": ..., "stub": False}`` shape used
by operator-facing health logging).

Two provider families are recognized:

* the live path, a rented GPU node's whisper-gpu service reached at
  ``AUDIOBOOKS_WHISPER_GPU_URL`` (or ``..._HOST`` / ``..._PORT``, typically
  the ``127.0.0.1:8765`` tunnel) — its ``GET /health`` answering
  ``{"status": "ok"}`` counts as one ready worker (``local-gpu-whisper``);
* RunPod serverless on ``api.runpod.ai`` (legacy, account decommissioned) —
  ``GET /v2/<endpoint>/health`` returning
  ``{"workers": {"ready": N, "running": M, ...}}``. Adding another RunPod-shaped
  provider is a one-line addition to ``_PROVIDERS``.

This module is provider-agnostic at the call-site level — callers that
inspect ``any_healthy`` work identically regardless of which provider
families are configured. Pessimistic by design: "unknown" maps to
"unhealthy", not "healthy". The pre-v8.3.10.5 stub returned
``any_healthy=True`` even when nothing was checked, which masked the
2026-05-04 prod incident where the worker was alive but starving the
user's chapter for 10+ minutes.
"""

from __future__ import annotations

import json
import logging
import os
import urllib.error
import urllib.request

from common_utils.secret_resolver import resolve_secret

logger = logging.getLogger(__name__)

# Trusted-host probe targets. Adding a new entry without verifying the
# host's TLS/CA chain is a security regression (the urllib.request
# invocations below intentionally trust these base URLs).
_PROVIDERS: tuple[tuple[str, str, str, str], ...] = (
    # (provider_name, api_key_env, endpoint_id_env, base_url)
    (
        "runpod",
        "AUDIOBOOKS_RUNPOD_API_KEY",
        "AUDIOBOOKS_RUNPOD_STREAMING_WHISPER_ENDPOINT",
        "https://api.runpod.ai",
    ),
)

PROBE_TIMEOUT_SEC = 3

LOCAL_GPU_PROVIDER_NAME = "local-gpu-whisper"


def _probe_local_gpu() -> dict | None:
    """Probe the live whisper-gpu endpoint (the tunnel to the rented node).

    ``None`` when neither ``AUDIOBOOKS_WHISPER_GPU_URL`` nor
    ``AUDIOBOOKS_WHISPER_GPU_HOST`` is set. Otherwise an entry with
    ``ready`` 1 when the service's ``/health`` reports ok, else 0 (an
    unreachable, unhealthy or misconfigured endpoint is cold, never raised).
    Env is read per call so a changed tunnel/URL is seen without a restart.
    """
    url = os.environ.get("AUDIOBOOKS_WHISPER_GPU_URL", "").strip()
    host = os.environ.get("AUDIOBOOKS_WHISPER_GPU_HOST", "").strip()
    if not url and not host:
        return None
    # Imported here: the STT module pulls requests and the secret resolver,
    # which a RunPod-only probe never needs.
    from .stt.local_gpu_whisper import LocalGPUWhisperSTT, redact_endpoint

    entry: dict = {
        "name": LOCAL_GPU_PROVIDER_NAME,
        "ready": 0,
        "endpoint_id": redact_endpoint(url or host),
    }
    try:
        port = int(os.environ.get("AUDIOBOOKS_WHISPER_GPU_PORT", "8765"))
        stt = LocalGPUWhisperSTT(host, port, base_url=url)
        entry["endpoint_id"] = stt.endpoint
        entry["ready"] = 1 if stt.is_available() else 0
    except (ValueError, OSError) as e:  # bad URL/port, json decode, socket errors
        logger.debug("%s warmth probe failed: %s", LOCAL_GPU_PROVIDER_NAME, type(e).__name__)
    return entry


def _probe_one_provider(name: str, api_key: str, endpoint: str, base_url: str) -> dict | None:
    """Probe a single ``(api_key, endpoint)`` pair for streaming worker health.

    Returns ``None`` if the provider is unconfigured (either credential
    missing); otherwise returns a dict with ``name``, ``ready``, and
    ``endpoint_id`` keys. ``ready`` is ``0`` if the probe fails for any
    reason (network, timeout, malformed response) — failure is *not*
    raised so the caller can iterate multiple providers and aggregate.
    """
    if not api_key or not endpoint:
        return None
    url = f"{base_url}/v2/{endpoint}/health"
    req = urllib.request.Request(url, headers={"Authorization": f"Bearer {api_key}"})  # noqa: S310
    entry: dict = {"name": name, "ready": 0, "endpoint_id": endpoint}
    try:
        # nosemgrep: python.lang.security.audit.dynamic-urllib-use-detected.dynamic-urllib-use-detected
        with urllib.request.urlopen(req, timeout=PROBE_TIMEOUT_SEC) as resp:  # nosec B310 — trusted provider hosts  # noqa: S310
            payload = json.loads(resp.read().decode())
        workers = payload.get("workers", {}) or {}
        entry["ready"] = int(workers.get("ready", 0))
    except (urllib.error.URLError, TimeoutError, ValueError) as e:
        # HTTPError (a URLError subclass) holds an open response object;
        # Python 3.14 warns if it is dropped without close(). A probe that
        # fails on every tick would otherwise leak one per provider per tick.
        if isinstance(e, urllib.error.HTTPError):
            e.close()
        logger.debug("%s warmth probe failed: %s", name, e)
    return entry


def probe_all_streaming_providers() -> dict:
    """Iterate every configured streaming provider, return aggregate health.

    Returns a dict with two keys:

    ``providers`` — list of ``{"name", "ready", "endpoint_id"}`` dicts,
    one per provider whose env-var pair is configured. Order matches
    :data:`_PROVIDERS` for determinism. Unconfigured providers are
    absent — *not* present with ready=0.

    ``any_healthy`` — True iff at least one configured provider has
    ``ready > 0``. False when no providers are configured, every probe
    returned 0 ready workers, or every probe failed.
    """
    providers: list[dict] = []
    for name, api_key_env, endpoint_env, base_url in _PROVIDERS:
        entry = _probe_one_provider(
            name=name,
            api_key=resolve_secret(api_key_env),
            endpoint=os.environ.get(endpoint_env, ""),
            base_url=base_url,
        )
        if entry is not None:
            providers.append(entry)
    local = _probe_local_gpu()
    if local is not None:
        providers.append(local)
    any_healthy = any(p["ready"] > 0 for p in providers)
    return {"providers": providers, "any_healthy": any_healthy}
