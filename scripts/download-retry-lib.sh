#!/bin/bash
# =============================================================================
# Download retry state for scripts/download-new-audiobooks
# =============================================================================
# A book Audible refuses is not banned: Audible does not tell "never" from
# "not now" (throttling, outage, preorder). Each failed book is kept as one
# row of a TSV state file and retried with backoff.
#
#   state file : ASIN <TAB> failure-count <TAB> last-attempt-epoch <TAB> reason
#   stamp file : epoch of the last retry batch (one number)
#
# Backoff: due again 1 day after the last attempt, doubling per consecutive
# failure (1, 2, 4, 8, 16 days), capped at 30 days. A success removes the row.
# Pacing: at most CAP retries per run (AUDIOBOOKS_DOWNLOAD_RETRY_PER_DAY, default
# 10) and one retry batch per day;
# books that never failed are not capped.
#
# shellcheck disable=SC2015 # "A && B || cleanup" is intended: cleanup on any failure
#
# Pure functions: every input is an argument, nothing reads the clock or the
# environment, so tests drive them with fixed timestamps. Sourced, not run.
# =============================================================================

DR_DAY=86400
DR_MAX_DAYS=30
DR_RETRY_CAP_DEFAULT=10

# dr_record_failure STATE ASIN NOW REASON
dr_record_failure() {
    local state="$1" asin="$2" now="$3" reason="$4" tmp
    reason="${reason//[$'\t\r\n']/ }"
    reason="${reason:0:80}"
    [[ -n "$reason" ]] || reason="no file"
    [[ -f "$state" ]] || : >"$state"
    tmp="$(mktemp "${state}.XXXXXX")" || return 1
    awk -F'\t' -v OFS='\t' -v a="$asin" -v n="$now" -v r="$reason" '
        $1 == a { c = $2 + 1; found = 1; print a, c, n, r; next }
        { print }
        END { if (!found) print a, 1, n, r }
    ' "$state" >"$tmp" && mv -f "$tmp" "$state" || {
        rm -f "${tmp:?}"
        return 1
    }
}

# dr_record_success STATE ASIN
dr_record_success() {
    local state="$1" asin="$2" tmp
    [[ -f "$state" ]] || return 0
    tmp="$(mktemp "${state}.XXXXXX")" || return 1
    awk -F'\t' -v a="$asin" '$1 != a' "$state" >"$tmp" && mv -f "$tmp" "$state" || {
        rm -f "${tmp:?}"
        return 1
    }
}

# dr_prune STATE CANDIDATES — drop rows for books no longer missing
dr_prune() {
    local state="$1" cand="$2" tmp
    [[ -f "$state" ]] || return 0
    tmp="$(mktemp "${state}.XXXXXX")" || return 1
    awk -F'\t' 'FILENAME == ARGV[1] { want[$1] = 1; next } ($1 in want)' "$cand" "$state" >"$tmp" \
        && mv -f "$tmp" "$state" || {
        rm -f "${tmp:?}"
        return 1
    }
}

# dr_stamp_batch STAMP NOW — record that a retry batch ran
dr_stamp_batch() {
    local stamp="$1" now="$2" tmp
    tmp="$(mktemp "${stamp}.XXXXXX")" || return 1
    echo "$now" >"$tmp" && mv -f "$tmp" "$stamp" || {
        rm -f "${tmp:?}"
        return 1
    }
}

# dr_select CANDIDATES STATE STAMP NOW [CAP]
# Prints "ASIN<TAB>new" for every candidate with no state row, then
# "ASIN<TAB>retry" for due rows (oldest due first) up to CAP, and none at all
# when the last retry batch is less than a day old.
dr_select() {
    local cand="$1" state="$2" stamp="$3" now="$4" cap="${5:-$DR_RETRY_CAP_DEFAULT}"
    local last_batch=0
    [[ -f "$state" ]] || state=/dev/null
    [[ -f "$stamp" ]] && last_batch="$(head -n1 "$stamp")"
    [[ "$last_batch" =~ ^[0-9]+$ ]] || last_batch=0
    awk -F'\t' -v OFS='\t' -v now="$now" -v cap="$cap" -v lb="$last_batch" \
        -v day="$DR_DAY" -v maxd="$DR_MAX_DAYS" '
        FILENAME == ARGV[1] { cnt[$1] = $2; last[$1] = $3; next }
        NF == 0 { next }
        !($1 in cnt) { print $1, "new"; next }
        {
            d = (cnt[$1] >= 6) ? maxd : 2 ^ (cnt[$1] - 1)
            if (d > maxd) d = maxd
            due = last[$1] + d * day
            if (due <= now) { n++; a[n] = $1; t[n] = due }
        }
        END {
            if (lb != 0 && now - lb < day) exit
            for (i = 1; i <= n; i++) {          # insertion sort, oldest due first
                for (j = i; j > 1 && t[j] < t[j - 1]; j--) {
                    x = t[j]; t[j] = t[j - 1]; t[j - 1] = x
                    y = a[j]; a[j] = a[j - 1]; a[j - 1] = y
                }
            }
            for (i = 1; i <= n && i <= cap; i++) print a[i], "retry"
        }
    ' "$state" "$cand"
}

# dr_stats STATE CANDIDATES NOW — "waiting=N due=M next_due=EPOCH|none"
dr_stats() {
    local state="$1" cand="$2" now="$3"
    [[ -f "$state" ]] || state=/dev/null
    awk -F'\t' -v now="$now" -v day="$DR_DAY" -v maxd="$DR_MAX_DAYS" '
        FILENAME == ARGV[1] { want[$1] = 1; next }
        ($1 in want) {
            w++
            d = ($2 >= 6) ? maxd : 2 ^ ($2 - 1)
            if (d > maxd) d = maxd
            due = $3 + d * day
            if (due <= now) k++
            else if (next_due == "" || due < next_due) next_due = due
        }
        END { printf "waiting=%d due=%d next_due=%s\n", w, k, (next_due == "" ? "none" : next_due) }
    ' "$cand" "$state"
}

# dr_migrate OLD_SKIP_LIST STATE NOW
# One-time import of the old flat list: every ASIN becomes a failure count 1
# that is due now; the old file is renamed (never deleted). Does nothing when
# there is no old list or the state file already exists.
dr_migrate() {
    local old="$1" state="$2" now="$3" tmp
    [[ -f "$old" ]] || return 0
    [[ -e "$state" ]] && return 0
    tmp="$(mktemp "${state}.XXXXXX")" || return 1
    awk -v OFS='\t' -v n="$((now - DR_DAY))" '
        /^[0-9A-Z]{10}[[:space:]]*$/ { gsub(/[[:space:]]/, ""); if (!seen[$0]++) print $0, 1, n, "migrated from skip list" }
    ' "$old" >"$tmp" && mv -f "$tmp" "$state" && mv -f "$old" "${old}.migrated" || {
        rm -f "${tmp:?}"
        return 1
    }
}

# dr_reason_from_log LOGFILE START_LINE
# The audible-cli error class (LicenseDenied, CustomerThrottled, ...) from the
# lines written after START_LINE, else "no file".
dr_reason_from_log() {
    local log="$1" start="$2" cls
    cls="$(tail -n +"$((start + 1))" "$log" 2>/dev/null | grep -oE '[A-Za-z]+(Denied|Throttled|Exception|Error)' | tail -n1)"
    echo "${cls:-no file}"
}
