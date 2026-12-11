#!/bin/bash
# smoke_probe.sh — Post-upgrade/post-install functional smoke probe
#
# This is the HARD GATE that upgrade.sh and install.sh call before printing
# "Successfully upgraded" / "Installation complete". It actually exercises
# the running system instead of trusting that rsync + systemctl enable was
# enough.
#
# Why this exists:
#   The v8.3.7.1 prod upgrade printed "Successfully upgraded to version
#   8.3.7.1" while the streaming worker was in start-limit-hit state and
#   two DB columns were missing. No probe, no knowledge. A passing file
#   copy is NOT proof that the thing works — only running the thing and
#   seeing it work is proof.
#
# What this probes:
#   1. Every required systemd service unit is `active` (not just enabled).
#   2. The API responds to /api/system/health with 200.
#   3. The API returns the version we just installed (not a cached value).
#   4. The DB has every REQUIRED_DB_COLUMNS entry from release-requirements.sh.
#   5. Whichever STT provider(s) the operator configured — RunPod,
#      local whisper-gpu — each configured endpoint's /health responds with a
#      non-error payload (workers may be idle; we don't wake them, just verify
#      the endpoint is reachable and auth succeeds). No configured provider is
#      an INFO, not a failure — non-streaming paths still work.
#   6. The stream-translate worker, if enabled, is not in a crash loop —
#      systemctl show NRestarts and compare to a reasonable threshold.
#
# What this does NOT do:
#   - Submit a real inference job (cost, latency).
#   - Download audiobook data.
#   - Reset DB state.
# It is purely observational and safe to run on any live system.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/release-requirements.sh"

# Color codes (fall back when run standalone).
_red="${RED:-\033[0;31m}"
_yellow="${YELLOW:-\033[1;33m}"
_green="${GREEN:-\033[0;32m}"
_blue="${BLUE:-\033[0;34m}"
_nc="${NC:-\033[0m}"

_smoke_fail=0
_smoke_warn=0

_fail() {
    echo -e "  ${_red}✗ $1${_nc}"
    _smoke_fail=$((_smoke_fail + 1))
}
_warn() {
    echo -e "  ${_yellow}⚠ $1${_nc}"
    _smoke_warn=$((_smoke_warn + 1))
}
_pass() {
    echo -e "  ${_green}✓ $1${_nc}"
}

