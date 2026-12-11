# Audiobooks - Standalone audiobook library browser
# A fully self-contained, portable product for cross-platform deployment.
# Includes all databases, dependencies, and runtime — no external services needed.
# Supports: Linux, macOS, Windows (via Docker Desktop)
# Platforms: linux/amd64, linux/arm64
#
# Build: docker build -t audiobooks .
# Run:   docker-compose up -d

# Pinned by sha256 digest for reproducible, supply-chain-safe builds.
# To refresh: run `docker pull python:3.14-slim && docker inspect python:3.14-slim --format '{{index .RepoDigests 0}}'`
# Last refreshed: 2026-04-22 (tag: python:3.14-slim)
#
# Accepted residual CVEs (no fix available in Debian Trixie as of 2026-04-22):
#
# From python:3.14-slim base (0 CRIT / 6 HIGH after digest refresh):
#   CVE-2025-69720 (HIGH) — ncurses buffer overflow; ncurses is a transient dep pulled
#     in by apt infrastructure only, not used by our application at runtime. No patch.
#   CVE-2026-29111 (HIGH) — systemd IPC DoS/RCE; systemd does NOT run inside this
#     container. libsystemd0/libudev1 are apt-infra deps; attack surface is zero. No patch.
#
# From apt-get install packages (ffmpeg, mesa, mbedtls — no Debian patch as of 2026-04-22):
#   CVE-2026-40962 (CRIT) — ffmpeg CENC integer overflow; affects file parsing. We use
#     ffmpeg only for conversion of user-owned audiobooks, not arbitrary untrusted input.
#   CVE-2026-40393 (CRIT) — Mesa out-of-bounds; Mesa GPU libs pulled in by ffmpeg as a
#     transient dep. This container has no GPU, mesa is never exercised. No patch.
#   CVE-2026-34873 (CRIT) — mbedTLS TLS 1.3 session impersonation; mbedtls pulled in by
#     ffmpeg. Our TLS termination uses Python ssl/OpenSSL, not mbedTLS. No patch.
#   CVE-2026-34875 (CRIT) — mbedTLS buffer overflow; same context as CVE-2026-34873.
#
# Full image CVE delta vs Phase 9c baseline: 15 CRIT / 62 HIGH → 15 CRIT / 60 HIGH.
# Base-image-only delta: 15 CRIT / 62 HIGH → 0 CRIT / 6 HIGH (digest refresh eliminated
# all python base CVEs). Residual 15 CRIT / 54 HIGH are in ffmpeg/mesa/mbedtls apt pkgs.
FROM python:3.14-slim@sha256:5b3879b6f3cb77e712644d50262d05a7c146b7312d784a18eff7ff5462e77033

# Read version from VERSION file during build
ARG APP_VERSION=8.7.2

LABEL maintainer="Audiobooks Project"
LABEL description="Standalone audiobook library — fully self-contained with all databases and dependencies"
LABEL version="${APP_VERSION}"

# OCI labels for GitHub Container Registry
LABEL org.opencontainers.image.source="https://github.com/TheBoscoClub/Audiobook-Manager"
LABEL org.opencontainers.image.description="Standalone audiobook library browser — portable, cross-platform, self-contained"
LABEL org.opencontainers.image.licenses="MIT"

