#!/bin/bash
# Print the build stamp for a source tree as JSON (bd Audiobook-Manager-51b):
#   {"commit": "<sha or unknown>", "dirty": true|false, "built": "<ISO-8601 time>"}
#
# The installers write it to <install root>/BUILD_INFO next to VERSION, so an
# installed app can say which commit it came from: staged releases re-point the
# same version at many commits, and the version string alone cannot tell them
# apart.
#
# Source of the stamp, in order:
#   1. git: HEAD of <src>; "dirty" when a TRACKED file differs from HEAD
#      (untracked files are ignored: a working checkout always carries scratch files)
#   2. <src>/BUILD_INFO, when it is valid JSON — a stamp carried with a copy
#      that has no .git (upgrade.sh --remote sync, release tarball)
#   3. otherwise commit "unknown"
#
# Usage: build-stamp.sh <source dir>

set -euo pipefail

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" || $# -ne 1 ]]; then
    echo "Usage: $(basename "$0") <source dir>"
    echo "Print the JSON build stamp (commit, dirty, built) for a source tree."
    [[ $# -eq 1 ]] && exit 0
    exit 2
fi

src="$1"
carried="${src}/BUILD_INFO"

# Read-only git calls. safe.directory: the web upgrade helper runs as root on
# a checkout owned by another user, which git otherwise refuses as "dubious
# ownership" (the stamp would then read "unknown").
_git() { git -c safe.directory='*' -C "$src" "$@"; }

commit="unknown"
dirty="false"
if head=$(_git rev-parse --verify -q HEAD 2>/dev/null); then
    commit="$head"
    if [[ -n "$(_git status --porcelain --untracked-files=no 2>/dev/null)" ]]; then
        dirty="true"
    fi
elif [[ -f "$carried" ]] && python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert isinstance(d.get("commit"), str)' "$carried" 2>/dev/null; then
    cat "$carried"
    exit 0
fi

printf '{"commit": "%s", "dirty": %s, "built": "%s"}\n' "$commit" "$dirty" "$(date -Iseconds)"