# ─── Probe 1: systemd service activity ──────────────────────────────────────
_probe_systemd() {
    echo -e "${_blue}Probing systemd services...${_nc}"
    local use_sudo=""
    if ! systemctl is-active audiobook.target &>/dev/null; then
        # Need sudo for is-active? No — is-active works without sudo. But
        # some distros gate status on sudo; try both.
        if sudo -n systemctl is-active audiobook.target &>/dev/null; then
            use_sudo="sudo -n"
        fi
    fi

    # Services that are INTENTIONALLY inactive between runs. These are
    # triggered by timers (downloader, enrichment) or lifecycle paths
    # (shutdown-saver runs on stop; upgrade-helper runs on path-unit
    # activation). "inactive" is the healthy steady state for these.
    local -A _expected_inactive
    _expected_inactive=(
        [audiobook-downloader.service]=1
        [audiobook-enrichment.service]=1
        [audiobook-shutdown-saver.service]=1
        [audiobook-upgrade-helper.service]=1
    )

    # Services that CANNOT be healthy without OPTIONAL, operator-supplied
    # credentials. On a credential-less test/QA VM (data-isolation policy,
    # testing.md) the Audible-backed downloader/enrichment units ALWAYS land in
    # `failed` because their config.toml is absent by design and the timer keeps
    # firing them. A `failed` state here is a real failure ONLY when the
    # credential IS present and the unit still died — otherwise it's the
    # expected "feature not configured" state and must not abort an otherwise-
    # healthy deploy. Core services (api, proxy, redirect, …) are never in this
    # set, so their failures always abort.
    local _var_dir="${AUDIOBOOKS_VAR_DIR:-/var/lib/audiobooks}"
    local -A _optional_credential_gated
    _optional_credential_gated=(
        [audiobook-downloader.service]="${_var_dir}/.audible/config.toml"
        [audiobook-enrichment.service]="${_var_dir}/.audible/config.toml"
    )

    # A credential file counts as present if it is readable directly or via
    # sudo -n (the file is often 0600 audiobooks:audiobooks and the probe may
    # run unprivileged). Absent ⇒ the gated unit's failure is expected.
    _cred_present() {
        local f="$1"
        [[ -f "$f" ]] && return 0
        sudo -n test -f "$f" 2>/dev/null && return 0
        return 1
    }

    for unit in "${REQUIRED_SYSTEMD_UNITS[@]}"; do
        # Only probe `.service` units for is-active — targets/timers/paths
        # have different activity semantics.
        if [[ "$unit" != *.service ]]; then
            continue
        fi
        # is-active can emit multiple lines if multiple units match, and some
        # systemd versions duplicate the line. Pin to the first token only —
        # anything past the first whitespace or newline is discarded so the
        # case statement below can match cleanly.
        local state_raw
        state_raw=$($use_sudo systemctl is-active "$unit" 2>/dev/null || echo "inactive")
        local state
        state=$(echo "$state_raw" | head -1 | awk '{print $1}')
        [[ -z "$state" ]] && state="inactive"
        case "$state" in
            active)
                _pass "$unit: $state"
                ;;
            activating)
                _warn "$unit: $state (still starting — may be init-scanning)"
                ;;
            failed)
                local _cred_file="${_optional_credential_gated[$unit]:-}"
                if [[ -n "$_cred_file" ]] && ! _cred_present "$_cred_file"; then
                    _warn "$unit: failed (optional — credential $_cred_file absent; feature not configured)"
                else
                    _fail "$unit: $state"
                fi
                ;;
            inactive)
                if [[ -n "${_expected_inactive[$unit]:-}" ]]; then
                    _pass "$unit: inactive (expected — timer/path-triggered)"
                else
                    # For non-timer services, inactive is concerning — but
                    # check if this was a oneshot that exited cleanly.
                    local exit_status
                    exit_status=$($use_sudo systemctl show "$unit" --property=ExecMainStatus --value 2>/dev/null | head -1)
                    if [[ "$exit_status" == "0" ]]; then
                        _pass "$unit: inactive (completed cleanly, oneshot)"
                    else
                        _fail "$unit: $state (ExecMainStatus=$exit_status)"
                    fi
                fi
                ;;
            *)
                _warn "$unit: $state"
                ;;
        esac

        # Crash-loop detection — if NRestarts > 3, the unit is struggling.
        local restarts
        restarts=$($use_sudo systemctl show "$unit" --property=NRestarts --value 2>/dev/null | head -1)
        if [[ -n "$restarts" ]] && [[ "$restarts" =~ ^[0-9]+$ ]] && [[ "$restarts" -gt 3 ]]; then
            _fail "$unit: excessive restarts ($restarts) — check journalctl -u $unit"
        fi
    done
}

