#!/bin/bash
# =============================================================================
# Helpers for the parallel converter (convert-audiobooks-opus-parallel)
# =============================================================================
# Sourced, never run: no configuration is loaded here, so the functions can be
# tested on their own. The converter sources this file after loading its
# configuration and exports convert_file to GNU parallel.
#
# Variables the functions read (set and exported by the converter):
#   CONVERTER_PATH, OUTPUT_DIR, LOG_DIR, OPUS_LEVEL, QUEUE_BUILDER
#   CONVERSION_RETRY_DIR      where failure markers live (one per source file)
#   AUDIOBOOKS_AAX_AUTHCODE   activation bytes for .aax/.aa sources, held in
#                             memory only; never written to a file or a log
# =============================================================================

# A file that failed to convert is held back this long before the next try,
# so a source that can never convert does not run every scan.
CONVERSION_RETRY_HOLD_MINUTES="${CONVERSION_RETRY_HOLD_MINUTES:-1440}"

# DRM sources the converter decrypts. .aaxc carries its own key (voucher);
# .aax and .aa need the account's activation bytes.
_DRM_FIND_ARGS=(\( -name "*.aaxc" -o -name "*.aax" -o -name "*.aa" \))

# queue_needs_rebuild SOURCES_DIR QUEUE_FILE
# Exit 0 when the queue file is missing or a DRM source newer than it has
# appeared. A non-empty queue does not stop the rebuild: its files may all be
# held back after failures, and new books must not wait behind them.
queue_needs_rebuild() {
    local sources_dir="$1" queue_file="$2"
    [[ -f "$queue_file" ]] || return 0
    [[ -n "$(find "$sources_dir" "${_DRM_FIND_ARGS[@]}" -type f -newer "$queue_file" -print -quit 2>/dev/null)" ]]
}

# needs_activation_bytes FILE
# Exit 0 when FILE is a format decrypted with the account's activation bytes.
needs_activation_bytes() {
    case "$1" in
        *.aax | *.aa) return 0 ;;
        *) return 1 ;;
    esac
}

# fetch_activation_bytes AUDIBLE_CMD
# Print the account's activation bytes (exactly eight hex digits) and exit 0.
# On any failure print nothing and exit 1: whatever audible-cli said is
# dropped, so an unexpected reply can never reach a log.
fetch_activation_bytes() {
    local audible_cmd="$1" reply value
    [[ -x "$audible_cmd" ]] || return 1
    reply=$("$audible_cmd" activation-bytes 2>/dev/null) || return 1
    value=$(printf '%s\n' "$reply" | tail -n 1 | tr -d '[:space:]')
    [[ "$value" =~ ^[0-9a-fA-F]{8}$ ]] || return 1
    printf '%s\n' "$value"
}

# drop_activation_sources: filter stdin (one path per line), keeping only
# sources that do not need activation bytes.
drop_activation_sources() {
    local path
    while IFS= read -r path; do
        [[ -z "$path" ]] && continue
        needs_activation_bytes "$path" || printf '%s\n' "$path"
    done
}

# _failure_marker SOURCE_FILE: path of the marker recording a failed conversion
_failure_marker() {
    printf '%s/%s.failed\n' "$CONVERSION_RETRY_DIR" "$(basename "$1")"
}

# filter_due_sources: filter stdin (one path per line), dropping sources whose
# last conversion failed less than CONVERSION_RETRY_HOLD_MINUTES ago.
filter_due_sources() {
    local path marker
    while IFS= read -r path; do
        [[ -z "$path" ]] && continue
        marker=$(_failure_marker "$path")
        if [[ -f "$marker" ]] && [[ -n "$(find "$marker" -mmin "-${CONVERSION_RETRY_HOLD_MINUTES}" -print -quit 2>/dev/null)" ]]; then
            continue
        fi
        printf '%s\n' "$path"
    done
}

_record_conversion_failure() {
    [[ -n "${CONVERSION_RETRY_DIR:-}" ]] || return 0
    mkdir -p "$CONVERSION_RETRY_DIR" 2>/dev/null || return 0
    : >"$(_failure_marker "$1")"
}

_clear_conversion_failure() {
    [[ -n "${CONVERSION_RETRY_DIR:-}" ]] || return 0
    local marker
    marker=$(_failure_marker "$1")
    rm -f "${marker:?}"
}

