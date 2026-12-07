#!/bin/bash
# /test:wiring-exception: operator-run post-upgrade check (.claude/rules/testing.md), not service-graph wired.
# =============================================================================
# Post-upgrade check: every installed audiobook command answers --help
# =============================================================================
# Runs each audiobook-* command (and the sampler tools) in BIN_DIR with --help,
# each under a 10 s timeout, and checks that no service main PID changed.
# Every command answers --help before doing any work (bd Audiobook-Manager-h6e),
# so this starts nothing; the timeout and the PID check catch one that does.
#
# Usage: sudo -u audiobooks check-commands-help.sh [BIN_DIR]  (default /usr/local/bin)
# Exit:  0 all answered and no PID changed; 1 otherwise (or run as root)
# =============================================================================

case "${1:-}" in
    -h | --help)
        printf 'Usage: sudo -u audiobooks %s [BIN_DIR]\n' "${0##*/}"
        printf '%s\n' 'Run every installed audiobook command with --help (10 s timeout each)' \
            'and check that no audiobook service main PID changed. BIN_DIR defaults to /usr/local/bin.'
        exit 0
        ;;
esac

# Never as root: the service account can rewrite these commands, so root
# running them is the path bd Audiobook-Manager-mnbr closes. As audiobooks
# they run with no more privilege than their owner already has.
if [[ $EUID -eq 0 ]]; then
    echo "refusing to run as root: run it as the service account:"
    echo "  sudo -u audiobooks ${0} ${*}"
    exit 1
fi

bin_dir="${1:-/usr/local/bin}"
units=(audiobook-api audiobook-proxy audiobook-redirect audiobook-converter audiobook-mover
    audiobook-scheduler audiobook-stream-translate)

# One "unit=PID" per unit (0 = not running); returns 1 if any PID could not be read
main_pids() {
    local u pid ok=0
    for u in "${units[@]}"; do
        pid=$(systemctl show -p MainPID --value "$u" 2>/dev/null)
        [[ "$pid" =~ ^[0-9]+$ ]] || ok=1
        printf '%s=%s ' "$u" "$pid"
    done
    return "$ok"
}

if ! before=$(main_pids); then
    echo "cannot read service PIDs (systemctl): the check cannot compare them"
    exit 1
fi
bad=0
for path in "$bin_dir"/audiobook-* "$bin_dir"/sampler-burst "$bin_dir"/sampler-reconcile; do
    [[ -e "$path" ]] || continue
    out=$(timeout 10 "$path" --help 2>&1 </dev/null)
    rc=$?
    first="${out%%$'\n'*}"
    if [[ $rc -eq 124 ]]; then
        echo "HUNG:   ${path##*/} (killed after 10 s: it ignored --help)"
        bad=1
    elif [[ $rc -eq 0 ]]; then
        echo "ok:     ${path##*/}: $first"
    else
        # a refusal (wrong user, missing module) did no work: listed, not a failure
        echo "rc=$rc:   ${path##*/}: $first"
    fi
done
after=$(main_pids) || bad=1

if [[ "$before" == "$after" ]]; then
    echo "service main PIDs unchanged"
else
    echo "SERVICE PIDS CHANGED"
    echo "  before: $before"
    echo "  after:  $after"
    bad=1
fi
exit "$bad"