# ─── Probe 2: API reachability + version ────────────────────────────────────
_probe_api() {
    echo -e "${_blue}Probing API...${_nc}"
    local api_port="${API_PORT:-5001}"
    local api_base="http://127.0.0.1:${api_port}"
    local expected_version="${EXPECTED_VERSION:-}"

    # Health endpoint. Services were usually started moments ago, so wait up
    # to SMOKE_HEALTH_WAIT_SECS (default 60) for the API to answer before
    # calling it unreachable (bd Audiobook-Manager-b0my.2).
    local health_body="" wait_secs="${SMOKE_HEALTH_WAIT_SECS:-60}" deadline
    [[ "$wait_secs" =~ ^[0-9]+$ ]] || wait_secs=60
    deadline=$((SECONDS + wait_secs))
    until health_body=$(curl -s --max-time 5 "${api_base}/api/system/health" 2>/dev/null); do
        if ((SECONDS >= deadline)); then
            _fail "API health endpoint unreachable at ${api_base}/api/system/health (waited ${wait_secs}s)"
            return
        fi
        sleep 1
    done
    if ! grep -q '"status"\s*:\s*"ok"' <<<"$health_body"; then
        _fail "API health returned non-ok: $health_body"
    else
        _pass "API health: ok"
    fi

    # Version endpoint
    if [[ -n "$expected_version" ]]; then
        local version_body
        version_body=$(curl -s --max-time 5 "${api_base}/api/system/version" 2>/dev/null)
        local got_version
        got_version=$(echo "$version_body" | grep -oP '"version"\s*:\s*"\K[^"]+' | head -1)
        if [[ "$got_version" == "$expected_version" ]]; then
            _pass "API version: $got_version (matches expected)"
        else
            _fail "API version mismatch: expected '$expected_version', got '$got_version'"
        fi
    fi
}