# convert_file SOURCE_FILE
# Convert one DRM source to Opus in OUTPUT_DIR. Playable formats are skipped.
# The source file is never modified or removed.
convert_file() {
    local SOURCE_FILE="$1"
    local BASENAME

    # Only convert DRM-encrypted formats — skip anything playable as-is
    case "$SOURCE_FILE" in
        *.aaxc) BASENAME=$(basename "$SOURCE_FILE" .aaxc) ;;
        *.aax) BASENAME=$(basename "$SOURCE_FILE" .aax) ;;
        *.aa) BASENAME=$(basename "$SOURCE_FILE" .aa) ;;
        *)
            echo -e "${YELLOW}⊘ SKIP${NC}: $(basename "$SOURCE_FILE") (playable format, no conversion needed)"
            return 0
            ;;
    esac
    local LOG_FILE="$LOG_DIR/conversion_${BASENAME}.log"

    # Check if source file still exists (queue might be stale)
    if [[ ! -f "$SOURCE_FILE" ]]; then
        echo -e "${YELLOW}⊘ SKIP${NC}: $BASENAME (source file missing)"
        return 0
    fi

    # Check if file is still being downloaded (modified in last 2 minutes)
    if find "$SOURCE_FILE" -mmin -2 2>/dev/null | grep -q .; then
        echo -e "${YELLOW}⊘ SKIP${NC}: $BASENAME (still downloading - modified recently)"
        return 0
    fi

    # Also check file size stability (file should not be growing)
    local SIZE1 SIZE2
    SIZE1=$(stat -c%s "$SOURCE_FILE" 2>/dev/null)
    sleep 2
    SIZE2=$(stat -c%s "$SOURCE_FILE" 2>/dev/null)
    if [ "$SIZE1" != "$SIZE2" ]; then
        echo -e "${YELLOW}⊘ SKIP${NC}: $BASENAME (file size changing - download in progress)"
        return 0
    fi

    # .aax/.aa need the account's activation bytes; without them the
    # converter cannot decrypt, so say so rather than fail inside it.
    local -a AUTH_ARGS=()
    if needs_activation_bytes "$SOURCE_FILE"; then
        if [[ -z "${AUDIOBOOKS_AAX_AUTHCODE:-}" ]]; then
            echo -e "${RED}✗ FAIL${NC}: $BASENAME (activation bytes unavailable)"
            _record_conversion_failure "$SOURCE_FILE"
            return 1
        fi
        AUTH_ARGS=(--authcode "$AUDIOBOOKS_AAX_AUTHCODE")
    fi

    echo -e "${CYAN}▶ START${NC}: $BASENAME"

    # Record start time for finding newly created output files
    local START_TIME
    START_TIME=$(date +%s)

    # Get converter directory
    local CONVERTER_DIR
    CONVERTER_DIR=$(dirname "$CONVERTER_PATH")

    # AAXC/AAX files: use AAXtoMP3 with audible-cli data for DRM decryption
    # shellcheck disable=SC2164,SC2016 # SC2164: cd failure handled by && chain; SC2016: $artist/$title are AAXtoMP3 template vars, not shell vars
    if cd "$CONVERTER_DIR" \
        && ionice -c2 -n0 bash "$(basename "$CONVERTER_PATH")" --opus --single --level "$OPUS_LEVEL" \
            --use-audible-cli-data \
            "${AUTH_ARGS[@]}" \
            --target_dir "$OUTPUT_DIR" \
            -D '$artist/$title' \
            --loglevel 0 \
            "$SOURCE_FILE" >"$LOG_FILE" 2>&1; then

        # Find newly created opus file (AAXtoMP3 renames to actual book title)
        # Look for .opus files created after conversion started, excluding cover files
        local OUTPUT_FILE
        OUTPUT_FILE=$(find "$OUTPUT_DIR" -name "*.opus" -type f ! -name "*.cover.opus" -newermt "@$START_TIME" 2>/dev/null | head -1)
        if [ -n "$OUTPUT_FILE" ]; then
            local FILE_SIZE
            FILE_SIZE=$(stat -c%s "$OUTPUT_FILE" 2>/dev/null || echo "0")

            # Check if file is larger than 100KB (minimum valid audiobook size)
            if [ "$FILE_SIZE" -lt 102400 ]; then
                echo -e "${RED}✗ CORRUPT${NC}: $BASENAME (output only ${FILE_SIZE} bytes - removing)"
                rm -f "${OUTPUT_FILE:?}"

                # Also check if source AAXC is corrupted
                local SOURCE_SIZE
                SOURCE_SIZE=$(stat -c%s "$SOURCE_FILE" 2>/dev/null || echo "0")
                if [ "$SOURCE_SIZE" -lt 102400 ]; then
                    echo -e "${RED}  Source file also corrupted (${SOURCE_SIZE} bytes)${NC}"
                    echo "[$(date '+%Y-%m-%d %H:%M:%S')] CORRUPTED SOURCE: $SOURCE_FILE (${SOURCE_SIZE} bytes)" >>"$LOG_DIR/corrupted_sources.log"
                fi
                _record_conversion_failure "$SOURCE_FILE"
                return 1
            fi

            local SIZE
            SIZE=$(du -h "$OUTPUT_FILE" 2>/dev/null | cut -f1)
            echo -e "${GREEN}✓ DONE${NC}: $BASENAME ($SIZE)"
            _clear_conversion_failure "$SOURCE_FILE"

            # Update indexes immediately (real-time tracking)
            if [[ -n "$QUEUE_BUILDER" ]] && [[ -x "$QUEUE_BUILDER" ]]; then
                "$QUEUE_BUILDER" --quick-update "$SOURCE_FILE" "$OUTPUT_FILE" 2>/dev/null || true
            fi
        else
            echo -e "${RED}✗ FAIL${NC}: $BASENAME (output file not found)"
            _record_conversion_failure "$SOURCE_FILE"
            return 1
        fi
    else
        echo -e "${RED}✗ FAIL${NC}: $BASENAME (see $LOG_FILE)"
        _record_conversion_failure "$SOURCE_FILE"
        return 1
    fi
}
