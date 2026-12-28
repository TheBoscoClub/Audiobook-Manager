#!/bin/bash
# =============================================================================
# Audiobook Library - Shell Configuration Loader
# =============================================================================
# Source this file in shell scripts to load configuration:
#   source /usr/local/lib/audiobooks/audiobook-config.sh
#   source "${AUDIOBOOKS_HOME}/lib/audiobook-config.sh"
#
# Configuration priority (later overrides earlier):
#   1. Built-in defaults
#   2. /etc/audiobooks/audiobooks.conf (system config)
#   3. ~/.config/audiobooks/audiobooks.conf (user config)
#   4. Environment variables (already set before sourcing)
# =============================================================================

# Prevent multiple sourcing
[[ -n "${_AUDIOBOOKS_CONFIG_LOADED:-}" ]] && return 0
_AUDIOBOOKS_CONFIG_LOADED=1

# -----------------------------------------------------------------------------
# Helper: true when a login profile (/etc/profile.d, ~/.profile) is sourcing
# this library, where messages would land in every login
# -----------------------------------------------------------------------------
_ab_from_profile() {
    local _ab_src
    for _ab_src in "${BASH_SOURCE[@]}"; do
        [[ "$_ab_src" == */profile.d/* || "$_ab_src" == */profile ]] && return 0
    done
    return 1
}