# ─── Probe 3: DB schema ──────────────────────────────────────────────────────
_probe_db_schema() {
    echo -e "${_blue}Probing database schema...${_nc}"
    local db_path="${DB_PATH:-${AUDIOBOOKS_VAR_DIR:-/var/lib/audiobooks}/db/audiobooks.db}"
    local use_sudo="${USE_SUDO:-}"

    if [[ ! -f "$db_path" ]]; then
        _warn "DB not found at $db_path — skipping schema probe"
        return
    fi

    local _sqlite_cmd="sqlite3"
    if [[ -n "$use_sudo" ]]; then
        _sqlite_cmd="sudo -u audiobooks sqlite3"
    fi

    # Flush WAL before probing — a freshly-migrated DB may still have pending
    # writes in -wal/-shm. Probing PRAGMA table_info on the main file before
    # checkpoint can miss columns added by the migration. TRUNCATE forces the
    # WAL into the main file and resets the WAL log. Failure is non-fatal
    # (read-only DB, no WAL, etc.) — we just degrade gracefully.
    $_sqlite_cmd "$db_path" "PRAGMA wal_checkpoint(TRUNCATE);" >/dev/null 2>&1 || true

    # Each query waits SQLITE_BUSY_TIMEOUT_MS for a lock, and a query that
    # errors fails the probe as "could not be read", never as a missing column
    # (bd Audiobook-Manager-b0my.2: a locked database read as missing columns).
    local _busy_ms="${SQLITE_BUSY_TIMEOUT_MS:-15000}" _out
    [[ "$_busy_ms" =~ ^[0-9]+$ ]] || _busy_ms=15000
    for entry in "${REQUIRED_DB_COLUMNS[@]}"; do
        local table="${entry%%.*}"
        local column="${entry##*.}"
        if ! _out=$($_sqlite_cmd -cmd ".timeout ${_busy_ms}" "$db_path" "PRAGMA table_info(${table});" 2>&1); then
            _fail "DB could not be read at ${db_path}: ${_out%%$'\n'*}"
            return
        fi
        # Trim whitespace from awk output to defend against version-dependent
        # PRAGMA formatting variations; grep -F -x for exact-string match.
        if grep -Fxq "$column" < <(awk -F'|' '{gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2}' <<<"$_out"); then
            _pass "DB column: $entry"
        else
            _fail "DB column missing: $entry (data-migration did not apply)"
        fi
    done

    # Whole-table invariants (e.g. sampler_jobs for v8.3.8). Missing/empty
    # array means skip this block entirely — backward compatible with envs
    # running an older release-requirements.sh.
    if declare -p REQUIRED_DB_TABLES >/dev/null 2>&1 \
        && [[ ${#REQUIRED_DB_TABLES[@]} -gt 0 ]]; then
        for tbl in "${REQUIRED_DB_TABLES[@]}"; do
            if ! _out=$($_sqlite_cmd -cmd ".timeout ${_busy_ms}" "$db_path" \
                "SELECT name FROM sqlite_master WHERE type='table' AND name='${tbl}';" 2>&1); then
                _fail "DB could not be read at ${db_path}: ${_out%%$'\n'*}"
                return
            fi
            if grep -Fxq "$tbl" < <(awk '{gsub(/^[ \t]+|[ \t]+$/, ""); print}' <<<"$_out"); then
                _pass "DB table: $tbl"
            else
                _fail "DB table missing: $tbl (data-migration did not apply)"
            fi
        done
    fi
}

# ─── Probe 4: STT providers (provider-agnostic) ──────────────────────────────
# Discovers STT backends from audiobooks.conf and probes each one's readiness.
# Supported: RunPod serverless (streaming+backlog endpoints) and a local
# whisper-gpu service (host:port).
# If NO provider is configured → INFO "streaming disabled" (not a failure).
# If at least one is reachable → PASS. If all configured are unreachable →
# WARN (feature unavailable); non-streaming paths still work so no hard fail.
_probe_stt_providers() {
    local conf_file="${1:-/etc/audiobooks/audiobooks.conf}"
    if [[ ! -f "$conf_file" ]]; then
        return
    fi

    local _grep_conf=(grep -oP)
    # Extract a config value, stripping surrounding quotes.
    _read_conf_val() {
        local key="$1"
        local val
        val=$("${_grep_conf[@]}" "^${key}=\\K.*" "$conf_file" 2>/dev/null | head -1)
        val="${val%\"}"; val="${val#\"}"
        val="${val%\'}"; val="${val#\'}"
        echo "$val"
    }

    local runpod_api runpod_stream runpod_backlog
    runpod_api=$(_read_conf_val "AUDIOBOOKS_RUNPOD_API_KEY")
    runpod_stream=$(_read_conf_val "AUDIOBOOKS_RUNPOD_STREAMING_WHISPER_ENDPOINT")
    runpod_backlog=$(_read_conf_val "AUDIOBOOKS_RUNPOD_BACKLOG_WHISPER_ENDPOINT")

    local whisper_gpu_host whisper_gpu_port whisper_gpu_url
    whisper_gpu_url=$(_read_conf_val "AUDIOBOOKS_WHISPER_GPU_URL")
    whisper_gpu_host=$(_read_conf_val "AUDIOBOOKS_WHISPER_GPU_HOST")
    whisper_gpu_port=$(_read_conf_val "AUDIOBOOKS_WHISPER_GPU_PORT")
    [[ -z "$whisper_gpu_port" ]] && whisper_gpu_port="8080"

    local configured=0
    local reachable=0

    # — RunPod endpoints —
    _probe_runpod_endpoint() {
        local label="$1" ep_id="$2"
        [[ -z "$ep_id" ]] || [[ -z "$runpod_api" ]] && return 1
        configured=$((configured + 1))
        local response
        response=$(curl -s --max-time 5 \
            -H "Authorization: Bearer ${runpod_api}" \
            "https://api.runpod.ai/v2/${ep_id}/health" 2>/dev/null || echo "")
        if [[ -z "$response" ]]; then
            _warn "RunPod $label endpoint $ep_id: unreachable or timeout"
            return 1
        elif grep -q '"workers"' <<<"$response"; then
            local ready unhealthy
            ready=$(echo "$response" | grep -oP '"ready"\s*:\s*\K[0-9]+' | head -1)
            unhealthy=$(echo "$response" | grep -oP '"unhealthy"\s*:\s*\K[0-9]+' | head -1)
            if [[ -n "$unhealthy" ]] && [[ "$unhealthy" != "0" ]]; then
                _warn "RunPod $label endpoint $ep_id: $unhealthy unhealthy worker(s)"
            elif [[ "$ready" == "0" ]]; then
                _warn "RunPod $label endpoint $ep_id: 0 ready workers (cold-start on first request)"
                reachable=$((reachable + 1))
            else
                _pass "RunPod $label endpoint $ep_id: $ready worker(s) ready"
                reachable=$((reachable + 1))
            fi
            return 0
        else
            _warn "RunPod $label endpoint $ep_id: unexpected response: ${response:0:100}"
            return 1
        fi
    }

    # — Local GPU Whisper service —
    _probe_local_gpu() {
        [[ -z "$whisper_gpu_host" && -z "$whisper_gpu_url" ]] && return 1
        configured=$((configured + 1))
        local url label
        if [[ -n "$whisper_gpu_url" ]]; then
            # URL overrides host/port (mirrors the Python provider). Label is
            # scheme://host[:port] only — never userinfo, path or query.
            url="${whisper_gpu_url%/}/health"
            label=$(printf '%s' "$whisper_gpu_url" | sed -E 's|^([A-Za-z]+://)([^/?#@]*@)?([^/?#]*).*$|\1\3|')
        else
            url="http://${whisper_gpu_host}:${whisper_gpu_port}/health"
            label="${whisper_gpu_host}:${whisper_gpu_port}"
        fi
        local response
        response=$(curl -s --max-time 3 "$url" 2>/dev/null || echo "")
        if [[ -z "$response" ]]; then
            _warn "Local GPU Whisper ${label}: unreachable"
            return 1
        fi
        _pass "Local GPU Whisper ${label}: reachable"
        reachable=$((reachable + 1))
        return 0
    }

    # Check if any provider key is set before printing the section header.
    if [[ -z "$runpod_api$runpod_stream$runpod_backlog$whisper_gpu_host$whisper_gpu_url" ]]; then
        echo -e "${_blue}STT provider probe: no backend configured — streaming translation disabled (this is fine).${_nc}"
        return
    fi

    echo -e "${_blue}Probing STT providers...${_nc}"

    _probe_runpod_endpoint "streaming" "$runpod_stream" || true
    _probe_runpod_endpoint "backlog" "$runpod_backlog" || true
    _probe_local_gpu || true

    if [[ $configured -eq 0 ]]; then
        # Keys partially set (e.g., API key present but no endpoint) — treat as
        # disabled without failing.
        _warn "STT provider keys are partially configured but no endpoint reachable. Streaming translation will not run."
    elif [[ $reachable -eq 0 ]]; then
        _warn "All ${configured} configured STT provider(s) unreachable. Streaming translation unavailable; non-streaming paths unaffected."
    fi
}

# ─── Main entry point ────────────────────────────────────────────────────────

run_smoke_probe() {
    echo ""
    echo -e "${_blue}=== Post-upgrade functional smoke probe ===${_nc}"
    _smoke_fail=0
    _smoke_warn=0

    _probe_systemd
    _probe_api
    _probe_db_schema
    _probe_stt_providers "${1:-/etc/audiobooks/audiobooks.conf}"

    echo ""
    if [[ $_smoke_fail -eq 0 ]] && [[ $_smoke_warn -eq 0 ]]; then
        echo -e "${_green}=== Smoke probe: ALL CHECKS PASSED ===${_nc}"
        return 0
    elif [[ $_smoke_fail -eq 0 ]]; then
        echo -e "${_yellow}=== Smoke probe: ${_smoke_warn} warning(s), 0 failures ===${_nc}"
        return 0
    else
        echo -e "${_red}=== Smoke probe: ${_smoke_fail} FAILURE(S), ${_smoke_warn} warning(s) ===${_nc}"
        echo -e "${_red}Install/upgrade is NOT safe to declare complete.${_nc}"
        echo -e "${_yellow}Review the failures above, fix, then re-run:${_nc}"
        echo "  sudo bash $(basename "${BASH_SOURCE[0]}")"
        return 1
    fi
}

# Allow direct invocation: `bash scripts/smoke_probe.sh` runs the probe.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    run_smoke_probe "$@"
fi
