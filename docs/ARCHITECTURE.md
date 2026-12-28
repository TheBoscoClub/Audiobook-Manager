# Audiobook-Manager Architecture Guide

This document describes the system architecture, installation workflows, storage layout, and recommendations for optimal deployment of Audiobook-Manager.

## Table of Contents

1. [System Overview](#system-overview)
2. [Hardware Requirements](#hardware-requirements)
3. [Component Architecture](#component-architecture)
4. [Authentication Module Architecture](#authentication-module-architecture)
5. [Scanner Module Architecture](#scanner-module-architecture)
6. [API Module Architecture](#api-module-architecture)
7. [Localization & Translation Pipeline](#localization--translation-pipeline)
8. [Multi-Author/Narrator Normalization](#multi-authornarrator-normalization-v70)
9. [Position Tracking Architecture](#position-tracking-architecture)
10. [Systemd Services Reference](#systemd-services-reference)
11. [Scripts Reference](#scripts-reference)
12. [Installation Workflow](#installation-workflow)
13. [Upgrade Workflow](#upgrade-workflow)
14. [Migration Workflow](#migration-workflow)
15. [Storage Layout](#storage-layout)
16. [Storage Recommendations](#storage-recommendations)
17. [Filesystem Recommendations](#filesystem-recommendations)
18. [Kernel Compatibility](#kernel-compatibility)
19. [Quick Reference](#quick-reference)
20. [Appendix: Storage Decision Tree](#appendix-storage-decision-tree)

---

## System Overview

Audiobook-Manager consists of seven logical component groups:

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                         AUDIOBOOK-MANAGER SYSTEM                            │
├─────────────────────────────────────────────────────────────────────────────┤
│                                                                             │
│  ┌─────────────────┐  ┌─────────────────┐  ┌─────────────────┐             │
│  │   APPLICATION   │  │    USER DATA    │  │    DATABASE     │             │
│  │                 │  │                 │  │                 │             │
│  │ • Python code   │  │ • Library/      │  │ • SQLite DB     │             │
│  │ • Web UI        │  │ • Sources/      │  │ • Indexes       │             │
│  │ • Scripts       │  │ • Supplements/  │  │ • Metadata      │             │
│  │ • Converter     │  │ • .covers/      │  │ • Positions     │             │
│  │                 │  │ • logs/         │  │                 │             │
│  └────────┬────────┘  └────────┬────────┘  └────────┬────────┘             │
│           │                    │                    │                       │
│           │              ┌─────────────────┐        │                       │
│           │              │ AUTHENTICATION  │        │                       │
│           │              │                 │        │                       │
│           │              │ • SQLCipher DB  │        │                       │
│           │              │ • WebAuthn      │        │                       │
│           │              │ • TOTP/FIDO2    │        │                       │
│           │              │ • Sessions      │        │                       │
│           │              └────────┬────────┘        │                       │
│           │                       │                 │                       │
│           ▼                       ▼                 ▼                       │
│  ┌─────────────────────────────────────────────────────────────┐           │
│  │                      CONFIGURATION                          │           │
│  │  /etc/audiobooks/audiobooks.conf  |  Environment Variables  │           │
│  └─────────────────────────────────────────────────────────────┘           │
│           │                                                                 │
│           ▼                                                                 │
│  ┌─────────────────────────────────────────────────────────────┐           │
│  │                    EXTERNAL INTEGRATIONS                     │           │
│  │             Metadata: Audible Library (download only)        │           │
│  └─────────────────────────────────────────────────────────────┘           │
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘
```

### Design Principles

1. **Separation of Concerns**: Application code, user data, and database are independent
2. **Symlink Architecture**: Scripts installed once, accessed via symlinks
3. **Configuration Hierarchy**: Defaults → System config → User config → Environment
4. **Storage Optimization**: Each component placed on appropriate storage tier
5. **Code Quality**: All functions target A-grade cyclomatic complexity (1–5); B-grade (6–10) is acceptable; C-grade and above is prohibited

### Code Quality & Complexity Management (v8.0.1+)

Every function in the codebase is held to a strict cyclomatic complexity standard measured by [radon](https://radon.readthedocs.io/):

| Grade | CC Range | Policy |
|-------|----------|--------|
| **A** | 1–5 | Target — simple, single-responsibility |
| **B** | 6–10 | Acceptable — clear logic with bounded branching |
| **C** | 11–15 | **Prohibited** — must be decomposed |
| **D–F** | 16+ | **Prohibited** — must be decomposed |

**Why this matters.** The v8.0.1.2 audit found 84 functions at C-grade or worse (up to F-62). The v8.0.1.4 audit
completed the work: all nested Flask route handlers across 14 `api_modular` files were extracted to module level and
complex functions were decomposed into focused helpers. As of v8.4.3, `radon cc library/` analyses **9,162 blocks**,
of which **46 score C or worse** — 15 of those in non-test code, concentrated in `streaming_translate.py`
(`_derive_phase` C-19, `segment_complete` C-18, `chapter_complete` C-15). That is tracked debt, not a clean sheet.
High complexity makes code harder to understand, test, review, and maintain. A function that scores
F-62 cannot be held in a single person's working memory — bugs hide in branches that no test exercises and no reviewer
reads. The refactoring was driven by four principles:

- **Manageability**: Small functions with clear inputs and outputs are easier to modify without breaking adjacent logic
- **Sustainability**: Lower complexity correlates with fewer defects per function and lower cost-of-change over the project's lifetime
- **Understandability**: A developer encountering `_apply_role_changes()` immediately knows its scope; encountering a 200-line `update_current_user()` does not
- **Aesthetics**: Code should be pleasant to read — not because beauty is a luxury, but because readable code is reviewed more carefully and maintained more willingly

**Refactoring patterns used:**

| Pattern | When Used | Example |
|---------|-----------|---------|
| **Route handler extraction** | Nested handler functions defined inside `init_*_routes()` | All `api_modular` blueprints — handlers now registered at module level with `@blueprint.route()`; `init_*_routes()` is a thin wrapper that sets `_db_path` |
| **Helper extraction** | Long function with distinct phases | `populate_series()` → `_fetch_books_needing_series()`, `_query_audible_series()`, `_update_from_api()`, `_update_from_titles()` |
| **Table-driven dispatch** | Repeated if/elif chains mapping keys to actions | `verify_metadata()` field checks → `FIELD_CHECKS` dict keyed by field name |
| **Guard clauses** | Deep nesting from early-return conditions | `claim_webauthn_complete()` — validate inputs and bail early, happy path at the end |
| **Parameter objects** | Functions with 5+ related parameters | Grouping filter/sort/pagination args into structured inputs |

**Enforcement.** `radon cc library/ -n C` is run during every `/test` audit (Phase 7). The gate is intended to block *new* C-grade functions; it is demonstrably **not** blocking on the existing 46, which are on `main` at v8.4.3. Treat the target as an invariant for new code and the current 46 as debt to be worked down, not as a claim that the tree is clean.

---

## Hardware Requirements

Audiobook-Manager is designed to run well on modest hardware. The only hard requirements are Python 3.12+ (3.14 recommended; CI proves 3.12, 3.13 and 3.14), FFmpeg, and enough disk for your library. Everything else in the matrix below is guidance based on what different deployment sizes tend to need in practice — there is no "certified" hardware list, and no component of the application requires a GPU.

| Component | Minimum | Recommended | Notes |
|-----------|---------|-------------|-------|
| **CPU** | 4 cores, x86_64 or ARM64 | 8+ cores | Conversion (`ffmpeg`) is the only CPU-heavy path. Streaming/browsing idle. |
| **RAM** | 8 GB | 16 GB+ | SQLite cache, multiple concurrent streams, and conversion scratch all want RAM headroom. |
| **System disk** | 50 GB SSD | 100 GB+ NVMe | Holds OS, app, venv, DBs, logs. Any modern SSD is fine. |
| **Library disk** | Sized to library | SSD for small libraries, HDD RAID for large ones | See [Storage Recommendations](#storage-recommendations) for filesystem-specific guidance. |
| **Network** | 100 Mbps LAN | 1 Gbps LAN | Only matters if you stream to multiple clients simultaneously. |
| **OS** | Any modern Linux with systemd, or Docker on any host | — | Primary target: systemd Linux (Arch, Debian, Fedora, Ubuntu, CachyOS, etc.). Docker container available for non-systemd hosts. |
| **GPU** | None required | None required | The application itself never uses a GPU. See "Optional local GPU transcription" below. |

### Optional: local GPU transcription

Chinese translation (and any future language localization) needs a GPU for two jobs, and both run on one rented node:

- **Speech-to-text**: `faster-whisper` (default model `large-v3`, `BatchedInferencePipeline`) served by `library/localization/stt/whisper_gpu_service.py` on port 8765. The application reaches it through `LocalGPUWhisperSTT` (`library/localization/stt/local_gpu_whisper.py`), configured with `AUDIOBOOKS_WHISPER_GPU_HOST` / `AUDIOBOOKS_WHISPER_GPU_PORT`.
- **Machine translation**: Qwen3-8B on vLLM, reached through `VLLMTranslator` (`library/localization/translation/vllm_mt.py`). `factory.py` selects it when `AUDIOBOOKS_MT_ENDPOINT` is set.

**GPU lifecycle (hand-rented, burst-shaped).** The reference deployment keeps no standing GPU. The operator rents a Vast.ai node with `scripts/gpu-node.sh` (`search`, `up`, `status`, `tunnel`, `bootstrap-status`, `down`), which bootstraps vLLM and the whisper service on the node. `gpu-node.sh tunnel` forwards `127.0.0.1:8000` to vLLM and `127.0.0.1:8765` to the whisper service over SSH, so the application sees both as loopback services. `scripts/gpu-budget-guard.sh` runs beside the session and destroys the node at a spend cap (`--cap`, required), a credit floor (`--floor`) or after idle minutes (`--max-idle`). `gpu-node.sh down` is the only off switch: a stopped instance still bills. Both scripts are stand-alone operator tools from the project tree, with no systemd unit and no installer entry. The setup walk-through is in `docs/MULTI-LANGUAGE-SETUP.md`. RunPod serverless was the earlier path and is **historical**: the account is decommissioned.

An optional local `whisper-gpu` systemd service also ships under `extras/whisper-gpu/` (not `systemd/`) for installers who prefer on-prem transcription.

| Local-GPU hardware | Support status |
|-------------------|----------------|
| **NVIDIA** (Turing / Ampere / Ada / Hopper) | First-class. CUDA is what PyTorch and Whisper are primarily developed against. |
| **Consumer AMD Radeon** (RDNA 2: RX 6000 series, RDNA 3: RX 7000 series) | **Not recommended.** Consumer RDNA 2/3 with ROCm has produced catastrophic host-level failures during long transcription runs on the maintainer's own rig (see `docs/reference-system.yml`). Use a rented remote GPU instead. |
| **AMD data-center / CDNA** (MI100, MI200, MI300) | Untested by the maintainer. Expected to be stable — this is what AMD actually validates ROCm against. |
| **Apple Silicon** (M1/M2/M3/M4) | Not wired up: `whisper_gpu_service.py` selects CUDA or CPU only. Use a rented remote GPU. |
| **CPU-only** | Works but slow. Not recommended for libraries over a few dozen hours. |

The GPU path is **not** zero-configuration, and it is off by default. With `AUDIOBOOKS_MT_ENDPOINT` unset, the factory returns no translation provider and callers degrade (skip and log for pipelines, 503 for endpoints). With no reachable STT provider, `get_stt_provider` raises `RuntimeError("No STT provider configured")`, so no new subtitles or translated narration are produced, and the sampler tier logs a staleness warning (the timer fires every 5 minutes, but `scripts/translation-monitor-sampler.py` logs `SAMPLER STALE` only once the last completed `sampler_job` is 3 or more days old (`STALE_COMPLETION_ALERT_DAYS`); on a fresh install with no completed job it logs `no sampler_job has EVER reached 'complete'` instead). Nothing else in the default install assumes a GPU, and the rest of the application is unaffected. To turn the subsystem off explicitly, see "Turning audio translation off" in `docs/MULTI-LANGUAGE-SETUP.md`.

### The maintainer's rig

The machine used to develop, test, and smoke-test releases is snapshotted in [`docs/reference-system.yml`](reference-system.yml) and exposed in-app via `Settings → About → Reference System`. It is published as a reference point so installers can compare their own hardware against a known-working configuration — **not** as a recommended or minimum spec.

---

## Component Architecture

### Component Responsibilities

| Component | Purpose | I/O Pattern | Latency Sensitivity |
|-----------|---------|-------------|---------------------|
| **Application** | Python code, web assets, scripts | Read-heavy on startup | Low |
| **Library** | Converted audiobooks (Opus) | Sequential streaming | Medium |
| **Sources** | Original AAXC files | Sequential read during conversion | Low |
| **Database** | SQLite with metadata, indexes | Random read/write | **High** |
| **Auth Database** | SQLCipher encrypted auth data | Random read/write | **High** |
| **Covers** | Cover art images (JPEG/PNG) | Random read | Medium |
| **Logs** | Application and conversion logs | Append-only write | Low |

### Symlink Architecture

```text
/usr/local/bin/                          /opt/audiobooks/scripts/
┌──────────────────────┐                 ┌──────────────────────────────────┐
│ audiobook-convert ───┼────symlink────▶ │ convert-audiobooks-opus-parallel │
│ audiobook-download ──┼────symlink────▶ │ download-new-audiobooks          │
│ audiobook-move-staged┼────symlink────▶ │ move-staged-audiobooks           │
│ audiobook-upgrade ───┼────symlink────▶ │ upgrade.sh                       │
│ audiobook-migrate ───┼────symlink────▶ │ migrate-api.sh                   │
└──────────────────────┘                 └──────────────────────────────────┘
         │                                              │
         │                                              │
    Commands in PATH                           Canonical location
    (auto-updated via symlinks)                (updated by upgrade.sh)
```

**Benefits:**

- `upgrade.sh` updates `/opt/audiobooks/scripts/` → all commands updated automatically
- No need to re-create symlinks after upgrades
- Single source of truth for each script

### Security Architecture

The API service runs with systemd security hardening (`NoNewPrivileges=yes`, `ProtectSystem=strict`) which prevents direct `sudo` usage. Privileged operations use a **privilege-separated helper service pattern**:

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                    PRIVILEGE-SEPARATED HELPER PATTERN                        │
└─────────────────────────────────────────────────────────────────────────────┘

  Web UI                    API Service                  Helper Service
  (Browser)                 (audiobooks user)            (root)
     │                           │                           │
     │  POST /api/system/        │                           │
     │  services/mover/stop      │                           │
     ├──────────────────────────▶│                           │
     │                           │                           │
     │                           │  Write request JSON to    │
     │                           │  /var/lib/audiobooks/     │
     │                           │  .control/upgrade-request │
     │                           ├──────────────────────────▶│
     │                           │                           │
     │                           │      Path unit detects    │
     │                           │      file, triggers       │
     │                           │      helper service       │
     │                           │                           │
     │                           │                           │  systemctl stop
     │                           │                           │  audiobook-mover
     │                           │                           │
     │                           │  Write status JSON to     │
     │                           │  .control/upgrade-status  │
     │                           │◀────────────────────────────
     │                           │                           │
     │                           │  Poll status file         │
     │                           │  until complete           │
     │                           │                           │
     │  {"success": true,        │                           │
     │   "message": "Stopped"}   │                           │
     │◀──────────────────────────│                           │
     │                           │                           │
```

**Components:**

| Unit | Purpose |
|------|---------|
| `audiobook-upgrade-helper.path` | Watches `/var/lib/audiobooks/.control/upgrade-request` |
| `audiobook-upgrade-helper.service` | Runs as root, processes privileged operations |
| `/var/lib/audiobooks/.control/` | IPC directory (owned by audiobooks user) |

**Supported Operations:**

- Service control: start, stop, restart individual services
- Bulk operations: start-all, stop-all
- Application upgrades: from GitHub or local project directory

**Why /var/lib/audiobooks/.control/ instead of /run/audiobooks/:**

The API runs with `ProtectSystem=strict` which creates a read-only filesystem overlay. While `RuntimeDirectory=` can create `/run/audiobooks`, the sandboxed namespace sees it with root ownership (not audiobooks), preventing writes. Using `/var/lib/audiobooks/.control/` works because it's explicitly listed in `ReadWritePaths`.

### Dual-Mode Security Architecture (v6.0+)

The application supports two deployment modes, controlled by a single configuration variable (`AUTH_ENABLED`). The `admin_or_localhost` decorator in `auth_shared.py` is the keystone — it adapts endpoint security automatically. (`auth.py` re-exports it via PEP 562, so `auth.admin_or_localhost` still resolves.)

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                    DUAL-MODE SECURITY ARCHITECTURE                          │
└─────────────────────────────────────────────────────────────────────────────┘

  ┌────────────────────────────────────────────────────────────────────────┐
  │  AUTH_ENABLED=false (Standalone Mode)                                  │
  │                                                                        │
  │  • Library endpoints: Open to all (pre-v5 behavior)                   │
  │  • Admin endpoints: Restricted to localhost only (127.0.0.1, ::1)     │
  │  • Auth endpoints: Disabled (return 404)                              │
  │  • No login required, no session management                           │
  │  • Ideal for: Single-user, LAN-only, home server                     │
  └────────────────────────────────────────────────────────────────────────┘

  ┌────────────────────────────────────────────────────────────────────────┐
  │  AUTH_ENABLED=true (Remote Access Mode)                                │
  │                                                                        │
  │  • Library endpoints: Require valid session (authenticated user)      │
  │  • Admin endpoints: Require authenticated admin user                  │
  │  • Auth endpoints: Active (login, register, admin panel)              │
  │  • Session cookies, WebAuthn, TOTP, backup codes                      │
  │  • Ideal for: Internet-facing, multi-user, reverse-proxied            │
  └────────────────────────────────────────────────────────────────────────┘
```

**The `admin_or_localhost` decorator** (`auth_shared.py:796`):

```python
@admin_or_localhost
def some_admin_endpoint():
    # AUTH_ENABLED=true  → requires authenticated admin user (401/403 if not)
    # AUTH_ENABLED=false → requires localhost origin (404 if remote)
    # Admin endpoints are NEVER wide-open regardless of mode
    ...
```

**Applied to 21 endpoints** across `utilities_system.py` (15), `streaming_translate.py` (4), `subtitles.py` (1), and `translated_audio.py` (1). In `utilities_system.py` these cover:

- Service control (start/stop/restart)
- System status and health
- Application upgrades
- Bulk service operations

**Why not just `@admin_if_enabled`?** That decorator does nothing when auth is disabled, leaving admin endpoints accessible from any IP. The `admin_or_localhost` decorator ensures defense-in-depth — even without authentication, sensitive operations require physical/network proximity.

### Reverse Proxy Architecture

The HTTPS reverse proxy (`proxy_server.py`) terminates SSL and forwards requests to the Flask API (WSGI under gunicorn/gevent since v8.4.2.0).

**Shell + iframe Architecture** (v7.1.3+): The web UI uses a shell + iframe design. `shell.html` is the persistent outer frame containing the audio player bar, navigation, and search. `index.html` (the library) loads inside an iframe. The proxy serves shell content at the clean URL `/` -- navigating to `/shell.html` returns a 301 redirect to `/`. Query strings (e.g., `/?autoplay=...`) are preserved using `urlparse` to separate path from parameters.
Auth pages (`login.html`, `verify.html`, etc.) navigate to `/` rather than `shell.html`.

**Mobile Viewport Handling** (v7.1.3+): The shell uses the `window.visualViewport` API to dynamically calculate actual visible height, compensating for mobile browser chrome (address bar, toolbar). The measured height is communicated to the iframe via `postMessage` and applied as the CSS custom property `--app-height`, preventing the player bar from being obscured by mobile browser UI.

**Modal Scroll-Lock Pattern (v8.3.10.1+)**: When `showBookDetail` mounts the book-detail modal, `AudiobookLibraryV2._lockBodyScroll()` freezes the document body at its current scroll position via `position: fixed; top: -<scrollY>px; overflow: hidden; width: 100%`. Without this, Brave Android's dynamic bottom URL bar can resize the visual viewport mid-mount and leave a `position: fixed` modal outside the visible area. The lock is idempotent via a `data-modal-scroll-lock` body attribute so a modal-replace sequence doesn't double-save the scroll position. Both close paths (backdrop click and close button) call `_unlockBodyScrollIfLocked()` which restores `scrollY` via `window.scrollTo({ top, behavior: 'auto' })`.

**Chapter-Skip Player Controls (v8.3.10.1+)**: The player bar carries two chapter-navigation buttons (`#sp-skip-back-chapter` ⏮, `#sp-skip-forward-chapter` ⏭) that are `display:none` by default and revealed in `ShellPlayer::playBook` only when client-side chapter boundaries are explicit (streaming MSE path OR `translatedEntries` legacy path). Three integration paths are handled: (1) streaming MSE — routes through `window.streamingTranslate.jumpToChapter(idx)`, which tears down the current MSE chain, clears `preloadedNextChapter`, then POSTs `/translate/stream` with the target index; (2) `translatedEntries` — decrements/increments `translatedChapterIdx` and swaps `audio.src` via `_loadTranslatedEntry`; (3) end-of-`translatedEntries` skip-forward — hands off to `streamingTranslate.check()` so a book with sampler tail + streaming bulk doesn't dead-end. The double-tap-back UX (Pattern A, matching Apple Books / Audible / Pocket Casts): tap within 3 seconds of chapter start = previous chapter; tap later = restart current chapter.

**Header Forwarding** (v6.0+): When deployed behind an external reverse proxy (Caddy, nginx, Cloudflare), the proxy forwards client identity and protocol headers:

```python
# Headers forwarded from upstream proxy
"X-Forwarded-For"  # Client's real IP address

"X-Forwarded-Proto"  # Original protocol (http/https)
"X-Real-IP"  # Alternative client IP header
"Host"  # Original hostname
```

These headers are essential for `admin_or_localhost` to correctly identify localhost requests that arrive through a reverse proxy chain, and for WebAuthn origin validation.

**CORS Configuration** (v6.0+): CORS origin is controlled via `_resolve_cors_origin()` in `proxy_server.py`. When a request carries an `Origin` header and credentials are in scope (all web-UI fetches use `credentials: "include"`), the proxy echoes the request `Origin` exactly — the CORS spec forbids `Access-Control-Allow-Origin: *` alongside `Access-Control-Allow-Credentials: true`. When no `Origin` header is present (non-browser callers), `*` is returned unchanged. `_send_cors_headers()` always emits all three required headers together: `Access-Control-Allow-Origin`, `Access-Control-Allow-Credentials: true`, and `Vary: Origin` (v8.3.10.5+; prior versions emitted only `Allow-Origin: *` without credentials support). For internet-facing deployments, no additional `CORS_ORIGIN` configuration is needed — the echo behaviour is spec-compliant and deployment-agnostic.

A critical requirement is filtering **hop-by-hop headers** per RFC 2616 and PEP 3333:

```python
# Headers that MUST NOT be forwarded by proxies
HOP_BY_HOP_HEADERS = frozenset(
    {
        "connection",
        "keep-alive",
        "proxy-authenticate",
        "proxy-authorization",
        "te",
        "trailers",
        "transfer-encoding",
        "upgrade",
    }
)

# Filter when forwarding response headers
for header, value in response.headers.items():
    if header.lower() not in HOP_BY_HOP_HEADERS:
        self.send_header(header, value)
```

**Symptoms of Missing Hop-by-hop Filter:**

- `AssertionError: Connection is a "hop-by-hop" header` from Gunicorn/WSGI
- Silently dropped API responses
- Intermittent failures only when accessed through proxy
- Works when hitting API directly on port 5001

**Why This Matters:**
HTTP/1.1 defines hop-by-hop headers as connection-specific; they must be consumed by the first proxy and not forwarded. WSGI servers (e.g., Gunicorn) reject responses containing these headers, causing the proxy to appear to "hang" or "fail silently."

**Security Response Headers** (v6.6+): All API responses include browser security headers applied via an `after_request` hook in `core.py`:

| Header | Value | Purpose |
|--------|-------|---------|
| `X-Content-Type-Options` | `nosniff` | Prevent MIME-type sniffing |
| `X-Frame-Options` | `SAMEORIGIN` | Allow same-origin iframe embedding; block cross-origin clickjacking |
| `Content-Security-Policy` | `default-src 'self'; script-src 'self' 'unsafe-inline'; ...` | Restrict resource loading origins |
| `Referrer-Policy` | `strict-origin-when-cross-origin` | Limit referrer information leakage |
| `Permissions-Policy` | `camera=(), microphone=(), geolocation=()` | Disable unused browser APIs |
| `Strict-Transport-Security` | `max-age=31536000; includeSubDomains` | Enforce HTTPS for 1 year (when HTTPS enabled) |

Session cookies are hardened with `Secure`, `HttpOnly`, and `SameSite=Lax` flags.

### Service User Permissions

The `audiobooks` service user must have write access to all data directories:

```text
Owner: audiobooks:audiobooks
├── /var/lib/audiobooks/     # Database, indexes, control files
├── /srv/audiobooks/Sources/ # Downloaded AAXC files (MUST be writable)
├── /srv/audiobooks/Library/ # Converted OPUS files
└── /srv/audiobooks/.covers/ # Cover art cache
```

**Common Issue**: Downloads or writes "fail silently" when directories are owned by a different user (e.g., `root` or a deploy user) but the service runs as `audiobooks`. The service can start successfully but cannot perform write operations.

**Detection**:

```bash
# Check for permission mismatches
for dir in /var/lib/audiobooks /srv/audiobooks/Sources /srv/audiobooks/Library; do
    owner=$(stat -c %U "$dir" 2>/dev/null)
    [[ "$owner" != "audiobooks" ]] && echo "WARN: $dir owned by $owner"
done
```

---

## Authentication Module Architecture

The authentication subsystem (v5.0+) provides multi-user access control with WebAuthn, TOTP, and backup code recovery. Located in `library/auth/`.

**Deployment modes** (v6.0+): The auth system operates in two modes controlled by `AUTH_ENABLED`. In standalone mode (`false`), auth endpoints return 404 and the system operates without login. In remote mode (`true`), all endpoints are auth-gated and admin operations require authenticated admin users. See [Dual-Mode Security Architecture](#dual-mode-security-architecture-v60) for details.

### Auth Module Components

```text
library/auth/
├── __init__.py       # Module entry point, exports public API
├── database.py       # SQLCipher encryption wrapper, key management
├── models.py         # ORM-like repositories (User, Session, AccessRequest, etc.)
├── audit.py          # AuditLog model and AuditLogRepository (v7.4.1+)
├── passkey.py        # WebAuthn/FIDO2 registration & authentication ceremonies
├── access_request.py # Access-request records for pending signups
├── messaging.py      # User<->admin inbox message model
├── pending.py        # Pending-user lifecycle
├── migrations/       # Auth DB schema migrations
├── totp.py           # TOTP (RFC 6238) with QR code generation
├── backup_codes.py   # Single-use recovery codes (8 per user)
├── cli.py            # Admin CLI tool (audiobook-user)
├── inbox_cli.py      # Admin inbox management CLI
├── notify_cli.py     # Notification management CLI
└── schema.sql        # Auth database schema (20 tables, v10)
```

**API-layer auth blueprint layout** (`library/backend/api_modular/`, v8.3.10.6+):

The auth-related blueprints that serve the API live in `api_modular/` and are organized around a shared leaf module to break cyclic imports:

```text
library/backend/api_modular/
├── auth_shared.py       # Leaf module — shared contract, zero intra-auth imports
│                        # Owns: auth_bp Blueprint, _auth_db handle, session-cookie
│                        # helpers, all @*_required decorators, get_current_user,
│                        # require_current_user, validation helpers
├── auth.py              # Re-exports every auth_shared public name; uses PEP 562
│                        # __getattr__ for rebindable state so test patches to
│                        # auth_shared propagate through auth.* call sites
├── auth_registration.py # POST /auth/register/*, /auth/register/claim
├── auth_account.py      # GET/PUT /auth/account/*, self-service profile changes
├── auth_admin.py        # GET/POST /auth/admin/*, admin user management
├── auth_recovery.py     # POST /auth/recovery/*, magic-link flow
├── auth_email.py        # ALL SMTP delivery — invitation, activation, recovery,
│                        # admin alert, admin reply
└── auth_webauthn.py     # POST /auth/passkey/*, WebAuthn ceremony endpoints
```

`auth_shared.py` is intentionally a leaf — it imports from `library/auth/` (the ORM/DB layer) but never from any other `auth_*` file in `api_modular/`. This breaks the import cycle that caused intermittent `ImportError` under certain pytest isolation orderings.

### Authentication Flow

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                    AUTHENTICATION ARCHITECTURE                               │
└─────────────────────────────────────────────────────────────────────────────┘

  Browser                     Flask API                    Auth Database
     │                            │                         (SQLCipher)
     │  GET /library              │                             │
     ├───────────────────────────▶│                             │
     │                            │  Check session cookie       │
     │                            ├────────────────────────────▶│
     │                            │  token_hash lookup          │
     │                            │◀────────────────────────────┤
     │                            │                             │
     │  ┌─ No valid session ──────┤                             │
     │  │  302 → /auth/login      │                             │
     │  │                         │                             │
     │  └─ Valid session ─────────┤                             │
     │     Serve page             │  Touch last_seen            │
     │                            ├────────────────────────────▶│
     │◀───────────────────────────┤                             │
```

### Claim Flow (New User Registration)

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                       CLAIM FLOW (ADMIN APPROVAL)                            │
└─────────────────────────────────────────────────────────────────────────────┘

  New User                    API                         Admin
     │                         │                            │
     │  POST /register/start   │                            │
     │  {username, email?}     │                            │
     ├────────────────────────▶│                            │
     │                         │  Create access_request     │
     │  ◀── claim_token ──────┤  (status: pending)         │
     │  (ABCD-1234-EFGH-5678) │                            │
     │                         │                            │
     │                         │  GET /admin/access-requests│
     │                         │◀───────────────────────────┤
     │                         │                            │
     │                         │  POST .../approve          │
     │                         │◀───────────────────────────┤
     │                         │  (status: approved)        │
     │                         │                            │
     │  POST /register/claim   │                            │
     │  {username, claim_token}│                            │
     ├────────────────────────▶│                            │
     │                         │  Verify token hash         │
     │                         │  Create user + TOTP secret │
     │                         │  Generate 8 backup codes   │
     │  ◀── TOTP QR + codes ──┤                            │
     │                         │                            │

  Special Case: First user → auto-approved as admin (no claim token needed)
```

### Auth Database Schema (SQLCipher)

**Encryption:** AES-256 via SQLCipher. Key stored at `/etc/audiobooks/auth.key` (mode 0600).

| Table | Purpose | Key Fields |
|-------|---------|------------|
| `users` | User accounts | username, auth_type, auth_credential, is_admin, can_download, multi_session |
| `sessions` | Active sessions | user_id, token_hash (SHA-256), expires_at, last_seen |
| `user_positions` | Per-user playback | user_id + audiobook_id composite PK, position_ms |
| `user_listening_history` | Per-user listening sessions | user_id, audiobook_id, started_at, ended_at, duration_listened_ms |
| `user_downloads` | Per-user download tracking | user_id, audiobook_id, downloaded_at, file_format |
| `user_preferences` | Per-user legacy preferences | user_id PK, new_books_seen_at (marquee tracking) |
| `user_settings` | Per-user key-value settings (v8+) | user_id + setting_key composite PK, setting_value TEXT |
| `access_requests` | Registration queue | username, status, claim_token_hash, credentials_claimed |
| `pending_registrations` | Verification tokens | username, token_hash, expires_at (15 min) |
| `pending_recovery` | Magic link tokens | user_id, token_hash, expires_at, used_at |
| `backup_codes` | Recovery codes | user_id, code_hash (SHA-256), used_at |
| `notifications` | System announcements | message, type, target_user_id, starts_at, expires_at |
| `notification_dismissals` | User dismissals | notification_id + user_id composite PK |
| `inbox` | User→admin messages | from_user_id, message, status, reply_via |
| `contact_log` | Audit trail | user_id, sent_at (no content stored) |
| `webauthn_credentials` | Passkey/FIDO2 credentials | user_id, credential_id, public_key, name, created_at |
| `audit_log` | User management audit trail | actor_id, target_user_id (ON DELETE SET NULL), action, details (JSON), created_at |
| `user_hidden_books` | My Library hidden books | user_id + audiobook_id composite PK, hidden_at |
| `system_settings` | Global system settings (v8.0.1.2+) | key (PK), value, updated_at |
| `schema_version` | Migration tracking | version, applied_at |

### Session Management

| Property | Value |
|----------|-------|
| **Cookie name** | `audiobooks_session` |
| **Token** | 32-byte URL-safe random (`secrets.token_urlsafe(32)`) |
| **Storage** | SHA-256 hash in `sessions` table |
| **Cookie flags** | `HttpOnly`, `Secure`, `SameSite=Lax` |
| **Policy** | Single session by default; multi-session opt-in via global setting and per-user override (v8.0.1.2+) |
| **Staleness** | 120-minute inactivity grace period (non-persistent sessions only) — `Session.DEFAULT_GRACE_MINUTES = 120` in `library/auth/models.py` (v8.3.10.5+; was 30 min, raised because audio streams bypass `/api/*` and never refresh `last_seen`, so a 30-min session would expire mid-listen before the next `PUT /api/position`) |
| **Persistent ("remember me") lifetime** | Honest 400-day `Max-Age`/`expires_at` horizon (browser cookie clamp, RFC 6265bis), advanced by rolling renewal on any authenticated request once past half its life (v8.4.2.0+) — full detail in [AUTH_RUNBOOK.md § Session Lifetimes & Rolling Renewal](AUTH_RUNBOOK.md#session-lifetimes--rolling-renewal) |

### Auth Endpoint Rate Limiting (v8.4.2.0+)

`library/backend/api_modular/rate_limit.py` throttles `/auth/login`,
`/auth/webauthn/complete`, and `/auth/backup-code` with an in-process,
worker-local sliding-window limiter keyed on `(scope, client address,
username)`: 5 failed (401/403) attempts within a 5-minute window locks that
key out for 5 minutes (`429` + `Retry-After`). Worker-local is safe today
because `audiobook-api.service` is pinned to `-w 1` for its in-memory
WebSocket connection manager — see [AUTH_RUNBOOK.md § Auth Endpoint Rate
Limiting](AUTH_RUNBOOK.md#auth-endpoint-rate-limiting-v8420) for full
operational detail and config keys.

### WebAuthn Auto-Configuration

WebAuthn RP ID and origin are derived automatically from deployment config:

```text
Priority chain:
  1. Explicit: WEBAUTHN_RP_ID, WEBAUTHN_ORIGIN env vars
  2. Derived:  AUDIOBOOKS_HOSTNAME + WEB_PORT + HTTPS setting
  3. Local:    Hostnames ending in .local, .localdomain, or single-label → "localhost"
  4. Default:  RP ID "localhost", Origin "http://localhost:5001"
```

**Challenge management:** In-memory dict, 5-minute expiry, auto-cleanup on each operation.

### Backup Codes

- **Count:** 8 per user
- **Format:** `XXXX-XXXX-XXXX-XXXX` (16 chars, 4 groups)
- **Alphabet:** `ABCDEFGHJKLMNPQRSTUVWXYZ23456789` (no 0/O/1/I confusion)
- **Storage:** SHA-256 hashed, single-use (marked with `used_at` timestamp)
- **Entropy:** ~77 bits

### Security Properties

| Property | Implementation |
|----------|---------------|
| Token storage | All tokens SHA-256 hashed before DB storage |
| Database encryption | SQLCipher AES-256 (key in `/etc/audiobooks/auth.key`) |
| Session isolation | Single session by default; configurable multi-session (v8.0.1.2+) |
| Credential protection | WebAuthn credentials stored as encrypted BLOB |
| CSRF protection | SameSite=Lax cookies prevent cross-origin requests |
| Claim tokens | One-time use, hash-verified, username-bound |

### Admin User Management API (v7.4.1+)

Admin endpoints require an authenticated admin session. All actions are recorded in `audit_log`.

| Endpoint | Method | Purpose |
|----------|--------|---------|
| `POST /auth/admin/users/create` | POST | Create user (username, email, auth_method) — returns setup info (QR, link, etc.) |
| `GET /auth/admin/users/<id>/setup-info` | GET | Re-fetch setup info for incomplete enrollment |
| `PUT /auth/admin/users/<id>/username` | PUT | Change username |
| `PUT /auth/admin/users/<id>/email` | PUT | Change email |
| `PUT /auth/admin/users/<id>/roles` | PUT | Update is_admin, can_download, multi_session flags |
| `PUT /auth/admin/users/<id>/auth-method` | PUT | Switch auth method |
| `POST /auth/admin/users/<id>/reset-credentials` | POST | Reset auth credentials (new TOTP secret, new magic link token, or clear passkey) |
| `DELETE /auth/admin/users/<id>/delete` | DELETE | Delete user (last-admin guard: error if only admin) |
| `GET /auth/admin/users/audit-log` | GET | Paginated audit log; query params: `page`, `per_page`, `action` filter |
| `GET /auth/admin/settings` | GET | Fetch system settings (e.g., `allow_multi_session`) |
| `PATCH /auth/admin/settings` | PATCH | Update system settings (JSON body with key-value pairs) |

### Self-Service Account API (v7.4.1+)

All endpoints require the requesting user's own authenticated session.

| Endpoint | Method | Purpose |
|----------|--------|---------|
| `GET /auth/account` | GET | Fetch own profile (username, email, auth_type, created_at) |
| `PUT /auth/account/username` | PUT | Change own username |
| `PUT /auth/account/email` | PUT | Change own email |
| `PUT /auth/account/auth-method` | PUT | Switch own auth method |
| `POST /auth/account/reset-credentials` | POST | Reset own auth credentials |
| `DELETE /auth/account` | DELETE | Delete own account (last-admin guard; requires confirmation text in request body) |

### Related Documentation

- [Secure Remote Access Spec](SECURE_REMOTE_ACCESS_SPEC.md) — Full design specification
- [Auth Runbook](AUTH_RUNBOOK.md) — Operational procedures and admin guide
- [Auth Failure Modes](AUTH_FAILURE_MODES.md) — Troubleshooting authentication issues

---

## Scanner Module Architecture

The scanner subsystem handles metadata extraction, library scanning, and database imports. Located in `library/scanner/`.

### Scanner Components

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                       SCANNER MODULE HIERARCHY                               │
└─────────────────────────────────────────────────────────────────────────────┘

  library/scanner/
  ├── metadata_utils.py      # Core metadata extraction (ffprobe wrapper)
  ├── scan_audiobooks.py     # Full library scanner
  ├── add_new_audiobooks.py  # Incremental scanner for new files
  ├── import_single.py       # Single-directory inline importer
  ├── find_missing_audiobooks.py  # Detect missing/moved files
  ├── create_priority_list.py     # Conversion queue prioritization
  ├── post_insert.py              # Post-insert hook registry (@register_post_insert)
  └── utils/                      # Shared scanner utilities (v8+)
      ├── __init__.py              # Re-exports constants and helpers
      ├── canonical.py             # Canonical author/title normalization
      ├── constants.py             # SUPPORTED_FORMATS list, is_cover_art_file()
      ├── cover_resolver.py        # Cover-art discovery and selection
      ├── db_helpers.py            # get_or_create_lookup_id() for author/narrator/genre tables
      ├── sampler_hook.py          # enqueue_sampler_for_new_book() post-insert hook
      └── text_normalize.py        # Shared text normalization helpers

  library/scripts/           # Standalone utility and enrichment scripts
  ├── enrichment/                  # Enrichment provider chain (v8.0.3.3+)
  │   ├── __init__.py              # Orchestrator: enrich_book() entry point, merge-only-empty semantics
  │   ├── base.py                  # EnrichmentProvider ABC (name, can_enrich, enrich)
  │   ├── provider_local.py        # ASIN from vouchers/filenames, series from title parsing
  │   ├── provider_audible.py      # Audible API: series, ratings, categories, editorial reviews
  │   ├── provider_google.py       # Google Books API: ISBN, description, language, publisher
  │   └── provider_openlibrary.py  # Open Library API: fallback series, subjects, cover
  ├── backfill_enrichment.py       # Two-phase backfill: ASIN recovery + provider chain
  ├── enrich_single.py             # Legacy inline enrichment (backward compat)
  ├── verify_metadata.py           # Cross-reference embedded tags vs API data, auto-correct conflicts
  ├── generate_hashes.py          # SHA-256 hash generation (parallel)
  ├── find_duplicates.py          # Duplicate detection and removal
  ├── populate_sort_fields.py     # Extract name/series/edition sort fields
  ├── populate_genres.py          # Sync genres from Audible export
  └── ...                         # Additional maintenance and repair scripts
```

### Data Pipeline Flow

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                         AUDIOBOOK DATA PIPELINE                              │
└─────────────────────────────────────────────────────────────────────────────┘

  STAGE 1: DOWNLOAD                      STAGE 2: CONVERT
  ┌─────────────────────┐                ┌─────────────────────┐
  │ download-new-       │                │ convert-audiobooks- │
  │ audiobooks          │                │ opus-parallel       │
  │                     │                │                     │
  │ Audible CLI         │                │ FFmpeg + AAX keys   │
  │     ↓               │                │     ↓               │
  │ Sources/*.aaxc      ├───────────────▶│ Staging/*.opus      │
  └─────────────────────┘                └─────────────────────┘
                                                   │
                                                   ▼
  STAGE 4: IMPORT                        STAGE 3: MOVE
  ┌─────────────────────┐                ┌─────────────────────┐
  │ import_single.py    │                │ move-staged-        │
  │                     │                │ audiobooks          │
  │ Extract metadata    │                │                     │
  │ Insert to SQLite    │◀───────────────│ rsync to Library/   │
  │ Extract cover art   │                │ Generate checksums  │
  └─────────────────────┘                └─────────────────────┘
          │
          ▼
  ┌─────────────────────┐
  │ SQLite Database     │
  │ • audiobooks table  │
  │ • FTS5 index        │
  │ • Lookup tables     │
  └─────────────────────┘
```

### Metadata Extraction

The `metadata_utils.py` module wraps ffprobe for metadata extraction:

```python
# CRITICAL: Opus files store metadata differently
def get_file_metadata(filepath):
    data = run_ffprobe(filepath)

    # Check format-level tags first (MP3, M4A, M4B)
    tags = data.get("format", {}).get("tags", {})

    # Fall back to stream-level tags (Opus/Ogg uses Vorbis comments)
    if not tags:
        streams = data.get("streams", [])
        if streams:
            tags = streams[0].get("tags", {})

    return tags
```

**Why this matters**: Opus files store metadata in Vorbis comments on the audio stream (`streams[0].tags`), not in the container format. Code that only checks `format.tags` will get empty metadata for Opus files.

### Import Single Module

The `import_single.py` module provides inline database import called directly by `move-staged-audiobooks`:

```bash
# In move-staged-audiobooks:
if python3 "${AUDIOBOOKS_HOME}/library/scanner/import_single.py" "$DEST"; then
    log "✓ Imported: $DIR_NAME"
fi
```

This eliminates the delay between file arrival and database visibility, making newly converted audiobooks immediately browsable in the web UI.

---

## API Module Architecture

The Flask API uses a modular blueprint architecture (`library/backend/api_modular/`).

### Blueprint Organization

| Blueprint | Prefix | Purpose |
|-----------|--------|---------|
| `auth_bp` | `/auth` | Authentication, registration, admin, `admin_or_localhost` decorator (v5.0+) |
| `audiobooks_bp` | `/api` | Main listing, streaming, single book |
| `collections_bp` | `/api` | Dynamic collections from enrichment data: genres, narrators, decades, ratings (v8+) |
| `editions_bp` | `/api` | Edition detection and grouping |
| `duplicates_bp` | `/api` | Duplicate detection (hash/title) |
| `supplements_bp` | `/api` | PDF, ebook companion files |
| `utilities_bp` | `/api` | CRUD, imports, exports, maintenance |
| `utilities_system_bp` | `/api` | Service control, upgrades, diagnostics (guarded by `@admin_or_localhost`) |
| `position_bp` | `/api` | Playback position tracking |
| `grouped_bp` | `/api` | Grouped A-Z view by author or narrator (v7.0+) |
| `admin_authors_bp` | `/api/admin` | Author/narrator rename, merge, reassign (v7.0+) |
| `user_bp` | `/api/user` | Per-user state: history, downloads, library, new books (v6.3+) |
| `preferences_bp` | `/api/user/preferences` | Key-value user preferences: sort, view, playback, accessibility settings (v8+) |
| `admin_activity_bp` | `/api/admin` | Admin activity log and statistics (v6.3+) |
| `roadmap_bp` | `/api` | Public roadmap entries |
| `suggestions_bp` | `/api` | User suggestions inbox |
| `maintenance_bp` | `/api` | Maintenance task scheduling and status |
| `i18n_bp` | `/api` | Locale catalogs and translation queue (`i18n_routes.py`) |
| `translations_bp` | `/api/translations` | Hash-based string-translation lookup |
| `subtitles_bp` | `/api` | Per-chapter VTT subtitle generation and serving |
| `translated_audio_bp` | `/api` | Translated narration generation and serving |
| `streaming_bp` | `/api/translate` | Streaming-translation coordinator (`streaming_translate.py`) |
| `utilities_crud_bp`, `utilities_db_bp`, `utilities_conversion_bp` | `/api` | Nested under `utilities_bp` (`utilities.py`) |

> **Note**: admin user management (`/auth/admin/*`) and self-service account routes (`/auth/account/*`) are registered on the shared `auth_bp` from `auth_admin.py` and `auth_account.py`. There are no separate `user_mgmt_bp` / `account_bp` Blueprint objects, despite earlier revisions of this table listing them.

### Collections Genre Classification (v8.3.10.1+)

`library/backend/api_modular/collections.py` classifies books into Fiction / Non-fiction buckets using two sets (`FICTION_GENRES`, `NONFICTION_GENRES`) populated with raw Audible category names as they appear in the database (e.g., `"Literature & Fiction"`, `"Politics & Social Sciences"`, `"Religion & Spirituality"`) rather than display-mapped names. The `_classify_genre_children` function applies a two-pass strategy:

1. **Exact set membership**: if the raw genre string is in `FICTION_GENRES` → fiction; if in `NONFICTION_GENRES` → non-fiction.
2. **Keyword fallback via `categorize_genre()`**: for genres in neither set, keyword matching (autobiography, biography, history, science, cooking, business, technology, etc.) routes to non-fiction; everything else defaults to fiction.

The sets must be updated when new Audible category names appear in imports. When expanding, add to `FICTION_GENRES` or `NONFICTION_GENRES` — do not add the same name to both. The `categorize_genre` fallback is the second-line defence, not a replacement for set membership.

### Path resolution: stored paths vs local resolution (v8.3.10.4+)

`audiobooks.file_path` carries the absolute path captured by whichever environment originally scanned the file. This is the **production-parity model**: dev and QA installs run with the same DB rows as production so smoke tests exercise the same data, even though their local library roots (set via `AUDIOBOOKS_LIBRARY`) differ from production's.

A naive `Path(row["file_path"]).exists()` only succeeds when the local install's library root happens to match the scan root. On any non-prod install the same call returns `False` and every audio-serving endpoint (`/api/stream/<id>`, `/api/download/<id>`, `/api/audiobooks/<id>/chapters`) responds 404 — even though the actual file is present on disk under the local root.

`library/backend/api_modular/audiobooks.py::resolve_local_audio_path()` handles this:

1. **Identity** — return the stored path if it exists (the prod-mirror case where DB and disk roots agree).
2. **Rebase** — split the stored path at the canonical `Library/` segment, take the relative subpath after it, and join under the local `AUDIOBOOKS_LIBRARY` root (defaulting to `/srv/audiobooks/Library`, the project install convention).

The helper is defensive against `..` traversal in the rebased subpath (rejects candidates that escape the local root) and contains zero operator-specific path literals — the `Library/` segment is the canonical project convention; the env var and its default are agnostic project install constants. Both unit tests (`library/tests/test_audio_path_resolution.py`) and the audio routes themselves stay portable across any install topology.

### Utilities Operations Submodules

The `utilities_ops/` package contains specialized operation handlers (refactored from monolithic `utilities_ops.py` in v3.9.8):

```text
library/backend/api_modular/utilities_ops/
├── __init__.py      # Re-exports all operations
├── _helpers.py      # Shared run_async_operation() and handle_result() (v8+)
├── audible.py       # Audible API operations (download, metadata sync)
├── hashing.py       # Hash generation for duplicate detection
├── library.py       # Library content management (rescan, cleanup)
├── maintenance.py   # Database maintenance (vacuum, reindex, FTS rebuild)
├── _subprocess.py   # run_with_progress() — streamed subprocess execution
└── status.py        # Operation status endpoint handlers
```

| Module | Key Functions | API Endpoints |
|--------|--------------|---------------|
| `_helpers.py` | `run_async_operation()`, `handle_result()` | (shared by all async endpoints) |
| `audible.py` | `download_audiobook()`, `sync_metadata()` | POST `/api/utilities/download` |
| `hashing.py` | `generate_hashes()`, `update_checksums()` | POST `/api/utilities/generate-hashes` |
| `library.py` | `rescan_library()`, `cleanup_missing()` | POST `/api/utilities/rescan` |
| `maintenance.py` | `vacuum_database()`, `rebuild_fts()` | POST `/api/utilities/maintenance` |
| `status.py` | `get_operation_status()` | GET `/api/utilities/status/<id>` |

## Localization & Translation Pipeline

The localization subsystem (v8.1.0+) provides full multi-language support with three
layers: static UI translation, dynamic content translation, and audiobook media
translation. All user-facing content is translated (1,093 keys per locale, plus book
descriptions, subtitles, and TTS narration). The admin/backoffice interface
(`utilities.html`) is intentionally excluded: it is used exclusively by the system
operator and translating admin-only pages would add maintenance burden with zero patron
benefit. For a complete setup guide including provider configuration, cost estimates,
and instructions for adding new languages, see
[MULTI-LANGUAGE-SETUP.md](MULTI-LANGUAGE-SETUP.md).

### Architecture Overview

```text
┌─────────────────────────────────────────────────────────────────┐
│                   LOCALIZATION SUBSYSTEM                         │
├─────────────────────────────────────────────────────────────────┤
│                                                                  │
│  ┌──────────────┐  ┌──────────────┐  ┌──────────────┐          │
│  │  UI STRINGS  │  │   DYNAMIC    │  │    MEDIA     │          │
│  │  (Catalogs)  │  │  (MT cache)  │  │  (Pipeline)  │          │
│  │              │  │              │  │              │          │
│  │ en.json      │  │ String cache │  │ STT (Whisper)│          │
│  │ zh-Hans.json │  │ Hash-keyed   │  │ Translation  │          │
│  │ i18n.js      │  │ Provider     │  │ TTS (edge/   │          │
│  │              │  │ abstraction  │  │   XTTS)      │          │
│  └──────┬───────┘  └──────┬───────┘  └──────┬───────┘          │
│         │                  │                  │                  │
│         ▼                  ▼                  ▼                  │
│  ┌─────────────────────────────────────────────────────┐        │
│  │              TRANSLATION QUEUE                       │        │
│  │  Background worker · Priority bumping · Per-chapter  │        │
│  └─────────────────────────────────────────────────────┘        │
│                                                                  │
└─────────────────────────────────────────────────────────────────┘
```

### i18n Framework (`library/backend/i18n.py`, `library/locales/`)

| Component | Path | Purpose |
|-----------|------|---------|
| Locale catalogs | `library/locales/{locale}.json` | Static UI strings (keys like `shell.play`, `help.title`) |
| i18n.js | `library/web-v2/js/i18n.js` | Client-side catalog loader, `data-i18n` attribute binder, cross-frame locale sync via `postMessage` |
| i18n Python module | `library/backend/i18n.py` | Server-side catalog access, `SUPPORTED_LOCALES`, `get_catalog()`, `reload_catalogs()` |
| i18n API routes | `library/backend/api_modular/i18n_routes.py` | 7 routes: `GET /api/i18n/supported`, `GET /api/i18n/<locale>`, `POST /api/i18n/reload`, `POST /api/i18n/activate`, `GET /api/translation/queue`, `POST /api/translation/bump`, `GET /api/translation/status/<book_id>/<locale>` |

Supported locales: `en` (default), `zh-Hans` (Simplified Chinese). Adding a new locale requires creating `library/locales/{locale}.json` and adding the locale code to `SUPPORTED_LOCALES`.

### Dynamic Content Translation (`library/localization/translation/`)

User-facing dynamic content (book titles, author names, collection names, announcements) is served from the on-demand translation cache.

**The machine-translation backend is `VLLMTranslator`** (`library/localization/translation/vllm_mt.py`): Qwen3-8B (`AUDIOBOOKS_MT_MODEL`, default `Qwen/Qwen3-8B`) served by vLLM on a rented GPU node. It is burst-shaped: `AUDIOBOOKS_MT_ENDPOINT` is set only while a `scripts/gpu-node.sh` session is up and tunnelled (typically `http://localhost:8000`). Unset, the normal state, `factory.py` returns no provider and existing zh-Hans translations keep serving from the translation cache/DB. The earlier hosted-API (DeepL) integration was removed in v8.5.0.

**Failure is not silent (v8.4.2.4+).** A provider outage or dead key used to fill every miss with the English source and return a `list[str]` structurally identical to success. `translate()` now takes `strict=`:

- Non-strict callers still degrade to source text, but must check `.degraded` / `.degraded_texts`; the failure is logged at ERROR.
- Callers that **persist** the result pass `strict=True` and get `TranslationUnavailableError` instead — the two VTT write sites in `library/localization/pipeline.py` and `library/localization/metadata/lookup.py`.

The split exists because an English string silently stored as though it were a translation is unrecoverable: nothing downstream can distinguish it from a real one. A raised exception leaves the artifact unwritten and the job retryable.

| Component | Path | Purpose |
|-----------|------|---------|
| Provider protocol | `library/localization/translation/base.py` | `TranslationProvider` protocol — the interface every MT backend implements, with `strict=` failure signalling (`TranslationUnavailableError`, `.degraded`) |
| Provider factory | `library/localization/translation/factory.py` | Returns `VLLMTranslator` when `AUDIOBOOKS_MT_ENDPOINT` is set, otherwise `None` |
| vLLM translator | `library/localization/translation/vllm_mt.py` | `VLLMTranslator` — Qwen3-8B via the vLLM OpenAI-compatible `/v1/chat/completions` endpoint |
| Translation memory | `library/localization/translation/memory.py` | Provider-neutral SQLite translation memory (SHA-256 hash keys) |
| String translations API | `library/backend/api_modular/translations.py` | `POST /api/translations/strings` (hash-based batch lookup), `GET /api/translations/by-locale/{locale}` |

### Media Translation Pipeline (`library/localization/`)

The three-step pipeline generates bilingual subtitles and translated audio for audiobook chapters:

```text
Audio Chapter ──► STT (Whisper) ──► Machine Translation ──► TTS (edge-tts/XTTS)
                     │                    │                       │
                     ▼                    ▼                       ▼
               English VTT         Translated VTT          Translated Opus
               (word-level          (sentence-level         (per-chapter
                timestamps)          alignment)              audio file)
```

#### STT Provider Abstraction (`library/localization/stt/`)

| Provider | Class | Config Key | Use Case |
|----------|-------|------------|----------|
| Local GPU (rented Vast.ai node via SSH tunnel) | `LocalGPUWhisperSTT` | `AUDIOBOOKS_WHISPER_GPU_HOST=127.0.0.1`, `AUDIOBOOKS_WHISPER_GPU_PORT=8765` | **Live path.** `faster-whisper` on a node rented with `scripts/gpu-node.sh`, reached through `gpu-node.sh tunnel`. |
| RunPod serverless Whisper (historical) | `WhisperSTT` | `AUDIOBOOKS_RUNPOD_STREAMING_WHISPER_ENDPOINT` / `AUDIOBOOKS_RUNPOD_BACKLOG_WHISPER_ENDPOINT` | Serverless GPU — warm pool for streaming, cold pool for backlog. *Historical: client code present, account decommissioned, not exercised.* |
| Local GPU (self-hosted) | `LocalGPUWhisperSTT` | `AUDIOBOOKS_WHISPER_GPU_HOST` | Same client, pointed at a machine you own: known-good AI hardware (NVIDIA CUDA or enterprise AMD Instinct/ROCm); consumer Radeon RDNA 2/3 is unsupported — see docs/MULTI-LANGUAGE-SETUP.md#local-gpu-optional |

Auto mode (`AUDIOBOOKS_STT_PROVIDER=auto`) builds its candidate list in `_remote_stt_candidates(workload)` in `library/localization/pipeline.py`. RunPod `WhisperSTT` candidates are added only when `AUDIOBOOKS_RUNPOD_API_KEY` plus an endpoint are set (`WorkloadHint.STREAMING` → streaming endpoint; other hints → backlog endpoint). `LocalGPUWhisperSTT` is appended last when `AUDIOBOOKS_WHISPER_GPU_HOST` is set and `is_available()` succeeds, so with the tunnel down it drops out of the list. With the RunPod variables unset, as in the reference deployment, the Vast.ai node behind the tunnel is the only candidate. The old Vast.ai serverless client was removed in v8.3.10.6; today's Vast.ai use is the hand-driven `gpu-node.sh` workflow above. See `docs/SERVERLESS-OPS.md` for the RunPod-era reference.

#### TTS Provider Factory (`library/localization/tts/factory.py`)

| Provider | Config Value | Output | Use Case |
|----------|-------------|--------|----------|
| edge-tts | `edge-tts` (default) | MP3 → Opus | CPU, no GPU required, always available |
| XTTS v2 (RunPod) | `xtts-runpod` | WAV → Opus | GPU serverless, natural voice. *Not provisioned in the reference deployment; edge-tts is the path actually in use.* |

#### Translation Queue (`library/localization/queue.py`)

Background daemon thread polls `translation_queue` every 10 seconds. Jobs progress through states: `pending` → `stt` → `translating` → `tts` → `completed`. Priority bumping via `/api/translation/bump` when a user opens a book.

#### Chapter Processing (`library/localization/chapters.py`)

Audiobooks are split into chapters via ffprobe metadata (with Audible `chapters.json` sidecar fallback). Each chapter is transcribed individually, producing per-chapter VTT files with offset-adjusted timestamps. Frontend shows "Chapter 3 of 42: Title" with a teal progress bar.

### Translation Asset Transfer (`library/localization/transfer.py`)

CLI tool (`audiobook-translations`) exports/imports translation assets between environments:

```bash
audiobook-translations export -o translations.tar.gz [--locale zh-Hans]
audiobook-translations import -a translations.tar.gz
```

Archive contains `manifest.json`, `vtt/*.vtt`, and nested audio trees. Import matches books by **title** (not ID) and rewrites file paths for the target environment. Manifest version 2 includes: subtitles, translated audio, audiobook translations, collection translations, string translations, completed queue entries, and streaming-audio segments.

**Nested arcname layout (v8.3.7+).** Early versions flattened every book's chapter/segment files to `audio/{basename}` — the import tarball kept only one `chapter.webm` across the entire export, and thousands of per-segment `seg0000.webm` files overwrote each other during tar write. Archives now nest by `(audiobook_id, chapter_index, locale, segment_index)`:

- Chapter audio: `audio/chapter/<audiobook_id>/ch<NNN>/<locale>/chapter.<ext>`
- Streaming segments: `audio/streaming/<audiobook_id>/ch<NNN>/<locale>/seg<NNNN>.<ext>`

Import reconstructs the nested arc key, then extracts to the target env's streaming-audio directory using the **remapped** audiobook_id, and writes that prod-local path into `streaming_segments.audio_path`. Legacy flat-format archives are still accepted (fallback to `audio/streaming/{basename}` when the nested key isn't present) so pre-fix tarballs still import — just with fewer files surviving.

### Database Tables

| Table | Purpose |
|-------|---------|
| `chapter_subtitles` | Per-chapter VTT paths, locale, STT/translation provider |
| `chapter_translations_audio` | Per-chapter translated audio paths, TTS provider, duration |
| `audiobook_translations` | Per-book translated title, author, series, description, pinyin sort |
| `collection_translations` | Genre/series name translations |
| `string_translations` | Translation memory: SHA-256 hash → translated string |
| `translation_queue` | Job queue: audiobook_id, locale, state, step, priority |
| `streaming_sessions` | Active streaming session tracking, GPU warm-up signal |
| `streaming_segments` | Per-segment state (pending/processing/completed/failed), priority, translated `vtt_content`, source-language `source_vtt_content` (v8.3.2+), per-segment opus `audio_path`, `retry_count` for transient failure recovery (v8.3.2+) |

### Streaming Translation Pipeline (v8.3.0+)

The streaming pipeline provides on-demand, real-time translation triggered by
playback. When a user presses play on an untranslated book, the coordinator
dispatches chapter-level work to GPU workers, buffers 3 minutes of translated
audio (6 x 30-second segments), then begins playback. Pre-translated books
(from the batch pipeline above) serve instantly from the shared permanent cache.

Both pipelines write to the same `chapter_subtitles` and
`chapter_translations_audio` tables. Once a chapter is translated by either
pipeline, future plays are free — the system self-heals as listening patterns
fill the cache.

| Component | Path | Purpose |
|-----------|------|---------|
| Coordinator API | `library/backend/api_modular/streaming_translate.py` | 14 endpoints: stream, seek, stop, warmup, warmth, segment bitmap, session state, worker callbacks (segment-complete / chapter-complete), and the sampler surface (activate / prefetch / batch-status / status) |
| Frontend state machine | `library/web-v2/js/streaming-translate.js` | IDLE → BUFFERING → STREAMING transitions, overlay UI, WebSocket event handling |
| GPU segment worker | `scripts/stream-translate-worker.py` | Polls `streaming_segments`, splits audio, runs STT + translation, reports completion — `claim_next_segment()` uses active-chapter preference within each priority tier (v8.3.10.5+) |
| Buffering overlay | `library/web-v2/shell.html` + `css/shell.css` | Gold-themed progress bar with segment count |
| Notification audio | `library/web-v2/audio/translation-buffering-*.mp3` | Localized edge-tts clips played during buffering |

**In-flight VTT stitching (v8.3.7+).** `/api/audiobooks/<id>/subtitles` merges
cached `chapter_subtitles` rows with a `streaming_segments` index deduped by
`(chapter_index, locale)`, so a chapter whose VTT has not yet been consolidated
on disk still appears in the manifest the moment the first segment lands. The
fall-through route `/api/audiobooks/<id>/subtitle/<chapter>/<locale>` returns
a stitched WEBVTT built from `streaming_segments` when no finalized VTT file
exists on disk. Stitched VTTs are never cached — they are rebuilt from segment
rows on every fetch so late-arriving segments appear on the next poll.

**6-minute pretranslation sampler (v8.3.8+).** Every book gets its opening
~6 minutes pretranslated into every enabled non-EN locale at ingest time,
enabling three effects simultaneously: (1) library-wide discovery — any
listener can preview any book in their language with zero GPU wait;
(2) cost control — full-book translation is only triggered when a listener
keeps listening past the sample; (3) GPU cold-start runway — when a user
commits to a book, the live pipeline has ~3–4 minutes of sample playback
to warm up and start running ahead of the cursor, so the transition from
sample to continuous translation is seamless (no "排队中" spinner).
Sampler segments run at dedicated priority `p2`, with a DB trigger that
ABORTs any INSERT/UPDATE attempting to demote them to `p0`/`p1`. See
`docs/SAMPLER.md` for the scope algorithm, adaptive buffer-fill threshold,
and API surface.

| Sampler component | Path | Purpose |
|-----|-----|-----|
| Pure scope algorithm + enqueue helper | `library/localization/sampler.py` | ≥6 min, extend to chapter boundary if within 3 min slack, hard-stop otherwise; creates `sampler_jobs` row + p2 `streaming_segments` |
| Scan-time auto-enqueue | `library/scanner/utils/sampler_hook.py` | Fires from `insert_audiobook`; failures logged, never block ingestion |
| Locale-add reconciler CLI | `scripts/sampler-reconcile.py` | Backfill sampler jobs for books missing one; idempotent |
| Priority-invariant triggers | `streaming_segments_sampler_priority_{ins,upd}` | DB-level `RAISE(ABORT)` on sampler at priority<2 |
| Adaptive buffer-fill | `GET /api/translate/warmth`, `POST /api/translate/sampler/activate` | 3-when-cold / 4-when-warm threshold based on RunPod `workers.ready` |

**Translation monitor (v8.3.9+).** Two systemd-timer-driven oneshot scripts
automatically reset translation jobs that are stuck in claimed/running states
beyond their expected duration, so the queue keeps progressing instead of
stalling on a worker that crashed or lost connectivity:

| Tier | Cadence | Scope |
|------|---------|-------|
| `translation-monitor-live` | every 30s | `streaming_segments` rows with `origin='live'` (priority 0/1) |
| `translation-monitor-sampler` | every 5min | `sampler_jobs` + `streaming_segments` with `origin in ('sampler','backlog')` |

Each pass detects stuck claims (`state IN ('processing','claimed') AND
started_at` past tier-specific timeout — 60s live, 2h sampler), retry-budget
exhaustion (`retry_count >= 3`), and orphan `sampler_jobs` rows
(`status='running'` and `updated_at >2h`). Every action writes one row to
`translation_monitor_events` for operator audit. Implementation in
`library/translation_monitor/{db,events,probe,notify}.py`; full operator guide in
`docs/TRANSLATION-MONITOR.md`.

**Operator email escalation on chapter starvation (v8.3.10.5+)**: detection
alone is insufficient — the 2026-05-04 prod incident saw `live_age_alert`
events accumulating in the audit table while no human looked at it.
`scripts/translation-monitor-live.py` now groups alerted segment IDs by
`audiobook_id` and calls `library.translation_monitor.notify.send_chapter_starvation_alert()`,
which delivers a plain-text email per book over the existing SMTP env
contract (`SMTP_*`) to `ADMIN_EMAIL` (falls back to `SMTP_FROM`).
Idempotent within a 60-minute cooldown via the new `live_age_alert_emailed`
event type — survives the timer-driven oneshot's process exit. SMTP
failures are caught and logged so a transient mail outage does not crash
the timer.

**Real GPU instance health (v8.3.10.5+)**: `library.translation_monitor.probe.probe_gpu_instance_health()`
was previously a stub returning `any_healthy=True` regardless of state.
It now delegates to the canonical `library.localization.gpu_health.probe_all_streaming_providers()`,
which performs an HTTP GET against each configured provider's
`/v2/<endpoint>/health` (RunPod serverless via existing
`AUDIOBOOKS_RUNPOD_*` env vars) with a 3-second timeout. Pessimistic by
default: `any_healthy=False` when no provider is configured or every
probe returns 0 ready workers. The same canonical helper backs
`streaming_translate.py::_probe_stt_warmth()` so the API and timer
share one provider-discovery path.

**Worker active-chapter preference in `claim_next_segment()` (v8.3.10.5+)**: `stream-translate-worker.py::claim_next_segment()` uses a three-tier `ORDER BY` that inserts an active-chapter preference tier between `priority ASC` and `chapter_index ASC`. A `LEFT JOIN streaming_sessions sess` (already present in the claim query) provides `sess.active_chapter` for the same `(audiobook_id, locale)`. Within each P0/P1/P2 priority bucket, the worker prefers rows whose `chapter_index` matches `sess.active_chapter` — so when the player advances from chapter N to N+1 mid-book, the worker stops draining N's remaining queue and starts filling N+1 immediately. This makes the "active chapter wins" behaviour — which `handle_seek_impl`'s seek-driven reprioritization already produced indirectly for seek events — the default for ANY chapter advance, including the v8.3.10 `translatedEntries`-end handoff path (which routes through `POST /api/translate/stream`, not `seek`, and therefore never triggered the prior reprioritization). No schema, API, or client change; the fix is a pure `ORDER BY` adjustment. Prior to this fix, a user advancing from chapter 5 to 6 while the worker still had 12 P0 segments queued on chapter 5 would see the buffering spinner for the duration of chapter 5's drain (~10 min in the worst observed case).

**Translation-monitor `StartLimitBurst` sizing (v8.3.10.1+)**: Timer-driven oneshot services that fire frequently must have `StartLimitBurst` set to at least twice their per-period invocation count, with margin. The live tier fires every 30 s inside a 300 s `StartLimitIntervalSec` window — 10 starts/window. The unit ships `StartLimitBurst=20` (2× headroom). The original value of 5 saturated at t≈150 s, causing `start-limit-hit` silences for ~150 s at a stretch. Rule: `Burst ≥ (IntervalSec / CadenceSec) × 2`. Never set `StartLimitIntervalSec=0` (removes the runaway cap entirely — see `feedback_systemd_startlimit.md`).

**Canonical audiobook-file iteration (v8.4.2.0+, supersedes the v8.3.10.1 per-function rglob filters)**: all library file discovery flows through one iterator, `library/scanner/utils/canonical.py::iter_canonical_audiobook_files(library_dir, formats)`, which excludes cover art and any path where `"translated"` is a directory component (`f.parts` check, exact directory name, not substring — books whose titles contain "Translated" are not excluded). Per-chapter translation artifacts live under `Library/{Author}/{Book}/translated/{Book}.ch{NNN}.zh-Hans.opus`; including them inflates "Conversion Progress" beyond 100%, skews deduplication checksums, and misclassifies chapter artifacts as audiobooks. The former ad-hoc collectors (`_count_opus_files` in `utilities_conversion.py`, `_collect_checksum_files` in `utilities_ops/hashing.py`, scanner collectors in `add_new_audiobooks.py`/`scan_audiobooks.py`/`import_single.py`) survive only as documented delegators to the iterator. Post-insert processing likewise self-registers via `library/scanner/post_insert.py::register_post_insert` instead of a hardcoded hook list.

**Session-expired toast on `PUT /api/position` 401 (v8.3.10.5+)**: `shell.js::savePositionToAPI()` intercepts HTTP 401 responses and routes them through `_showSessionExpiredToast()` — a one-time notification (suppressed for 5 minutes to avoid spam during a stale-session run) that surfaces "Your session expired — sign in again to keep your progress saved." Audio playback continues unimpeded; only progress persistence is affected. `shell.html` loads `css/notifications.css` and includes a shell-level `#toast-container` (iframe content pages keep their own). The i18n key `shell.sessionExpired` in `locales/{en,zh-Hans}.json` drives the message. Prior to this fix the 401 was silently discarded with a `console.warn` — the user had no indication their progress had stopped being saved.

**Listening-session idle window (v8.3.10.1+)**: `ListeningHistoryRepository.get_open_session` finds a reusable session row using the predicate `ended_at IS NULL OR ended_at > datetime('now', 'localtime', '-30 minutes')`. The `SESSION_IDLE_TIMEOUT_MINUTES = 30` constant controls the window. SQLite's `datetime('now')` is UTC; the query uses `'localtime'` modifier to match Python's `datetime.now()` timestamps stored in `ended_at`. Without `'localtime'`, a CDT deployment would see a ~5-hour offset causing the window to never match, triggering a fresh `INSERT` on every position save.

**Path- and log-injection defense (v8.3.7+).** `streaming_translate.py`
exposes two boundary helpers used by every filesystem/DB write that accepts
worker-provided paths:

- `_safe_join_under(base, *parts)` resolves the target and verifies
  `is_relative_to(base)` before returning — used at the chapter-audio
  consolidation output and for any future nested-path composition.
- `_validate_audio_path(path)` rejects paths outside
  `_streaming_audio_root` with HTTP 400; the `chapter-complete` callback
  runs `translated_vtt_path` and `source_vtt_path` through the same
  resolver against `_streaming_subtitles_root`.

Every `logger.*` call site that interpolated tainted-flow values casts ints
with `int(...)` and routes strings through `_safe_log_value`, satisfying
CodeQL `py/log-injection`. These helpers are unit-tested in
`test_streaming_translate.py::TestSafeJoinUnder` and `TestValidateAudioPath`.

**Deferred translation state (v8.3.7+).** `queue.py::get_book_translation_status`
collapses `pending` / `processing` / `failed` rows on non-English locales to
`{"state": "deferred", "reason": "streaming_pipeline"}`, masking pre-streaming-era
legacy-batch-pipeline failures from the UI. The canonical progress surface
for non-en locales is the streaming overlay, not the legacy banner. `'en'`
locale is exempt — English STT failures are real, not stale.

For the complete architecture, playback flow, state machine diagrams, and
operational guide, see [STREAMING-TRANSLATION.md](STREAMING-TRANSLATION.md).

### CJK Search & Sort (`library/backend/api_modular/search_cjk.py`)

SQLite's `unicode61` tokenizer drops CJK characters entirely, so queries containing CJK characters swap FTS `MATCH` for LIKE-based bigram matching against `audiobooks.title`, `audiobooks.author`, and `audiobook_translations.title`.

Chinese locale sort uses `pinyin_sort` column (populated via `pypinyin`) with `ORDER BY COALESCE(NULLIF(pinyin_sort, ''), audiobooks.title)` so untranslated rows fall back to English titles.

### Multi-Author/Narrator Normalization (v7.0+)

The v7.0.0 release introduced normalized author and narrator storage, replacing the flat `author`/`narrator` text columns with proper many-to-many relationships.

#### New Database Tables

```sql
-- Individual author entities
CREATE TABLE authors (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL UNIQUE,
    sort_name TEXT NOT NULL  -- "Last, First" for sorting
);

-- Individual narrator entities
CREATE TABLE narrators (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL UNIQUE,
    sort_name TEXT NOT NULL
);

-- Many-to-many: books <-> authors
CREATE TABLE book_authors (
    audiobook_id INTEGER NOT NULL REFERENCES audiobooks(id),
    author_id INTEGER NOT NULL REFERENCES authors(id),
    position INTEGER NOT NULL DEFAULT 0,  -- ordering
    PRIMARY KEY (audiobook_id, author_id)
);

-- Many-to-many: books <-> narrators
CREATE TABLE book_narrators (
    audiobook_id INTEGER NOT NULL REFERENCES audiobooks(id),
    narrator_id INTEGER NOT NULL REFERENCES narrators(id),
    position INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (audiobook_id, narrator_id)
);
```

#### Name Parser Module

`library/backend/name_parser.py` provides three-tier metadata extraction:

1. **Structured tags**: Direct use of tag fields when available
2. **Delimiter splitting**: Splits on semicolons, " and ", " & "
3. **Comma disambiguation**: Distinguishes "Last, First" from "Author1, Author2"

Handles group names (Full Cast, BBC Radio), compound last names (de, van, von, le), and role suffixes (translator, editor, foreword). Role suffixes are excluded from the authors table.

#### API Extensions

| Endpoint | Method | Purpose |
|----------|--------|---------|
| `GET /api/audiobooks/grouped?by=author\|narrator` | GET | Books grouped by normalized author/narrator |
| `GET /api/audiobooks` | GET | Now includes `authors` and `narrators` arrays |
| `PUT /api/admin/authors/<id>` | PUT | Rename an author |
| `POST /api/admin/authors/merge` | POST | Merge duplicate authors |
| `PUT /api/admin/books/<id>/authors` | PUT | Reassign authors for a book |
| `PUT /api/admin/narrators/<id>` | PUT | Rename a narrator |
| `POST /api/admin/narrators/merge` | POST | Merge duplicate narrators |
| `PUT /api/admin/books/<id>/narrators` | PUT | Reassign narrators for a book |

#### Data Migration

`migrate_to_normalized_authors.py` is an idempotent script that parses flat author/narrator columns and populates junction tables. Run automatically during `upgrade.sh`. Group name redirection ensures entities like "Full Cast" are classified as narrators.

#### Frontend Changes

- **Grouped sort view**: "Author (Grouped A-Z)" and "Narrator (Grouped A-Z)" sort options display books under collapsible Art Deco-styled headers
- **Sidebar filters**: Now show individual names from the normalized `authors` table rather than the raw composite `audiobooks.author` strings, sorted by last name. (Earlier revisions quoted "572 individual authors vs 138 composite strings" from one deployment's database; those figures are library-specific and drift with the catalogue, so they are omitted here.)
- **Author/narrator filtering**: Uses junction table JOINs for exact per-author matching

---

## Position Tracking Architecture

Audiobook-Manager provides local-only per-user playback position tracking. When authentication is enabled, each user has independent positions stored in the encrypted auth database. When auth is disabled, positions are stored globally in the library database.

### Position Tracking Overview

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                   POSITION TRACKING ARCHITECTURE                            │
└─────────────────────────────────────────────────────────────────────────────┘

  ┌──────────────────┐         ┌───────────────────┐
  │   Web Browser    │         │  Audiobook-Manager │
  │   (Player)       │         │       API          │
  ├──────────────────┤         ├───────────────────┤
  │                  │  Every  │                   │
  │  localStorage ───┼───5s───▶│  Auth Database    │  (per-user, encrypted)
  │  (fast cache)    │  save   │     OR            │
  │                  │         │  Library Database │  (global, auth disabled)
  │  PlaybackManager │         │                   │
  │  class           │         │  position_sync.py │
  └──────────────────┘         └───────────────────┘
```

### Position Tracking Modes

| Mode | Auth Setting | Storage | Isolation | History |
|------|-------------|---------|-----------|---------|
| **Per-user** | `AUTH_ENABLED=true` | Auth DB (SQLCipher) | Each user independent | Listening sessions tracked |
| **Global** | `AUTH_ENABLED=false` | Library DB (SQLite) | Single shared position | Playback history table |

### Position Save Flow

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                    POSITION SAVE DATA FLOW                                   │
└─────────────────────────────────────────────────────────────────────────────┘

  Web Player                   Flask API
      │                            │
      │  Every 5s during play      │
      ├───────────────────────────▶│
      │  PUT /api/position/<id>    │
      │  {position_ms: 3600000}    │
      │                            │
      │                  ┌─────────┴──────────┐
      │                  │  Auth enabled?      │
      │                  └────┬──────────┬─────┘
      │                       │          │
      │               YES     │          │  NO
      │                       ▼          ▼
      │               ┌────────────┐  ┌────────────┐
      │               │ Auth DB    │  │ Library DB │
      │               │ Per-user   │  │ Global     │
      │               │ (encrypted)│  │ position   │
      │               └────────────┘  └────────────┘
      │                       │
      │               ┌───────┘
      │               │ (auth only)
      │               ▼
      │        ┌──────────────┐
      │        │ Listening    │
      │        │ History      │
      │        │ (automatic)  │
      │        └──────────────┘
      │                            │
      │  {success, position_ms}    │
      │◀───────────────────────────┤
```

### Dual-Layer Storage

The web player uses two storage tiers for optimal responsiveness:

| Layer | Purpose | Persistence |
|-------|---------|-------------|
| **localStorage** | Fast cache for immediate resume | Per-browser, volatile |
| **API/Database** | Persistent per-user storage | Survives browser clears, any device |

### Per-User State Module (v6.3+)

The user state module (`user_state.py`) extends per-user tracking beyond positions:

| Feature | Endpoint | Description |
|---------|----------|-------------|
| Listening history | `GET /api/user/history` | Paginated session records |
| Download tracking | `GET /api/user/downloads` | Paginated download records |
| Record download | `POST /api/user/downloads/<id>/complete` | Mark download complete |
| Personal library | `GET /api/user/library` | Books user has interacted with |
| New book discovery | `GET /api/user/new-books` | Books added since last visit |
| Dismiss new books | `POST /api/user/new-books/dismiss` | Update seen timestamp |

### Admin Activity Module (v6.3+)

The admin activity module (`admin_activity.py`) provides cross-user audit capabilities:

| Feature | Endpoint | Description |
|---------|----------|-------------|
| Activity log | `GET /api/admin/activity` | Unified log (listens + downloads), filterable |
| Statistics | `GET /api/admin/activity/stats` | Aggregate stats: top listened, top downloaded, active users |

### Database Schema (Position and User State)

**Auth Database (SQLCipher) -- Per-User:**

```sql
-- Per-user playback positions
CREATE TABLE user_positions (
    user_id INTEGER NOT NULL,
    audiobook_id INTEGER NOT NULL,
    position_ms INTEGER NOT NULL,
    updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (user_id, audiobook_id)
);

-- Per-user listening history (automatic session tracking)
CREATE TABLE user_listening_history (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id INTEGER NOT NULL,
    audiobook_id TEXT NOT NULL,
    started_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
    ended_at DATETIME,
    position_start_ms INTEGER,
    position_end_ms INTEGER,
    duration_listened_ms INTEGER
);

-- Per-user download tracking
CREATE TABLE user_downloads (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id INTEGER NOT NULL,
    audiobook_id TEXT NOT NULL,
    downloaded_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
    file_format TEXT
);

-- Per-user preferences (legacy marquee tracking)
CREATE TABLE user_preferences (
    user_id INTEGER PRIMARY KEY,
    new_books_seen_at DATETIME,
    created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- Per-user key-value settings (v8+: sort, view mode, playback speed, accessibility)
CREATE TABLE user_settings (
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    setting_key TEXT NOT NULL,
    setting_value TEXT NOT NULL,
    updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (user_id, setting_key)
);

-- User hidden books (soft-hide from My Library view, preserves all data)
CREATE TABLE user_hidden_books (
    user_id INTEGER NOT NULL,
    audiobook_id INTEGER NOT NULL,
    hidden_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (user_id, audiobook_id),
    FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);
```

**Library Database (SQLite) -- Global Fallback:**

```sql
-- In audiobooks table
playback_position_ms INTEGER DEFAULT 0,
playback_position_updated TIMESTAMP,

-- Global playback history
CREATE TABLE playback_history (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    audiobook_id INTEGER NOT NULL,
    position_ms INTEGER NOT NULL,
    source TEXT NOT NULL,  -- 'local'
    recorded_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);
```

### Content Type Classification

The `content_type` field in the audiobooks table stores Audible's content classification:

| Content Type | Description | Main Library |
|-------------|-------------|--------------|
| `Product` | Standard audiobooks | Yes |
| `Lecture` | Educational content (Great Courses, etc.) | Yes |
| `Performance` | Dramatized productions | Yes |
| `Speech` | Speeches, talks | Yes |
| `Podcast` | Podcast episodes | No |
| `Newspaper/Magazine` | News content | No |
| `Radio/TV Program` | Broadcast content | No |
| `Show` | Series-based content | No |

The `library_audiobooks` view filters the main library to standard audiobook content types:

```sql
CREATE VIEW library_audiobooks AS
SELECT * FROM audiobooks
WHERE content_type IN ('Product', 'Lecture', 'Performance', 'Speech')
   OR content_type IS NULL;
```

This view ensures the main library displays full-length audiobooks only.

### Frontend Pages (v6.3+)

| Page/Section | Description |
|-------------|-------------|
| **My Library** tab | Personal library showing books user has listened to, downloaded, or has positions for |
| **New Books** marquee | Scrolling banner showing recently added books since user's last visit |
| **About** page | Version info (displayed prominently at top, fetched live from `/api/system/version`), library description, attributions, and links |
| **Admin Audit** section | Back Office section showing unified activity log and statistics |
| **USERS tab** (v7.4.1+) | Back Office tab: create users (TOTP/Magic Link/Passkey), edit username/email/roles, switch auth method, reset credentials, delete users, paginated audit log with action filter, notification badge for new audit entries |
| **My Account modal** (v7.4.1+) | Shell header modal: view profile (username, email, auth type, member since), inline-edit username/email, switch auth method (two-step: select → configure), reset credentials, delete own account with custom confirmation text |

### Shared Frontend Modules (v8+)

Common JavaScript functionality is consolidated into shared modules to eliminate duplication across page scripts:

| Module | Purpose | Key Exports |
|--------|---------|-------------|
| `js/api.js` | Centralized API client with error handling and toast notifications | a single global `api` object — `api.get()`, `api.post()`, `api.put()`, `api.patch()`, `api.delete()` |
| `js/utils.js` | Shared utility functions | `formatDate()`, `formatDateTime()`, `formatLocal()`, `pollOperation()`, `checkAuthStatus()` |

Page scripts (`account.js`, `utilities.js`, etc.) import from these shared modules rather than defining their own fetch wrappers, date formatters, or polling logic.

### Shared Test Helpers (v8+)

```text
library/tests/helpers/
├── __init__.py                # wait_for_thread_completion() — shared by utilities_ops test files
├── software_authenticator.py  # Software WebAuthn authenticator for passkey tests
└── vm_credentials.py          # VM credential resolution for --vm integration tests
```

The `wait_for_thread_completion()` helper provides consistent thread-join logic for async operation tests across all `utilities_ops` extended test modules.

### Admin Notification Flow (v7.4.1+)

Critical user management actions trigger notifications on two channels simultaneously:

1. **In-app badge**: The Back Office USERS tab shows an unread-count badge pushed via WebSocket to all connected admin clients. The badge clears when the admin opens the audit log.
2. **Email alerts**: All admins with an email address on file receive an email summarizing the action (actor, target, action type). Delivery uses the shared `SMTP_*` contract, which defaults to the host's local mail relay at `127.0.0.1:25` with **no credential** — `SMTP_USER`/`SMTP_PASS` are only needed when submitting directly to a provider. Set `SMTP_FROM` to an address the relay may send as. See `docs/EMAIL-SETUP.md`, which also documents three send sites that are currently broken on the relay path.

**Critical actions that trigger notifications**: username change, auth method switch, credential reset, account deletion (self or admin-initiated).

Non-critical actions (email update, role change) are recorded in the audit log but do not trigger notifications.

### Book Card UI (v7.1.3+)

Book cards display cover art with a progress bar for in-progress books. The Play button always resumes from the user's last saved position — there is no separate Resume button (removed in v7.1.3.3). The Play button tooltip shows the saved position (e.g., "Resume from 12:34").

As of v8.0.0, card overlays also display **series name and book order** when the audiobook belongs to a series (e.g., "The Wheel of Time · Book 1").

For complete position tracking documentation, see [Position Sync Guide](POSITION_SYNC.md).

---

## WebSocket Infrastructure

The application uses WebSocket for real-time bidirectional communication between the server and connected browsers.

### Server Stack

| Layer | Technology | Purpose |
|-------|-----------|---------|
| WSGI Server | Gunicorn (production) / `gevent.pywsgi.WSGIServer` (direct `__main__`) | Production HTTP server |
| Worker Class | `gevent` (standard gevent worker) | Cooperative I/O; `flask_sock` handles WebSocket upgrades natively |
| Direct Execution | `gevent.pywsgi.WSGIServer` with no custom handler class | `flask_sock` handles WebSocket upgrades natively |
| Monkey-Patch | `gevent.monkey.patch_all()` | Patches stdlib (including sqlite3) for greenlet scheduling |
| WebSocket Lib | flask-sock | Flask route decorator for WebSocket endpoints |
| Worker Count | `-w 1` (HARD CONSTRAINT) | Single worker required for in-memory ConnectionManager |

### Connection Manager

`api_modular/websocket.py` provides the `ConnectionManager` singleton:

- **Thread-safe** registration, heartbeat tracking, and broadcast
- **Admin endpoint** `/api/admin/connections` exposes live connection data
- **Stale detection** identifies connections that miss heartbeat windows
- **Broadcast** sends JSON messages to all connected clients (dead connections auto-pruned)

### Client Side

`js/websocket.js` provides automatic WebSocket with REST polling fallback:

- 10-second heartbeat interval with activity state reporting
- Exponential backoff reconnection (1s → 2s → 4s → ... → 30s cap)
- Falls back to REST polling if WebSocket fails 3 consecutive times; while polling, every 30-second tick also retries the WebSocket (a tab open across an API restart rejoins by itself) and the poll reports the player state (`?state=`)
- Dispatches custom DOM events: `maintenance-announce`, `maintenance-dismiss`, `maintenance-update`, `ws-connected`

### Proxy Tunneling

`proxy_server.py` detects WebSocket upgrade requests (`Connection: Upgrade` + `Upgrade: websocket`) and tunnels them as raw TCP sockets, bypassing HTTP proxy logic.

- **Workers**: `proxy_server.py` is a WSGI app served by gunicorn with gevent workers (2 by default, `gunicorn_proxy.conf.py`; override via `AUDIOBOOKS_PROXY_WORKERS`). WebSocket tunnels hijack the raw client socket (`environ["gunicorn.socket"]`) and block their greenlet for the connection's lifetime; gevent's cooperative I/O keeps all other requests flowing. TLS (1.2 minimum) is terminated by gunicorn via the config's `ssl_context` hook. (Pre-v8.4.2.0 this was a `ThreadingHTTPServer` with one thread per tunnel — replaced to remove the single-process cold-start bottleneck behind transient post-upgrade 502s.)
- **SSL buffer drain**: The bidirectional relay in `_tunnel_websocket()` calls `ssl.SSLSocket.pending()` before each `select.select()`. TLS decrypts data into an internal buffer that `select()` cannot observe (it only monitors the underlying TCP fd); without the `pending()` drain loop, browser heartbeats arriving through TLS accumulate in the SSL buffer and Flask's `ws.receive(timeout=15)` times out and closes the connection.

---

## Maintenance Scheduling

Automated and manual maintenance with real-time user notification.

### Architecture Overview

```text
Scheduler Daemon ──writes──> maintenance_notifications table
                                       │
                          (5s poll by gevent greenlet)
                                       │
                              ConnectionManager.broadcast()
                                       │
                              WebSocket → Browser
                                       │
                              maintenance-banner.js
```

### Scheduler Daemon

`maintenance_scheduler.py` runs as `audiobook-scheduler.service`:

- Polls `maintenance_windows` table every 60 seconds for due tasks
- Executes tasks via the plugin registry (`maintenance_tasks/`)
- Records results in `maintenance_history`
- Writes notifications to `maintenance_notifications` for WebSocket delivery
- File lock at `$AUDIOBOOKS_RUN_DIR/maintenance.lock` prevents concurrent execution

### Task Registry

Plugin pattern in `api_modular/maintenance_tasks/`:

- `base.py`: `MaintenanceTask` ABC with `validate()` + `execute()` contract
- `MaintenanceRegistry`: Auto-discovers task modules via `pkgutil.iter_modules`
- `@registry.register` decorator for task registration

Built-in tasks (10 registered): `db_vacuum`, `db_integrity`, `db_backup`, `library_scan`, `hash_verify`, `auth_cleanup`, `backup_retention`, `cleanup_orphaned_supplements`, `staging_cleanup`, `host_downtime`

`host_downtime` is a deliberate no-op: a window of that type exists for its lead-time announcement (the host is going down for a restart or hardware work) and must not set off any of the library's own jobs.

Window times are compared in Python, not SQL (`library/common_utils/maintenance_time.py`): `next_run_at` is a text column that has held three forms — the browser's `toISOString()` (`2031-01-25T09:00:00.000Z`), an aware `isoformat()` with a `Z` appended (`2031-01-25T09:00:00+00:00Z`, written for recurring windows before 8.7.2) and SQLite's own (`2031-01-25 09:00:00`). SQLite's `datetime()` cannot parse the second and text comparison gets the first wrong. `parse_utc()` reads all three as the same moment; `to_storage()` writes the browser's form, which is what the scheduler and the API now write.

### Maintenance From The Command Line

`audiobook-maintenance` lets a root script on the same host do, without a browser, what an admin does in the Activity and Maint Sched tabs. Its purpose is host maintenance: a script about to restart the machine asks whether anyone is listening and warns users first. Design: `docs/superpowers/specs/2026-11-12-maintenance-cli-design.md`.

```text
audiobook-maintenance (root → runuser → audiobooks)
        │  reads $AUDIOBOOKS_MAINTENANCE_TOKEN_FILE (0400 audiobooks)
        ▼
http://127.0.0.1:$AUDIOBOOKS_API_PORT/api/local/maintenance/*      (never through the proxy)
        │  Bearer token + loopback peer + no forwarding header
        ▼
maintenance_local.py ──> ConnectionManager / PollTracker (who is there)
                     ──> maintenance_messages   (announce, clear)
                     ──> maintenance_windows    (host_downtime window, cancel)
```

| Command | Does |
|---------|------|
| `status` | One summary line (`connected=N listening=N polling=N`) and one line per connection |
| `announce "<text>"` | Banner to every user now; prints the id |
| `clear [ID]` | Dismiss one, or all, announcements this command created |
| `window add --start T --minutes N --lead-hours N --message "<text>"` | Host-downtime window: announced from the lead time until the start, runs nothing. `--start` without a zone is this host's local time |
| `window cancel ID` | Cancel a host-downtime window this command created |

`status` exit codes — only `0` means nobody:

| Code | Meaning |
|------|---------|
| `0` | Nobody connected, or the app is not running (prints `app=down connected=0`) |
| `10` | Someone connected, nobody listening |
| `20` | Someone listening, or a browser the app cannot see into (`polling`, or a state it does not know) |
| `30`, or any other | Unknown: the app is running but gave no usable answer (timeout, token unreadable, malformed answer, the command itself failing), or it reports nobody less than 90 seconds after starting |

"Not running" is claimed only on positive evidence: `systemctl is-active audiobook-api.service` says `inactive` or `failed` **and** the API port refuses the connection. The audio a listener plays is served by the API process (`/api/stream/<id>`), so with that process gone nobody can be streaming. A unit that is starting, stopping, or running but silent is unknown.

**The token.** `api_server.py` writes 32 random bytes (hex) to `AUDIOBOOKS_MAINTENANCE_TOKEN_FILE` at every start, mode `0400`, owned by the service user; the previous value stops working. `create_app()` never writes it, so tests and tools that build an app cannot touch an installation's run directory. If the file cannot be written the door stays shut (503). The token is never logged or returned.

**Just restarted.** The connection list starts empty and fills as browsers reconnect (retries at 1, 2 and 4 seconds, then a poll every 30). The status answer carries `uptime_seconds`; the command treats "nobody" from a process younger than 90 seconds as unknown.

**The locks** — a request must pass all three:

1. `maintenance_local.py` requires a loopback peer **and** no `X-Real-IP` / `X-Forwarded-For` header. `proxy_server.py` re-authors both headers on everything it relays — ordinary requests and the WebSocket tunnel alike — so a request that came through the front door is refused (404) even with a valid token.
2. A `Bearer` token equal to the issued one, compared in constant time (401 otherwise). The session cookie is not consulted on these paths and the token opens nothing else.
3. `proxy_server.py` answers 404 for any path that resolves to `/api/local` — judged after dropping the query, decoding percent escapes twice, collapsing repeated slashes and dot segments, and ignoring case.

**Who is counted.** WebSocket connections as in `GET /api/admin/connections`, plus logged-in sessions that polled `GET /api/maintenance/announcements` within the last 60 seconds and hold no WebSocket (`PollTracker` in `websocket.py`). A poll carries the player state in `?state=` (`browsing`, `connected` or `listening`, the heartbeat's words) and is counted in that state; a poll with no usable state is recorded as `polling`, a browser the app cannot see into. Both live in the memory of the single API worker.

Limits: a paused player stays `connected` for as long as its tab is open; a buffering stream counts as `listening`; two tabs of one session are one entry; audio already buffered in a browser the app can no longer see is undetectable; in single-user mode (`AUTH_ENABLED=false`) there are no sessions, so a polling browser is not counted; the answer is up to about 15 seconds old for WebSocket clients and 60 seconds for polling ones.

The command and the window only inform. Whether the host may restart is the caller's decision, taken on `status` at the moment it acts.

### Notification Bridge

The scheduler daemon and API server are separate processes. The notification queue (`maintenance_notifications` table) bridges them:

1. Scheduler writes notification rows with `delivered = 0`
2. Gevent greenlet in the API process polls every 5 seconds
3. Pending notifications are broadcast to all WebSocket clients
4. Rows marked `delivered = 1` after successful broadcast

### Announcement Banner

`js/maintenance-banner.js` renders on all pages:

- Pulsing red indicator (bottom-right) when announcements are active
- Expandable panel with neon red 3D text messages
- SVG Frankenstein knife switch with Web Audio API synthesized sounds
- Session-scoped dismissal via sessionStorage
- Keyboard and ARIA accessible

---

## Systemd Services Reference

All systemd units are located in `systemd/` and installed to `/usr/local/lib/systemd/system/`, the directory systemd searches for units an administrator installs. `/etc/systemd/system/` holds only what belongs to the administrator: drop-ins (`<unit>.d/`) and the links `systemctl enable` writes. An install made before this layout has regular unit files in `/etc/systemd/system/`; `upgrade.sh` moves each one (disable, remove, reload, enable again if it was enabled), because a file left there would shadow the new copy. Two exceptions:

- `systemd/audiobook-api-derive-secrets.conf.example` is a drop-in **template**, not a unit. It is installed to `/etc/systemd/system/audiobook-api.service.d/derive-secrets.conf` only when `/usr/bin/derive-service-secret` exists on the target host.
- The optional local-GPU unit ships separately at `extras/whisper-gpu/whisper-gpu.service`.

### Service Units

| Unit | Type | Purpose |
|------|------|---------|
| `audiobook-api.service` | Service | Flask REST API (Gunicorn+gevent on port 5001) |
| `audiobook-proxy.service` | Service | HTTPS reverse proxy (port 8443 → 5001) |
| `audiobook-redirect.service` | Service | HTTP→HTTPS redirect (port 8080 → 8443) |
| `audiobook-converter.service` | Service | AAXC to Opus conversion daemon |
| `audiobook-mover.service` | Service | Staging to Library file mover |
| `audiobook-downloader.service` | Service | Audible download daemon |
| `audiobook-upgrade-helper.service` | Service | Privileged operations helper (runs as root) |
| `audiobook-shutdown-saver.service` | Service | Saves staging to disk on system shutdown |
| `audiobook-scheduler.service` | Service | Maintenance task scheduler daemon (croniter-based) |
| `audiobook-enrichment.service` | Service | Metadata enrichment backfill (timer-triggered) |
| `audiobook-stream-translate.service` | Service | Streaming-translation worker daemon |
| `audiobook-translation-monitor-live.service` | Service (oneshot) | Live-tier stuck-claim / retry-budget sweep |
| `audiobook-translation-monitor-sampler.service` | Service (oneshot) | Sampler-tier sweep + completion-staleness alert |

### Timer Units

| Unit | Schedule | Purpose |
|------|----------|---------|
| `audiobook-downloader.timer` | Daily, 04:30 | Triggers download checks |
| `audiobook-enrichment.timer` | Nightly | Triggers metadata enrichment catch-up |
| `audiobook-translation-monitor-live.timer` | Every 30 s | Triggers the live-tier monitor |
| `audiobook-translation-monitor-sampler.timer` | Every 5 min | Triggers the sampler-tier monitor |

### Path Units

| Unit | Watches | Purpose |
|------|---------|---------|
| `audiobook-upgrade-helper.path` | `/var/lib/audiobooks/.control/upgrade-request` | Triggers helper on upgrade request |

### Target Unit

| Unit | Purpose |
|------|---------|
| `audiobook.target` | Groups all audiobook services for unified start/stop |

### tmpfiles.d Configuration

| File | Purpose |
|------|---------|
| `audiobooks-tmpfiles.conf` | Creates runtime directories on boot |

---

## Scripts Reference

All scripts are located in `scripts/` and installed to `/opt/audiobooks/scripts/`.

### Core Pipeline Scripts

| Script | Purpose | Service |
|--------|---------|---------|
| `download-new-audiobooks` | Downloads new purchases from audible.com through a signed-in browser (Audible ended API downloads); refused books retried with backoff (`download-retry-lib.sh`); mails the operator once when signed out or when the library cannot be read | audiobook-downloader |
| `audible-browser-download.py` | Lists the library (`--list`) or fetches one book through a signed-in Chromium profile (`AUDIOBOOKS_BROWSER_PROFILE`), saved as `<ASIN>_<Title>-LC_128_44100_stereo.aax`; never signs in | audiobook-downloader |
| `convert-audiobooks-opus-parallel` | Parallel AAXC/AAX→Opus conversion; `.aax` decrypted with activation bytes fetched from audible-cli per batch (memory only); failed sources wait 24 h (`convert-helpers.sh`) | audiobook-converter |
| `move-staged-audiobooks` | Moves completed conversions to Library | audiobook-mover |

### Service Control Scripts

| Script | Purpose |
|--------|---------|
| `audiobook-start` | Start all audiobook services |
| `audiobook-stop` | Stop all audiobook services |
| `audiobook-status` | Show service and timer status |
| `audiobook-maintenance` | Who is connected, announcements, host-downtime windows (see Maintenance From The Command Line) |
| `audiobook-enable` | Enable services for auto-start |
| `audiobook-disable` | Disable services from auto-start |

### Utility Scripts

| Script | Purpose |
|--------|---------|
| `audiobook-help` | Display help and usage information |
| `build-conversion-queue` | Build/rebuild conversion priority queue |
| `cleanup-stale-indexes` | Remove orphaned index entries |
| `copy-audiobook-metadata` | Copy metadata between audiobook files |
| `embed-cover-art.py` | Embed cover images into audio files |
| `fix-wrong-chapters-json` | Repair malformed chapter metadata |
| `monitor-audiobook-conversion` | Watch conversion progress in real-time |
| `audiobook-download-monitor` | Watch download progress |
| `audiobook-save-staging` | Manually save staging to persistent storage |
| `audiobook-save-staging-auto` | Auto-save staging (called by shutdown service) |
| `audiobook-translations` | Export/import translation assets between environments |

### Symlink Architecture

Wrapper scripts in `/usr/local/bin/` provide system-wide access:

```text
/usr/local/bin/audiobook-*  →  /opt/audiobooks/scripts/*
```

**Key wrappers:**

- `audiobook-convert` → `convert-audiobooks-opus-parallel`
- `audiobook-download` → `download-new-audiobooks`
- `audiobook-move-staged` → `move-staged-audiobooks`
- `audiobook-upgrade` → `upgrade.sh`
- `audiobook-migrate` → `migrate-api.sh`
- `audiobook-status` → `audiobook-status`
- `audiobook-help` → `audiobook-help`
- `audiobook-translations` → `audiobook-translations`
- `audiobook-maintenance` → `audiobook-maintenance`

---

## Installation Workflow

### System Installation Flow

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                      SYSTEM INSTALLATION (v6.0+)                            │
└─────────────────────────────────────────────────────────────────────────────┘
                                    │
                                    ▼
                    ┌───────────────────────────────┐
                    │     ./install.sh --system     │
                    └───────────────────────────────┘
                                    │
                    ┌───────────────┴───────────────┐
                    ▼                               ▼
        ┌───────────────────┐           ┌───────────────────┐
        │   Check Ports     │           │  Check sudo       │
        │   5001, 8443,     │           │  access           │
        │   8080            │           │                   │
        └─────────┬─────────┘           └─────────┬─────────┘
                  │                               │
                  └───────────────┬───────────────┘
                                  ▼
                    ┌───────────────────────────────┐
                    │   Create service account      │
                    │   • groupadd --gid 934        │
                    │     audiobooks (canonical)    │
                    │   • useradd --uid 935 --gid   │
                    │     934 audiobooks            │
                    │     (system, nologin shell)   │
                    └───────────────────────────────┘
                                  │
                                  ▼
                    ┌───────────────────────────────┐
                    │   Create directories          │
                    │   • /opt/audiobooks/          │
                    │   • /opt/audiobooks/scripts/  │
                    │   • /etc/audiobooks/          │
                    │   • /var/lib/audiobooks/      │
                    │   • /var/log/audiobooks/      │
                    └───────────────────────────────┘
                                  │
                                  ▼
                    ┌───────────────────────────────┐
                    │   Copy application files      │
                    │   • library/ → /opt/.../      │
                    │   • converter/ → /opt/.../    │
                    │   • scripts/ → /opt/.../      │
                    └───────────────────────────────┘
                                  │
                                  ▼
                    ┌───────────────────────────────┐
                    │   Create config file          │
                    │   /etc/audiobooks/            │
                    │   audiobooks.conf             │
                    │   (if not exists)             │
                    └───────────────────────────────┘
                                  │
                                  ▼
                    ┌───────────────────────────────┐
                    │   Generate auth key           │
                    │   /etc/audiobooks/auth.key    │
                    │   • 64 hex chars (32 bytes)   │
                    │   • audiobooks:audiobooks     │
                    │   • mode 0600                 │
                    └───────────────────────────────┘
                                  │
                                  ▼
                    ┌───────────────────────────────┐
                    │   Initialize database         │
                    │   /var/lib/audiobooks/db/     │
                    │   audiobooks.db               │
                    │   (from schema.sql)           │
                    └───────────────────────────────┘
                                  │
                                  ▼
                    ┌───────────────────────────────┐
                    │   Set directory ownership     │
                    │   chown -R audiobooks:        │
                    │   audiobooks on data, state,  │
                    │   and log directories         │
                    └───────────────────────────────┘
                                  │
                                  ▼
                    ┌───────────────────────────────┐
                    │   Create wrapper scripts      │
                    │   • audiobook-api             │
                    │   • audiobook-web             │
                    │   • audiobook-scan            │
                    │   • audiobook-import          │
                    │   • audiobook-config          │
                    └───────────────────────────────┘
                                  │
                                  ▼
                    ┌───────────────────────────────┐
                    │   Setup Python venv           │
                    │   • Validate with             │
                    │     python --version          │
                    │   • Recreate if broken        │
                    │   • Install requirements.txt  │
                    └───────────────────────────────┘
                                  │
                                  ▼
                    ┌───────────────────────────────┐
                    │   Generate SSL certificates   │
                    │   certs/server.crt + .key     │
                    │   (self-signed, 3 year)       │
                    └───────────────────────────────┘
                                  │
                                  ▼
                    ┌───────────────────────────────┐
                    │   Install systemd services    │
                    │   • User=audiobooks           │
                    │   • Group=audiobooks          │
                    │   • WorkingDirectory set      │
                    │   • EnvironmentFile set       │
                    │   • audiobook-api.service     │
                    │   • audiobook-proxy.service   │
                    │   • audiobook.target          │
                    └───────────────────────────────┘
                                  │
                                  ▼
                    ┌───────────────────────────────┐
                    │   Install logrotate config    │
                    │   /etc/logrotate.d/           │
                    │   audiobooks                  │
                    └───────────────────────────────┘
                                  │
                                  ▼
                    ┌───────────────────────────────┐
                    │   Create environment profile  │
                    │   /etc/profile.d/             │
                    │   audiobooks.sh               │
                    └───────────────────────────────┘
                                  │
                                  ▼
                         ┌───────────────┐
                         │   COMPLETE    │
                         └───────────────┘
```

**Note:** Wrapper scripts in `/usr/local/bin/` source configuration from `/opt/audiobooks/lib/audiobook-config.sh` (canonical path). The backward-compat symlink at `/usr/local/lib/audiobooks` ensures older scripts continue to work.

### User Installation Flow

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                            USER INSTALLATION                                │
└─────────────────────────────────────────────────────────────────────────────┘
                                    │
                                    ▼
                    ┌───────────────────────────────┐
                    │      ./install.sh --user      │
                    │         (no sudo)             │
                    └───────────────────────────────┘
                                    │
                                    ▼
                    ┌───────────────────────────────┐
                    │   Create directories          │
                    │   • ~/.local/lib/audiobooks/  │
                    │   • ~/.config/audiobooks/     │
                    │   • ~/Audiobooks/             │
                    └───────────────────────────────┘
                                    │
                                    ▼
                    ┌───────────────────────────────┐
                    │   Copy application files      │
                    │   to ~/.local/lib/audiobooks/ │
                    └───────────────────────────────┘
                                    │
                                    ▼
                    ┌───────────────────────────────┐
                    │   Create wrapper scripts      │
                    │   in ~/.local/bin/            │
                    └───────────────────────────────┘
                                    │
                                    ▼
                    ┌───────────────────────────────┐
                    │   Install systemd --user      │
                    │   services                    │
                    │   ~/.config/systemd/user/     │
                    └───────────────────────────────┘
                                    │
                                    ▼
                         ┌───────────────┐
                         │   COMPLETE    │
                         └───────────────┘
```

---

## Upgrade Workflow

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                              UPGRADE WORKFLOW                               │
└─────────────────────────────────────────────────────────────────────────────┘

                    ┌───────────────────────────────┐
                    │   audiobook-upgrade          │
                    │        OR                     │
                    │   upgrade.sh --from-project   │
                    │   upgrade.sh --from-github    │
                    └───────────────────────────────┘
                                    │
                                    ▼
                    ┌───────────────────────────────┐
                    │   Compare versions            │
                    │   Project vs Installed        │
                    └───────────────────────────────┘
                                    │
                    ┌───────────────┴───────────────┐
                    │                               │
             Same version?                   Newer available?
                    │                               │
                    ▼                               ▼
           ┌───────────────┐              ┌───────────────────┐
           │  Exit (noop)  │              │  Stop services    │
           └───────────────┘              │  (automatic)      │
                                          └─────────┬─────────┘
                                                    │
                                                    ▼
                                          ┌───────────────────┐
                                          │  Create backup    │
                                          │  /opt/audiobooks  │
                                          │  .backup.YYYYMMDD │
                                          └─────────┬─────────┘
                                                    │
                                                    ▼
                    ┌─────────────────────────────────────────────────────────┐
                    │                    UPDATE COMPONENTS                    │
                    ├─────────────────────────────────────────────────────────┤
                    │                                                         │
                    │  ┌─────────────┐  ┌─────────────┐  ┌─────────────┐     │
                    │  │  scripts/   │  │  library/   │  │  converter/ │     │
                    │  │  (rsync)    │  │  (rsync)    │  │  (rsync)    │     │
                    │  │             │  │             │  │             │     │
                    │  │  Excludes:  │  │  Excludes:  │  │             │     │
                    │  │  (none)     │  │  • venv/    │  │             │     │
                    │  │             │  │  • *.db     │  │             │     │
                    │  │             │  │  • certs/   │  │             │     │
                    │  └─────────────┘  └─────────────┘  └─────────────┘     │
                    │                                                         │
                    └─────────────────────────────────────────────────────────┘
                                                    │
                                                    ▼
                                          ┌───────────────────┐
                                          │  Deploy config    │
                                          │  files (e.g.      │
                                          │  logrotate)       │
                                          └─────────┬─────────┘
                                                    │
                                                    ▼
                                          ┌───────────────────┐
                                          │  Update VERSION   │
                                          │  file             │
                                          └─────────┬─────────┘
                                                    │
                                                    ▼
                                          ┌───────────────────┐
                                          │  Restart services │
                                          │  (automatic)      │
                                          └─────────┬─────────┘
                                                    │
                                                    ▼
                                          ┌───────────────────┐
                                          │  Verify health    │
                                          │  endpoints        │
                                          └─────────┬─────────┘
                                                    │
                                                    ▼
                                           ┌───────────────┐
                                           │   COMPLETE    │
                                           └───────────────┘

Note: Symlinks in /usr/local/bin/ automatically point to updated scripts
      because they reference /opt/audiobooks/scripts/ (canonical location)

Note: Since v7.0.0, upgrade.sh automatically detects and applies database
      schema migrations (e.g., 011_multi_author_narrator.sql). It checks
      for the authors table and runs DDL + data migration if needed.
```

### Web-Triggered Upgrade (Privilege-Separated Helper)

The web UI cannot run upgrades directly (Flask runs as `audiobooks` user, upgrades need root). A privilege-separated helper pattern solves this:

```text
┌──────────────────────────────────────────────────────────────────────┐
│                  WEB-TRIGGERED UPGRADE FLOW                         │
└──────────────────────────────────────────────────────────────────────┘

  Browser (admin)          Flask API (5001)        systemd (root)
  ─────────────────        ─────────────────       ──────────────────
  POST /upgrade    ──────► Write JSON request ───► path unit detects
                           to .run/upgrade-req     new file
                                                        │
                                                        ▼
                                                   helper-process
                                                   runs as root
                                                        │
                                                        ▼
                                                   upgrade.sh
                                                   --skip-service-lifecycle
                                                   (helper owns stop/start)
```

**Lifecycle ownership**: The helper process (`upgrade-helper-process`) owns the full 9-step lifecycle. `upgrade.sh` is invoked with `--skip-service-lifecycle` so it only handles file sync, venv rebuild, and config migrations. The helper handles service stop/start, backup, and verification.

**Helper trust boundary**: the request file comes from the API, which runs as the service account, so the helper treats
it and everything the service account can write as untrusted:

- the installed tree (`/opt/audiobooks`, its `library/venv` and the `lib/` that `/usr/local/lib/audiobooks` links to)
  is `root:root` and world-readable: root runs it, services only read it. The audible-cli venv under
  `/var/lib/audiobooks` belongs to the service account, which alone runs it; its pip never runs as root
- a `project` source is accepted only if its path is canonical (no symlink in it) and the service account can write
  nothing in the tree or above it (`_project_tree_trusted`; dangling links must point inside the tree), checked before
  any service stops; the refusal message reaches the UI through the status file
- root never opens, chowns or chmods by path inside `.control`: the request is read and the status file written as the
  service account (`runuser`), and `upgrade.sh` writes the preflight report the same way
- the Caddy status mirror is written only into a directory owned by the helper's user that no one else can write
- a `github` source installs only a verified release of the expected repository: `.release-info` (in the install tree)
  names the repository only when root owns it and its directory and no one else can write either; the API URL is
  always built from the validated name; the download must be that repository's release asset; and the tarball's
  sha256 must match GitHub's asset digest (or the release's `.sha256` file) before anything is extracted.
  `bootstrap-install.sh` verifies the same `.sha256`

**9-step lifecycle stages**:

1. `preflight_recheck` — Re-validate preflight checks
2. `backing_up` — Rolling backup (keep last 5)
3. `stopping_services` — Stop application services
4. `upgrading` — Run upgrade.sh (file sync, venv, migrations)
5. `rebuilding_venv` — (Part of upgrade.sh execution)
6. `migrating_config` — (Part of upgrade.sh execution)
7. `starting_services` — Restart application services
8. `verifying` — Health check endpoints
9. `complete` / `failed` — Write result to status file

### Build Stamp

Every install records the commit it came from in `<install root>/BUILD_INFO` (JSON: `commit`, `dirty`, `built`),
written by `scripts/build-stamp.sh` from `install.sh` and `upgrade.sh`. A staged release re-points one version at
many commits, so the version alone cannot identify a build. The stamp comes from git in a checkout; a copy without
`.git` carries one (`upgrade.sh --remote` sends it with the sync, `create-release.sh` puts it in the tarball, the
Docker image gets `GIT_COMMIT` from the release workflow). `/api/system/version` reports it as `build` and the
Utilities page shows it. `upgrade.sh --check` treats the same version at a different known commit as an upgrade
("Same version, different build"); without a stamp on either side it still needs `--force`.

### Preflight System

Upgrades require a valid preflight check before execution (unless `--force`). Inspired by LEAPP's pre-upgrade validation pattern.

```text
GET /api/system/upgrade/preflight
  → Runs disk space, version, dependency checks
  → Writes result JSON to .control/upgrade-preflight.json (written by the service
    account even when upgrade.sh runs as root; see Helper trust boundary)
  → Returns check results + staleness timestamp

POST /api/system/upgrade
  → Reads preflight JSON, validates freshness (< 30 min server-side, < 10 min browser-side)
  → Rejects if stale or missing (unless force=true)
  → Writes upgrade request JSON → triggers helper

POST /api/system/purge-cache
  → Purges Cloudflare CDN edge cache
  → Credential: CLOUDFLARE_PURGE_TOKEN (or CLOUDFLARE_PURGE_TOKEN_FILE), via
    secret_resolver. Scoped Zone > Cache Purge token ONLY — the legacy
    CF_TOKEN_FILE Global-API-Key fallback was removed in v8.4.3, along with
    CF_GLOBAL_API_KEY / CF_AUTH_EMAIL and the X-Auth-Key header path. Missing
    or empty credential is now a hard 503, not a silent downgrade.
  → Called by the library Refresh flow to push cache invalidation
  → upgrade.sh purge_cloudflare_cache (after a deploy) reads the same keys —
    CF_ZONE_ID, CLOUDFLARE_PURGE_TOKEN / CLOUDFLARE_PURGE_TOKEN_FILE — from its
    environment, else from the installed audiobooks.conf; unset → skipped,
    non-fatal. No home-directory credential store is read. A web-UI upgrade
    runs it as root (privileged helper); a CLI upgrade runs it as the invoking
    user and reads audiobooks.conf (0640 root:audiobooks) or the token file
    (0400 audiobooks) through `sudo -n` when that user cannot (never prompts;
    only the key lines leave the config; the token stays off every argv).
    Each key in the environment wins over the config. No privilege is used
    when CF_ZONE_ID and CLOUDFLARE_PURGE_TOKEN are both in the environment,
    when every file still consulted is readable, or as root. CF_ZONE_ID +
    CLOUDFLARE_PURGE_TOKEN_FILE in the environment with an unreadable config
    still read it through sudo -n: an inline CLOUDFLARE_PURGE_TOKEN there
    beats the file. sudo -n refused, or the privileged read failing → skipped,
    non-fatal, the unreadable file named, never reported as an unset key —
    except with CLOUDFLARE_PURGE_TOKEN_FILE in the environment, which is then
    used without a note (bd Audiobook-Manager-3q1e).
    `--remote` purges from the deploying host with that host's configuration.
```

### Library Refresh & Cache Invalidation

The Refresh button in the library view (`library/web-v2/js/library.js::refreshLibrary()`) does three things in order:

1. **Clear Cache Storage** — `caches.keys()` then `caches.delete(name)` for every entry.
2. **Purge the CDN** — `POST /api/system/purge-cache`, wrapped in its own `try/catch` and non-fatal. A failed purge does not block the reload.
3. **Hard-reload the TOP window with a cache-buster** — resolve `window.top` inside a `try/catch` (a cross-origin ancestor falls back to `window`; a standalone load already has `window.top === window`), then `searchParams.set("_cb", Date.now())` and `location.replace()`. Using `set` overwrites any previous `_cb` rather than accumulating them, and preserves other query params and the hash.

**The `window.top` targeting is load-bearing.** `library.js` runs inside the shell's `#content-frame` iframe, so a bare `location.replace()` reloads *only the iframe* and leaves the shell's scripts — player, websocket, streaming-translate, version-poller, subtitles — on exactly the cached copies the button exists to evict. That was the regression fixed in v8.4.2.5.

### Traffic Flow During Maintenance

```text
Normal:    Cloudflare (443) → cloudflared → Caddy (8084) → proxy_server (8443) → Flask (5001)

During upgrade, three tiers of maintenance handling:

1. Browser overlay     — Authenticated admin sees 9-step progress overlay
                         (tolerates API downtime, polls for recovery)

2. Caddy maintenance   — External/unauthenticated visitors get static
                         maintenance page (auto-reloads via health polling)

3. Cloudflare 502      — If Caddy is also unreachable, Cloudflare shows
                         its default error page
```

### Always-On Backup

Backup runs on every upgrade with rolling retention (keep last 5). The `--backup` flag is retained for backward compatibility but is now a no-op.

```text
Backups: /opt/audiobooks.backup.YYYYMMDD-HHMMSS/
Retention: Keep 5 most recent, delete oldest when exceeding limit
Scope: Full /opt/audiobooks/ directory (excludes venv, .git)
```

### Dependency lock

`library/requirements.txt` carries only `>=` floors (CVE minimums), so on its own every deploy would pull the newest versions those floors allow, and production could run versions the test VM never ran. `library/requirements.lock` fixes that: the exact `name==version` set the **test VM** ran at release time, applied by pip as a constraint (`pip install --upgrade -r requirements.txt -c requirements.lock`) in `upgrade.sh`, both `install.sh` paths and the Dockerfile. Floors still move whenever the lock is regenerated.

Release step, after `/test` passes on the test VM and before tagging:

```bash
scripts/generate-requirements-lock.sh <test-vm-ip>      # freezes the VM's venv over ssh, rewrites library/requirements.lock
git add library/requirements.lock && git commit
```

- The generator refuses to write a lock that fails any specifier in `requirements.txt` or `requirements-docker.txt`, or lacks an entry for a requirement.
- `library/tests/test_requirements_lock.py` enforces the same on every commit and in CI: raising a floor without regenerating the lock fails the build.
- No lock present (a checkout that never had one): the installers print a warning and fall back to floors only; the `upgrade.sh` summary line says whether the lock was applied.

---

## Migration Workflow

The migration workflow switches between API architectures (monolithic ↔ modular):

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                             MIGRATION WORKFLOW                              │
└─────────────────────────────────────────────────────────────────────────────┘

                    ┌───────────────────────────────┐
                    │   audiobook-migrate           │
                    │        --to modular           │
                    │        --to monolithic        │
                    │        --check                │
                    └───────────────────────────────┘
                                    │
                                    ▼
                    ┌───────────────────────────────┐
                    │   Detect current architecture │
                    │   (check api_server.py)       │
                    └───────────────────────────────┘
                                    │
                    ┌───────────────┴───────────────┐
                    │                               │
               --check?                        --to <arch>?
                    │                               │
                    ▼                               ▼
           ┌───────────────┐              ┌───────────────────┐
           │  Display      │              │  Validate target  │
           │  current arch │              │  architecture     │
           │  and exit     │              │  exists           │
           └───────────────┘              └─────────┬─────────┘
                                                    │
                                                    ▼
                                          ┌───────────────────┐
                                          │  Stop API service │
                                          └─────────┬─────────┘
                                                    │
                                                    ▼
                                          ┌───────────────────┐
                                          │  Update wrapper   │
                                          │  scripts:         │
                                          │                   │
                                          │  monolithic:      │
                                          │    → api.py       │
                                          │                   │
                                          │  modular:         │
                                          │    → api_server.py│
                                          └─────────┬─────────┘
                                                    │
                                                    ▼
                                          ┌───────────────────┐
                                          │  Restart services │
                                          └─────────┬─────────┘
                                                    │
                                                    ▼
                                          ┌───────────────────┐
                                          │  Verify API       │
                                          │  responding       │
                                          └─────────┬─────────┘
                                                    │
                                                    ▼
                                           ┌───────────────┐
                                           │   COMPLETE    │
                                           └───────────────┘

Architecture Comparison:
┌─────────────────────────────────────────────────────────────────────────────┐
│  MONOLITHIC (api.py)              │  MODULAR (api_modular/)                 │
├───────────────────────────────────┼─────────────────────────────────────────┤
│  • Single file (~2000 lines)      │  • Multiple modules (~200-400 lines)    │
│  • Simple deployment              │  • Better code organization             │
│  • Battle-tested                  │  • Easier parallel development          │
│  • All tests pass                 │  • Foundation for microservices         │
└───────────────────────────────────┴─────────────────────────────────────────┘
```

---

## Storage Layout

### Default Locations

| Component | System Install | User Install | Environment Variable |
|-----------|----------------|--------------|---------------------|
| **Application** | `/opt/audiobooks/` | `~/.local/lib/audiobooks/` | `AUDIOBOOKS_HOME` |
| **Library** | `/srv/audiobooks/Library/` | `~/Audiobooks/Library/` | `AUDIOBOOKS_LIBRARY` |
| **Sources** | `/srv/audiobooks/Sources/` | `~/Audiobooks/Sources/` | `AUDIOBOOKS_SOURCES` |
| **Supplements** | `/srv/audiobooks/Supplements/` | `~/Audiobooks/Supplements/` | `AUDIOBOOKS_SUPPLEMENTS` |
| **Database** | `/var/lib/audiobooks/db/audiobooks.db` | `~/.local/share/audiobooks/audiobooks.db` | `AUDIOBOOKS_DATABASE` |
| **Covers** | `/srv/audiobooks/.covers/` | `~/Audiobooks/.covers/` | `AUDIOBOOKS_COVERS` |
| **Logs** | `/var/log/audiobooks/` | `~/Audiobooks/logs/` | `AUDIOBOOKS_LOGS` |
| **Config** | `/etc/audiobooks/audiobooks.conf` | `~/.config/audiobooks/audiobooks.conf` | - |
| **Certs** | `/etc/audiobooks/certs/` | `~/.config/audiobooks/certs/` | `AUDIOBOOKS_CERTS` |

### Configuration Priority

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                        CONFIGURATION PRIORITY                               │
│                     (later sources override earlier)                        │
└─────────────────────────────────────────────────────────────────────────────┘

  ┌─────────────────┐
  │  Built-in       │  ◀── Lowest priority
  │  Defaults       │      (hardcoded in config.py)
  └────────┬────────┘
           │
           ▼
  ┌─────────────────┐
  │  /etc/audiobooks│      System-wide config
  │  /audiobooks.   │      (affects all users)
  │  conf           │
  └────────┬────────┘
           │
           ▼
  ┌─────────────────┐
  │  ~/.config/     │      Per-user overrides
  │  audiobooks/    │
  │  audiobooks.conf│
  └────────┬────────┘
           │
           ▼
  ┌─────────────────┐
  │  Environment    │  ◀── Highest priority
  │  Variables      │      (AUDIOBOOKS_*)
  └─────────────────┘
```

### Credential Resolution (v8.4.0.0+)

The resolver is name-agnostic, so any credential supports an optional `*_FILE` pointer pattern in addition to an inline env var value — in practice `SMTP_PASS`, `AUDIOBOOKS_RUNPOD_API_KEY`, and `CLOUDFLARE_PURGE_TOKEN`. All reads route through a single resolver at `library/common_utils/secret_resolver.py::resolve_secret(name)`. Note that the default deployment holds **no** SMTP credential at all (mail goes to a credential-less local relay) and **no** RunPod credential (no STT provider is configured).

Operators wanting root-derived per-boot secrets can point the `*_FILE` pointers at `/run/audiobooks/` paths populated by a `derive-service-secret` systemd drop-in — see the template `systemd/audiobook-api-derive-secrets.conf.example` and `docs/EMAIL-SETUP.md`. The app's contract remains just the pointer pattern; the derive tooling is operator-side and optional.

The shipped template derives exactly **one** secret: the Cloudflare cache-purge token (the store entry named by `CLOUDFLARE_PURGE_TOKEN_STORE_VAR` in `audiobooks.conf` → `/run/audiobooks/cloudflare-purge-token`, mode `0400`, owner `audiobooks`). `audiobook-api.service` provides the target directory via `RuntimeDirectory=audiobooks`, which systemd wipes and recreates on every start — so the derived value is refreshed each start and cannot drift from the canonical store. **No SMTP secret is derived**, because the default mail path has none.

Resolution precedence (first non-empty wins):

1. **Inline env var** — e.g. `SMTP_PASS=...` set in `audiobooks.conf` or the process environment
2. **`*_FILE` pointer** — e.g. `SMTP_PASS_FILE=/etc/audiobooks/smtp-pass` points at a 0600 file whose contents are read and stripped
3. **Empty string default** — unconfigured credentials never raise; downstream features that need them gracefully skip

File location convention: `/etc/audiobooks/<name>` owned `audiobooks:audiobooks` mode `0600`. `install.sh` and `upgrade.sh` create exactly **one** optional credential stub — `/etc/audiobooks/auth.key` (`0600 audiobooks:audiobooks`), the sole entry in `OPTIONAL_CREDENTIAL_FILES` in `scripts/install-manifest.sh`. Any other `*_FILE` target is operator-created. Existing files are never overwritten.

This mirrors the established `AUTH_KEY_FILE` and `CLOUDFLARE_PURGE_TOKEN_FILE` pointer patterns in `library/auth/cli.py` and `library/backend/api_modular/utilities_system.py` (`CF_TOKEN_FILE` itself was removed in v8.4.3 with the Global-API-Key path). The resolver is the single canonical source for credential reads across the codebase — `auth/audit.py`, `auth/inbox_cli.py`, `backend/api_modular/auth_email.py`, `localization/config.py`, `localization/gpu_health.py`, `translation_monitor/notify.py`, and `scripts/email-report.py` all delegate to it.

---

## Storage Recommendations

### By Component Type

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                       STORAGE TIER RECOMMENDATIONS                          │
└─────────────────────────────────────────────────────────────────────────────┘

┌─────────────────────────────────────────────────────────────────────────────┐
│  TIER 1: HIGH-PERFORMANCE (NVMe SSD)                                        │
│  ═══════════════════════════════════                                        │
│                                                                             │
│  ┌─────────────────┐  ┌─────────────────┐                                  │
│  │    DATABASE     │  │   APPLICATION   │                                  │
│  │                 │  │   (optional)    │                                  │
│  │ • SQLite DB     │  │                 │                                  │
│  │ • Random I/O    │  │ • Fast startup  │                                  │
│  │ • Low latency   │  │ • Script exec   │                                  │
│  │   critical      │  │                 │                                  │
│  └─────────────────┘  └─────────────────┘                                  │
│                                                                             │
│  Recommended: NVMe SSD with low queue depth latency                        │
│  Capacity: 1-10 GB sufficient                                              │
│                                                                             │
├─────────────────────────────────────────────────────────────────────────────┤
│  TIER 2: BALANCED (SATA SSD or Fast HDD)                                    │
│  ═══════════════════════════════════════                                    │
│                                                                             │
│  ┌─────────────────┐  ┌─────────────────┐  ┌─────────────────┐             │
│  │     COVERS      │  │      LOGS       │  │   SUPPLEMENTS   │             │
│  │                 │  │                 │  │                 │             │
│  │ • Random read   │  │ • Append-only   │  │ • Sequential    │             │
│  │ • Small files   │  │ • Low priority  │  │ • Occasional    │             │
│  │ • Cacheable     │  │                 │  │                 │             │
│  └─────────────────┘  └─────────────────┘  └─────────────────┘             │
│                                                                             │
│  Recommended: SATA SSD or high-quality HDD                                  │
│  Capacity: 10-50 GB typical                                                 │
│                                                                             │
├─────────────────────────────────────────────────────────────────────────────┤
│  TIER 3: BULK STORAGE (HDD / HDD RAID)                                      │
│  ═════════════════════════════════════                                      │
│                                                                             │
│  ┌─────────────────────────────────────────────────────────────────┐       │
│  │                         AUDIOBOOK DATA                          │       │
│  │                                                                 │       │
│  │  ┌─────────────────┐              ┌─────────────────┐          │       │
│  │  │     LIBRARY     │              │     SOURCES     │          │       │
│  │  │                 │              │                 │          │       │
│  │  │ • Opus files    │              │ • AAXC files    │          │       │
│  │  │ • Sequential    │              │ • Sequential    │          │       │
│  │  │   streaming     │              │   read (convert)│          │       │
│  │  │ • Large files   │              │ • Write once    │          │       │
│  │  │   (50-500 MB)   │              │                 │          │       │
│  │  └─────────────────┘              └─────────────────┘          │       │
│  │                                                                 │       │
│  └─────────────────────────────────────────────────────────────────┘       │
│                                                                             │
│  Recommended: HDD RAID (RAID0 for speed, RAID1/5/6 for redundancy)         │
│  Capacity: 500 GB - 10+ TB depending on library size                       │
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘
```

### I/O Characteristics

| Component | Read Pattern | Write Pattern | Typical Size | IOPS Need |
|-----------|--------------|---------------|--------------|-----------|
| **Database** | Random, frequent | Random, moderate | 50-500 MB | **High** |
| **Library** | Sequential streaming | Rare (after conversion) | 100-500 MB/file | Low |
| **Sources** | Sequential (conversion) | Once (download) | 100-800 MB/file | Low |
| **Covers** | Random, cached | Once (extraction) | 50-500 KB/file | Medium |
| **Logs** | Rare | Append-only | Grows over time | Low |
| **Application** | Startup, occasional | Upgrades only | ~100 MB | Low |

### Example Configurations

#### Home Server (Budget)

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│  BUDGET HOME SERVER                                                         │
│  Single 1TB NVMe + 4TB HDD                                                  │
└─────────────────────────────────────────────────────────────────────────────┘

  NVMe (1TB):
    /                           # Root filesystem
    /var/lib/audiobooks/        # Database (on fast storage)
    /opt/audiobooks/            # Application

  HDD (4TB):
    /srv/audiobooks/            # All audiobook data
      ├── Library/              # Converted files
      ├── Sources/              # Original files
      ├── .covers/              # Cover art
      └── logs/                 # Application logs
```

#### Performance-Optimized

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│  PERFORMANCE-OPTIMIZED                                                      │
│  NVMe + SATA SSD + HDD RAID                                                │
└─────────────────────────────────────────────────────────────────────────────┘

  NVMe (500GB):
    /var/lib/audiobooks/        # Database
    /opt/audiobooks/            # Application
    /srv/audiobooks/.covers/    # Cover art (symlinked)

  SATA SSD (1TB):
    /var/log/audiobooks/        # Logs
    /srv/audiobooks/Supplements # PDFs

  HDD RAID0 (8TB):
    /srv/audiobooks/            # AUDIOBOOKS_DATA
      ├── Library/              # Streaming source
      └── Sources/              # Original files
```

#### High-Availability

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│  HIGH-AVAILABILITY                                                          │
│  NVMe RAID1 + HDD RAID6                                                    │
└─────────────────────────────────────────────────────────────────────────────┘

  NVMe RAID1 (mirrored):
    /var/lib/audiobooks/        # Database (redundant)
    /opt/audiobooks/            # Application

  HDD RAID6 (8-disk):
    /storage/audiobooks/        # All user data
      ├── Library/
      ├── Sources/
      ├── .covers/
      └── Supplements/
```

---

## Filesystem Recommendations

### Comparison Matrix

| Filesystem | Database | Audiobooks | Logs | Best For |
|------------|----------|------------|------|----------|
| **ext4** | ★★★★☆ | ★★★★☆ | ★★★★★ | General purpose, stability |
| **XFS** | ★★★★☆ | ★★★★★ | ★★★★☆ | Large files, streaming |
| **Btrfs** | ★★★☆☆ | ★★★★☆ | ★★★★☆ | Snapshots, compression |
| **ZFS** | ★★★★★ | ★★★★★ | ★★★★★ | Enterprise, data integrity |
| **F2FS** | ★★★★★ | ★★★☆☆ | ★★★★☆ | Flash optimization |

### Detailed Recommendations

#### ext4 (Recommended for Most Users)

```sql
Best for: General-purpose, maximum compatibility
Kernel support: All Linux kernels (stable since 2.6.28)

Recommended mount options:
  # Database/Application (NVMe/SSD)
  defaults,noatime,commit=60

  # Audiobook data (HDD)
  defaults,noatime,data=ordered

Tuning for SQLite (database partition):
  # Disable access time updates
  noatime

  # Increase commit interval for write batching
  commit=60

  # Enable barriers for data integrity
  barrier=1
```

#### XFS (Recommended for Large Audiobook Libraries)

```text
Best for: Large files, high-throughput streaming, >1TB libraries
Kernel support: All Linux kernels (stable since 2.4)

Recommended mount options:
  # Audiobook data (HDD/RAID)
  defaults,noatime,logbufs=8,logbsize=256k

  # Enable reflinks if using XFS 5.1+ (kernel 5.1+)
  reflink=1  # (at mkfs time)

Tuning:
  # Increase log buffer for write performance
  logbufs=8,logbsize=256k

  # Disable access time
  noatime

  # For SSDs: enable discard
  discard
```

#### Btrfs (Recommended for Snapshot/Backup Workflows)

```text
Best for: Snapshots, compression, flexible storage
Kernel support: Stable for single-disk since 3.10, RAID since 5.0+

⚠️  CAUTION for Database:
    Btrfs copy-on-write (CoW) can cause fragmentation with SQLite.
    Disable CoW for database directory:

    chattr +C /var/lib/audiobooks/

Recommended mount options:
  # Audiobook data (take advantage of compression)
  defaults,noatime,compress=zstd:3,space_cache=v2

  # Database (disable CoW)
  defaults,noatime,nodatacow  # Or use chattr +C on directory

Subvolume layout (recommended):
  @audiobooks          → /srv/audiobooks       (HDD RAID, bulk storage)
  @var-lib-audiobooks  → /var/lib/audiobooks   (NVMe, state + DB)
  @etc-audiobooks      → /etc/audiobooks       (NVMe, configuration)
  @audiobooks-db       → /var/lib/audiobooks/db (NVMe, nodatacow)

Compression notes:
  - Opus audio files are already compressed; zstd provides minimal benefit
  - PDFs and logs benefit from compression
  - Use compress-force=zstd:1 for moderate compression with low overhead
```

#### ZFS (Recommended for Enterprise/Data Integrity)

```text
Best for: Data integrity, enterprise deployments, large arrays
Kernel support: Via OpenZFS module (all modern kernels)

⚠️  NOTE: ZFS is not in mainline kernel; requires OpenZFS installation

Dataset layout:
  tank/audiobooks/library      compression=off, recordsize=1M
  tank/audiobooks/sources      compression=off, recordsize=1M
  tank/audiobooks/database     compression=lz4, recordsize=16K, sync=standard
  tank/audiobooks/covers       compression=lz4, recordsize=128K
  tank/audiobooks/logs         compression=lz4, recordsize=128K

Tuning for audiobook streaming:
  # Large recordsize for sequential streaming
  zfs set recordsize=1M tank/audiobooks/library

  # Standard recordsize for database (matches SQLite page size)
  zfs set recordsize=16K tank/audiobooks/database

  # Enable compression where beneficial
  zfs set compression=lz4 tank/audiobooks/logs
```

#### F2FS (Recommended for Flash-Only Systems)

```text
Best for: All-flash systems, embedded devices, SSDs
Kernel support: Stable since 3.8

Recommended mount options:
  # SSD/NVMe
  defaults,noatime,background_gc=on,discard,no_heap,inline_xattr

Tuning:
  # Enable background garbage collection
  background_gc=on

  # Enable discard for TRIM support
  discard

  # Disable heap allocation for better random performance
  no_heap
```

### tmpfs and RAM-based Filesystem Considerations

If your `/tmp` or `/var` directories (or subdirectories) are mounted as **tmpfs** (RAM-based filesystems), additional configuration is required. tmpfs partitions are cleared on every reboot, but Audiobook-Manager expects certain directories to exist for inter-service communication.

#### tmpfs Overview

```text
tmpfs (temporary filesystem):
  • Resides entirely in RAM (and swap if needed)
  • Contents are lost on reboot
  • Extremely fast I/O (no disk latency)
  • Common for /tmp, /var/run, sometimes /var/tmp

Benefits:
  • Reduces SSD/NVMe write wear
  • Near-instant file operations
  • Ideal for truly temporary data

Risks for Audiobook-Manager:
  • Inter-service directories disappear on reboot
  • Services fail to start if directories don't exist
  • Trigger files and FIFOs are lost
```

#### Required Directories

Audiobook-Manager uses these directories for runtime operations:

| Directory | Purpose | Filesystem Type |
|-----------|---------|-----------------|
| `/tmp/audiobook-staging` | In-progress downloads and conversions | tmpfs-safe (recreated at boot) |
| `/tmp/audiobook-triggers` | Inter-service completion signals | tmpfs-safe (recreated at boot) |
| `/var/lib/audiobooks/.control` | Privileged helper IPC | May be tmpfs |
| `/var/lib/audiobooks/.run` | Runtime locks, temp files, FIFOs | May be tmpfs |

**Note:** If `/var/lib` or `/var/lib/audiobooks` is on tmpfs, the `.control` and `.run` directories will also be cleared on reboot.

#### tmpfiles.d Configuration

The `audiobooks-tmpfiles.conf` file ensures these directories are recreated at boot:

```ini
# /etc/tmpfiles.d/audiobooks.conf

# Control directory for privileged helper communication
d /var/lib/audiobooks/.control 0755 audiobooks audiobooks -

# Runtime directory for locks, temp files, and FIFOs
d /var/lib/audiobooks/.run 0775 audiobooks audiobooks -

# Staging directory for in-progress downloads and conversions
d /tmp/audiobook-staging 0775 audiobooks audiobooks -

# Triggers directory for inter-service signaling
d /tmp/audiobook-triggers 0755 audiobooks audiobooks -
```

#### Setup and Verification

```bash
# Deploy tmpfiles.d configuration (if not installed automatically)
sudo cp systemd/audiobooks-tmpfiles.conf /etc/tmpfiles.d/audiobooks.conf

# Create directories immediately (without reboot)
sudo systemd-tmpfiles --create /etc/tmpfiles.d/audiobooks.conf

# Verify directories exist with correct ownership
for dir in /tmp/audiobook-staging /tmp/audiobook-triggers \
           /var/lib/audiobooks/.control /var/lib/audiobooks/.run; do
    stat -c '%U:%G %a %n' "$dir" 2>/dev/null || echo "MISSING: $dir"
done
```

#### Detecting tmpfs Issues

```bash
# Check if /tmp is tmpfs
mount | grep 'on /tmp type'
# Output like "tmpfs on /tmp type tmpfs" indicates tmpfs

# Check if /var or subdirectories are tmpfs
mount | grep '/var'
findmnt --target /var/lib/audiobooks

# Look for symptoms in journal
journalctl -u 'audiobook-*' --since today | \
    grep -E '(No such file|Read-only|Permission denied|ENOENT)'
```

#### Symptoms of Missing tmpfs Configuration

| Symptom | Likely Cause | Solution |
|---------|--------------|----------|
| Services fail after reboot | Missing tmpfiles.d | Deploy `audiobooks-tmpfiles.conf` |
| "Read-only file system" errors | Trigger directory doesn't exist | Run `systemd-tmpfiles --create` |
| Converter stops mid-queue | Trigger files can't be written | Check `/tmp/audiobook-triggers` exists |
| Mover leaves files in staging | Can't signal completion | Verify directory permissions |
| API can't control services | `.control` directory missing | Check `/var/lib/audiobooks/.control` |

#### When to Keep /tmp as tmpfs

Despite the configuration overhead, keeping `/tmp` as tmpfs is often beneficial:

```text
✓ KEEP tmpfs for /tmp if:
  • SSD/NVMe wear is a concern
  • System has adequate RAM (4GB+)
  • tmpfiles.d is properly configured
  • You understand the reboot implications

✗ CONSIDER persistent /tmp if:
  • System has limited RAM (<2GB)
  • Frequent reboots with in-flight conversions
  • Simpler configuration is preferred
```

### Kernel Version Compatibility

| Filesystem | Minimum Kernel | Recommended Kernel | Notes |
|------------|----------------|-------------------|-------|
| **ext4** | 2.6.28 | Any stable | Universal support |
| **XFS** | 2.4.x | 5.10+ | reflinks require 5.1+ |
| **Btrfs** | 3.10 (single) | 6.1+ | RAID5/6 stable in 5.0+ |
| **ZFS** | N/A (module) | Any with OpenZFS | Not in mainline |
| **F2FS** | 3.8 | 5.4+ | Compression in 5.6+ |
| **tmpfs** | 2.4+ | Any stable | RAM-based; requires tmpfiles.d |

---

## Kernel Compatibility

### Supported Kernel Versions

Audiobook-Manager is tested and supported on:

| Distribution Type | Kernel Range | Status |
|------------------|--------------|--------|
| **LTS Kernels** | 5.4, 5.10, 5.15, 6.1, 6.6 | ✅ Fully Supported |
| **Stable Kernels** | 6.8, 6.9, 6.10, 6.11 | ✅ Fully Supported |
| **Rolling Release** | 6.12+ (CachyOS, Arch, etc.) | ✅ Fully Supported |

### Distribution-Specific Notes

#### Enterprise/LTS Distributions

```text
RHEL/Rocky/Alma 8.x:    Kernel 4.18 ✅ (with backports)
RHEL/Rocky/Alma 9.x:    Kernel 5.14 ✅
Ubuntu 20.04 LTS:       Kernel 5.4  ✅
Ubuntu 22.04 LTS:       Kernel 5.15 ✅ (or 6.5 HWE)
Ubuntu 24.04 LTS:       Kernel 6.8  ✅
Debian 11 (Bullseye):   Kernel 5.10 ✅
Debian 12 (Bookworm):   Kernel 6.1  ✅
```

#### Rolling Release Distributions

```yaml
Arch Linux:             Latest stable  ✅
CachyOS:                Latest + patches ✅ (optimized for performance)
openSUSE Tumbleweed:    Latest stable  ✅
Fedora (current):       Recent stable  ✅
Gentoo:                 User choice    ✅
```

### Kernel Features Used

| Feature | Minimum Kernel | Used By |
|---------|----------------|---------|
| inotify | 2.6.13 | File watching |
| epoll | 2.5.44 | Network I/O |
| sendfile | 2.2 | Efficient file transfer |
| splice | 2.6.17 | Zero-copy I/O |
| io_uring | 5.1 | Async I/O (optional) |
| cgroups v2 | 4.5 | Container support |

### Performance Optimizations by Kernel

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                     KERNEL PERFORMANCE FEATURES                             │
└─────────────────────────────────────────────────────────────────────────────┘

Kernel 5.4+:
  • Multi-queue block layer (blk-mq) mature
  • BFQ I/O scheduler recommended for HDDs

Kernel 5.10+:
  • io_uring optimizations
  • Better NVMe performance

Kernel 6.1+ (LTS):
  • Improved Btrfs stability
  • Better memory management
  • Enhanced BPF capabilities

Kernel 6.6+ (Current LTS):
  • Latest Btrfs RAID fixes
  • Improved I/O scheduling
  • Better container support

Kernel 6.12+ (Rolling):
  • Cutting-edge performance
  • Latest driver support
  • Experimental features

CachyOS Kernel Recommendations:
  • Use BORE or EEVDF scheduler for desktop responsiveness
  • Enable BFQ for HDD-based audiobook storage
  • Use mq-deadline for NVMe database storage
```

### I/O Scheduler Recommendations

```bash
# Check current scheduler
cat /sys/block/sda/queue/scheduler

# For HDD (audiobook storage): BFQ
echo bfq | sudo tee /sys/block/sda/queue/scheduler

# For NVMe (database): none or mq-deadline
echo none | sudo tee /sys/block/nvme0n1/queue/scheduler

# Persistent via udev rule (/etc/udev/rules.d/60-io-scheduler.rules):
# HDDs: BFQ for fair queuing during conversion
ACTION=="add|change", KERNEL=="sd[a-z]", ATTR{queue/rotational}=="1", \
    ATTR{queue/scheduler}="bfq"

# NVMe: none (hardware handles scheduling)
ACTION=="add|change", KERNEL=="nvme[0-9]*", ATTR{queue/rotational}=="0", \
    ATTR{queue/scheduler}="none"

# SATA SSDs: mq-deadline
ACTION=="add|change", KERNEL=="sd[a-z]", ATTR{queue/rotational}=="0", \
    ATTR{queue/scheduler}="mq-deadline"
```

---

## Quick Reference

### Environment Variables

```bash
# Core paths
export AUDIOBOOKS_HOME=/opt/audiobooks
export AUDIOBOOKS_DATA=/srv/audiobooks
export AUDIOBOOKS_LIBRARY=/srv/audiobooks/Library
export AUDIOBOOKS_SOURCES=/srv/audiobooks/Sources
export AUDIOBOOKS_DATABASE=/var/lib/audiobooks/db/audiobooks.db
export AUDIOBOOKS_COVERS=/srv/audiobooks/.covers

# Server settings
export AUDIOBOOKS_API_PORT=5001
export AUDIOBOOKS_WEB_PORT=8443
export AUDIOBOOKS_BIND_ADDRESS=0.0.0.0
```

### Common Commands

```bash
# Installation
./install.sh --system              # System install
./install.sh --user                # User install
./install.sh --uninstall           # Remove via install.sh (delegates to uninstall.sh)
./uninstall.sh --system --keep-data --force  # Comprehensive uninstall (keep data)
./uninstall.sh --system --delete-data --force  # Full removal including data
sudo /opt/audiobooks/uninstall.sh --system --keep-data  # Installed copy (refreshed by every upgrade)

# Upgrade
audiobook-upgrade                 # From GitHub
audiobook-upgrade --check         # Check for updates
upgrade.sh --from-project /path    # From local project

# Migration
audiobook-migrate --check         # Show current architecture
audiobook-migrate --to modular    # Switch to modular
audiobook-migrate --to monolithic # Switch to monolithic

# Services
sudo systemctl start audiobook.target
sudo systemctl status audiobook-api
sudo systemctl restart audiobook-proxy
```

### Health Checks

```bash
# API health (unauthenticated, for monitoring tools)
curl -s http://localhost:5001/api/system/health

# Web interface
curl -sk https://localhost:8443/ -o /dev/null -w '%{http_code}\n'

# Database
sqlite3 /var/lib/audiobooks/db/audiobooks.db 'SELECT COUNT(*) FROM audiobooks;'

# Service status
systemctl status audiobook.target --no-pager
```

---

## Appendix: Storage Decision Tree

```text
                                    START
                                      │
                                      ▼
                    ┌─────────────────────────────────┐
                    │  Is this the DATABASE?          │
                    └─────────────────────────────────┘
                                      │
                    ┌─────────────────┴─────────────────┐
                   YES                                  NO
                    │                                   │
                    ▼                                   ▼
        ┌───────────────────┐           ┌─────────────────────────────────┐
        │  Place on NVMe    │           │  Is this AUDIOBOOK FILES?       │
        │  or fastest SSD   │           │  (Library/ or Sources/)         │
        │                   │           └─────────────────────────────────┘
        │  Filesystem:      │                           │
        │  ext4 or XFS      │           ┌───────────────┴───────────────┐
        │  (disable CoW     │          YES                              NO
        │   on Btrfs)       │           │                               │
        └───────────────────┘           ▼                               ▼
                                ┌───────────────────┐   ┌───────────────────────┐
                                │  Place on bulk    │   │  Is this COVERS or    │
                                │  storage (HDD     │   │  SUPPLEMENTS?         │
                                │  RAID preferred)  │   └───────────────────────┘
                                │                   │               │
                                │  Filesystem:      │   ┌───────────┴───────────┐
                                │  XFS (large files)│  YES                      NO
                                │  or ext4          │   │                       │
                                └───────────────────┘   ▼                       ▼
                                                ┌───────────────┐   ┌───────────────┐
                                                │  Balanced     │   │  LOGS or      │
                                                │  storage:     │   │  APPLICATION  │
                                                │  SATA SSD     │   │               │
                                                │  or NVMe      │   │  Any storage  │
                                                │               │   │  tier is fine │
                                                │  Filesystem:  │   │               │
                                                │  Any          │   │  ext4 for     │
                                                └───────────────┘   │  simplicity   │
                                                                    └───────────────┘
```

---

*Document Version: 8.4.3*
*Last Updated: 2026-08-26*