# -----------------------------------------------------------------------------
# Helper: Load config file if it exists
# -----------------------------------------------------------------------------
_load_config_file() {
    local config_file="$1"
    [[ -f "$config_file" ]] || return 0

    # The system config is 0640 root:audiobooks (it may hold credentials), and
    # /etc/profile.d sources this library for every account. A caller outside
    # the group gets the defaults: silently when a profile script sourced this
    # (a login or a session launcher's plain `sh -c`, neither of which asked),
    # and with one line anywhere else, where a script is about to run without
    # the installation's settings.
    if [[ ! -r "$config_file" ]]; then
        _ab_from_profile && return 0
        echo "audiobook-config: $config_file is not readable by $(id -un); using defaults" >&2
        return 0
    fi

    local key value current_val
    while IFS='=' read -r key value; do
        # Skip comments and empty lines
        [[ "$key" =~ ^[[:space:]]*# ]] && continue
        [[ -z "$key" ]] && continue

        # Clean up key and value
        key=$(echo "$key" | xargs)
        value=$(echo "$value" | xargs | sed -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'$//")

        # Keys become variable names (and were once eval'd): accept identifiers only
        [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue

        # Never export what changes how programs load or shells start: root
        # processes (upgrade helper, operator sudo commands) source this file
        # (bd Audiobook-Manager-ur75.7).
        case "$key" in
            LD_* | BASH_ENV | ENV | BASH_FUNC_* | BASHOPTS | SHELLOPTS | PROMPT_COMMAND | PS4 | IFS | CDPATH | GLOBIGNORE | PATH | HOME | SHELL | PYTHON* | PERL5* | PERLLIB | RUBYOPT | RUBYLIB | NODE_OPTIONS | NODE_PATH | GCONV_PATH | HOSTALIASES | LOCPATH | MALLOC_* | GLIBC_TUNABLES | TMPDIR)
                _ab_from_profile || echo "audiobook-config: ignoring ${key} in ${config_file}: not a setting this library exports" >&2
                continue
                ;;
        esac

        # Leading tilde means the invoking user's home
        # shellcheck disable=SC2088  # matching the literal text '~/', not expanding it
        if [[ "$value" == '~' || "$value" == '~/'* ]]; then
            value="${HOME:-}${value:1}"
        fi

        # Only set if not already set in environment. The value is stored
        # LITERALLY: ${VAR} references are expanded once, after every source
        # and default is in place (_ab_expand_config_paths below), with cycle
        # and undefined-variable detection. Nothing is eval'd.
        current_val="${!key:-}"
        if [[ -z "$current_val" ]]; then
            export "$key=$value"
        fi
    done <"$config_file"
}

# -----------------------------------------------------------------------------
# Reference expansion: ${NAME} / $NAME inside path settings
# -----------------------------------------------------------------------------
# systemd's EnvironmentFile= does NOT expand ${...}: a service started with
# `AUDIOBOOKS_LIBRARY=${AUDIOBOOKS_DATA}/Library` receives that literal text,
# which a WorkingDirectory-relative process then resolves as a relative path
# (this created /opt/audiobooks/${AUDIOBOOKS_DATA}/Library). Sourcing the conf
# with bash cannot help when the variable is already set literally in the
# environment, so every path setting is expanded here regardless of its origin.
_AB_PATH_VARS=(
    AUDIOBOOKS_HOME AUDIOBOOKS_DATA AUDIOBOOKS_LIBRARY AUDIOBOOKS_SOURCES
    AUDIOBOOKS_SUPPLEMENTS AUDIOBOOKS_LOGS AUDIOBOOKS_DATABASE AUDIOBOOKS_COVERS
    AUDIOBOOKS_CERTS AUDIOBOOKS_VENV AUDIOBOOKS_CADDY_DIR AUDIOBOOKS_CONVERTER
    AUDIOBOOKS_STAGING AUDIOBOOKS_WEBM_CACHE AUDIOBOOKS_RUN_DIR AUDIOBOOKS_VAR_DIR
    AUDIOBOOKS_STREAMING_AUDIO_DIR AUDIOBOOKS_STREAMING_SUBTITLES_DIR DATA_DIR
    AUDIOBOOKS_TRIGGERS AUDIOBOOKS_DOWNLOADER_LOCK AUDIOBOOKS_AUDIBLE_VENV
    AUDIOBOOKS_AUDIBLE_CMD AUDIOBOOKS_INDEX AUDIOBOOKS_PROJECT_DIR AUTH_DATABASE
    AUTH_DB_PATH AUTH_KEY_FILE SMTP_PASS_FILE CLOUDFLARE_PURGE_TOKEN_FILE
    AUDIOBOOKS_RUNPOD_API_KEY_FILE AUDIOBOOKS_WHISPER_GPU_TOKEN_FILE
)
_AB_EXPAND_STACK=()
_AB_ERRORS=()

# Expand references in variable $1 in place (recursively, dependency order).
# Returns 1 with a message naming the setting on a cycle or undefined reference.
_ab_resolve_var() {
    local _ab_name="$1" _ab_s _ab_val _ab_out="" _ab_rest _ab_ref
    for _ab_s in "${_AB_EXPAND_STACK[@]}"; do
        if [[ "$_ab_s" == "$_ab_name" ]]; then
            _AB_ERRORS+=("${_AB_EXPAND_STACK[0]}: circular variable reference (${_AB_EXPAND_STACK[*]} -> ${_ab_name})")
            return 1
        fi
    done
    _ab_val="${!_ab_name-}"
    [[ "$_ab_val" == *'$'* ]] || return 0
    _AB_EXPAND_STACK+=("$_ab_name")
    _ab_rest="$_ab_val"
    # shellcheck disable=SC2016  # the regex is deliberately single-quoted
    local _ab_re='^([^$]*)\$(\{([A-Za-z_][A-Za-z0-9_]*)\}|([A-Za-z_][A-Za-z0-9_]*))(.*)$'
    while [[ "$_ab_rest" =~ $_ab_re ]]; do
        _ab_ref="${BASH_REMATCH[3]:-${BASH_REMATCH[4]}}"
        _ab_out+="${BASH_REMATCH[1]}"
        _ab_rest="${BASH_REMATCH[5]}"
        if [[ -z "${!_ab_ref+x}" ]]; then
            _AB_ERRORS+=("${_ab_name} references undefined variable ${_ab_ref} (value: ${_ab_val})")
            return 1
        fi
        _ab_resolve_var "$_ab_ref" || return 1
        _ab_out+="${!_ab_ref}"
    done
    unset "_AB_EXPAND_STACK[$((${#_AB_EXPAND_STACK[@]} - 1))]"
    _AB_EXPAND_STACK=("${_AB_EXPAND_STACK[@]}")
    printf -v "$_ab_name" '%s' "${_ab_out}${_ab_rest}"
    export "${_ab_name?}"
}

# Expand every path setting. A setting that cannot be expanded (undefined
# variable, cycle, or a '$' left over) is UNSET, never left holding the literal
# text -- callers source this file without `set -e` and must not be able to
# carry on with '${...}' as a path. The other settings are still expanded. All
# refusals are reported once, to stderr and to the journal, and the sourcing
# status is 1.
_ab_expand_config_paths() {
    local _ab_v _ab_msg
    _AB_ERRORS=()
    for _ab_v in "${_AB_PATH_VARS[@]}"; do
        _AB_EXPAND_STACK=()
        if ! _ab_resolve_var "$_ab_v"; then
            unset "$_ab_v"
        elif [[ "${!_ab_v-}" == *'$'* ]]; then
            _AB_ERRORS+=("${_ab_v}='${!_ab_v}' still contains '\$' after reference expansion; either a reference could not be expanded or the path holds a literal '\$' (no escape syntax: rename the directory)")
            unset "$_ab_v"
        fi
    done
    [[ "${#_AB_ERRORS[@]}" -eq 0 ]] && return 0
    for _ab_msg in "${_AB_ERRORS[@]}"; do
        echo "audiobook-config: refusing path setting: ${_ab_msg}" >&2
        command -v logger >/dev/null 2>&1 &&
            logger -t audiobook-config -p daemon.err -- "refusing path setting: ${_ab_msg}" 2>/dev/null
    done
    return 1
}

# -----------------------------------------------------------------------------
# Detect AUDIOBOOKS_HOME if not set
# -----------------------------------------------------------------------------
if [[ -z "${AUDIOBOOKS_HOME:-}" ]]; then
    # Try to detect from this script's location
    # Use BASH_SOURCE to find this script's directory
    if [[ -n "${BASH_SOURCE[0]:-}" ]]; then
        _script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    elif [[ -n "${0:-}" ]]; then
        _script_dir="$(cd "$(dirname "$0")" && pwd)"
    fi
    if [[ -n "${_script_dir:-}" ]]; then
        # System install: /usr/local/lib/audiobooks/audiobook-config.sh is a
        # shared config loader, NOT inside the application tree. The actual
        # app lives at /opt/audiobooks (or wherever AUDIOBOOKS_HOME was set
        # at install time). Fall through to the hardcoded default below.
        if [[ "$_script_dir" == "/usr/local/lib/audiobooks" ]]; then
            : # leave AUDIOBOOKS_HOME unset so the default at line ~105 applies
        # Project working tree: lib/ is inside the project; HOME = parent dir
        elif [[ "$(basename "$_script_dir")" == "lib" ]]; then
            AUDIOBOOKS_HOME="$(dirname "$_script_dir")"
        else
            AUDIOBOOKS_HOME="$_script_dir"
        fi
        [[ -n "${AUDIOBOOKS_HOME:-}" ]] && export AUDIOBOOKS_HOME
        unset _script_dir
    fi
fi

# -----------------------------------------------------------------------------
# Load configuration files
# -----------------------------------------------------------------------------

# System config first
_load_config_file "/etc/audiobooks/audiobooks.conf"

# User config second (overrides system)
# HOME may be unset in system-context systemd services; guard against set -u.
# If HOME is empty, _load_config_file returns 0 on missing path — harmless.
_load_config_file "${HOME:-}/.config/audiobooks/audiobooks.conf"

# Legacy config.env in project root (for backwards compatibility)
[[ -n "${AUDIOBOOKS_HOME:-}" ]] && _load_config_file "${AUDIOBOOKS_HOME}/config.env"

# -----------------------------------------------------------------------------
# Set defaults for any unset variables
# -----------------------------------------------------------------------------

# Core data directory
: "${AUDIOBOOKS_DATA:=/srv/audiobooks}"

# Data subdirectories
: "${AUDIOBOOKS_LIBRARY:=${AUDIOBOOKS_DATA}/Library}"
: "${AUDIOBOOKS_SOURCES:=${AUDIOBOOKS_DATA}/Sources}"
: "${AUDIOBOOKS_SUPPLEMENTS:=${AUDIOBOOKS_DATA}/Supplements}"
: "${AUDIOBOOKS_LOGS:=${AUDIOBOOKS_DATA}/logs}"

# Application directories — CANONICAL DEFAULTS
#
# These MUST match library/config.py exactly. Any drift between the bash-side
# defaults here and the Python-side defaults causes split-brain bugs where
# bash-sourced scripts (upgrade.sh, systemd EnvironmentFile reads) and the
# Python app compute different paths for the same key. See
# docs/INSTALLER-ARCHITECTURE.md for the full rationale.
#
# AUDIOBOOKS_HOME defaults to /opt/audiobooks for system installs; user
# installs override it to ~/.local/share/audiobooks before sourcing this file.
: "${AUDIOBOOKS_HOME:=/opt/audiobooks}"
: "${AUDIOBOOKS_VAR_DIR:=/var/lib/audiobooks}" # Persistent state data; the database and covers live under it
: "${AUDIOBOOKS_DATABASE:=${AUDIOBOOKS_VAR_DIR}/db/audiobooks.db}"
: "${AUDIOBOOKS_COVERS:=${AUDIOBOOKS_VAR_DIR}/covers}"
: "${AUDIOBOOKS_CERTS:=${AUDIOBOOKS_HOME}/library/certs}"
: "${AUDIOBOOKS_VENV:=${AUDIOBOOKS_HOME}/library/venv}"
: "${AUDIOBOOKS_CADDY_DIR:=/etc/caddy}" # Caddy static dir (maintenance.html, upgrade-status.json)
: "${AUDIOBOOKS_CONVERTER:=${AUDIOBOOKS_HOME}/converter/AAXtoMP3}"

# Conversion settings
: "${AUDIOBOOKS_STAGING:=/tmp/audiobook-staging}" # tmpfs staging directory
: "${AUDIOBOOKS_PARALLEL_JOBS:=12}"               # Number of parallel conversions
: "${AUDIOBOOKS_SCAN_INTERVAL:=300}"              # Seconds between scans when idle
: "${AUDIOBOOKS_TMPFS_THRESHOLD:=85}"             # Pause if tmpfs exceeds this %
: "${AUDIOBOOKS_OPUS_LEVEL:=10}"                  # Opus compression level (0-10)
: "${AUDIOBOOKS_DOWNLOAD_DELAY:=30}"              # Seconds between downloads
: "${AUDIOBOOKS_DOWNLOAD_RETRY_PER_DAY:=10}"      # Books refused earlier that are retried per day
: "${AUDIOBOOKS_DOWNLOAD_EXCLUDE:=${AUDIOBOOKS_VAR_DIR}/audiobook-download-exclude.txt}" # ASINs never downloaded
: "${AUDIOBOOKS_BROWSER_PROFILE:=}"                # Signed-in browser profile books are downloaded with; empty = off
: "${AUDIOBOOKS_BROWSER_RETRY_WAIT:=600}"          # Seconds before a sign-in page is tried again
: "${AUDIOBOOKS_BROWSER_CHROMIUM:=/usr/bin/chromium}" # Chromium the downloader drives

# WebM cache directory
: "${AUDIOBOOKS_WEBM_CACHE:=${AUDIOBOOKS_DATA}/.webm-cache}"

# Runtime directories
: "${AUDIOBOOKS_RUN_DIR:=${AUDIOBOOKS_VAR_DIR}/.run}" # Runtime data (locks, temp) - NOT /run due to ProtectSystem=strict

# Streaming translation audio buffer — per-segment opus files staged for the
# streaming pipeline. Short-lived (tens of seconds to a few minutes per book),
# but needs a stable path across service restarts. Default lives under
# AUDIOBOOKS_VAR_DIR so it picks up the same ownership and backup policy as
# other persistent state. MUST stay in sync with library/config.py.
: "${AUDIOBOOKS_STREAMING_AUDIO_DIR:=${AUDIOBOOKS_VAR_DIR}/streaming-audio}"

# Streaming translation subtitles cache — consolidated per-chapter VTT files
# produced by the streaming pipeline (rolled up from per-segment vtt_content
# in the streaming_segments table). MUST be writable at runtime, so it lives
# under AUDIOBOOKS_VAR_DIR rather than the read-only install tree at
# /opt/audiobooks/library. MUST stay in sync with library/config.py.
: "${AUDIOBOOKS_STREAMING_SUBTITLES_DIR:=${AUDIOBOOKS_VAR_DIR}/streaming-subtitles}"

# Data directory for scan results and intermediate files
: "${DATA_DIR:=${AUDIOBOOKS_VAR_DIR}/data}"
: "${AUDIOBOOKS_TRIGGERS:=/tmp/audiobook-triggers}" # Trigger files for service coordination
: "${AUDIOBOOKS_DOWNLOADER_LOCK:=/tmp/audiobook-downloader.lock}"

# External tools — audible-cli has its own venv to avoid httpx version conflicts
: "${AUDIOBOOKS_AUDIBLE_VENV:=${AUDIOBOOKS_VAR_DIR}/audible-venv}"
: "${AUDIOBOOKS_AUDIBLE_CMD:=${AUDIOBOOKS_AUDIBLE_VENV}/bin/audible}"

# Cloudflare CDN cache purge (API endpoint and upgrade.sh). Off while empty; the
# token is CLOUDFLARE_PURGE_TOKEN or CLOUDFLARE_PURGE_TOKEN_FILE (audiobooks.conf).
: "${CF_ZONE_ID:=}" # Set in /etc/audiobooks/audiobooks.conf or environment

# Localization / i18n
: "${AUDIOBOOKS_DEFAULT_LOCALE:=en}"
: "${AUDIOBOOKS_SUPPORTED_LOCALES:=en,zh-Hans}"

# Scheduled translation drain (scripts/translation-drain.sh, run by
# audiobook-translation-drain.timer — ships disabled). Each run that finds
# pending translation_queue rows rents a Vast.ai GPU node and destroys it.
: "${AUDIOBOOKS_DRAIN_BUDGET_USD:=25}"             # spend cap per run (gpu-budget-guard.sh --cap)
: "${AUDIOBOOKS_DRAIN_MONTHLY_BUDGET_USD:=100}"    # ceiling per calendar month, local time
: "${AUDIOBOOKS_DRAIN_MIN_RUN_USD:=1}"             # do not rent when less than this is left
: "${AUDIOBOOKS_DRAIN_MAX_MINUTES:=240}"           # wall-clock limit, GPU subtitle batch
: "${AUDIOBOOKS_DRAIN_NARRATION_MAX_MINUTES:=120}" # wall-clock limit, host narration pass
: "${AUDIOBOOKS_DRAIN_BOOTSTRAP_TIMEOUT:=1800}"    # seconds to wait for vLLM + whisper to answer
# AUDIOBOOKS_DRAIN_LABEL: no default here — the drain and reaper derive
# abm-drain-<short hostname> (localization.drain_limits) and refuse any label
# not of that form, so two hosts sharing one Vast account never police each
# other's nodes.
: "${AUDIOBOOKS_DRAIN_MAX_ATTEMPTS:=3}"           # consecutive failed runs before a book is quarantined
: "${AUDIOBOOKS_DRAIN_MAX_SUSPECT:=3}"            # runs losing the node with the same book in flight before quarantine
: "${AUDIOBOOKS_DRAIN_REAPER_MARGIN_MINUTES:=30}" # reaper: slack past the drain's longest legitimate run
: "${AUDIOBOOKS_DRAIN_LOCK:=${AUDIOBOOKS_RUN_DIR}/translation-drain.lock}"
# Token for the API's local maintenance door; written by the API at every
# start (0400), read by audiobook-maintenance. MUST match library/config.py.
: "${AUDIOBOOKS_MAINTENANCE_TOKEN_FILE:=${AUDIOBOOKS_RUN_DIR}/maintenance-token}"
: "${AUDIOBOOKS_DRAIN_LEDGER:=${AUDIOBOOKS_VAR_DIR}/translation-drain/spend-ledger.tsv}"

# Server settings
: "${AUDIOBOOKS_API_PORT:=5001}"
: "${AUDIOBOOKS_WEB_PORT:=8443}"           # HTTPS port (changed from 8090)
: "${AUDIOBOOKS_HTTP_REDIRECT_PORT:=8080}" # HTTP to HTTPS redirect port
: "${AUDIOBOOKS_BIND_ADDRESS:=0.0.0.0}"
: "${AUDIOBOOKS_HTTPS_ENABLED:=true}"
: "${AUDIOBOOKS_HTTP_REDIRECT_ENABLED:=true}" # Enable HTTP to HTTPS redirect
# AUDIOBOOKS_USE_WAITRESS removed in v7.2 — migrated to Gunicorn+gevent

# Expand ${VAR} references in path settings (systemd delivers them literally);
# refuse to continue if any path would still hold an unexpanded reference.
_ab_config_rc=0
_ab_expand_config_paths || _ab_config_rc=1

# Export all variables
export AUDIOBOOKS_DATA AUDIOBOOKS_LIBRARY AUDIOBOOKS_SOURCES AUDIOBOOKS_SUPPLEMENTS
export AUDIOBOOKS_HOME AUDIOBOOKS_DATABASE AUDIOBOOKS_COVERS AUDIOBOOKS_CERTS
export AUDIOBOOKS_LOGS AUDIOBOOKS_VENV AUDIOBOOKS_CONVERTER AUDIOBOOKS_CADDY_DIR
export AUDIOBOOKS_STAGING AUDIOBOOKS_PARALLEL_JOBS AUDIOBOOKS_SCAN_INTERVAL
export AUDIOBOOKS_TMPFS_THRESHOLD AUDIOBOOKS_OPUS_LEVEL AUDIOBOOKS_DOWNLOAD_DELAY AUDIOBOOKS_DOWNLOAD_RETRY_PER_DAY
export AUDIOBOOKS_DOWNLOAD_EXCLUDE
export AUDIOBOOKS_BROWSER_PROFILE AUDIOBOOKS_BROWSER_CHROMIUM AUDIOBOOKS_BROWSER_RETRY_WAIT
export AUDIOBOOKS_WEBM_CACHE DATA_DIR
export AUDIOBOOKS_RUN_DIR AUDIOBOOKS_VAR_DIR AUDIOBOOKS_TRIGGERS AUDIOBOOKS_DOWNLOADER_LOCK
export AUDIOBOOKS_DRAIN_BUDGET_USD AUDIOBOOKS_DRAIN_MONTHLY_BUDGET_USD AUDIOBOOKS_DRAIN_MIN_RUN_USD
export AUDIOBOOKS_DRAIN_MAX_MINUTES AUDIOBOOKS_DRAIN_NARRATION_MAX_MINUTES AUDIOBOOKS_DRAIN_BOOTSTRAP_TIMEOUT
export AUDIOBOOKS_DRAIN_MAX_ATTEMPTS AUDIOBOOKS_DRAIN_MAX_SUSPECT AUDIOBOOKS_DRAIN_REAPER_MARGIN_MINUTES AUDIOBOOKS_DRAIN_LOCK AUDIOBOOKS_DRAIN_LEDGER
export AUDIOBOOKS_STREAMING_AUDIO_DIR AUDIOBOOKS_STREAMING_SUBTITLES_DIR
export AUDIOBOOKS_AUDIBLE_VENV AUDIOBOOKS_AUDIBLE_CMD
export CF_ZONE_ID AUDIOBOOKS_PROJECT_DIR
export AUDIOBOOKS_DEFAULT_LOCALE AUDIOBOOKS_SUPPORTED_LOCALES
export AUDIOBOOKS_MAINTENANCE_TOKEN_FILE
export AUDIOBOOKS_API_PORT AUDIOBOOKS_WEB_PORT AUDIOBOOKS_HTTP_REDIRECT_PORT AUDIOBOOKS_BIND_ADDRESS AUDIOBOOKS_HTTPS_ENABLED AUDIOBOOKS_HTTP_REDIRECT_ENABLED

# -----------------------------------------------------------------------------
# Legacy variable mapping (for backwards compatibility)
# -----------------------------------------------------------------------------
# Map old variable names to new ones
export PROJECT_DIR="${AUDIOBOOKS_HOME:-}"
export AUDIOBOOK_DIR="${AUDIOBOOKS_LIBRARY:-}"
export DATABASE_PATH="${AUDIOBOOKS_DATABASE:-}"
export COVER_DIR="${AUDIOBOOKS_COVERS:-}"
export SOURCES_DIR="${AUDIOBOOKS_SOURCES:-}"
export SUPPLEMENTS_DIR="${AUDIOBOOKS_SUPPLEMENTS:-}"
export API_PORT="${AUDIOBOOKS_API_PORT:-}"
export WEB_PORT="${AUDIOBOOKS_WEB_PORT:-}"

# -----------------------------------------------------------------------------
# Helper functions
# -----------------------------------------------------------------------------

# Print current configuration
audiobooks_print_config() {
    echo "Audiobook Library Configuration"
    echo "================================"
    echo "AUDIOBOOKS_HOME:        ${AUDIOBOOKS_HOME:-<not set>}"
    echo "AUDIOBOOKS_DATA:        ${AUDIOBOOKS_DATA}"
    echo "AUDIOBOOKS_LIBRARY:     ${AUDIOBOOKS_LIBRARY}"
    echo "AUDIOBOOKS_SOURCES:     ${AUDIOBOOKS_SOURCES}"
    echo "AUDIOBOOKS_SUPPLEMENTS: ${AUDIOBOOKS_SUPPLEMENTS}"
    echo "AUDIOBOOKS_DATABASE:    ${AUDIOBOOKS_DATABASE}"
    echo "AUDIOBOOKS_COVERS:      ${AUDIOBOOKS_COVERS}"
    echo "AUDIOBOOKS_CERTS:       ${AUDIOBOOKS_CERTS}"
    echo "AUDIOBOOKS_LOGS:        ${AUDIOBOOKS_LOGS}"
    echo "AUDIOBOOKS_VENV:        ${AUDIOBOOKS_VENV}"
    echo "AUDIOBOOKS_AUDIBLE_VENV: ${AUDIOBOOKS_AUDIBLE_VENV}"
    echo "AUDIOBOOKS_STREAMING_AUDIO_DIR:     ${AUDIOBOOKS_STREAMING_AUDIO_DIR}"
    echo "AUDIOBOOKS_STREAMING_SUBTITLES_DIR: ${AUDIOBOOKS_STREAMING_SUBTITLES_DIR}"
    echo "AUDIOBOOKS_CONVERTER:   ${AUDIOBOOKS_CONVERTER}"
    echo "AUDIOBOOKS_API_PORT:    ${AUDIOBOOKS_API_PORT}"
    echo "AUDIOBOOKS_WEB_PORT:    ${AUDIOBOOKS_WEB_PORT} (HTTPS)"
    echo "AUDIOBOOKS_HTTP_REDIRECT_PORT: ${AUDIOBOOKS_HTTP_REDIRECT_PORT}"
    echo "AUDIOBOOKS_BIND_ADDRESS: ${AUDIOBOOKS_BIND_ADDRESS}"
    echo "AUDIOBOOKS_HTTPS_ENABLED: ${AUDIOBOOKS_HTTPS_ENABLED}"
    echo "WSGI_SERVER:              Gunicorn+geventwebsocket"
    echo "================================"
}

# Verify required directories exist
audiobooks_check_dirs() {
    local missing=0
    local dirs=(
        "$AUDIOBOOKS_LIBRARY"
        "$AUDIOBOOKS_SOURCES"
        "$(dirname "$AUDIOBOOKS_DATABASE")"
    )

    for dir in "${dirs[@]}"; do
        if [[ ! -d "$dir" ]]; then
            echo "Warning: Directory does not exist: $dir" >&2
            ((missing++))
        fi
    done

    return $missing
}

# Normalize ownership and permissions on a system installation tree.
# MUST be called unconditionally at the end of install.sh and upgrade.sh for
# system installs (/opt/audiobooks). Previous deployments occasionally left
# files owned by the wrong user (e.g. <deploy-user>:<deploy-user> with dir mode 700), which
# broke the audiobook-proxy service (static files unreadable -> 404).
#
# Usage: audiobooks_normalize_permissions <target_dir>
# Returns 0 on success, nonzero on error. Requires root (caller must invoke
# this under sudo or the function will attempt `sudo` internally if available).
audiobooks_normalize_permissions() {
    local target="${1:-}"
    if [[ -z "$target" || ! -d "$target" ]]; then
        echo "audiobooks_normalize_permissions: target dir missing: $target" >&2
        return 1
    fi

    local owner="audiobooks:audiobooks"
    local sudo_cmd=""
    if [[ "$(id -u)" -ne 0 ]]; then
        if command -v sudo >/dev/null 2>&1; then
            sudo_cmd="sudo"
        else
            echo "audiobooks_normalize_permissions: not root and sudo unavailable" >&2
            return 1
        fi
    fi

    # 1) Ownership: every file and directory must be audiobooks:audiobooks
    $sudo_cmd chown -R "$owner" "$target"

    # 2) Directories: 755 (service user MUST be able to traverse/list)
    $sudo_cmd find "$target" -type d -exec chmod 755 {} +

    # 3) Regular files: 644 default (readable by all)
    $sudo_cmd find "$target" -type f -exec chmod 644 {} +

    # 4) Shell scripts and python entry scripts: 755
    $sudo_cmd find "$target" -type f \( -name "*.sh" -o -name "launch*.sh" \) -exec chmod 755 {} +

    # 4b) Extension-less shebang scripts under scripts/ and library/**/scripts
    # (e.g. /opt/audiobooks/scripts/audiobook-api). These are the canonical
    # targets of /usr/local/bin/audiobook-* symlinks and MUST be executable
    # or the symlinks break and reconcile-filesystem reports "missing wrapper".
    if [[ -d "$target/scripts" ]]; then
        while IFS= read -r -d '' _f; do
            if $sudo_cmd head -c 2 "$_f" 2>/dev/null | grep -q '^#!'; then
                $sudo_cmd chmod 755 "$_f"
            fi
        done < <($sudo_cmd find "$target/scripts" -maxdepth 2 -type f -print0)
    fi

    # 5) Preserve venv executable bits (venv/bin/* must remain executable)
    if [[ -d "$target/library/venv/bin" ]]; then
        $sudo_cmd find "$target/library/venv/bin" -type f -exec chmod 755 {} +
    fi
    if [[ -d "$target/library/audible-venv/bin" ]]; then
        $sudo_cmd find "$target/library/audible-venv/bin" -type f -exec chmod 755 {} +
    fi

    # 6) Sensitive files (tighter than 644)
    local cert_dir="${AUDIOBOOKS_CERTS:-/etc/audiobooks/certs}"
    if [[ -f "$cert_dir/server.key" ]]; then
        $sudo_cmd chmod 640 "$cert_dir/server.key"
        $sudo_cmd chown "$owner" "$cert_dir/server.key"
    fi
    local var_dir="${AUDIOBOOKS_VAR_DIR:-/var/lib/audiobooks}"
    if [[ -f "$var_dir/auth.key" ]]; then
        $sudo_cmd chmod 600 "$var_dir/auth.key"
        $sudo_cmd chown "$owner" "$var_dir/auth.key"
    fi
    if [[ -f "$var_dir/auth.db" ]]; then
        $sudo_cmd chmod 640 "$var_dir/auth.db"
        $sudo_cmd chown "$owner" "$var_dir/auth.db"
    fi

    return 0
}

# Get Python interpreter from venv
audiobooks_python() {
    if [[ -x "${AUDIOBOOKS_VENV}/bin/python" ]]; then
        echo "${AUDIOBOOKS_VENV}/bin/python"
    elif [[ -x "${AUDIOBOOKS_VENV}/bin/python3" ]]; then
        echo "${AUDIOBOOKS_VENV}/bin/python3"
    else
        echo "python3"
    fi
}

# ─── User gate ───────────────────────────────────────────────────────────────
# Every script that reads/writes the audiobook DB, reads the operator config,
# or invokes worker subprocesses MUST run as the audiobooks service account.
# Failing fast with a clear usage message is strictly better than spawning
# doomed workers or, worse, having them silently succeed on unintended state.
#
# The DB is 0640 audiobooks:audiobooks by design — running as root or as an
# interactive user (even one with group membership) bypasses the permission
# model that the systemd units depend on.

require_audiobooks_user() {
    # Bypass for pytest / sandboxes — production scripts never set this.
    if [[ "${AUDIOBOOKS_SKIP_USER_GATE:-}" == "1" ]]; then
        return 0
    fi
    local current
    current="$(id -un)"
    if [[ "$current" != "audiobooks" ]]; then
        local script_name
        script_name="$(basename "${BASH_SOURCE[1]:-$0}")"
        cat >&2 <<EOF
error: $script_name must run as the audiobooks user.

  current:  $current (uid $(id -u))
  required: audiobooks

Re-invoke with:

  sudo -u audiobooks $script_name $*

(The audiobook database and /etc/audiobooks/audiobooks.conf are owned
audiobooks:audiobooks by design. Running as anyone else bypasses the
permission model the systemd units rely on.)
EOF
        exit 1
    fi
}

# Run if executed directly (for testing), not when sourced
_sourced=false
[[ "${BASH_SOURCE[0]:-}" != "$0" ]] && _sourced=true
if [[ "$_sourced" == false ]]; then
    audiobooks_print_config
fi
unset _sourced
# A refused path setting was unset above; make the sourcing status say so.
_ab_rc=$_ab_config_rc
unset _ab_config_rc
# shellcheck disable=SC2317  # exit is the fallback when executed rather than sourced
return "$_ab_rc" 2>/dev/null || exit "$_ab_rc"