# Install system dependencies (Debian Trixie packages)
# - ffmpeg: Audio/video processing for conversion and metadata
# - mediainfo: Audio file metadata extraction
# - jq: JSON processing for AAXtoMP3 converter
# - curl: Health checks and API testing
# - libsqlcipher-dev: Encrypted SQLite for auth database
# - openssl: TLS certificate generation
#
# Versions pinned to current Debian Trixie stable for reproducible image
# builds (Audiobook-Manager-rdd). Captured 2026-06-22 from `apt-cache policy`
# inside the same `python:3.14-slim` base used by `FROM`. Pins MUST track the
# Trixie point-release stream: `apt-get upgrade -y` (above) installs the latest
# security patch level, so a stale pin that is older than the upgraded package
# makes the subsequent install a downgrade — which apt refuses without
# --allow-downgrades and fails the build (exit 100). The 2026-06 Trixie point
# release bumped ffmpeg 7.1.4→7.1.5 (2026-07 point release; 7.1.4 purged from the
# mirror, install failed with "Version not found"). 2026-07-28: same failure for
# curl — deb13u3 purged after the deb13u4 security update, bumped here.
# 2026-08-26: jq deb13u2→deb13u3 and openssl 3.5.6→3.5.7. The jq failure had a
# different shape worth recognising — the pin was not purged, so the error was
# not "Version not found" but a dependency conflict:
#     jq : Depends: libjq1 (= 1.7.1-6+deb13u2) but 1.7.1-6+deb13u3 is to be installed
# `apt-get upgrade -y` had already pulled the unpinned libjq1 to u3, and the
# pinned jq=u2 requires libjq1 at exactly u2. Any pinned package whose unpinned
# shared library gets a security update fails this way, so bump the pin rather
# than pinning the library too. Revisit on the next point release — bumping any
# pin ALSO requires re-validating the CVE notes at the top of this Dockerfile
# (checked 2026-08-26: those notes cover ffmpeg/mesa/mbedtls/ncurses/systemd and
# are unaffected by the jq and openssl bumps, which move onto security updates).
# 2026-10-02: the same libjq1 conflict again — jq deb13u3→deb13u4 and openssl
# deb13u2→deb13u3 (CVE notes re-checked, same reasoning, still unaffected).
# 2026-10-14: the same conflict for curl — a libcurl4t64 security update to deb13u7
# against the pinned curl=deb13u5; curl bumped to deb13u7 (CVE notes unaffected: none
# covers curl). All other pins re-captured unchanged.
#
# To re-capture every pin at once, run against the digest in `FROM`:
#   docker run --rm python:3.14-slim@sha256:<digest> bash -c 'apt-get update -qq; \
#     for p in ffmpeg mediainfo jq curl libsqlcipher-dev openssl; do \
#       echo "$p => $(apt-cache policy $p | awk "/Candidate:/{print \$2}")"; done'
RUN apt-get update && apt-get upgrade -y && apt-get install -y --no-install-recommends \
    ffmpeg=7:7.1.5-0+deb13u1 \
    mediainfo=25.04-1 \
    jq=1.7.1-6+deb13u4 \
    curl=8.14.1-2+deb13u7 \
    libsqlcipher-dev=4.6.1-2 \
    openssl=3.5.10-1~deb13u1 \
    && rm -rf /var/lib/apt/lists/*

# Set working directory
WORKDIR /app

# Upgrade pip to latest before installing dependencies
# hadolint ignore=DL3013
RUN pip install --no-cache-dir --upgrade pip

# Copy Docker-specific requirements (excludes audible CLI — not needed in standalone container)
# requirements.lock is the release-tested exact set (scripts/generate-requirements-lock.sh);
# used as a constraint, so packages absent from the Docker requirements are simply ignored
COPY library/requirements-docker.txt /app/requirements.txt
COPY library/requirements.lock /app/requirements.lock
RUN pip install --no-cache-dir --upgrade -r requirements.txt -c requirements.lock

# Copy configuration and utility modules (shared by all Python scripts)
COPY library/config.py /app/config.py
COPY library/common.py /app/common.py
COPY library/common_utils /app/common_utils

# Copy application components
COPY library/auth /app/auth
COPY library/backend /app/backend
COPY library/localization /app/localization
COPY library/locales /app/locales
COPY library/scanner /app/scanner
COPY library/scripts /app/scripts
COPY library/web-v2 /app/web

# Copy converter tools (AAXtoMP3 fork v2.2 for optional in-container conversion)
# Converter uses: ffmpeg, jq, mp4v2-utils (system), mutagen (pip)
# mutagen is required for Opus cover art embedding via METADATA_BLOCK_PICTURE
COPY converter /app/converter

# Copy documentation for reference inside container
COPY README.md /app/README.md

# Copy version and release information
COPY VERSION /app/VERSION

# Build stamp: the commit the image was built from (bd Audiobook-Manager-51b);
# the release workflow passes GIT_COMMIT, a local build leaves it "unknown"
ARG GIT_COMMIT=unknown
RUN printf '{"commit": "%s", "dirty": false, "built": "%s"}\n' "${GIT_COMMIT}" "$(date -Iseconds)" > /app/BUILD_INFO

# Create .release-info for version identification
# Note: Docker upgrades via image pulls, not upgrade.sh
SHELL ["/bin/bash", "-o", "pipefail", "-c"]
RUN printf '{\n  "github_repo": "TheBoscoClub/Audiobook-Manager",\n  "github_api": "https://api.github.com/repos/TheBoscoClub/Audiobook-Manager",\n  "version": "%s",\n  "install_type": "docker",\n  "install_date": "%s"\n}\n' \
  "$(tr -d '[:space:]' < /app/VERSION)" "$(date -Iseconds)" > /app/.release-info
SHELL ["/bin/sh", "-c"]

# Create directories for data persistence
# Covers and supplements will be populated at runtime or mounted as volumes
RUN mkdir -p /app/data /app/covers /app/supplements

# Set environment variables
ENV FLASK_APP=backend.api_modular:create_app
ENV PYTHONUNBUFFERED=1
ENV PYTHONDONTWRITEBYTECODE=1
ENV PYTHONPATH=/app

# Docker-specific paths (overrides config.py defaults)
ENV AUDIOBOOKS_HOME=/app
ENV PROJECT_DIR=/app
ENV AUDIOBOOK_DIR=/audiobooks
ENV DATABASE_PATH=/app/data/audiobooks.db
ENV COVER_DIR=/app/covers
ENV DATA_DIR=/app/data
ENV SUPPLEMENTS_DIR=/supplements
ENV WEB_PORT=8443
ENV API_PORT=5001

# Expose ports
# 5001: Flask REST API
# 8443: HTTPS Web interface
# 8080: HTTP redirect to HTTPS
EXPOSE 5001 8443 8080

# Health check
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD curl -f http://localhost:5001/api/system/health || exit 1

# Create non-root user for security.
#
# UID/GID must match the host's audiobooks account so bind-mounted host
# volumes (docker-data, Library, Supplements) have the same ownership
# inside and outside the container. Without UID alignment the container
# sees host-written DB files as "not mine", re-triggers the scanner init
# path, and writes new files the host service account can't read back.
#
# Defaults to matched 935:935 (v8.3.8 convention — UID == GID simplifies
# bind-mount portability). Operators whose host's audiobooks UID differs
# can override at build time:
#   docker build --build-arg AUDIOBOOKS_UID=1042 --build-arg AUDIOBOOKS_GID=1042 -t audiobook-manager:X.Y.Z .
# install.sh auto-probes for a free matched pair and writes the chosen
# values into /etc/audiobooks/audiobooks.conf; use those values as your
# build-args to keep the Docker image aligned with your host.
ARG AUDIOBOOKS_UID=935
ARG AUDIOBOOKS_GID=935
RUN groupadd --system --gid "$AUDIOBOOKS_GID" audiobooks && \
    useradd --system --uid "$AUDIOBOOKS_UID" --gid audiobooks --shell /bin/bash --create-home audiobooks && \
    chown -R audiobooks:audiobooks /app

# Copy and set entrypoint (755 = readable and executable by all)
COPY docker-entrypoint.sh /docker-entrypoint.sh
RUN chmod 755 /docker-entrypoint.sh

# Switch to non-root user
USER audiobooks

ENTRYPOINT ["/docker-entrypoint.sh"]
