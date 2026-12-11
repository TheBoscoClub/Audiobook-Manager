#!/bin/bash
# =============================================================================
# Audiobook Library - Upgrade Script
# =============================================================================
# Upgrades an installed application from a source project or GitHub release.
#
# This script is designed to be run from OR against an installed application.
# It will pull updates and apply them while preserving user data and config.
#
# Usage:
#   ./upgrade.sh [OPTIONS]
#
# Options:
#   --from-project PATH   Upgrade from local project directory
#   --from-github         Upgrade from latest GitHub release
#   --version VERSION     Install specific version (with --from-github)
#   --check               Check for available updates without upgrading
#   --backup              Create backup before upgrading
#   --target PATH         Target installation to upgrade
#   --remote HOST         Deploy to remote host via SSH (requires --from-project)
#   --user USER           SSH username for remote deploy (default: claude)
#   --yes, -y             Non-interactive mode (skip all confirmation prompts)
#   --switch-to-modular   Switch to modular Flask Blueprint architecture
#   --switch-to-monolithic  Switch to single-file architecture
#   --force               Force upgrade even if versions are identical
#   --major-version, --mv Perform major version upgrade (venv rebuild,
#                         config migration, enable new services)
#   --dry-run             Show what would be done without making changes
#   --help                Show this help message
#
# Examples:
#   # Upgrade from GitHub (recommended for standalone installations):
#   audiobook-upgrade
#   ./upgrade.sh --from-github --target /opt/audiobooks
#
#   # Upgrade to specific version:
#   audiobook-upgrade --version 3.2.0
#
#   # From local project directory:
#   ./upgrade.sh --from-project /path/to/Audiobook-Manager --target /opt/audiobooks
#
#   # Deploy to remote VM (full lifecycle: stop, backup, sync, venv, restart):
#   ./upgrade.sh --from-project . --remote <vm-host> --yes
#
#   # Non-interactive local upgrade:
#   ./upgrade.sh --from-project . --target /opt/audiobooks --yes
# =============================================================================

set -e

# Ensure files are created with proper permissions (readable by group/others)
umask 022

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# -----------------------------------------------------------------------------
# Development artifacts that must NEVER reach an installed application
# -----------------------------------------------------------------------------
# The project working tree is a git checkout with Claude tooling, session
# records and audit snapshots in it. The installed tree is served to the
# network: library/web-v2/ IS the reverse proxy's document root, so anything
# rsync'd into it is a candidate for public retrieval.
#
# This list is the single canonical "never ship this" set; every rsync in this
# script expands "${_NEVER_SHIP_EXCLUDES[@]}" and adds only its own
# site-specific exclusions (venv, databases, certs, …).
#
# The library sync used to carry NO such exclusions at all, which is how
# `.claude-session-ring.jsonl` — a raw session transcript — reached
# /opt/audiobooks/library/web-v2/ and became fetchable over HTTPS. The remote
# sync did exclude '.claude', but that pattern matches the directory only:
# every '.claude-*' FILE sailed straight past it. Hence the glob.
_NEVER_SHIP_EXCLUDES=(
    --exclude='.claude*'
    --exclude='SESSION_RECORD*'
    --exclude='.snapshots'
    --exclude='.btrbk-snapshots'
    --exclude='.test-sandbox'
    --exclude='.staged-release'
    --exclude='.git'
    --exclude='.pytest_cache'
    --exclude='.ruff_cache'
    --exclude='__pycache__'
    --exclude='*.pyc'
    --exclude='test-results.json'
    # Editor/backup litter. A gitignored `auth.py.backup` (a stale 199KB copy
    # of the auth module) was shipped to a target because rsync copies the
    # working tree, not the git index — .gitignore does not apply here. These
    # globs stop any *.backup/*.bak/*.orig/*.rej/*~/*.swp from riding along.
    --exclude='*.backup'
    --exclude='*.bak'
    --exclude='*.orig'
    --exclude='*.rej'
    --exclude='*~'
    --exclude='*.swp'
    # Test and coverage output (Audiobook-Manager-b0my.10). library/tests and
    # pytest.ini still ship: pytest runs against a deployed library on a VM.
    --exclude='.mypy_cache'
    --exclude='.benchmarks'
    --exclude='htmlcov'
    --exclude='coverage_html'
    --exclude='coverage.json'
    --exclude='coverage.xml'
    --exclude='.coverage'
    --exclude='test-output.log'
)

# -----------------------------------------------------------------------------
# sudo in non-TTY contexts (systemd helper, ssh without -t, pipes)
# -----------------------------------------------------------------------------
# sudo prompts for passwords on /dev/tty. When this script runs without a
# controlling terminal (upgrade-helper-process via systemd, ssh without -t,
# cron), that prompt dies with "a terminal is required" — often invisibly,
# because many call sites redirect stderr. This wrapper adds -n (never prompt)
# whenever /dev/tty is unavailable so privileged calls fail fast instead of
# hanging or dying mid-upgrade, and _require_sudo() turns that fast failure
# into one clear, actionable error before the first privileged section runs.
# Interactive runs are unaffected: with a controlling terminal the wrapper
# runs plain sudo. The web-upgrade path is also unaffected: the helper runs
# this script as root, and root's sudo never prompts.
_SUDO_CAN_PROMPT=false
if { : </dev/tty; } 2>/dev/null; then
    _SUDO_CAN_PROMPT=true
fi

sudo() {
    if [[ "$_SUDO_CAN_PROMPT" == "true" ]]; then
        command sudo "$@"
    else
        command sudo -n "$@"
    fi
}

_require_sudo() {
    # Validate sudo access before the first privileged operation. Returns 0
    # when escalation works; otherwise prints one clear, actionable error
    # (instead of dozens of masked per-call failures) and returns 1.
    #
    # Probe with `sudo true`, NOT `sudo -v`. `-v` does not ask "can I run a
    # command as root?" — it asks sudo to validate and refresh the invoking
    # user's authentication timestamp, and modern sudo refuses to do that
    # non-interactively even for a user with NOPASSWD: ALL, because there is
    # no password to cache. The result is `sudo -n -v` -> "sudo: a password is
    # required" (exit 1) on a host where `sudo -n true` succeeds and every
    # privileged call in this script would have worked.
    #
    # That false negative aborted a real production upgrade on 2026-08-26 and
    # was misread as "sudo needs a TTY", sending the operator to an
    # interactive shell to fix a problem that did not exist. `sudo true`
    # probes the capability the script actually uses. Note the remote deploy
    # path already probes correctly with `sudo -n true` over ssh — this makes
    # the local path agree with it.
    if sudo true 2>/dev/null; then
        return 0
    fi
    echo -e "${RED}Error: sudo access required but not available${NC}" >&2
    if [[ "$_SUDO_CAN_PROMPT" != "true" ]]; then
        echo -e "${RED}No terminal is attached, so sudo cannot ask for a password (sudo -n failed).${NC}" >&2
        echo -e "${YELLOW}Fix one of the following, then retry:${NC}" >&2
        echo "  - run from an interactive shell (or ssh -t) so sudo can prompt" >&2
        echo "  - configure passwordless sudo for $(id -un) (NOPASSWD in sudoers)" >&2
        echo "  - use the web Utilities upgrade, which runs via the root helper service" >&2
    fi
    return 1
}

show_usage() {
    echo -e "${CYAN}${BOLD}Audiobook Library — Upgrade Script${NC}"
    echo ""
    echo -e "${BOLD}USAGE${NC}"
    echo "  ./upgrade.sh [OPTIONS]"
    echo ""
    echo -e "${BOLD}UPGRADE SOURCES${NC}"
    echo -e "  ${GREEN}--from-project${NC} PATH   Upgrade from a local project directory"
    echo -e "  ${GREEN}--from-github${NC}         Upgrade from the latest GitHub release"
    echo -e "  ${GREEN}--version${NC} VERSION     Install a specific version (use with --from-github)"
    echo ""
    echo -e "${BOLD}TARGET${NC}"
    echo -e "  ${GREEN}--target${NC} PATH         Target installation directory (default: auto-detect)"
    echo -e "  ${GREEN}--remote${NC} HOST         Deploy to a remote host via SSH (requires --from-project)"
    echo -e "  ${GREEN}--user${NC} USER           SSH username for remote deploy (default: current user)"
    echo -e "  ${GREEN}--ssh-key${NC} PATH        SSH private key for remote deploy (default: standard SSH discovery)"
    echo ""
    echo -e "${BOLD}MODES${NC}"
    echo -e "  ${GREEN}--check${NC}               Check for available updates without upgrading"
    echo -e "  ${GREEN}--dry-run${NC}             Show what would be done without making changes"
    echo -e "  ${GREEN}--backup${NC}              Create a backup of the installation before upgrading"
    echo -e "  ${GREEN}--force${NC}               Force upgrade even if versions are identical"
    echo -e "  ${GREEN}--yes${NC}, ${GREEN}-y${NC}             Non-interactive mode (skip all confirmation prompts)"
    echo ""
    echo -e "${BOLD}MAJOR UPGRADES${NC}"
    echo -e "  ${GREEN}--major-version${NC}, ${GREEN}--mv${NC} Perform major version upgrade (venv rebuild,"
    echo "                         config migration, enable new services)"
    echo ""
    echo -e "${BOLD}ARCHITECTURE${NC}"
    echo -e "  ${GREEN}--switch-to-modular${NC}   Switch to modular Flask Blueprint architecture"
    echo -e "  ${GREEN}--switch-to-monolithic${NC} Switch to single-file architecture"
    echo ""
    echo -e "${BOLD}COMMON WORKFLOWS${NC}"
    echo ""
    echo -e "  ${BLUE}# Deploy from local project to system installation:${NC}"
    echo "  ./upgrade.sh --from-project . --target /opt/audiobooks --yes"
    echo ""
    echo -e "  ${BLUE}# Deploy to a remote VM (full lifecycle: stop, sync, venv, restart):${NC}"
    echo "  ./upgrade.sh --from-project . --remote <vm-host> --yes"
    echo ""
    echo -e "  ${BLUE}# Upgrade from the latest GitHub release:${NC}"
    echo "  ./upgrade.sh --from-github --target /opt/audiobooks"
    echo ""
    echo -e "  ${BLUE}# Upgrade to a specific version from GitHub:${NC}"
    echo "  ./upgrade.sh --from-github --version 7.1.0 --target /opt/audiobooks"
    echo ""
    echo -e "  ${BLUE}# Check if updates are available (no changes):${NC}"
    echo "  ./upgrade.sh --from-github --check"
    echo ""
    echo -e "  ${BLUE}# Dry run to see what would happen:${NC}"
    echo "  ./upgrade.sh --from-project . --target /opt/audiobooks --dry-run"
    echo ""
    echo -e "  ${BLUE}# Major version upgrade with venv rebuild:${NC}"
    echo "  ./upgrade.sh --from-project . --target /opt/audiobooks --major-version --yes"
}

# Safety net: restart services if script dies after stopping them.
# set -e can kill the script mid-upgrade, leaving services dead with no 502
# recovery. This trap ensures services always come back up.
_SERVICES_STOPPED=false
_SERVICES_USE_SUDO=""
_cleanup_on_exit() {
    local _staged_dir
    for _staged_dir in "${_STAGED_TMPDIRS[@]}"; do
        rm -rf "${_staged_dir:?}"
    done
    if [[ "$_SERVICES_STOPPED" == "true" ]]; then
        if [[ "$SKIP_SERVICE_LIFECYCLE" == "true" ]]; then
            echo ""
            echo -e "${YELLOW}Services were stopped but --skip-service-lifecycle is set — leaving restart to caller.${NC}"
        else
            echo ""
            echo -e "${YELLOW}Script exited before services were restarted — restarting now...${NC}"
            start_services "$_SERVICES_USE_SUDO" 2>/dev/null || {
                echo -e "${RED}CRITICAL: Failed to restart services. Run manually:${NC}"
                echo -e "${RED}  sudo systemctl start audiobook-api audiobook-proxy${NC}"
            }
        fi
    fi
}
trap _cleanup_on_exit EXIT

# Script location - could be in project OR installed app
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Where a system install keeps its unit files, and where installs made before
# the move still have them. Same values as scripts/install-manifest.sh, which
# says why; /etc/systemd/system keeps the drop-ins and the enable links.
SYSTEM_UNIT_DIR="/usr/local/lib/systemd/system"
SYSTEM_UNIT_LEGACY_DIR="/etc/systemd/system"

# Options
PROJECT_DIR=""
TARGET_DIR=""
DRY_RUN=false
CHECK_ONLY=false
CREATE_BACKUP=false
FORCE=false
SWITCH_ARCHITECTURE=""           # modular or monolithic
UPGRADE_SOURCE="project"         # "project" or "github"
REQUESTED_VERSION=""             # Specific version to install, or empty for latest
REMOTE_HOST=""                   # Remote host for SSH-based deployment
REMOTE_USER="${USER:-$(whoami)}" # SSH username for remote deployment (defaults to current user)
AUTO_YES=false                   # Skip confirmation prompts (--yes/-y)
MAJOR_VERSION=false              # Force venv rebuild + config migration + service enablement
SKIP_SERVICE_LIFECYCLE=false     # Internal: caller (upgrade-helper) manages service start/stop

# GitHub configuration (repository from a protected .release-info, else these;
# the API URL is always derived from the repository — load_release_info)
GITHUB_REPO="TheBoscoClub/Audiobook-Manager"
GITHUB_API="https://api.github.com/repos/TheBoscoClub/Audiobook-Manager"

# -----------------------------------------------------------------------------
# Script-to-CLI Name Aliases
# -----------------------------------------------------------------------------
# Maps repo script names (in scripts/) to user-facing CLI names (in /usr/local/bin/).
# Scripts already named audiobook-* don't need an alias — they're auto-linked.
declare -A SCRIPT_ALIASES=(
    ["convert-audiobooks-opus-parallel"]="audiobook-convert"
    ["build-conversion-queue"]="audiobook-build-queue"
    ["download-new-audiobooks"]="audiobook-download"
    ["monitor-audiobook-conversion"]="audiobook-monitor"
    ["move-staged-audiobooks"]="audiobook-move-staged"
    ["copy-audiobook-metadata"]="audiobook-copy-metadata"
    ["cleanup-stale-indexes"]="audiobook-cleanup-indexes"
    ["find-duplicate-sources"]="audiobook-find-duplicates"
    ["fix-wrong-chapters-json"]="audiobook-fix-chapters"
    ["embed-cover-art.py"]="audiobook-embed-covers"
    # Sampler admin tools (unprefixed — docs reference them by these short names)
    ["sampler-burst.sh"]="sampler-burst"
    ["sampler-reconcile.py"]="sampler-reconcile"
)

# -----------------------------------------------------------------------------
# Helper Functions
# -----------------------------------------------------------------------------

refresh_bin_symlinks() {
    # Maintain /usr/local/bin symlinks pointing to canonical script location.
    # Called after scripts are upgraded to ensure CLI commands stay in sync.
    local target="$1"
    local use_sudo="${2:-}"
    local bin_dir="/usr/local/bin"
    local scripts_dir="$target/scripts"

    # Only refresh if /usr/local/bin exists (system installation)
    [[ -d "$bin_dir" ]] || return 0

    echo -e "${BLUE}Refreshing ${bin_dir} symlinks...${NC}"

    # 1. Auto-link all audiobook-* scripts (same name, no alias needed)
    for script in "$scripts_dir"/audiobook-*; do
        [[ -f "$script" ]] || continue
        local name=$(basename "$script")
        if [[ "$DRY_RUN" == "true" ]]; then
            echo "  [DRY-RUN] Would link: ${bin_dir}/${name} -> ${script}"
        else
            ${use_sudo} rm -f "${bin_dir:?}/${name:?}"
            ${use_sudo} ln -s "$script" "${bin_dir}/${name}"
            echo "  Linked: ${name}"
        fi
    done

    # 2. Create alias symlinks for scripts with non-audiobook-* names
    for script_name in "${!SCRIPT_ALIASES[@]}"; do
        local target_name="${SCRIPT_ALIASES[$script_name]}"
        local source_path="${scripts_dir}/${script_name}"
        local link_path="${bin_dir}/${target_name}"
        if [[ -f "$source_path" ]]; then
            if [[ "$DRY_RUN" == "true" ]]; then
                echo "  [DRY-RUN] Would link: ${link_path} -> ${source_path}"
            else
                ${use_sudo} rm -f "${link_path:?}"
                ${use_sudo} ln -s "$source_path" "$link_path"
                echo "  Linked: ${target_name} -> ${script_name}"
            fi
        fi
    done
}

remove_pre_rename_bin_copies() {
    # Early installs copied scripts into bin_dir under their repo names
    # (build-conversion-queue, ...). They now live under SCRIPT_ALIASES names,
    # but the old regular-file copies survived and shadowed the current
    # scripts on PATH. Remove one only when this install provably owns the
    # command: old name is a regular file AND the alias is our symlink.
    # Sets PRE_RENAME_FOUND to the number of copies found (the audit's issue count).
    local target="$1"
    local use_sudo="${2:-}"
    local bin_dir="${3:-/usr/local/bin}"
    PRE_RENAME_FOUND=0

    for script_name in "${!SCRIPT_ALIASES[@]}"; do
        local target_name="${SCRIPT_ALIASES[$script_name]}"
        local old_path="${bin_dir}/${script_name}"
        local alias_path="${bin_dir}/${target_name}"
        [[ "$script_name" != "$target_name" ]] || continue
        [[ -f "$old_path" && ! -L "$old_path" ]] || continue
        # readlink prints nothing for a missing path or a regular file
        [[ "$(readlink "$alias_path")" == "${target}/scripts/${script_name}" ]] || continue
        if [[ "$DRY_RUN" == "true" ]]; then
            echo -e "  ${YELLOW}[DRY-RUN] Would remove pre-rename copy: ${old_path} (now ${target_name})${NC}"
        else
            ${use_sudo} rm -f "${bin_dir:?}/${script_name:?}"
            if [[ -e "$old_path" ]]; then
                echo -e "  ${YELLOW}Warning: could not remove pre-rename copy: ${old_path}${NC}"
            else
                echo -e "  ${GREEN}Removed pre-rename copy: ${old_path} (now ${target_name})${NC}"
            fi
        fi
        PRE_RENAME_FOUND=$((PRE_RENAME_FOUND + 1))
    done
    if [[ $PRE_RENAME_FOUND -eq 0 ]]; then
        echo -e "  ${GREEN}No pre-rename copies found${NC}"
    fi
    return 0
}

do_remote_upgrade() {
    # Deploy to a remote host via SSH, running the full upgrade lifecycle remotely.
    # Requires --from-project to specify the local project directory.
    local project_dir="${PROJECT_DIR:-$SCRIPT_DIR}"
    local remote_tmp="/tmp/audiobook-upgrade-$$"
    # Build SSH options — uses standard SSH key discovery (agent, ~/.ssh/)
    # unless --ssh-key is explicitly provided
    local ssh_opts=(-o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new)
    [[ -n "${SSH_KEY:-}" ]] && ssh_opts+=(-i "$SSH_KEY")
    local ssh_target="${REMOTE_USER}@${REMOTE_HOST}"

    echo -e "${BLUE}=== Remote Upgrade Mode ===${NC}"
    echo "  Host:    $ssh_target"
    echo "  Project: $project_dir"
    echo "  Target:  ${TARGET_DIR:-/opt/audiobooks}"
    echo ""

    # Test SSH connectivity
    echo -e "${BLUE}Testing SSH connectivity...${NC}"
    if ! ssh "${ssh_opts[@]}" "$ssh_target" "echo 'SSH OK'" &>/dev/null; then
        echo -e "${RED}Error: Cannot connect to $ssh_target via SSH${NC}"
        echo "  Ensure the remote host is running and accessible"
        echo "  Ensure your SSH key is authorized on the remote host"
        [[ -n "${SSH_KEY:-}" ]] && echo "  SSH key: $SSH_KEY"
        return 1
    fi
    echo -e "${GREEN}  SSH connection OK${NC}"

    # Verify passwordless sudo on the remote BEFORE syncing anything — ssh
    # without -t allocates no TTY, so remote sudo cannot prompt; -n makes
    # that fail fast here with an actionable message instead of mid-upgrade.
    echo -e "${BLUE}Checking passwordless sudo on remote...${NC}"
    if ! ssh "${ssh_opts[@]}" "$ssh_target" "sudo -n true" 2>/dev/null; then
        echo -e "${RED}Error: passwordless sudo unavailable for ${REMOTE_USER} on ${REMOTE_HOST}${NC}"
        echo "  Remote upgrades run 'sudo upgrade.sh' over a TTY-less SSH session,"
        echo "  so sudo cannot prompt for a password. Configure NOPASSWD sudo for"
        echo "  ${REMOTE_USER} on ${REMOTE_HOST} (e.g. via /etc/sudoers.d/), then retry."
        return 1
    fi
    echo -e "${GREEN}  Passwordless sudo OK${NC}"

    if [[ "$DRY_RUN" == "true" ]]; then
        echo ""
        echo -e "${YELLOW}=== DRY RUN MODE ===${NC}"
        echo "  Would rsync project to $ssh_target:$remote_tmp"
        [[ "$FORCE" != "true" ]] && echo "  Would run: sudo -n $remote_tmp/upgrade.sh --from-project $remote_tmp --target ${TARGET_DIR:-/opt/audiobooks} --check"
        echo "  Would run: sudo -n $remote_tmp/upgrade.sh --from-project $remote_tmp --target ${TARGET_DIR:-/opt/audiobooks} --yes"
        echo "  Would cleanup $remote_tmp"
        return 0
    fi

    # rsync project to remote temp directory
    echo -e "${BLUE}Syncing project to remote...${NC}"
    # shellcheck disable=SC2029  # $remote_tmp intentionally expands client-side
    ssh "${ssh_opts[@]}" "$ssh_target" "mkdir -p '$remote_tmp'"
    rsync -az --delete \
        "${_NEVER_SHIP_EXCLUDES[@]}" \
        --exclude='venv' \
        --exclude='*.db' \
        --exclude='testdata' \
        -e "ssh ${ssh_opts[*]}" \
        "$project_dir/" "$ssh_target:$remote_tmp/"
    # The synced copy has no .git: carry this checkout's build stamp with it
    # so the remote install records the real commit (bd Audiobook-Manager-51b).
    if [[ -f "$project_dir/scripts/build-stamp.sh" ]]; then
        # shellcheck disable=SC2029  # $remote_tmp intentionally expands client-side
        bash "$project_dir/scripts/build-stamp.sh" "$project_dir" |
            ssh "${ssh_opts[@]}" "$ssh_target" "cat > '$remote_tmp/BUILD_INFO'" ||
            echo -e "${YELLOW}  Warning: build stamp not carried to the remote${NC}"
    fi
    echo -e "${GREEN}  Project synced${NC}"

    # Run upgrade.sh remotely with full lifecycle
    local remote_target="${TARGET_DIR:-/opt/audiobooks}"

    # Satisfy the remote preflight gate the way the local path does. The
    # remote upgrade.sh runs validate_preflight(), which aborts with
    # "Preflight check required before upgrade." unless a fresh preflight
    # report exists on the remote recorded for THIS project source. The local
    # path generates that report via a prior `--check` run; the remote path
    # never did, so every --remote deploy died at the gate and could only be
    # forced through (Audiobook-Manager-90x). Run `--check` first, in the SAME
    # remote temp dir, so the recorded source (project:$remote_tmp) matches the
    # real run's expected source. Skipped under --force, which bypasses the
    # gate entirely anyway. (--check no-ops cleanly if no update is pending.)
    if [[ "$FORCE" != "true" ]]; then
        local check_flags="--check"
        [[ "$MAJOR_VERSION" == "true" ]] && check_flags="$check_flags --major-version"
        echo -e "${BLUE}Generating remote preflight report (--check)...${NC}"
        # shellcheck disable=SC2029  # $remote_tmp, $remote_target, $check_flags intentionally expand client-side
        ssh "${ssh_opts[@]}" "$ssh_target" \
            "sudo -n '$remote_tmp/upgrade.sh' --from-project '$remote_tmp' --target '$remote_target' $check_flags" \
            || {
                local rc=$?
                echo -e "${RED}Remote preflight check failed (exit code $rc)${NC}"
                # shellcheck disable=SC2029  # $remote_tmp intentionally expands client-side
                ssh "${ssh_opts[@]}" "$ssh_target" "rm -rf '$remote_tmp'" 2>/dev/null || true
                return $rc
            }
    fi

    local remote_flags="--yes"
    [[ "$FORCE" == "true" ]] && remote_flags="$remote_flags --force"
    [[ "$MAJOR_VERSION" == "true" ]] && remote_flags="$remote_flags --major-version"
    echo -e "${BLUE}Running remote upgrade (full lifecycle)...${NC}"
    echo ""
    # shellcheck disable=SC2029  # $remote_tmp, $remote_target, $remote_flags intentionally expand client-side
    ssh "${ssh_opts[@]}" "$ssh_target" \
        "sudo -n '$remote_tmp/upgrade.sh' --from-project '$remote_tmp' --target '$remote_target' $remote_flags" \
        || {
            local rc=$?
            echo -e "${RED}Remote upgrade failed (exit code $rc)${NC}"
            # Cleanup on failure
            # shellcheck disable=SC2029  # $remote_tmp intentionally expands client-side
            ssh "${ssh_opts[@]}" "$ssh_target" "rm -rf '$remote_tmp'" 2>/dev/null || true
            return $rc
        }

    # Cleanup remote temp directory
    echo ""
    echo -e "${BLUE}Cleaning up remote temp files...${NC}"
    # shellcheck disable=SC2029  # $remote_tmp intentionally expands client-side
    ssh "${ssh_opts[@]}" "$ssh_target" "rm -rf '$remote_tmp'"
    echo -e "${GREEN}  Cleanup complete${NC}"

    # Health check — wait for API
    echo ""
    echo -e "${BLUE}Waiting for API health check...${NC}"
    local api_port="${API_PORT:-5001}"
    local max_wait=15
    local waited=0
    while [[ $waited -lt $max_wait ]]; do
        local resp
        resp=$(curl -s --connect-timeout 3 "http://${REMOTE_HOST}:${api_port}/api/system/version" 2>/dev/null) && {
            echo -e "${GREEN}  API responding: $resp${NC}"
            break
        }
        sleep 1
        waited=$((waited + 1))
    done

    if [[ $waited -ge $max_wait ]]; then
        echo -e "${YELLOW}  API not responding after ${max_wait}s — check remote services${NC}"
    fi

    # Purge Cloudflare CDN cache (runs locally — CDN is external to the VM)
    purge_cloudflare_cache

    echo ""
    echo -e "${GREEN}=== Remote Upgrade Complete ===${NC}"
}

print_header() {
    echo -e "${CYAN}"
    echo "╔═══════════════════════════════════════════════════════════════════╗"
    echo "║             Audiobook Library Upgrade Script                      ║"
    echo "╚═══════════════════════════════════════════════════════════════════╝"
    echo -e "${NC}"
}

get_version() {
    local dir="$1"
    if [[ -f "$dir/VERSION" ]]; then
        cat "$dir/VERSION"
    else
        echo "unknown"
    fi
}

compare_versions() {
    # Compare two version strings
    # Returns: 0 if equal, 1 if v1 > v2, 2 if v1 < v2
    local v1="$1"
    local v2="$2"

    if [[ "$v1" == "$v2" ]]; then
        return 0
    fi

    # Simple comparison - could be enhanced for semantic versioning
    local sorted=$(printf '%s\n%s\n' "$v1" "$v2" | sort -V | head -n1)
    if [[ "$sorted" == "$v1" ]]; then
        return 2 # v1 < v2
    else
        return 1 # v1 > v2
    fi
}

find_project_dir() {
    # Try to find the project directory
    local candidates=(
        "$SCRIPT_DIR"
        "$HOME/Projects/Audiobook-Manager"
        "$HOME/audiobooks-project"
        "$HOME/Audiobook-Manager"
    )

    for dir in "${candidates[@]}"; do
        if [[ -f "$dir/install.sh" ]] && [[ -f "$dir/VERSION" ]] && [[ -d "$dir/library" ]]; then
            echo "$dir"
            return 0
        fi
    done

    return 1
}

find_installed_dir() {
    # Try to find the installed application
    # Only check actual application install locations (NOT data directories)
    local candidates=(
        "/opt/audiobooks"             # Standard system installation
        "/usr/local/lib/audiobooks"   # Alternative system location
        "$HOME/.local/lib/audiobooks" # User installation
    )

    local found=()
    for dir in "${candidates[@]}"; do
        # Require ALL markers of a real installation (scripts + library + VERSION)
        # Data directories (e.g., /srv/audiobooks) may have scripts/ but no VERSION
        if [[ -d "$dir/scripts" ]] && [[ -d "$dir/library" ]] && [[ -f "$dir/VERSION" ]]; then
            found+=("$dir")
        fi
    done

    if [[ ${#found[@]} -eq 0 ]]; then
        return 1
    fi

    # Warn if multiple installations found
    if [[ ${#found[@]} -gt 1 ]]; then
        echo -e "${YELLOW}Warning: Multiple installations found:${NC}" >&2
        for dir in "${found[@]}"; do
            local ver=$(get_version "$dir")
            echo "  - $dir (v$ver)" >&2
        done
        echo -e "${YELLOW}Using: ${found[0]} (use --target to specify)${NC}" >&2
    fi

    echo "${found[0]}"
    return 0
}

detect_architecture() {
    # Detect which API architecture is currently installed
    local target="$1"

    # Check wrapper script for api_server.py (modular) vs api.py (monolithic)
    local wrapper=""
    for w in "$target/bin/audiobook-api" "/usr/local/bin/audiobook-api" "$HOME/.local/bin/audiobook-api"; do
        if [[ -f "$w" ]]; then
            wrapper="$w"
            break
        fi
    done

    if [[ -n "$wrapper" ]]; then
        if grep -q "api_server.py" "$wrapper" 2>/dev/null; then
            echo "modular"
        elif grep -q "api.py" "$wrapper" 2>/dev/null; then
            echo "monolithic"
        else
            echo "unknown"
        fi
    else
        echo "unknown"
    fi
}

switch_architecture() {
    local target="$1"
    local new_arch="$2"
    local use_sudo="$3"

    if [[ "$new_arch" != "modular" ]] && [[ "$new_arch" != "monolithic" ]]; then
        echo -e "${RED}Invalid architecture: $new_arch${NC}"
        return 1
    fi

    local current=$(detect_architecture "$target")

    if [[ "$current" == "$new_arch" ]]; then
        echo -e "${GREEN}Already using $new_arch architecture${NC}"
        return 0
    fi

    echo -e "${BLUE}Switching architecture: $current → $new_arch${NC}"

    local entry_point
    if [[ "$new_arch" == "modular" ]]; then
        entry_point="api_server.py"
    else
        entry_point="api.py"
    fi

    # Find and update wrapper scripts
    local wrappers=("$target/bin/audiobook-api")
    if [[ "$use_sudo" == "true" ]]; then
        wrappers+=("/usr/local/bin/audiobook-api")
    else
        wrappers+=("$HOME/.local/bin/audiobook-api")
    fi

    for wrapper in "${wrappers[@]}"; do
        if [[ -f "$wrapper" ]]; then
            if [[ "$DRY_RUN" == "true" ]]; then
                echo "  [DRY-RUN] Would update: $wrapper"
            else
                if [[ -n "$use_sudo" ]]; then
                    sudo sed -i "s|api_server\.py|${entry_point}|g; s|api\.py|${entry_point}|g" "$wrapper"
                else
                    sed -i "s|api_server\.py|${entry_point}|g; s|api\.py|${entry_point}|g" "$wrapper"
                fi
                echo "  Updated: $wrapper"
            fi
        fi
    done

    echo -e "${GREEN}Architecture switched to: $new_arch${NC}"
}

_abort_backup_failure() {
    # Called when the backup copy failed: remove the partial backup (it must
    # not survive to be mistaken for a good one, or rotate a real backup out
    # of retention) and abort the upgrade. Both create_backup call sites run
    # BEFORE stop_services, so exiting here leaves services untouched.
    local backup_dir="$1"
    rm -rf "${backup_dir:?}" 2>/dev/null || sudo rm -rf "${backup_dir:?}" 2>/dev/null || true
    echo -e "${RED}Error: Backup FAILED — backup at $backup_dir did not complete${NC}" >&2
    echo -e "${RED}Aborting upgrade: refusing to continue without a verified backup.${NC}" >&2
    echo -e "${YELLOW}Check free disk space, permissions, and sudo access, then retry.${NC}" >&2
    exit 1
}

_harden_backup_databases() {
    # Restrict every SQLite artifact under a freshly-created backup to 0640.
    # Covers the WAL/SHM sidecars too — a -wal file holds committed rows that
    # have not been checkpointed into the main .db yet.
    local backup_dir="$1"
    [[ -d "$backup_dir" ]] || return 0
    if [[ -w "$backup_dir" ]]; then
        find "$backup_dir" \( -name '*.db' -o -name '*.db-wal' -o -name '*.db-shm' \) \
            -type f -exec chmod 640 {} + 2>/dev/null || true
    else
        sudo find "$backup_dir" \( -name '*.db' -o -name '*.db-wal' -o -name '*.db-shm' \) \
            -type f -exec chmod 640 {} + 2>/dev/null || true
    fi
}

create_backup() {
    local target="$1"
    local backup_dir="${target}.backup.$(date +%Y%m%d-%H%M%S)"

    echo -e "${BLUE}Creating backup...${NC}"
    echo "  Source: $target"
    echo "  Backup: $backup_dir"

    if [[ "$DRY_RUN" == "true" ]]; then
        echo "  [DRY-RUN] Would create backup at $backup_dir"
        return 0
    fi

    # Determine if we need sudo. Every copy is exit-checked: a backup that
    # silently didn't happen is worse than none, so any cp failure aborts
    # the upgrade via _abort_backup_failure (never falls through to the
    # "created successfully" message below).
    if [[ -w "$target" ]]; then
        if ! cp -a "$target" "$backup_dir"; then
            _abort_backup_failure "$backup_dir"
        fi
        # cp -a preserves source mtime; refresh the backup dir's mtime so it sorts
        # newest-first by both mtime and filename (filename encodes timestamp).
        touch "$backup_dir"
    else
        if ! _require_sudo || ! sudo cp -a "$target" "$backup_dir"; then
            _abort_backup_failure "$backup_dir"
        fi
        sudo touch "$backup_dir"
    fi

    # cp -a preserves modes, so any SQLite file inside the installation is
    # copied at whatever mode it had — 0644 in practice, i.e. world-readable.
    # Backups outlive the upgrade and sit next to the install root, so tighten
    # them to 0640 (owner rw, group r) to match backup_auth_db(). The parent
    # directory's 0750 already limits reach; defence in depth for the case
    # where a backup is later moved or the parent mode is relaxed.
    _harden_backup_databases "$backup_dir"

    echo -e "${GREEN}  Backup created successfully${NC}"

    # Rolling retention: keep last 5 backups, delete older ones.
    # Sort by filename (lexical = chronological because timestamp is embedded)
    # rather than mtime — mtime sort historically evicted the fresh backup when
    # cp -a inherited an older source mtime.
    local -a backups
    # shellcheck disable=SC2012  # filename lexical sort is intentional (see comment above)
    mapfile -t backups < <(ls -1d "${target}.backup."* 2>/dev/null | sort -r)
    if ((${#backups[@]} > 5)); then
        for old_backup in "${backups[@]:5}"; do
            echo -e "${BLUE}  Removing old backup: $old_backup${NC}"
            rm -rf "${old_backup:?}" 2>/dev/null || sudo rm -rf "${old_backup:?}" 2>/dev/null \
                || echo -e "${YELLOW}  Warning: failed to remove old backup: $old_backup${NC}"
        done
    fi
}

# Commit from a build stamp (scripts/build-stamp.sh JSON) on stdin; empty if none.
_build_stamp_commit() {
    grep -oP '"commit":\s*"\K[^"]+' | head -1
}

check_for_updates() {
    local project="$1"
    local installed="$2"

    local proj_ver=$(get_version "$project")
    local inst_ver=$(get_version "$installed")

    echo "Version comparison:"
    echo "  Project version:   $proj_ver"
    echo "  Installed version: $inst_ver"
    echo ""

    compare_versions "$inst_ver" "$proj_ver"
    local result=$?

    case $result in
        0)
            # Same version: staged releases re-point one version at many commits,
            # so compare the build stamps (bd Audiobook-Manager-51b). Both must be
            # known; an install without BUILD_INFO keeps the old behaviour.
            local proj_commit inst_commit
            proj_commit=$(_build_stamp_commit < <(bash "${project}/scripts/build-stamp.sh" "$project" 2>/dev/null))
            inst_commit=""
            [[ -f "${installed}/BUILD_INFO" ]] && inst_commit=$(_build_stamp_commit <"${installed}/BUILD_INFO")
            if [[ -n "$proj_commit" && "$proj_commit" != "unknown" &&
                -n "$inst_commit" && "$inst_commit" != "unknown" &&
                "$proj_commit" != "$inst_commit" ]]; then
                echo -e "${GREEN}Same version, different build: ${inst_commit:0:12} → ${proj_commit:0:12}${NC}"
                return 0
            fi
            if [[ "$FORCE" == "true" ]]; then
                echo -e "${YELLOW}Versions are identical, but --force specified. Proceeding.${NC}"
                return 0
            fi
            echo -e "${GREEN}Versions are identical. No upgrade needed.${NC}"
            return 1
            ;;
        1)
            echo -e "${YELLOW}Warning: Installed version ($inst_ver) is newer than project ($proj_ver)${NC}"
            echo "This might indicate the installed application was modified directly."
            return 2
            ;;
        2)
            echo -e "${GREEN}Upgrade available: $inst_ver → $proj_ver${NC}"
            return 0
            ;;
    esac
}

apply_schema_migrations() {
    # Apply database schema migrations (safe to run multiple times, idempotent).
    # Called both during upgrade and as a standalone post-check.
    local target="$1"
    local use_sudo="${2:-}"

    if [[ ! -d "$target/library" ]]; then
        return 0
    fi

    # Locate the library database from config or default
    local db_path=""
    if [[ -f "/etc/audiobooks/audiobooks.conf" ]]; then
        db_path=$(grep -oP '^AUDIOBOOKS_DATABASE=\K.*' /etc/audiobooks/audiobooks.conf 2>/dev/null)
        # Strip surrounding quotes if present
        db_path="${db_path%\"}"
        db_path="${db_path#\"}"
    fi
    db_path="${db_path:-${AUDIOBOOKS_VAR_DIR:-/var/lib/audiobooks}/db/audiobooks.db}"

    if [[ ! -f "$db_path" ]]; then
        return 0
    fi

    # Apply DDL migration for normalized author/narrator tables
    local migration_sql="$target/library/backend/migrations/011_multi_author_narrator.sql"
    if [[ -f "$migration_sql" ]]; then
        local needs_migration
        needs_migration=$(sqlite3 "$db_path" \
            "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='authors';" 2>/dev/null)
        if [[ "$needs_migration" == "0" ]]; then
            echo -e "${BLUE}Applying schema migrations...${NC}"
            if [[ -n "$use_sudo" ]]; then
                cat "$migration_sql" | sudo sqlite3 "$db_path"
            else
                sqlite3 "$db_path" <"$migration_sql"
            fi
            echo "  Applied: 011_multi_author_narrator.sql"
        fi
    fi

    # Run data migration to populate normalized tables (idempotent)
    local migration_py="$target/library/backend/migrations/migrate_to_normalized_authors.py"
    local venv_python="$target/library/venv/bin/python"
    if [[ -f "$migration_py" ]] && [[ -x "$venv_python" ]]; then
        local author_count
        author_count=$(sqlite3 "$db_path" "SELECT COUNT(*) FROM authors;" 2>/dev/null || echo "0")
        if [[ "$author_count" == "0" ]]; then
            echo -e "${BLUE}Running author/narrator data migration...${NC}"
            if [[ -n "$use_sudo" ]]; then
                (cd "$target" && sudo -u audiobooks PYTHONPATH="$target/library" \
                    "$venv_python" -m backend.migrations.migrate_to_normalized_authors \
                    --db-path "$db_path" 2>&1) || {
                    echo -e "${YELLOW}Warning: Author migration failed (non-critical, grouped sort unavailable)${NC}"
                }
            else
                (cd "$target" && PYTHONPATH="$target/library" \
                    "$venv_python" -m backend.migrations.migrate_to_normalized_authors \
                    --db-path "$db_path" 2>&1) || {
                    echo -e "${YELLOW}Warning: Author migration failed (non-critical, grouped sort unavailable)${NC}"
                }
            fi
            echo "  Data migration complete"
        fi
    fi
}

# -----------------------------------------------------------------------------
# Major Version Upgrade Functions
# -----------------------------------------------------------------------------

# Relative path (under the install dir) of the sorted `pip freeze` recorded after
# every dependency sync. The next deploy diffs against it, so drift between
# environments (and CVE-floor bumps actually landing) is visible per deploy.
# Written inside a venv when a rebuild finishes; its absence next to a
# venv.pre-upgrade means the rebuild was interrupted.
VENV_COMPLETE_MARKER=".rebuild-complete"
INSTALLED_REQUIREMENTS_REL="library/.installed-requirements.txt"

_requirements_diff() {
    # Print added/removed/changed packages between two sorted `pip freeze` files.
    # ASCII "->" on purpose: scripts/upgrade-helper-process scans output lines for
    # the unicode arrow to extract old/new VERSION numbers — a package line
    # containing it would overwrite them.
    local old_file="$1" new_file="$2"
    awk '
        function nm(l, i) { i = index(l, "=="); return i ? substr(l, 1, i - 1) : l }
        function vr(l, i) { i = index(l, "=="); return i ? substr(l, i + 2) : "" }
        NR == FNR { if ($0 != "") { k = tolower(nm($0)); old[k] = vr($0); onm[k] = nm($0) } next }
        $0 != "" {
            k = tolower(nm($0)); seen[k] = 1
            if (!(k in old)) printf "  + %s %s\n", nm($0), vr($0)
            else if (old[k] != vr($0)) printf "  ~ %s %s -> %s\n", nm($0), old[k], vr($0)
        }
        END { for (k in old) if (!(k in seen)) printf "  - %s %s\n", onm[k], old[k] }
    ' "$old_file" "$new_file" | LC_ALL=C sort -k2,2
}

_record_installed_requirements() {
    # Write the exact installed package set (sorted pip freeze) into the install
    # and print a concise diff. The baseline is the venv as it stood BEFORE this
    # sync ($3, the pre-sync freeze), so drift between deploys (a package
    # downgraded or removed by hand) shows up; if that is unavailable it falls back
    # to the previous deploy's record and says so. The record is still rewritten
    # as the persisted artifact. Returns non-zero if the freeze cannot be taken
    # or recorded.
    local target="$1"
    local use_sudo="${2:-}"
    local pre_sync="${3:-}"
    local pip="$target/library/venv/bin/pip"
    local record="$target/$INSTALLED_REQUIREMENTS_REL"
    local owner="${UPGRADE_VENV_OWNER:-root}" # the app venv is root-owned (bd mnbr)
    local runner=()
    [[ -n "$use_sudo" ]] && runner=(sudo -u "$owner")

    local new_file frozen
    new_file=$(mktemp) || return 1
    # Capture first: in a pipeline a failing `pip freeze` would be masked by sort's status.
    if ! frozen=$("${runner[@]}" "$pip" freeze) || [[ -z "$frozen" ]] \
        || ! printf '%s\n' "$frozen" | LC_ALL=C sort >"$new_file"; then
        echo -e "${RED}  Could not record installed packages (pip freeze failed or was empty)${NC}"
        rm -f "${new_file:?}"
        return 1
    fi

    local count baseline="" label=""
    count=$(wc -l <"$new_file")
    if [[ ! -f "$record" ]]; then
        : # first recorded deploy: count only (operator-approved), no baseline
    elif [[ -n "$pre_sync" && -s "$pre_sync" ]]; then
        baseline="$pre_sync"
        label="vs the venv before this sync"
    else
        baseline="$record"
        label="vs last deploy's record — pre-sync freeze unavailable, drift between deploys not visible"
    fi
    if [[ -z "$baseline" ]]; then
        echo -e "${GREEN}  Installed packages: ${count} (first recorded deploy — no previous record to diff)${NC}"
    else
        local diff_out added removed changed
        diff_out=$(_requirements_diff "$baseline" "$new_file")
        if [[ -z "$diff_out" ]]; then
            echo -e "${GREEN}  Installed packages: ${count} (no changes ${label})${NC}"
        else
            added=$(grep -c '^  + ' <<<"$diff_out" || true)
            removed=$(grep -c '^  - ' <<<"$diff_out" || true)
            changed=$(grep -c '^  ~ ' <<<"$diff_out" || true)
            echo -e "${GREEN}  Installed packages: ${count} (+${added} added, -${removed} removed, ~${changed} changed ${label})${NC}"
            echo "$diff_out"
        fi
    fi

    if ! $use_sudo install -m 644 "$new_file" "$record"; then
        echo -e "${RED}  Could not write $record${NC}"
        rm -f "${new_file:?}"
        return 1
    fi
    [[ -n "$use_sudo" ]] && sudo chown "$owner:$owner" "$record"
    rm -f "${new_file:?}"
    return 0
}

# Scratch dirs holding files pip must read as the venv owner; removed by the
# EXIT trap (_cleanup_on_exit) if a signal or abort skipped the normal cleanup.
_STAGED_TMPDIRS=()

_make_stage_dir() {
    # A 0755 scratch dir (mktemp -d is 0700, which the venv owner cannot enter).
    local d
    d=$(mktemp -d) || return 1
    chmod 755 "$d" || {
        rm -rf "${d:?}"
        return 1
    }
    _STAGED_TMPDIRS+=("$d")
    echo "$d"
}

sync_python_dependencies() {
    # Install/upgrade the venv from a requirements file and record the result.
    # `--upgrade` on EVERY deploy so a raised `>=` floor (CVE fix) actually moves
    # an existing venv (Audiobook-Manager-gwq). A failure is FATAL: there is no
    # minimal-package fallback — a 2-package venv would leave a broken app that
    # still reports a successful deploy.
    #
    # Called BEFORE any application file is copied (prepare_python_environment),
    # against the PROJECT's requirements.txt, so a failure aborts the upgrade with
    # the old code, VERSION and database untouched. If pip fails midway the venv
    # can hold a mix of old and new packages; the pre-sync freeze is therefore
    # re-applied best-effort (--no-deps, exact pins) to put the OLD set back.
    #
    # Dependency lock: when requirements.lock sits next to the requirements file it is
    # passed to pip as a CONSTRAINT (-c), so production installs exactly the set the
    # test VM ran at release time (scripts/generate-requirements-lock.sh) instead of
    # whatever is newest within the >= floors. No lock (dev checkout) = floors only,
    # with a warning.
    #
    # Arguments: $1 target install dir, $2 sudo prefix, $3 requirements file
    # (default: $target/library/requirements.txt)
    local target="$1"
    local use_sudo="${2:-}"
    local req="${3:-$target/library/requirements.txt}"
    local pip="$target/library/venv/bin/pip"
    local owner="${UPGRADE_VENV_OWNER:-root}" # test seam; the app venv is root-owned (bd mnbr)
    local runner=()
    [[ -n "$use_sudo" ]] && runner=(sudo -u "$owner")

    if [[ ! -f "$req" ]]; then
        echo -e "${RED}  requirements.txt missing at $req — cannot sync dependencies${NC}"
        return 1
    fi

    # Stage everything pip must READ in a directory the venv owner can enter.
    # `sudo -u <owner> pip -r /dev/stdin < file` does NOT work: pip open()s the
    # path, which resolves to /proc/self/fd/0, and the permission check is repeated
    # as the new uid against the underlying file (EACCES, verified with real pip).
    # A 0600 mktemp file or a --from-github release dir (mktemp -d, 0700) is
    # equally unreadable to the owner, so copy into a 0755 dir with 0644 files.
    local stage
    stage=$(_make_stage_dir) || return 1
    local req_staged="$stage/requirements.txt" before="$stage/before.txt"
    if ! install -m 644 "$req" "$req_staged"; then
        echo -e "${RED}  Could not stage requirements.txt for pip${NC}"
        return 1
    fi
    local lock="${req%/*}/requirements.lock" lock_staged="" lock_applied="no" constraint=()
    if [[ -f "$lock" ]]; then
        lock_staged="$stage/requirements.lock"
        if ! install -m 644 "$lock" "$lock_staged"; then
            echo -e "${RED}  Could not stage requirements.lock for pip${NC}"
            return 1
        fi
        constraint=(-c "$lock_staged")
        lock_applied="yes"
    else
        echo -e "${YELLOW}  WARNING: no requirements.lock next to $req — installing the newest versions the >= floors allow (not the release-tested set)${NC}"
    fi
    "${runner[@]}" "$pip" freeze >"$before" 2>/dev/null || : >"$before"
    chmod 644 "$before"

    if ! "${runner[@]}" "$pip" install --upgrade --quiet -r "$req_staged" "${constraint[@]}"; then
        echo -e "${RED}  pip install --upgrade FAILED — dependencies are not in a known-good state${NC}"
        if [[ -s "$before" ]]; then
            if "${runner[@]}" "$pip" install --quiet --no-deps -r "$before"; then
                echo -e "${YELLOW}  Previous package set restored${NC}"
            else
                echo -e "${RED}  Could not restore the previous package set — venv may be mixed${NC}"
            fi
        fi
        rm -rf "${stage:?}"
        return 1
    fi
    if [[ "$lock_applied" == "yes" ]]; then
        echo -e "${GREEN}  Dependencies synced (requirements.lock applied)${NC}"
    else
        echo -e "${GREEN}  Dependencies synced (NO lock applied — floors only)${NC}"
    fi
    local rc=0
    _record_installed_requirements "$target" "$use_sudo" "$before" || rc=$?
    rm -rf "${stage:?}"
    return $rc
}

_venv_needs_recreate() {
    # Succeeds (and says why) when the target venv must be rebuilt rather than synced.
    local target="$1"
    if [[ ! -d "$target/library/venv" ]]; then
        return 0
    elif ! "$target/library/venv/bin/python" --version &>/dev/null; then
        echo -e "${YELLOW}Venv has broken Python symlinks — recreating${NC}"
        return 0
    # systemd ProtectHome=yes blocks /home/, breaking pyenv-created venvs
    elif readlink -f "$target/library/venv/bin/python" | grep -q "^/home/"; then
        echo -e "${YELLOW}Venv points to /home/ (breaks ProtectHome=yes) — recreating${NC}"
        return 0
    fi
    return 1
}

prepare_python_environment() {
    # Bring the install's venv in line with the PROJECT's requirements.txt BEFORE
    # any application file is copied. Failure returns non-zero with the target's
    # code, VERSION and data untouched (callers restart services on the old code).
    # A rebuild moves the old venv aside and restores it on failure — a venv cannot
    # be built elsewhere and renamed (absolute paths in its script shebangs).
    local project="$1"
    local target="$2"
    local use_sudo="${3:-}"
    local req="$project/library/requirements.txt"

    [[ -d "$target/library" ]] || return 0

    local venv="$target/library/venv"
    local aside="$target/library/venv.pre-upgrade"

    # A leftover aside is either (a) an INTERRUPTED rebuild: the aside is the good
    # venv and $venv is half-built, or (b) a completed rebuild whose aside could not
    # be removed. The completion marker, written inside the new venv as the last
    # step of a rebuild, tells them apart: no marker = interrupted.
    if [[ -e "$aside" ]]; then
        if [[ "$DRY_RUN" == "true" ]]; then
            echo "  [DRY-RUN] Would reconcile leftover $aside"
        elif [[ -e "$venv/$VENV_COMPLETE_MARKER" ]]; then
            local aside_ver aside_mtime
            aside_ver=$(grep -m1 '^version' "$aside/pyvenv.cfg" 2>/dev/null | tr -s ' ' || true)
            aside_mtime=$(stat -c %y "$aside" 2>/dev/null || echo unknown)
            echo -e "${YELLOW}Removing stale $aside (rebuild had completed; aside python: ${aside_ver:-unknown}; modified ${aside_mtime})${NC}"
            $use_sudo rm -rf "${aside:?}" || echo -e "${YELLOW}  Could not remove $aside${NC}"
        else
            echo -e "${YELLOW}Found $aside from an interrupted rebuild (no completion marker in $venv) — restoring it as the venv${NC}"
            if ! { $use_sudo rm -rf "${venv:?}" && $use_sudo mv "$aside" "$venv"; }; then
                echo -e "${RED}  Could not restore $aside — aborting; nothing was deleted beyond the half-built venv${NC}"
                return 1
            fi
        fi
    fi

    local rebuild=false
    if [[ "$MAJOR_VERSION" == "true" ]]; then
        rebuild=true
        echo -e "${BLUE}Force-rebuilding Python virtual environment...${NC}"
    elif _venv_needs_recreate "$target"; then
        rebuild=true
        echo -e "${BLUE}Recreating Python virtual environment (system Python)...${NC}"
    fi

    if [[ "$DRY_RUN" == "true" ]]; then
        if [[ "$rebuild" == "true" ]]; then
            echo "  [DRY-RUN] Would delete and recreate venv at $target/library/venv"
        else
            echo "  [DRY-RUN] Would run pip install --upgrade -r $req (with -c requirements.lock when present)"
        fi
        return 0
    fi

    if [[ "$rebuild" == "false" ]]; then
        echo -e "${BLUE}Syncing Python dependencies (pip install --upgrade)...${NC}"
        sync_python_dependencies "$target" "$use_sudo" "$req"
        return $?
    fi

    local sys_python="/usr/bin/python3"
    [[ -x /usr/bin/python3.14 ]] && sys_python="/usr/bin/python3.14"
    [[ -x /usr/bin/python3.13 ]] && [[ ! -x /usr/bin/python3.14 ]] && sys_python="/usr/bin/python3.13"

    # $aside cannot exist here (restored above). Move the good venv aside; if that
    # fails abort at once — nothing has been deleted.
    if [[ -d "$venv" ]] && ! $use_sudo mv "$venv" "$aside"; then
        echo -e "${RED}  Could not move $venv aside — aborting, original venv untouched${NC}"
        return 1
    fi
    local ok=true
    # Root-owned like the rest of the install tree (bd Audiobook-Manager-mnbr):
    # root runs pip in it during upgrades, so the service account must not be
    # able to change what that pip executes.
    $use_sudo "$sys_python" -m venv "$venv" || ok=false
    if [[ "$ok" == "true" ]]; then
        sync_python_dependencies "$target" "$use_sudo" "$req" || ok=false
    fi
    if [[ "$ok" == "true" ]]; then
        $use_sudo touch "$venv/$VENV_COMPLETE_MARKER" || ok=false
    fi
    if [[ "$ok" == "false" ]]; then
        $use_sudo rm -rf "${venv:?}"
        if [[ -d "$aside" ]]; then
            $use_sudo mv "$aside" "$venv"
            echo -e "${YELLOW}  Previous venv restored${NC}"
        fi
        return 1
    fi
    if ! $use_sudo rm -rf "${aside:?}"; then
        echo -e "${YELLOW}  Could not remove $aside — it will be treated as an interrupted rebuild next run${NC}"
    fi
    echo -e "${GREEN}  Venv rebuilt with fresh dependencies${NC}"
}

apply_config_migrations() {
    # Apply config file migrations — add new variables to existing audiobooks.conf.
    # Each migration in config-migrations/*.sh is idempotent (checks before modifying).
    local project="$1"
    local use_sudo="${2:-}"

    local migrations_dir="$project/config-migrations"
    if [[ ! -d "$migrations_dir" ]]; then
        return 0
    fi

    # Find the config file (system or user-level)
    local conf_file=""
    if [[ -f "/etc/audiobooks/audiobooks.conf" ]]; then
        conf_file="/etc/audiobooks/audiobooks.conf"
    elif [[ -f "${HOME}/.config/audiobooks/audiobooks.conf" ]]; then
        conf_file="${HOME}/.config/audiobooks/audiobooks.conf"
    fi

    if [[ -z "$conf_file" ]]; then
        echo -e "${YELLOW}  No audiobooks.conf found — skipping config migrations${NC}"
        return 0
    fi

    echo -e "${BLUE}Applying config migrations...${NC}"

    local migration_count=0
    for migration in "$migrations_dir"/*.sh; do
        [[ -f "$migration" ]] || continue

        # Export variables for the migration script
        export CONF_FILE="$conf_file"
        export USE_SUDO="$use_sudo"
        export DRY_RUN

        # Source the migration (runs in current shell context)
        source "$migration"
        migration_count=$((migration_count + 1))
    done

    if [[ $migration_count -gt 0 ]]; then
        echo -e "${GREEN}  Applied $migration_count config migration(s)${NC}"
    else
        echo "  No config migrations to apply"
    fi
}

apply_data_migrations() {
    # Apply data-state migrations — reclassify, backfill, or repair DB rows
    # when an upgrade crosses a version boundary that changed classification
    # or enrichment logic.
    #
    # Unlike config migrations (always-run, idempotent), data migrations are
    # version-gated: each script declares a MIN_VERSION, and only runs when
    # the installed version is below that boundary AND the target version is
    # at or above it. The scripts themselves are still idempotent (safe to
    # re-run), but gating avoids unnecessary work on large databases.
    #
    # On fresh installs (installed_version="unknown"), ALL migrations run
    # automatically — there are no user overrides to conflict with.
    local project="$1"
    local target="$2"
    local use_sudo="${3:-}"
    local interactive="${4:-true}"

    local migrations_dir="$project/data-migrations"
    if [[ ! -d "$migrations_dir" ]]; then
        return 0
    fi

    # Locate the database. Precedence: explicit DB_PATH env > conf file >
    # AUDIOBOOKS_VAR_DIR fallback. Letting DB_PATH win enables test harnesses
    # and operators to point the dispatcher at a specific DB without editing
    # /etc/audiobooks/audiobooks.conf.
    local db_path="${DB_PATH:-}"
    if [[ -z "$db_path" ]] && [[ -f "/etc/audiobooks/audiobooks.conf" ]]; then
        db_path=$(grep -oP '^AUDIOBOOKS_DATABASE=\K.*' /etc/audiobooks/audiobooks.conf 2>/dev/null)
        db_path="${db_path%\"}"
        db_path="${db_path#\"}"
    fi
    db_path="${db_path:-${AUDIOBOOKS_VAR_DIR:-/var/lib/audiobooks}/db/audiobooks.db}"

    if [[ ! -f "$db_path" ]]; then
        return 0
    fi

    local venv_python="$target/library/venv/bin/python"
    local installed_version
    # Prefer the pre-upgrade version captured at the top of do_upgrade.
    # get_version "$target" here would read the *already-overwritten* VERSION
    # file (do_upgrade writes it at ~line 1765, well before this function is
    # called at ~line 1891). That silently broke every data migration on real
    # upgrades because the gate compared installed==new_version > MIN_VERSION
    # and continued. $_DO_UPGRADE_PRE_VERSION is set by do_upgrade before any
    # files are touched; fall back to reading target/VERSION for callers that
    # invoke this function outside do_upgrade (e.g. check_for_updates path).
    if [[ -n "${_DO_UPGRADE_PRE_VERSION:-}" ]]; then
        installed_version="$_DO_UPGRADE_PRE_VERSION"
    else
        installed_version=$(get_version "$target")
    fi
    local target_version
    target_version=$(get_version "$project")

    local migration_count=0
    local applied_count=0

    for migration in "$migrations_dir"/*.sh; do
        [[ -f "$migration" ]] || continue
        migration_count=$((migration_count + 1))

        # Read MIN_VERSION from the script (grep the variable assignment)
        local min_ver
        min_ver=$(grep -oP '^MIN_VERSION="\K[^"]+' "$migration" 2>/dev/null || true)
        if [[ -z "$min_ver" ]]; then
            echo -e "${YELLOW}  Skipping $(basename "$migration"): no MIN_VERSION declared${NC}"
            continue
        fi

        # Version gate — belt-and-suspenders defense after the v8.3.7.1 bug:
        #
        # Historically the gate skipped migrations when installed > MIN_VERSION.
        # That policy depended on `installed_version` accurately reflecting the
        # PRE-upgrade state — which it didn't, because upgrade.sh was writing
        # the new VERSION file before this function ran. Two safeguards now:
        #
        #   1. do_upgrade captures $_DO_UPGRADE_PRE_VERSION at entry (see
        #      do_upgrade's version-ordering fix), so the value we compare
        #      against is the real pre-upgrade version.
        #   2. Even when the gate says "skip", every migration is required to
        #      carry its own idempotency guard (PRAGMA / IF NOT EXISTS / column
        #      existence check). Running a redundant migration is a safe no-op.
        #
        # Policy: ALWAYS attempt the migration unless the gate is high-confidence
        # that it's already applied. "High-confidence" means:
        #   - installed_version is known (not "unknown"/empty)
        #   - AND installed_version > MIN_VERSION (strictly past boundary)
        #   - AND the comparison itself succeeded (cmp != error)
        # If ANY of those preconditions is shaky, run the migration — the
        # idempotency guard is cheap insurance compared to the catastrophic
        # failure mode of leaving a required column unwritten.
        local _should_skip=0
        if [[ -n "$installed_version" ]] && [[ "$installed_version" != "unknown" ]]; then
            set +e
            compare_versions "$installed_version" "$min_ver"
            local cmp=$?
            set -e
            # cmp=0: equal (boundary — run, idempotent guard handles no-op)
            # cmp=1: installed > min (past it — safe to skip)
            # cmp=2: installed < min (below boundary — MUST run)
            # any other value: comparison failed — MUST run (belt-and-suspenders)
            if [[ $cmp -eq 1 ]]; then
                _should_skip=1
            fi
        fi
        if [[ $_should_skip -eq 1 ]]; then
            continue
        fi

        local migration_name
        migration_name=$(basename "$migration" .sh)
        echo -e "${BLUE}  Data migration: ${migration_name} (boundary: v${min_ver})${NC}"

        # Export context for the migration script
        export DB_PATH="$db_path"
        export VENV_PYTHON="$venv_python"
        export APP_DIR="$target"
        export USE_SUDO="$use_sudo"
        export DRY_RUN
        export INTERACTIVE="$interactive"

        # Support two migration styles:
        #   (a) top-level commands: work is done during `source`
        #   (b) function-pattern: script defines `run_migration` and expects
        #       the dispatcher to invoke it after sourcing
        # We always source; then if `run_migration` is defined we invoke it
        # and unset it so it can't leak into the next iteration.
        source "$migration"
        if declare -F run_migration >/dev/null 2>&1; then
            if ! run_migration; then
                echo -e "${YELLOW}  Migration ${migration_name} reported non-zero exit${NC}"
            fi
            unset -f run_migration
        fi
        applied_count=$((applied_count + 1))
    done

    if [[ $applied_count -gt 0 ]]; then
        echo -e "${GREEN}  Applied $applied_count data migration(s)${NC}"
    elif [[ $migration_count -gt 0 ]]; then
        echo "  No data migrations needed for this version range"
    fi
}

# Path of an installed unit file: the unit directory, else the legacy
# directory on an install not yet moved. Prints nothing and returns 1 when the
# unit is in neither. Every lookup of an installed unit goes through this.
_unit_file_path() {
    local unit="$1"
    if [[ -f "${SYSTEM_UNIT_DIR}/${unit}" ]]; then
        printf '%s\n' "${SYSTEM_UNIT_DIR}/${unit}"
    elif [[ -f "${SYSTEM_UNIT_LEGACY_DIR}/${unit}" ]]; then
        printf '%s\n' "${SYSTEM_UNIT_LEGACY_DIR}/${unit}"
    else
        return 1
    fi
}

# Take one unit's regular file out of the legacy directory once its copy is in
# the unit directory. Runs on every upgrade, not once: a file left there
# shadows the unit directory (it sorts first in systemd's search path), so an
# old copy would win silently.
#
# One unit at a time, so an interrupted upgrade leaves at most one unit
# without its enable links: disable while the legacy file still backs the unit
# (that removes every link pointing at it), remove the file, reload, and enable
# again only if it was enabled. A unit that was disabled, static or
# operator-disabled comes out exactly as it went in. A symlink in the legacy
# directory (a mask, or the administrator's own link) is not ours to touch.
_retire_legacy_unit() {
    local unit="$1"
    local use_sudo="$2"
    local legacy="${SYSTEM_UNIT_LEGACY_DIR}/${unit}"

    [[ -f "$legacy" && ! -L "$legacy" ]] || return 0
    [[ -f "${SYSTEM_UNIT_DIR}/${unit}" ]] || return 0

    local was_enabled
    was_enabled=$(systemctl is-enabled "$unit" 2>/dev/null) || true
    $use_sudo systemctl disable "$unit" >/dev/null 2>&1 || true
    $use_sudo rm -f "${legacy:?}"
    $use_sudo systemctl daemon-reload 2>/dev/null || true
    if [[ "$was_enabled" == "enabled" ]]; then
        if ! $use_sudo systemctl enable "$unit" >/dev/null 2>&1; then
            echo -e "  ${RED}Could not re-enable ${unit} after moving it — run: systemctl enable ${unit}${NC}"
        fi
    fi
    echo "  Moved: ${unit} (${SYSTEM_UNIT_LEGACY_DIR} -> ${SYSTEM_UNIT_DIR})"
}

# Enable a unit, and start it if it has a runtime target (audiobook.target,
# multi-user.target, timers.target, etc.). Skips --now for shutdown-only units
# (WantedBy halt/reboot/shutdown.target) since those must NOT activate during
# normal operation.
#
# Why: plain `systemctl enable` only installs the .wants/ symlink — it does
# NOT start the unit. For new units added in a release, that meant they sat
# enabled-but-inactive until the next reboot (Audiobook-Manager-hp2,
# discovered after v8.3.9 prod upgrade left both translation-monitor timers
# silently dead). `enable --now` closes that gap.
#
# Idempotent: --now on an already-active unit is a no-op.
_enable_unit_smart() {
    local unit="$1"
    local use_sudo="$2"
    local unit_file
    unit_file=$(_unit_file_path "$unit") || return 0

    # ── Operator intent (Audiobook-Manager P1, 2026-08-26) ──────────────
    # An upgrade must not silently re-enable something the operator turned off.
    # It used to: three independent paths (target Wants= parse, the
    # standalone_units array, and an unconditional enable of
    # audiobook-stream-translate) all funnelled through here and none consulted
    # current state, so `systemctl disable` survived exactly until the next
    # upgrade. The 6ap mitigation was reverted that way by the v8.4.2.5 deploy.
    #
    # `systemctl is-enabled` cannot express intent — it reports "disabled" both
    # for a unit the operator switched off and for one that has simply never
    # been enabled — so intent is recorded explicitly instead. Absence from the
    # list means "no opinion", which is why newly shipped units still enable
    # normally.
    #
    # The list is AUTHORITATIVE, not merely advisory: a listed unit that is
    # currently running gets stopped and disabled. That makes the file
    # self-applying — writing a unit into it is the whole operation.
    local disabled_list="${CONFIG_DIR:-/etc/audiobooks}/disabled-units"
    # Pipe form, deliberately not `grep ... <(...)`: process substitution needs
    # /dev/fd, which is not available in every context this script runs under —
    # and when it is missing the test simply returns false, so the guard would
    # silently never fire. Measured: the procsub form failed to match a list
    # entry that the pipe form matched byte-identically.
    if [[ -f "$disabled_list" ]] \
        && sed -e 's/#.*//' -e 's/[[:space:]]//g' "$disabled_list" | grep -qxF "$unit"; then
        # A DROP-IN WITH AN UNSATISFIABLE CONDITION. Two simpler approaches were
        # tried against the real system and BOTH failed:
        #   disable  — only removes the boot-time WantedBy symlink.
        #              audiobook.target declares these with `Wants=` and
        #              upgrade.sh starts that target, so a *disabled* unit is
        #              still STARTED. Measured on the v8.4.3 deploy: all three
        #              came back enabled=disabled active=active.
        #   mask     — needs to symlink /etc/systemd/system/<unit> to /dev/null,
        #              but these units ARE real files at exactly that path, so
        #              the mask silently does nothing (is-enabled stays
        #              "disabled" and the target still starts them).
        #              (True while the unit files lived there; they are now in
        #              the unit directory. The drop-in stays the mechanism: it
        #              names its reason in `systemctl status`.)
        # A drop-in condition works for both: systemd evaluates it on every
        # start attempt including a Wants= pull, leaves the unit inactive, and
        # reports the reason in `systemctl status`.
        local dropin_dir="${SYSTEMD_DIR:-/etc/systemd/system}/${unit}.d"
        $use_sudo mkdir -p "$dropin_dir" 2>/dev/null || true
        printf '%s\n' \
            '[Unit]' \
            '# Operator-disabled via /etc/audiobooks/disabled-units.' \
            '# The path below is never created; the condition therefore always' \
            '# fails and systemd skips the unit instead of starting it. Remove' \
            '# the entry from disabled-units and re-run upgrade.sh to restore.' \
            'ConditionPathExists=/nonexistent/audiobook-manager-operator-disabled' \
            | $use_sudo tee "${dropin_dir}/zz-operator-disabled.conf" >/dev/null
        $use_sudo systemctl daemon-reload 2>/dev/null || true
        $use_sudo systemctl disable --now "$unit" 2>/dev/null || true
        echo "  Disabled per ${disabled_list}: $unit"
        return 0
    fi

    # Not listed. Remove any drop-in a previous run left behind, so deleting a
    # line from the list actually restores the unit rather than leaving it
    # permanently condition-blocked.
    local stale_dropin="${SYSTEMD_DIR:-/etc/systemd/system}/${unit}.d/zz-operator-disabled.conf"
    if [[ -f "$stale_dropin" ]]; then
        $use_sudo rm -f "${stale_dropin:?}" 2>/dev/null || true
        $use_sudo rmdir "$(dirname "$stale_dropin")" 2>/dev/null || true
        $use_sudo systemctl daemon-reload 2>/dev/null || true
        echo "  Re-enabled (no longer in ${disabled_list}): $unit"
    fi


    # Extract WantedBy= from the [Install] section only.
    local wanted_by
    wanted_by=$(awk '
        /^\[Install\]/ { in_install = 1; next }
        /^\[/          { in_install = 0 }
        in_install && /^WantedBy=/ {
            sub(/^WantedBy=/, "")
            print
        }
    ' "$unit_file")

    # Treat as runtime (start --now) unless WantedBy= consists *only* of
    # halt/reboot/shutdown targets.
    local has_runtime_target=0
    if [[ -z "$wanted_by" ]]; then
        # No WantedBy= — defensive default to runtime (matches existing behavior
        # where every project unit either declares a runtime target or is the
        # shutdown-saver outlier).
        has_runtime_target=1
    else
        for tgt in $wanted_by; do
            case "$tgt" in
                halt.target | reboot.target | shutdown.target) ;;
                *) has_runtime_target=1 ;;
            esac
        done
    fi

    if [[ $has_runtime_target -eq 1 ]]; then
        # Defensive belt-and-suspenders for Audiobook-Manager-0q0: if a transient
        # filesystem-permission window during the upgrade leaves the unit hitting
        # StartLimitBurst, `enable --now` returns non-zero. reset-failed clears
        # the StartLimit counter so a single retry — once perms have settled —
        # succeeds. The earlier verify_installation_permissions call in do_upgrade
        # eliminates the race window in the v8.3.10+ upgrade path; this retry
        # covers any future race we haven't yet seen.
        if ! $use_sudo systemctl enable --now "$unit" 2>/dev/null; then
            $use_sudo systemctl reset-failed "$unit" 2>/dev/null || true
            $use_sudo systemctl enable --now "$unit" 2>/dev/null || true
        fi
    else
        $use_sudo systemctl enable "$unit" 2>/dev/null || true
    fi
}

enable_new_services() {
    # Enable (and start) the full audiobook unit set for persistence across
    # reboots and the current boot. Idempotent — already-enabled/active units
    # are silently skipped. Safe to run on every upgrade.
    #
    # Covers two disjoint sets:
    #   1. Target-wanted units: parsed from audiobook.target Wants= lines
    #      (currently: api, proxy, redirect, converter, mover, stream-translate,
    #      scheduler, downloader.timer, translation-monitor-{live,sampler}.timer)
    #   2. Standalone units that fire outside audiobook.target but ship with
    #      the project:
    #      - audiobook-enrichment.timer (metadata enrichment)
    #      - audiobook-shutdown-saver.service (shutdown-only oneshot — enabled
    #        but NOT started; activates from halt/reboot/shutdown.target)
    #
    # Historical bugs:
    #   - v8.3.1 → 8.3.2 QA: function was gated on MAJOR_VERSION=true, so patch
    #     upgrades shipped new units (stream-translate) that never got enabled.
    #     After host reboot, QA's reverse proxy returned Cloudflare 502 because
    #     nothing started at boot. The gate is gone; runs on every upgrade.
    #   - v8.3.9 prod (Audiobook-Manager-hp2): `enable` without `--now` left
    #     newly-added timers enabled-but-inactive until reboot. `_enable_unit_smart`
    #     now enables AND starts runtime units in the current boot.
    #
    # The explicit reference to audiobook-stream-translate.service is required
    # by library/tests/test_stream_translate_wiring.py to guard against the
    # v8.3.1 orphan-script regression class.
    local use_sudo="${1:-}"

    # Skip only if the target file hasn't been installed yet (bare system).
    # Note: use_sudo may legitimately be empty when upgrade.sh runs as root
    # (--remote mode sudos once at the boundary and then everything inside is
    # already privileged). Do NOT gate on use_sudo — an empty value is valid.
    local target_file
    target_file=$(_unit_file_path "audiobook.target") || return 0

    echo -e "${BLUE}Enabling all audiobook services and timers...${NC}"

    if [[ "$DRY_RUN" == "true" ]]; then
        echo "  [DRY-RUN] Would enable audiobook.target + all Wants= units + standalone timers"
        return 0
    fi

    # Ensure the target itself is enabled so multi-user.target pulls it in at boot
    $use_sudo systemctl enable audiobook.target 2>/dev/null || true

    # (1) Parse Wants= lines from the target file
    local target_wants
    target_wants=$(grep '^Wants=' "$target_file" \
        | sed 's/Wants=//' | tr ' ' '\n' \
        | grep -v 'network-online' | grep -v '^$')

    for svc in $target_wants; do
        _enable_unit_smart "$svc" "$use_sudo"
        echo "  Enabled: $svc"
    done

    # (2) Standalone units not declared in audiobook.target Wants=
    local standalone_units=(
        audiobook-enrichment.timer                  # backfill un-enriched metadata
        audiobook-shutdown-saver.service            # saves tmpfs staging before reboot/halt (shutdown-only)
        audiobook-translation-monitor-live.timer    # v8.3.9: 30s live-tier monitor
        audiobook-translation-monitor-sampler.timer # v8.3.9: 5min sampler-tier monitor
        audiobook-translation-reaper.timer          # 4j4: destroy-only guard for drain nodes
    )
    for unit in "${standalone_units[@]}"; do
        if _unit_file_path "$unit" >/dev/null; then
            _enable_unit_smart "$unit" "$use_sudo"
            echo "  Enabled: $unit"
        fi
    done

    # Belt-and-suspenders: explicit enable+start for streaming translation worker.
    # Required by library/tests/test_stream_translate_wiring.py.
    _enable_unit_smart "audiobook-stream-translate.service" "$use_sudo"

    echo -e "${GREEN}  All services and timers enabled${NC}"
}

# -----------------------------------------------------------------------------
# Audit & Cleanup (runs on every upgrade)
# -----------------------------------------------------------------------------

audit_and_cleanup() {
    # Post-sync audit: remove broken symlinks, stale units, legacy files.
    # Runs on every upgrade (not gated by --major-version). Idempotent.
    local target="$1"
    local use_sudo="${2:-}"
    local project="${3:-}"

    echo ""
    echo -e "${BLUE}=== Post-Upgrade Audit & Cleanup ===${NC}"

    local issues=0

    # --- (a) Broken symlinks in /usr/local/bin ---
    # Covers audiobook-* (standard prefix) and sampler-* (unprefixed admin
    # tools: sampler-burst, sampler-reconcile). AAXtoMP3 intentionally
    # excluded — converter lifecycle is separate.
    echo -e "${BLUE}Checking for broken symlinks in /usr/local/bin...${NC}"
    local broken_links
    mapfile -t broken_links < <(
        find /usr/local/bin \( -name "audiobook*" -o -name "sampler-*" \) \
            -xtype l 2>/dev/null
    )
    if [[ ${#broken_links[@]} -gt 0 ]]; then
        for link in "${broken_links[@]}"; do
            local link_target
            link_target=$(readlink "$link" 2>/dev/null || echo "unknown")
            if [[ "$DRY_RUN" == "true" ]]; then
                echo -e "  ${YELLOW}[DRY-RUN] Would remove broken symlink: $link -> $link_target${NC}"
            else
                if [[ -n "$use_sudo" ]]; then
                    sudo rm -f "${link:?}"
                else
                    rm -f "${link:?}"
                fi
                echo -e "  ${GREEN}Removed broken symlink: $link -> $link_target${NC}"
            fi
            issues=$((issues + 1))
        done
    else
        echo -e "  ${GREEN}No broken symlinks found${NC}"
    fi

    # --- (a2) /usr/local/lib/audiobooks symlink ---
    # install.sh creates /usr/local/lib/audiobooks -> ${target}/lib so shell
    # scripts invoked outside the project tree can source audiobook-config.sh
    # from a stable path. If it ever goes missing (manual cleanup, partial
    # uninstall, disk reshuffle), every sampler-burst / stream-translate-
    # daemon / audiobook-* CLI run by the operator breaks with "file not
    # found" on the canonical source. Recreate defensively here.
    echo -e "${BLUE}Checking /usr/local/lib/audiobooks symlink...${NC}"
    local lib_link="/usr/local/lib/audiobooks"
    local lib_target="${target}/lib"
    if [[ ! -L "$lib_link" ]] || [[ "$(readlink "$lib_link")" != "$lib_target" ]]; then
        if [[ "$DRY_RUN" == "true" ]]; then
            echo -e "  ${YELLOW}[DRY-RUN] Would create/fix: $lib_link -> $lib_target${NC}"
        else
            $use_sudo ln -sfn "$lib_target" "$lib_link"
            echo -e "  ${GREEN}Created/fixed: $lib_link -> $lib_target${NC}"
        fi
        issues=$((issues + 1))
    else
        echo -e "  ${GREEN}Symlink present${NC}"
    fi

    # --- (b) Stale legacy symlinks (wrong target) ---
    echo -e "${BLUE}Checking for stale legacy symlinks...${NC}"
    local legacy_found=0
    while IFS= read -r link; do
        [[ -z "$link" ]] && continue
        local link_target
        link_target=$(readlink "$link" 2>/dev/null || echo "")
        # Flag symlinks pointing to /usr/local/lib/audiobooks/ instead of /opt/audiobooks/scripts/
        if [[ "$link_target" == /usr/local/lib/audiobooks/* ]]; then
            local script_name
            script_name=$(basename "$link_target")
            local correct_target="${target}/scripts/${script_name}"
            if [[ -f "$correct_target" ]]; then
                if [[ "$DRY_RUN" == "true" ]]; then
                    echo -e "  ${YELLOW}[DRY-RUN] Would relink: $link -> $correct_target (was $link_target)${NC}"
                else
                    if [[ -n "$use_sudo" ]]; then
                        sudo rm -f "${link:?}"
                        sudo ln -s "$correct_target" "$link"
                    else
                        rm -f "${link:?}"
                        ln -s "$correct_target" "$link"
                    fi
                    echo -e "  ${GREEN}Relinked: $link -> $correct_target (was $link_target)${NC}"
                fi
                legacy_found=$((legacy_found + 1))
                issues=$((issues + 1))
            fi
        fi
    done < <(find /usr/local/bin -name "audiobook*" -type l 2>/dev/null)
    if [[ $legacy_found -eq 0 ]]; then
        echo -e "  ${GREEN}No stale legacy symlinks found${NC}"
    fi

    # --- (b2) Pre-rename regular-file copies shadowing alias links ---
    echo -e "${BLUE}Checking for pre-rename copies in /usr/local/bin...${NC}"
    remove_pre_rename_bin_copies "$target" "$use_sudo"
    issues=$((issues + PRE_RENAME_FOUND))

    # --- (c) Orphaned systemd units ---
    echo -e "${BLUE}Checking for orphaned systemd units...${NC}"
    local orphan_found=0
    # Canonical source order (first hit wins):
    #   1. $project/systemd              — the release that's actually being installed
    #   2. $target/systemd               — last-known-good on disk in the target
    #   3. $SCRIPT_DIR/systemd           — upgrade.sh next to a project tree
    # SCRIPT_DIR alone is dangerous: when upgrade.sh is copied to /tmp/ and
    # executed there (a common --from-github bootstrap pattern), SCRIPT_DIR=/tmp
    # and /tmp/systemd doesn't exist. Without the earlier-priority sources we
    # would falsely conclude that every installed audiobook-*.service is
    # "orphaned" and rm -f them — exactly the regression that wiped units on
    # dev + QA during the v8.3.7.1 from-github upgrade.
    local project_systemd_dir=""
    for _candidate in "${project}/systemd" "${target}/systemd" "${SCRIPT_DIR}/systemd"; do
        if [[ -n "$_candidate" ]] && [[ -d "$_candidate" ]] \
            && compgen -G "${_candidate}/audiobook*.service" >/dev/null 2>&1; then
            project_systemd_dir="$_candidate"
            break
        fi
    done
    # Safety gate: if NO source has audiobook-*.service files, skip the orphan
    # check entirely. Deleting installed units because we couldn't find the
    # canonical list is worse than leaving a genuinely-obsolete unit in place
    # for one more upgrade cycle.
    if [[ -z "$project_systemd_dir" ]]; then
        echo -e "  ${YELLOW}Skipped: no canonical systemd unit source found${NC}"
        echo -e "  ${YELLOW}(checked: \$project/systemd, \$target/systemd, \$SCRIPT_DIR/systemd)${NC}"
        # Fall through to drop-in check with an empty source; the drop-in loop
        # is a no-op when project_systemd_dir is empty.
    fi
    # Only run the destructive orphan loop when we have a trustworthy source.
    # Without it, an empty or missing directory would make every installed unit
    # look orphaned.
    if [[ -n "$project_systemd_dir" ]]; then
        while IFS= read -r unit_path; do
            [[ -z "$unit_path" ]] && continue
            local unit_name
            unit_name=$(basename "$unit_path")
            # Skip the .wants directory (managed by systemd enable/disable)
            [[ "$unit_path" == *".wants/"* ]] && continue
            # Skip non-unit files (e.g., audiobooks-tmpfiles.conf in /etc/systemd is unlikely but be safe)
            [[ "$unit_name" != *.service && "$unit_name" != *.timer && "$unit_name" != *.path && "$unit_name" != *.target ]] && continue
            # Check if this unit exists in the project's systemd/ directory
            if [[ ! -f "${project_systemd_dir}/${unit_name}" ]]; then
                if [[ "$DRY_RUN" == "true" ]]; then
                    echo -e "  ${YELLOW}[DRY-RUN] Would remove orphaned unit: $unit_name${NC}"
                else
                    # $use_sudo is "" when running as root, "sudo" when non-root.
                    # Either way, we have (or need and have) the privilege to rm.
                    $use_sudo systemctl disable "$unit_name" 2>/dev/null || true
                    $use_sudo systemctl stop "$unit_name" 2>/dev/null || true
                    $use_sudo rm -f "${unit_path:?}"
                    echo -e "  ${GREEN}Removed orphaned unit: $unit_name${NC}"
                fi
                orphan_found=$((orphan_found + 1))
                issues=$((issues + 1))
            fi
        done < <(find "$SYSTEM_UNIT_DIR" "$SYSTEM_UNIT_LEGACY_DIR" -maxdepth 1 -name "audiobook*" -type f 2>/dev/null)
        if [[ $orphan_found -eq 0 ]]; then
            echo -e "  ${GREEN}No orphaned systemd units found${NC}"
        fi
    fi

    # --- (c2) Orphaned drop-in fragments referencing removed services ---
    # When an orphan unit (e.g. audiobook-secrets.service) is removed in (c),
    # any drop-in fragment under /etc/systemd/system/*.service.d/*.conf that
    # references it via Requires=/After= will make the parent service fail to
    # start with "Unit audiobook-secrets.service not found". Sweep drop-in
    # dirs for any .conf that points at a removed audiobook-* unit.
    local dropin_found=0
    while IFS= read -r _conf; do
        [[ -z "$_conf" ]] && continue
        # Extract every audiobook-*.service referenced by this drop-in
        while IFS= read -r _ref; do
            [[ -z "$_ref" ]] && continue
            # If the referenced unit doesn't ship in the project, the drop-in is orphaned
            if [[ ! -f "${project_systemd_dir}/${_ref}" ]] \
                && ! _unit_file_path "$_ref" >/dev/null; then
                if [[ "$DRY_RUN" == "true" ]]; then
                    echo -e "  ${YELLOW}[DRY-RUN] Would remove orphan drop-in: $_conf (ref to $_ref)${NC}"
                else
                    $use_sudo rm -f "${_conf:?}"
                    echo -e "  ${GREEN}Removed orphan drop-in: $(basename "$_conf") (referenced missing $_ref)${NC}"
                    # Best-effort: if the drop-in dir is now empty, drop it.
                    $use_sudo rmdir "$(dirname "$_conf")" 2>/dev/null || true
                fi
                dropin_found=$((dropin_found + 1))
                issues=$((issues + 1))
                break
            fi
        done < <(grep -hoE 'audiobook-[a-zA-Z0-9_-]+\.service' "$_conf" 2>/dev/null | sort -u)
    done < <(find /etc/systemd/system -maxdepth 3 -path '*.service.d/*.conf' -type f 2>/dev/null)
    if [[ $dropin_found -eq 0 ]]; then
        echo -e "  ${GREEN}No orphan drop-ins found${NC}"
    else
        $use_sudo systemctl daemon-reload 2>/dev/null || true
    fi

    # --- (d) Legacy files in the app directory ---
    echo -e "${BLUE}Checking for legacy files in ${target}...${NC}"
    local legacy_files=(
        "$target/library/launch-v3.sh"
        "$target/install-services.sh"
        "$target/install-system.sh"
        "$target/install-user.sh"
        "$target/deploy.sh"
        "$target/deploy-vm.sh"
    )
    for legacy_file in "${legacy_files[@]}"; do
        if [[ -f "$legacy_file" ]]; then
            if [[ "$DRY_RUN" == "true" ]]; then
                echo -e "  ${YELLOW}[DRY-RUN] Would remove legacy file: $legacy_file${NC}"
            else
                if [[ -n "$use_sudo" ]]; then
                    sudo rm -f "${legacy_file:?}"
                else
                    rm -f "${legacy_file:?}"
                fi
                echo -e "  ${GREEN}Removed legacy file: $legacy_file${NC}"
            fi
            issues=$((issues + 1))
        fi
    done
    # Warn about waitress files in venv (venv rebuild handles these)
    local waitress_count
    waitress_count=$(find "$target/library/venv/" -name "*waitress*" 2>/dev/null | wc -l)
    if [[ "$waitress_count" -gt 0 ]]; then
        echo -e "  ${YELLOW}Found $waitress_count waitress-related file(s) in venv — will be cleaned on next venv rebuild (--major-version)${NC}"
    fi

    # --- (e) Stale config references ---
    echo -e "${BLUE}Checking for stale config references...${NC}"
    local conf_file="/etc/audiobooks/audiobooks.conf"
    if [[ -f "$conf_file" ]]; then
        if grep -q "AUDIOBOOKS_USE_WAITRESS" "$conf_file" 2>/dev/null; then
            if [[ "$DRY_RUN" == "true" ]]; then
                echo -e "  ${YELLOW}[DRY-RUN] Would remove AUDIOBOOKS_USE_WAITRESS from $conf_file${NC}"
            else
                if [[ -n "$use_sudo" ]]; then
                    sudo sed -i '/AUDIOBOOKS_USE_WAITRESS/d' "$conf_file"
                else
                    sed -i '/AUDIOBOOKS_USE_WAITRESS/d' "$conf_file"
                fi
                echo -e "  ${GREEN}Removed AUDIOBOOKS_USE_WAITRESS from $conf_file${NC}"
            fi
            issues=$((issues + 1))
        else
            echo -e "  ${GREEN}No stale config references found${NC}"
        fi
    else
        echo -e "  ${GREEN}No config file to check (not a system install)${NC}"
    fi

    # --- (f) Legacy app directory ---
    # /usr/local/lib/audiobooks is INTENTIONALLY created by install.sh as a
    # backward-compat symlink → ${APP_DIR}/lib (the canonical lib location).
    # Only flag as legacy if it's a real directory (not the expected symlink).
    echo -e "${BLUE}Checking for legacy install location...${NC}"
    if [[ -L "/usr/local/lib/audiobooks" ]]; then
        # Symlink — confirm it points to the canonical location
        local link_target
        link_target="$(readlink -f /usr/local/lib/audiobooks 2>/dev/null)"
        if [[ "$link_target" == "${target}/lib" ]] || [[ "$link_target" == "/opt/audiobooks/lib" ]]; then
            echo -e "  ${GREEN}Legacy compat symlink OK (→ $link_target)${NC}"
        else
            echo -e "  ${YELLOW}WARNING: /usr/local/lib/audiobooks is a symlink to unexpected path: $link_target${NC}"
            issues=$((issues + 1))
        fi
    elif [[ -d "/usr/local/lib/audiobooks" ]]; then
        echo -e "  ${YELLOW}WARNING: Legacy install directory /usr/local/lib/audiobooks still exists (real dir, not symlink)${NC}"
        echo -e "  ${YELLOW}  This is the old install location. Consider removing it:${NC}"
        echo -e "  ${YELLOW}  sudo rm -rf /usr/local/lib/audiobooks${NC}"
        issues=$((issues + 1))
    else
        echo -e "  ${GREEN}No legacy install directory found${NC}"
    fi

    # --- (g) Orphaned scripts in target/scripts/ ---
    # Mirror of section (c) for systemd units: scripts retired from the
    # project must not survive on installed systems. Added 2026-04-19 after
    # v8.3.2 retirement (fleet-watchdog.sh, translation-check.sh,
    # translation-daemon.sh) left 3 files on QA because the scripts/ copy
    # loop above uses per-file `cp` (no rsync --delete) and the legacy_files
    # list in (d) is a hand-maintained allowlist, not a diff.
    echo -e "${BLUE}Checking for orphaned scripts in ${target}/scripts/...${NC}"
    local orphan_scripts=0
    local project_scripts_dir="${PROJECT_DIR:-${SCRIPT_DIR}}/scripts"
    # Scripts copied into target/scripts/ from project root (see
    # "Upgrade root-level management scripts" block above). They live at
    # PROJECT_DIR, not PROJECT_DIR/scripts, so without this allowlist the
    # diff below would flag them as orphans on every upgrade.
    local root_level_scripts=(upgrade.sh migrate-api.sh)
    if [[ -d "${target}/scripts" ]] && [[ -d "${project_scripts_dir}" ]]; then
        while IFS= read -r installed_script; do
            [[ -z "$installed_script" ]] && continue
            local script_name
            script_name=$(basename "$installed_script")
            # Allowlist scripts sourced from the project root rather than scripts/
            local is_allowlisted=0
            for root_script in "${root_level_scripts[@]}"; do
                if [[ "$script_name" == "$root_script" ]]; then
                    is_allowlisted=1
                    break
                fi
            done
            [[ $is_allowlisted -eq 1 ]] && continue
            # If the script still ships in the project, it's current — keep it
            if [[ ! -f "${project_scripts_dir}/${script_name}" ]]; then
                if [[ "$DRY_RUN" == "true" ]]; then
                    echo -e "  ${YELLOW}[DRY-RUN] Would remove orphan script: $script_name${NC}"
                else
                    $use_sudo rm -f "${installed_script:?}"
                    echo -e "  ${GREEN}Removed orphan script: $script_name${NC}"
                fi
                orphan_scripts=$((orphan_scripts + 1))
                issues=$((issues + 1))
            fi
        done < <(find "${target}/scripts" -maxdepth 1 -type f 2>/dev/null)
    fi
    if [[ $orphan_scripts -eq 0 ]]; then
        echo -e "  ${GREEN}No orphaned scripts found${NC}"
    fi

    # Summary
    echo ""
    if [[ $issues -gt 0 ]]; then
        if [[ "$DRY_RUN" == "true" ]]; then
            echo -e "${YELLOW}Audit found $issues issue(s) (dry-run — no changes made)${NC}"
        else
            echo -e "${GREEN}Audit complete — resolved $issues issue(s)${NC}"
        fi
    else
        echo -e "${GREEN}Audit complete — installation is clean${NC}"
    fi
}

# -----------------------------------------------------------------------------
# Preflight Check System
# -----------------------------------------------------------------------------

# The control directory belongs to the service account (the API writes upgrade
# requests there). Root (the web upgrade helper runs this script) and sudo
# never write, chmod or chown there by path: a symlink the account plants
# between two calls would aim them at any file (bd Audiobook-Manager-ur75.4).

# _ensure_preflight_control_dir VAR_DIR CONTROL_DIR — create it if missing,
# owned by the service account; chown -h never follows a planted symlink.
_ensure_preflight_control_dir() {
    local var_dir="$1" control_dir="$2"
    [[ -d "$control_dir" ]] && return 0
    if [[ ! -w "$var_dir" ]]; then
        sudo mkdir -p "$control_dir"
        sudo chown -h audiobooks:audiobooks "$control_dir" 2>/dev/null || true
    else
        mkdir -p "$control_dir"
        if [[ $EUID -eq 0 ]]; then chown -h audiobooks:audiobooks "$control_dir"; fi
    fi
}

# _write_preflight_report CONTROL_DIR PREFLIGHT_FILE TMP_FILE — the writer of
# the control directory (the service account, unless the caller can write it
# and is not root) puts the report in a temp file there and renames it into
# place; TMP_FILE is removed.
_write_preflight_report() {
    local control_dir="$1" preflight_file="$2" tmp_file="$3"
    # shellcheck disable=SC2016  # expands in the inner shell
    local write='t=$(mktemp "$1/.upgrade-preflight.XXXXXX") && cat >"$t" && chmod 644 "$t" && mv -fT "$t" "$2"'
    if [[ $EUID -eq 0 ]]; then
        runuser -u audiobooks -- bash -c "$write" _ "$control_dir" "$preflight_file" <"$tmp_file"
    elif [[ ! -w "$control_dir" ]]; then
        sudo -u audiobooks bash -c "$write" _ "$control_dir" "$preflight_file" <"$tmp_file"
    else
        bash -c "$write" _ "$control_dir" "$preflight_file" <"$tmp_file"
    fi
    rm -f "${tmp_file:?}"
}

generate_preflight() {
    # Generate a preflight report for the pending upgrade.
    # Writes JSON to ${AUDIOBOOKS_VAR_DIR}/.control/upgrade-preflight.json.
    # Called during --check mode and before the main upgrade begins.
    #
    # Arguments:
    #   $1 - project dir (source)
    #   $2 - target dir (installed)
    local project="${1:-$PROJECT_DIR}"
    local target="${2:-$TARGET_DIR}"

    local var_dir="${AUDIOBOOKS_VAR_DIR:-/var/lib/audiobooks}"
    local control_dir="${var_dir}/.control"
    local preflight_file="${control_dir}/upgrade-preflight.json"

    # Determine versions
    local current_version
    current_version=$(get_version "$target")
    local target_version
    target_version=$(get_version "$project")

    # Determine upgrade source identifier
    local source_id
    if [[ "$UPGRADE_SOURCE" == "github" ]]; then
        source_id="github:${REQUESTED_VERSION:-latest}"
    else
        source_id="project:${project}"
    fi

    # Determine if this is a major version bump (first digit change)
    local is_major="false"
    local cur_major
    cur_major=$(echo "$current_version" | cut -d. -f1)
    local new_major
    new_major=$(echo "$target_version" | cut -d. -f1)
    if [[ "$cur_major" != "$new_major" ]] && [[ "$cur_major" != "unknown" ]] && [[ "$new_major" != "unknown" ]]; then
        is_major="true"
    fi

    # Detect if venv rebuild is needed (major version or requirements.txt changed)
    local venv_rebuild_needed="false"
    if [[ "$is_major" == "true" ]] || [[ "$MAJOR_VERSION" == "true" ]]; then
        venv_rebuild_needed="true"
    elif [[ -f "${project}/library/requirements.txt" ]] && [[ -f "${target}/library/requirements.txt" ]]; then
        if ! diff -q "${project}/library/requirements.txt" "${target}/library/requirements.txt" >/dev/null 2>&1; then
            venv_rebuild_needed="true"
        fi
    fi

    # Detect config changes (new keys in audiobooks.conf template)
    local config_changes="false"
    if [[ -d "${project}/config-migrations" ]]; then
        local migration_count
        migration_count=$(find "${project}/config-migrations" -name "*.sh" 2>/dev/null | wc -l)
        if [[ "$migration_count" -gt 0 ]]; then
            config_changes="true"
        fi
    fi

    # Detect new systemd services in project vs installed
    local new_services="[]"
    if [[ -d "${project}/systemd" ]] && [[ -d "${target}/systemd" ]]; then
        local new_svc_list=""
        for svc in "${project}/systemd/"*.service; do
            [[ -f "$svc" ]] || continue
            local svc_name
            svc_name=$(basename "$svc")
            if [[ ! -f "${target}/systemd/${svc_name}" ]]; then
                new_svc_list="${new_svc_list}\"${svc_name}\","
            fi
        done
        if [[ -n "$new_svc_list" ]]; then
            new_services="[${new_svc_list%,}]"
        fi
    fi

    # Count changed files (rough estimate from library and scripts)
    local files_changed=0
    for check_dir in "library" "scripts"; do
        if [[ -d "${project}/${check_dir}" ]] && [[ -d "${target}/${check_dir}" ]]; then
            local changed
            changed=$(diff -rq --exclude="*.pyc" --exclude="__pycache__" \
                "${project}/${check_dir}" "${target}/${check_dir}" 2>/dev/null | wc -l || echo "0")
            files_changed=$((files_changed + changed))
        fi
    done

    # Collect warnings
    local warnings="[]"
    local warn_list=""
    if [[ "$is_major" == "true" ]]; then
        warn_list="${warn_list}\"Major version upgrade — manual review recommended\","
    fi

    # Check disk space: estimate 200MB needed for upgrade
    local disk_free_kb
    disk_free_kb=$(df -k "$target" 2>/dev/null | awk 'NR==2{print $4}' || echo "999999")
    if [[ "$disk_free_kb" -lt 204800 ]]; then
        warn_list="${warn_list}\"Low disk space: ${disk_free_kb}KB free at ${target}\","
    fi

    if [[ -n "$warn_list" ]]; then
        warnings="[${warn_list%,}]"
    fi

    # Ensure control directory exists
    _ensure_preflight_control_dir "$var_dir" "$control_dir"

    local timestamp
    timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

    # Write JSON report using printf (no jq dependency)
    local tmp_file
    tmp_file=$(mktemp)
    printf '{
  "timestamp": "%s",
  "source": "%s",
  "current_version": "%s",
  "target_version": "%s",
  "is_major": %s,
  "venv_rebuild_needed": %s,
  "config_changes": %s,
  "new_services": %s,
  "files_changed": %d,
  "warnings": %s
}\n' \
        "$timestamp" \
        "$source_id" \
        "$current_version" \
        "$target_version" \
        "$is_major" \
        "$venv_rebuild_needed" \
        "$config_changes" \
        "$new_services" \
        "$files_changed" \
        "$warnings" >"$tmp_file"

    _write_preflight_report "$control_dir" "$preflight_file" "$tmp_file"

    echo -e "${BLUE}Preflight report written: $preflight_file${NC}"
    echo "  Source:          $source_id"
    echo "  Current version: $current_version"
    echo "  Target version:  $target_version"
    echo "  Major upgrade:   $is_major"
    echo "  Venv rebuild:    $venv_rebuild_needed"
    echo "  Config changes:  $config_changes"
    echo "  Files changed:   $files_changed"
    if [[ "$warnings" != "[]" ]]; then
        echo -e "  ${YELLOW}Warnings: $warnings${NC}"
    fi
}

validate_preflight() {
    # Validate the preflight report before proceeding with an upgrade.
    # Returns 0 (valid/proceed) or 1 (invalid — caller should abort or re-run check).
    #
    # Arguments:
    #   $1 - project dir (source), used to verify source matches
    local project="${1:-$PROJECT_DIR}"

    # --force bypasses preflight validation (but NOT backup)
    if [[ "$FORCE" == "true" ]]; then
        echo -e "${YELLOW}Warning: --force specified — skipping preflight validation.${NC}"
        return 0
    fi

    local var_dir="${AUDIOBOOKS_VAR_DIR:-/var/lib/audiobooks}"
    local preflight_file="${var_dir}/.control/upgrade-preflight.json"

    # Check file exists
    if [[ ! -f "$preflight_file" ]]; then
        echo -e "${RED}Preflight check required before upgrade.${NC}"
        echo "Run: ./upgrade.sh --check --from-project $project --target $TARGET_DIR"
        echo "Then re-run the upgrade."
        return 1
    fi

    # Check timestamp freshness (< 30 minutes)
    local file_mtime
    file_mtime=$(stat -c %Y "$preflight_file" 2>/dev/null || echo "0")
    local now
    now=$(date +%s)
    local age_seconds=$((now - file_mtime))
    local max_age=1800 # 30 minutes

    if [[ "$age_seconds" -gt "$max_age" ]]; then
        echo -e "${RED}Preflight report is stale (${age_seconds}s old, max ${max_age}s).${NC}"
        echo "Re-run: ./upgrade.sh --check --from-project $project --target $TARGET_DIR"
        return 1
    fi

    # Check source matches current request
    local expected_source
    if [[ "$UPGRADE_SOURCE" == "github" ]]; then
        expected_source="github:${REQUESTED_VERSION:-latest}"
    else
        expected_source="project:${project}"
    fi

    local recorded_source
    recorded_source=$(grep -oP '"source":\s*"\K[^"]+' "$preflight_file" 2>/dev/null || echo "")

    if [[ "$recorded_source" != "$expected_source" ]]; then
        echo -e "${RED}Preflight source mismatch.${NC}"
        echo "  Expected: $expected_source"
        echo "  Recorded: $recorded_source"
        echo "Re-run: ./upgrade.sh --check --from-project $project --target $TARGET_DIR"
        return 1
    fi

    echo -e "${GREEN}Preflight validated (${age_seconds}s old, source: $recorded_source)${NC}"
    return 0
}

# -----------------------------------------------------------------------------
# Deployed-tree dev-artifact purge
# -----------------------------------------------------------------------------
# Dev-artifact names that must never PERSIST in a deployed, served tree. This is
# the "purge on sight" subset of _NEVER_SHIP_EXCLUDES — the entries that are
# always illegitimate on a target. It deliberately does NOT include
# venv/certs/db/testdata/data: those are excluded from the sync yet MUST persist
# on the target, which is exactly why a blanket `rsync --delete-excluded` is
# unsafe (it would wipe them). `.claude*` never matches any of them.
_PURGE_DEV_ARTIFACT_NAMES=(
    '.claude*'
    'SESSION_RECORD*'
    '*.backup'
    '*.bak'
    '*.orig'
    '*.rej'
    '*~'
    '*.swp'
    '*.pyc'
    '__pycache__'
    '.pytest_cache'
    '.ruff_cache'
    '.mypy_cache'
    '.benchmarks'
    'htmlcov'
    'coverage_html'
    'coverage.json'
    'coverage.xml'
    '.coverage'
    'test-output.log'
    '.test-sandbox'
)

purge_deployed_dev_artifacts() {
    # Remove dev artifacts a PRIOR (pre-fix) sync may have left on the target's
    # served tree. rsync --delete does NOT remove receiver files matching an
    # --exclude pattern, so once `.claude-session-ring.jsonl` landed in
    # $target/library/web-v2/ it was shielded from cleanup by every future
    # upgrade — the same exclude that stops new leaks froze the old one in place
    # (Audiobook-Manager-emq). This runs unconditionally after every library
    # sync, regardless of whether the source currently contains such files, and
    # NEVER touches venv/certs/db/testdata/data.
    #
    # Arguments:
    #   $1 - deployed tree to scrub (e.g. "$target/library")
    #   $2 - sudo prefix ("" when writable/root, "sudo" otherwise)
    local target_tree="$1"
    local sudo_prefix="${2:-}"

    [[ -d "$target_tree" ]] || return 0

    # Assemble the -name match expression from the canonical list.
    local name_expr=()
    local n
    for n in "${_PURGE_DEV_ARTIFACT_NAMES[@]}"; do
        [[ ${#name_expr[@]} -gt 0 ]] && name_expr+=(-o)
        name_expr+=(-name "$n")
    done

    # Single canonical find expression: prune the persist-on-target dirs so we
    # never descend into venv/certs/db/testdata/data, then act on everything
    # matching a dev-artifact name (file or directory). Reused for both the
    # dry-run listing and the real delete so they can never diverge.
    local find_expr=(
        -type d '(' -name 'venv' -o -name 'certs' -o -name 'db' \
            -o -name 'testdata' -o -name 'data' -o -name 'node_modules' ')' -prune
        -o '(' "${name_expr[@]}" ')'
    )

    local artifacts
    artifacts=$($sudo_prefix find "${target_tree:?}" "${find_expr[@]}" -print 2>/dev/null)
    [[ -z "$artifacts" ]] && return 0

    if [[ "$DRY_RUN" == "true" ]]; then
        echo -e "${YELLOW}  [DRY-RUN] Would purge leaked dev artifacts under $target_tree:${NC}"
        echo "$artifacts" | sed 's/^/    /'
        return 0
    fi

    echo -e "${BLUE}Purging leaked dev artifacts from deployed tree...${NC}"
    # rm -rf handles both files and matched dirs (__pycache__ etc.); stderr is
    # suppressed because pruning a parent dir can race child entries.
    local purge_path
    while IFS= read -r -d '' purge_path; do
        $sudo_prefix rm -rf -- "${purge_path:?}" 2>/dev/null || true
    done < <($sudo_prefix find "${target_tree:?}" "${find_expr[@]}" -print0 2>/dev/null)
    local count
    count=$(printf '%s\n' "$artifacts" | grep -c . || true)
    echo "  Purged ${count} leaked dev artifact(s) under $(basename "$target_tree")/"
}

reload_caddy_report() {
    # Reload Caddy after its site config changed and say what actually
    # happened: reloaded, reload failed, not running, or no caddy unit. Never
    # fatal: a failed reload is reported and the caller carries on. Same
    # outcomes as uninstall.sh::_reload_caddy and install.sh::reload_caddy_report
    # (inline-duplicated: each script runs before any shared library is reachable).
    if ! command -v systemctl >/dev/null 2>&1 \
        || [[ -z "$(systemctl list-unit-files caddy.service --no-legend 2>/dev/null)" ]]; then
        echo "  Caddy: no caddy unit — nothing to reload"
        return 0
    fi
    if ! systemctl is-active --quiet caddy 2>/dev/null; then
        echo "  Caddy: not running — not reloaded (it reads the new config when it starts)"
        return 0
    fi
    if sudo systemctl reload caddy 2>/dev/null; then
        echo "  Caddy: reloaded"
    else
        echo -e "${YELLOW}  Warning: caddy reload failed — it keeps the old config until 'sudo systemctl reload caddy' succeeds${NC}"
    fi
    return 0
}

install_uninstaller() {
    # Refresh the installed uninstall.sh from the release on every upgrade
    # (Audiobook-Manager-b49). install-manifest.json names it at
    # <install root>/uninstall.sh, but no upgrade ever copied it, so an
    # installed copy stayed frozen at first install and kept unsafe deletions
    # the repo had already fixed. install.sh plants the same file at the same
    # path; the ownership and mode normalisation that follows the sync
    # (verify_installation_permissions) treats it like every other *.sh.
    #
    # Arguments:
    #   $1 - project/release root holding uninstall.sh
    #   $2 - install root (e.g. /opt/audiobooks)
    #   $3 - sudo prefix ("" when writable/root, "sudo" otherwise)
    local project="$1"
    local target="$2"
    local sudo_prefix="${3:-}"
    local src="${project}/uninstall.sh"
    local dst="${target}/uninstall.sh"

    if [[ ! -f "$src" ]]; then
        echo -e "${YELLOW}  Warning: ${src} not found — installed uninstall.sh not refreshed${NC}"
        return 1
    fi
    if [[ "$DRY_RUN" == "true" ]]; then
        echo "  [DRY-RUN] Would update: uninstall.sh -> ${dst}"
        return 0
    fi
    if $sudo_prefix cp "$src" "$dst" && $sudo_prefix chmod 755 "$dst"; then
        echo "  Updated: uninstall.sh"
    else
        echo -e "${RED}  Error: could not refresh ${dst}${NC}"
        return 1
    fi
}

# -----------------------------------------------------------------------------
# Core Upgrade
# -----------------------------------------------------------------------------

# _upgrade_step LABEL COMMAND... — run one installed-file step of do_upgrade.
# do_upgrade runs with errexit off, so a failed cp/rsync used to pass unseen
# and the upgrade reported complete over stale files (bd Audiobook-Manager-so9c).
# A failure prints the label and appends it to do_upgrade's failed_steps.
_upgrade_step() {
    local label="$1"
    shift
    "$@" && return 0
    echo -e "${RED}  Error: ${label} failed${NC}"
    failed_steps+=("$label")
    return 1
}

do_upgrade() {
    # Disable errexit inside the upgrade — functions like compare_versions use
    # nonzero return codes for flow control, and the EXIT trap (_cleanup_on_exit)
    # handles catastrophic failures by restarting services.
    set +e

    local project="$1"
    local target="$2"
    local use_sudo=""
    # Installed-file steps that failed. Such a failure does not stop the steps
    # after it (they must still run), but it makes do_upgrade return nonzero
    # at the end so the caller reports the upgrade as failed (see
    # _report_failed_upgrade_steps).
    local -a failed_steps=()

    # Check if we need sudo
    if [[ ! -w "$target" ]]; then
        use_sudo="sudo"
        echo -e "${YELLOW}Note: Using sudo (target not writable by current user)${NC}"
        if ! _require_sudo; then
            return 1
        fi
    fi

    # Capture the pre-upgrade installed version BEFORE any file write touches
    # $target/VERSION. apply_data_migrations gates on this value; if we read
    # it after the VERSION overwrite below, the gate sees installed==new and
    # "skip if installed > MIN_VERSION" fires on every migration — the exact
    # bug that let v8.3.7.1 ship to prod without applying migrations 006/007
    # and left streaming_segments.retry_count + source_vtt_content absent.
    # See docs/INSTALLER-ARCHITECTURE.md §Data Migrations for the invariant.
    local _pre_upgrade_version
    _pre_upgrade_version=$(get_version "$target")
    export _DO_UPGRADE_PRE_VERSION="$_pre_upgrade_version"

    echo -e "${GREEN}=== Upgrading Application ===${NC}"
    echo "Project: $project"
    echo "Target:  $target"
    echo "Installed: $_pre_upgrade_version"
    echo ""

    # Dependencies FIRST, against the project's requirements.txt, before any
    # application file, VERSION or migration is touched. If pip fails, return now:
    # the target still holds the old code + VERSION + schema, and the caller
    # restarts services on it. (Previously this ran after the copy, leaving new
    # code + new VERSION + unmigrated DB behind a failed deploy.)
    prepare_python_environment "$project" "$target" "$use_sudo" || {
        echo -e "${RED}Upgrade aborted before any application file was changed.${NC}"
        return 1
    }

    # Upgrade scripts
    # Dev-only scripts (git hooks, dev-machine admin tools) stay in the project
    if [[ -d "$target/scripts" ]]; then
        echo -e "${BLUE}Upgrading scripts...${NC}"
        for script in "${project}/scripts/"*; do
            if [[ -f "$script" ]] && [[ "$(basename "$script")" != "__pycache__" ]]; then
                local script_name=$(basename "$script")
                # Dev-machine tools, deliberately NOT installed (Audiobook-Manager-soo):
                # purge-users.sh drives a remote VM over HTTPS with an admin TOTP secret to wipe
                # user rows — a test-environment tool with no role in a production install.
                # install-hooks.sh wires the project's git hooks and needs a git checkout.
                # An installed copy is a leftover and is listed in OBSOLETE_ROOT_PATHS
                # (scripts/install-manifest.sh) so the reconciler removes it.
                case "$script_name" in
                    install-hooks.sh | purge-users.sh) continue ;;
                esac
                if [[ "$DRY_RUN" == "true" ]]; then
                    echo "  [DRY-RUN] Would update: $script_name"
                else
                    _upgrade_step "copy scripts/${script_name}" \
                        $use_sudo cp "$script" "$target/scripts/" \
                        && _upgrade_step "chmod scripts/${script_name}" \
                            $use_sudo chmod +x "$target/scripts/$script_name" \
                        && echo "  Updated: $script_name"
                fi
            fi
        done
    fi

    # Upgrade root-level management scripts (upgrade.sh, migrate-api.sh)
    # These live at project root but get installed to target/scripts/
    for script in upgrade.sh migrate-api.sh; do
        if [[ -f "${project}/${script}" ]]; then
            if [[ "$DRY_RUN" == "true" ]]; then
                echo "  [DRY-RUN] Would update: $script"
            else
                _upgrade_step "copy ${script} into scripts/" \
                    $use_sudo cp "${project}/${script}" "$target/scripts/" \
                    && _upgrade_step "chmod scripts/${script}" \
                        $use_sudo chmod +x "$target/scripts/${script}" \
                    && echo "  Updated: $script"
            fi
        fi
    done

    # uninstall.sh lives at the install root, not under scripts/ (the path
    # install-manifest.json records and install.sh plants). Audiobook-Manager-b49.
    install_uninstaller "$project" "$target" "$use_sudo" \
        || failed_steps+=("refresh ${target}/uninstall.sh")

    # Upgrade lib
    if [[ -d "$target/lib" ]]; then
        echo -e "${BLUE}Upgrading configuration library...${NC}"
        if [[ "$DRY_RUN" == "true" ]]; then
            echo "  [DRY-RUN] Would update: audiobook-config.sh"
        else
            _upgrade_step "copy lib/audiobook-config.sh" \
                $use_sudo cp "${project}/lib/audiobook-config.sh" "$target/lib/" \
                && echo "  Updated: audiobook-config.sh"
        fi
    fi

    # Upgrade library (web app, backend, etc.)
    if [[ -d "$target/library" ]]; then
        echo -e "${BLUE}Upgrading library components...${NC}"
        if [[ "$DRY_RUN" == "true" ]]; then
            echo "  [DRY-RUN] Would sync library/ (excluding venv, db, cache)"
        else
            local rsync_args=(
                -av --delete
                "${_NEVER_SHIP_EXCLUDES[@]}"
                --exclude='venv'
                --exclude='venv.pre-upgrade'
                --exclude='.installed-requirements.txt'
                --exclude='audiobooks.db'
                --exclude='audiobooks-dev.db'
                --exclude='testdata'
                --exclude='certs'
            )

            _upgrade_step "sync library/" \
                $use_sudo rsync "${rsync_args[@]}" "${project}/library/" "$target/library/"

            # Purge any dev artifacts a prior (pre-fix) sync left behind — the
            # library rsync's --exclude patterns shield already-present copies
            # from --delete, so this is the only thing that removes a leaked
            # .claude-session-ring.jsonl / *.backup from the served tree.
            # Runs on the target host, so it covers the --remote path too (that
            # path re-invokes this upgrade.sh on the remote). Never touches
            # venv/certs/db/testdata.
            purge_deployed_dev_artifacts "$target/library" "$use_sudo"
        fi
    fi

    # Upgrade converter
    if [[ -d "$target/converter" ]]; then
        echo -e "${BLUE}Upgrading converter...${NC}"
        if [[ "$DRY_RUN" == "true" ]]; then
            echo "  [DRY-RUN] Would sync converter/"
        else
            local rsync_args=(-av --delete "${_NEVER_SHIP_EXCLUDES[@]}")
            _upgrade_step "sync converter/" \
                $use_sudo rsync "${rsync_args[@]}" "${project}/converter/" "$target/converter/"
        fi
    fi

    # Upgrade systemd templates (stored in installation)
    if [[ -d "$target/systemd" ]]; then
        echo -e "${BLUE}Upgrading systemd templates...${NC}"
        for file in "${project}/systemd/"*; do
            if [[ -f "$file" ]]; then
                local file_name=$(basename "$file")
                if [[ "$DRY_RUN" == "true" ]]; then
                    echo "  [DRY-RUN] Would update: $file_name"
                else
                    _upgrade_step "copy systemd template ${file_name}" \
                        $use_sudo cp "$file" "$target/systemd/" \
                        && echo "  Updated: $file_name"
                fi
            fi
        done
    fi

    # Update active systemd services and helper configuration.
    # Gate only on /etc/systemd/system existing — $use_sudo is a command prefix,
    # empty when we're already root. Gating on `-n $use_sudo` was a bug that
    # skipped unit installation entirely when upgrade.sh ran under sudo.
    if [[ -d "/etc/systemd/system" ]]; then
        echo -e "${BLUE}Updating systemd service files...${NC}"

        # The unit directory is created once and never removed or recreated by
        # an upgrade (a host may keep it under version control as a directory).
        # Both levels are named so each gets its mode whatever the umask is.
        if [[ "$DRY_RUN" != "true" && ! -d "$SYSTEM_UNIT_DIR" ]]; then
            $use_sudo install -d -m 0755 -o root -g root \
                "$(dirname "$SYSTEM_UNIT_DIR")" "$SYSTEM_UNIT_DIR"
        fi

        # Copy new/updated service, target, path, and timer units, and take
        # each one's old copy out of the legacy directory
        for unit_file in "${project}/systemd/"*.service "${project}/systemd/"*.target "${project}/systemd/"*.path "${project}/systemd/"*.timer; do
            if [[ -f "$unit_file" ]]; then
                local unit_name=$(basename "$unit_file")
                if [[ "$DRY_RUN" == "true" ]]; then
                    echo "  [DRY-RUN] Would install: $unit_name"
                    if [[ -f "${SYSTEM_UNIT_LEGACY_DIR}/${unit_name}" && ! -L "${SYSTEM_UNIT_LEGACY_DIR}/${unit_name}" ]]; then
                        echo "  [DRY-RUN] Would move: $unit_name (${SYSTEM_UNIT_LEGACY_DIR} -> ${SYSTEM_UNIT_DIR})"
                    fi
                else
                    if _upgrade_step "install unit ${unit_name}" \
                        $use_sudo cp "$unit_file" "${SYSTEM_UNIT_DIR}/${unit_name}" \
                        && _upgrade_step "chmod unit ${unit_name}" \
                            $use_sudo chmod 644 "${SYSTEM_UNIT_DIR}/${unit_name}"; then
                        echo "  Installed: $unit_name"
                        _retire_legacy_unit "$unit_name" "$use_sudo"
                    fi
                fi
            fi
        done

        # Optional hardened-secrets drop-in: only when the operator's
        # derive-service-secret tool is present on this host. The stock unit
        # works without it via the /etc/audiobooks *_FILE pointer stubs.
        # See systemd/audiobook-api-derive-secrets.conf.example.
        local derive_dropin_src="${project}/systemd/audiobook-api-derive-secrets.conf.example"
        local derive_dropin_dir="/etc/systemd/system/audiobook-api.service.d"
        if [[ -x /usr/bin/derive-service-secret ]] && [[ -f "$derive_dropin_src" ]]; then
            _install_api_derive_dropin "$derive_dropin_src" "$derive_dropin_dir" "$use_sudo"
        else
            echo "  Skipped derive-secrets drop-in: /usr/bin/derive-service-secret not present (stock *_FILE pointer files remain in use)"
        fi

        # Same host-conditional pattern for the Vast.ai credential of the
        # translation drain and its independent reaper. The drain's timer ships
        # disabled and is never enabled here; see the templates' headers.
        local vast_unit vast_src vast_dir
        for vast_unit in audiobook-translation-drain audiobook-translation-reaper; do
            vast_src="${project}/systemd/${vast_unit}-derive-secrets.conf.example"
            vast_dir="/etc/systemd/system/${vast_unit}.service.d"
            if [[ -x /usr/bin/derive-service-secret ]] && [[ -f "$vast_src" ]]; then
                if [[ "$DRY_RUN" == "true" ]]; then
                    echo "  [DRY-RUN] Would install: ${vast_dir}/derive-secrets.conf"
                else
                    $use_sudo mkdir -p "$vast_dir"
                    $use_sudo install -m 0644 "$vast_src" "${vast_dir}/derive-secrets.conf"
                    echo "  Installed: ${vast_dir}/derive-secrets.conf (derive-service-secret detected)"
                fi
            else
                echo "  Skipped ${vast_unit} derive-secrets drop-in: /usr/bin/derive-service-secret not present (VAST_API_KEY_FILE must come from audiobooks.conf)"
            fi
        done

        # Patch ReadWritePaths if data dir differs from default /srv/audiobooks.
        # ProtectSystem=strict makes the filesystem read-only except for listed paths.
        # Without this, cover art extraction and other data writes silently fail.
        local conf_data_dir=""
        if [[ -f "/etc/audiobooks/audiobooks.conf" ]]; then
            conf_data_dir=$(grep -oP '^AUDIOBOOKS_DATA=\K.*' /etc/audiobooks/audiobooks.conf 2>/dev/null)
        fi
        if [[ -n "$conf_data_dir" && "$conf_data_dir" != "/srv/audiobooks" ]]; then
            local api_svc="${SYSTEM_UNIT_DIR}/audiobook-api.service"
            if [[ -f "$api_svc" ]] && sudo grep -q "ReadWritePaths=" "$api_svc" 2>/dev/null; then
                if [[ "$DRY_RUN" == "true" ]]; then
                    echo "  [DRY-RUN] Would patch ReadWritePaths += ${conf_data_dir}"
                else
                    sudo sed -i "s|ReadWritePaths=\(.*\)|ReadWritePaths=\1 ${conf_data_dir}|" "$api_svc"
                    echo "  Patched: audiobook-api.service ReadWritePaths += ${conf_data_dir}"
                    # Also update RequiresMountsFor so systemd waits for the mount
                    if sudo grep -q "RequiresMountsFor=" "$api_svc" 2>/dev/null; then
                        sudo sed -i "s|RequiresMountsFor=\(.*\)|RequiresMountsFor=\1 ${conf_data_dir}|" "$api_svc"
                        echo "  Patched: audiobook-api.service RequiresMountsFor += ${conf_data_dir}"
                    fi
                fi
            fi
        fi

        # Install/update logrotate configuration
        if [[ -f "${project}/config/logrotate-audiobooks" ]]; then
            if [[ "$DRY_RUN" == "true" ]]; then
                echo "  [DRY-RUN] Would update logrotate configuration"
            else
                sudo cp "${project}/config/logrotate-audiobooks" /etc/logrotate.d/audiobooks
                sudo chmod 644 /etc/logrotate.d/audiobooks
                echo "  Updated: /etc/logrotate.d/audiobooks"
            fi
        fi

        # Install/update tmpfiles.d configuration for runtime directories
        if [[ -f "${project}/systemd/audiobooks-tmpfiles.conf" ]]; then
            if [[ "$DRY_RUN" == "true" ]]; then
                echo "  [DRY-RUN] Would update tmpfiles.d configuration"
            else
                sudo cp "${project}/systemd/audiobooks-tmpfiles.conf" /etc/tmpfiles.d/audiobooks.conf
                sudo chmod 644 /etc/tmpfiles.d/audiobooks.conf
                # Ensure runtime directories exist
                sudo systemd-tmpfiles --create /etc/tmpfiles.d/audiobooks.conf 2>/dev/null || {
                    # Fallback: create directories manually if tmpfiles fails
                    local var_dir="${AUDIOBOOKS_VAR_DIR:-/var/lib/audiobooks}"
                    local staging="${AUDIOBOOKS_STAGING:-/tmp/audiobook-staging}"
                    local stream_audio="${AUDIOBOOKS_STREAMING_AUDIO_DIR:-${var_dir}/streaming-audio}"
                    local stream_subtitles="${AUDIOBOOKS_STREAMING_SUBTITLES_DIR:-${var_dir}/streaming-subtitles}"
                    sudo mkdir -p "${var_dir}/.control" "${var_dir}/.run" "$staging" "$stream_audio" "$stream_subtitles"
                    sudo chown -h audiobooks:audiobooks "${var_dir}/.control" "${var_dir}/.run" "$staging" "$stream_audio" "$stream_subtitles"
                    sudo chmod 755 "${var_dir}/.control"
                    sudo chmod 775 "${var_dir}/.run" "$staging"
                    sudo chmod 750 "$stream_audio"
                    sudo chmod 755 "$stream_subtitles"
                }
                echo "  Updated: tmpfiles.d/audiobooks.conf"
            fi
        fi

        # Sync Caddy files if Caddy is installed
        if command -v caddy &>/dev/null && [[ -d "${project}/caddy" ]]; then
            echo -e "${BLUE}Upgrading Caddy maintenance page...${NC}"
            local caddy_changed=false
            local caddy_dir
            caddy_dir=$(_resolve_caddy_dir)
            for caddy_file in audiobooks.conf maintenance.html unavailable.html; do
                local src="${project}/caddy/${caddy_file}"
                local dst
                if [[ "$caddy_file" == "audiobooks.conf" ]]; then
                    dst="${caddy_dir}/conf.d/audiobooks.conf"
                else
                    dst="${caddy_dir}/${caddy_file}"
                fi
                if [[ -f "$src" ]]; then
                    # For audiobooks.conf, substitute native + docker upstream ports
                    # into the two-site template (:8084 native, :8085 docker).
                    local src_content
                    if [[ "$caddy_file" == "audiobooks.conf" ]]; then
                        # Read ports directly from the installed conf file —
                        # upgrade.sh does not source it (can't safely eval
                        # arbitrary shell from a config). Shell env is a
                        # secondary override, defaults match lib/audiobook-config.sh.
                        # v8.3.2 QA drift: without this, dual-stack hosts like
                        # QA (WEB_PORT=8090) silently fell through to 8443 and
                        # Caddy :8084 proxied into the void, producing 502.
                        local native_port=""
                        local docker_port=""
                        if [[ -f "/etc/audiobooks/audiobooks.conf" ]]; then
                            native_port=$(grep -oP '^AUDIOBOOKS_WEB_PORT="?\K[^"]*' \
                                /etc/audiobooks/audiobooks.conf 2>/dev/null | head -1)
                            docker_port=$(grep -oP '^AUDIOBOOKS_DOCKER_PORT="?\K[^"]*' \
                                /etc/audiobooks/audiobooks.conf 2>/dev/null | head -1)
                        fi
                        native_port="${native_port:-${AUDIOBOOKS_WEB_PORT:-8443}}"
                        docker_port="${docker_port:-${AUDIOBOOKS_DOCKER_PORT:-8443}}"
                        src_content=$(sed -e "s|__NATIVE_PORT__|${native_port}|g" \
                            -e "s|__DOCKER_PORT__|${docker_port}|g" \
                            -e "s|__CADDY_DIR__|${caddy_dir}|g" "$src")
                    else
                        src_content=$(cat "$src")
                    fi
                    # Compare with installed version
                    if [[ ! -f "$dst" ]] || [[ "$src_content" != "$(cat "$dst" 2>/dev/null)" ]]; then
                        if [[ "$DRY_RUN" == "true" ]]; then
                            echo "  [DRY-RUN] Would update: $caddy_file"
                        else
                            sudo mkdir -p "$(dirname "$dst")"
                            echo "$src_content" | sudo tee "$dst" >/dev/null
                            caddy_changed=true
                            echo "  Updated: $caddy_file"
                        fi
                    fi
                fi
            done
            if [[ "$caddy_changed" == "true" ]]; then
                reload_caddy_report
            fi
        fi

        # Reconcile UFW rules for the audiobook stack — idempotent. Catches up
        # existing installs whose UFW preset diverged from the canonical port
        # set (see install.sh for the same block + incident note).
        if [[ "$DRY_RUN" == "false" ]] && command -v ufw &>/dev/null \
            && sudo ufw status 2>/dev/null | head -1 | grep -q "active"; then
            for port in 5001/tcp 8090/tcp 8080/tcp 8443/tcp 8084/tcp 8085/tcp; do
                if ! sudo ufw status 2>/dev/null | awk '{print $1}' | grep -qx "$port"; then
                    sudo ufw allow "$port" >/dev/null 2>&1 && echo -e "${BLUE}UFW allow: $port${NC}"
                fi
            done
        fi

        # Reload systemd to pick up changes
        if [[ "$DRY_RUN" == "false" ]]; then
            sudo systemctl daemon-reload

            # Clear any start-limit-hit / failed state on audiobook units so a
            # pre-upgrade failure (caused by the OLD unit file, a missing venv,
            # or a since-fixed config) doesn't persist past the upgrade and
            # cause the smoke probe to incorrectly flag a healthy upgrade as
            # broken. Confirmed case: v8.3.8 fixed enrichment unit's wrong
            # venv path; without reset-failed, the old start-limit-hit state
            # lingered and the probe reported "failed" even though the
            # corrected unit would start cleanly on next trigger.
            sudo systemctl reset-failed 'audiobook-*' 2>/dev/null || true

            # Enable and start the privileged helper path unit if not already running
            if _unit_file_path "audiobook-upgrade-helper.path" >/dev/null; then
                sudo systemctl enable audiobook-upgrade-helper.path 2>/dev/null || true
                sudo systemctl start audiobook-upgrade-helper.path 2>/dev/null || true
            fi
        fi
    fi

    # Update VERSION file
    if [[ "$DRY_RUN" == "false" ]]; then
        if [[ -n "$use_sudo" ]]; then
            sudo cp "${project}/VERSION" "$target/" 2>/dev/null || true
        else
            cp "${project}/VERSION" "$target/" 2>/dev/null || true
        fi

        # Build stamp: which commit this install came from (bd Audiobook-Manager-51b)
        if [[ -f "${project}/scripts/build-stamp.sh" ]]; then
            if bash "${project}/scripts/build-stamp.sh" "$project" |
                $use_sudo tee "$target/BUILD_INFO" >/dev/null; then
                $use_sudo chmod 644 "$target/BUILD_INFO"
                echo -e "${GREEN}  Build stamp: $(_build_stamp_commit <"$target/BUILD_INFO" | cut -c1-12)${NC}"
            else
                echo -e "${YELLOW}  Warning: could not write the build stamp $target/BUILD_INFO${NC}"
            fi
        fi

        # Update reference-system.yml (shipped alongside VERSION so the
        # /api/system/reference-system endpoint has its snapshot after upgrade)
        if [[ -f "${project}/docs/reference-system.yml" ]]; then
            if [[ -n "$use_sudo" ]]; then
                sudo cp "${project}/docs/reference-system.yml" "$target/" 2>/dev/null || true
            else
                cp "${project}/docs/reference-system.yml" "$target/" 2>/dev/null || true
            fi
        fi

        # Refresh install-manifest.json (shipped alongside VERSION). Before
        # this, neither install.sh nor upgrade.sh ever copied the manifest to
        # the target, so its "version" field froze at first-install and drifted
        # arbitrarily far from VERSION (prod sat at 6.6.2.6 while running
        # 8.4.0.3). The repo manifest is guarded == VERSION by
        # test_version_pin_consistency, so a straight copy keeps the installed
        # manifest — which /test Phase 9b reads to validate the deployment —
        # in lockstep. Audiobook-Manager-2ob.
        if [[ -f "${project}/install-manifest.json" ]]; then
            if [[ -n "$use_sudo" ]]; then
                sudo cp "${project}/install-manifest.json" "$target/" 2>/dev/null || true
            else
                cp "${project}/install-manifest.json" "$target/" 2>/dev/null || true
            fi
        fi

        # Update version in utilities.html
        local new_version=$(cat "${project}/VERSION" 2>/dev/null)
        if [[ -n "$new_version" ]] && [[ -f "$target/library/web-v2/utilities.html" ]]; then
            echo -e "${BLUE}Updating version in utilities.html to v${new_version}...${NC}"
            if [[ -n "$use_sudo" ]]; then
                sudo sed -i "s/· v[0-9.]*\"/· v${new_version}\"/" "$target/library/web-v2/utilities.html"
            else
                sed -i "s/· v[0-9.]*\"/· v${new_version}\"/" "$target/library/web-v2/utilities.html"
            fi
        fi

        # Bump HTML cachebust stamps so browsers don't serve stale JS/CSS from
        # the PREVIOUS deploy. Without this, every deploy of library.js or
        # library.css requires a manual ?v= bump in index.html + shell.html +
        # utilities.html — a class of bug that repeatedly caused "shipped the
        # feature, user can't see it" incidents (see v8.3.4 qalib 2000-ID
        # URL-overflow 400 as the motivating case). One stamp per deploy,
        # same across all three entrypoints. See scripts/bump-cachebust.sh.
        local bumper="${project}/scripts/bump-cachebust.sh"
        if [[ -x "$bumper" ]]; then
            local web_dir="${target}/library/web-v2"
            local stamp
            stamp=$(date +%s)
            if [[ "$DRY_RUN" == "true" ]]; then
                echo "  [DRY-RUN] Would bump cachebust stamps to ${stamp} in ${web_dir}"
            elif [[ -n "$use_sudo" ]]; then
                sudo bash "$bumper" "$stamp" "$web_dir" || echo -e "${YELLOW}  cachebust bump had a warning${NC}"
            else
                bash "$bumper" "$stamp" "$web_dir" || echo -e "${YELLOW}  cachebust bump had a warning${NC}"
            fi
        fi
    fi

    # Fix ownership of entire installation (cp/rsync don't set correct owner).
    # root:root: root executes this tree (upgrade helper, operator commands),
    # so the service account must not be able to write any of it; services
    # only read it (bd Audiobook-Manager-mnbr).
    if [[ -n "$use_sudo" ]]; then
        echo -e "${BLUE}Setting ownership to root:root...${NC}"
        if [[ "$DRY_RUN" == "true" ]]; then
            echo "  [DRY-RUN] Would run: chown -R root:root $target"
        else
            sudo chown -R root:root "$target"
        fi
    fi

    # Venv management happens EARLY (prepare_python_environment, before any file
    # copy) so a dependency failure aborts with the old code untouched.

    # Sync audible-cli isolated venv
    if [[ "$DRY_RUN" == "false" ]]; then
        local audible_venv="${AUDIOBOOKS_VAR_DIR:-/var/lib/audiobooks}/audible-venv"
        if [[ -d "$audible_venv" ]]; then
            echo -e "${BLUE}Syncing audible-cli and Playwright (library/requirements-audible.txt)...${NC}"
            # The audible venv belongs to the service account (the downloader
            # runs it), so its pip never runs as root: root would execute code
            # the account can change (bd Audiobook-Manager-mnbr). The
            # requirements file is staged where that account can read it.
            local _aud_stage _aud_runner=()
            if [[ $EUID -eq 0 ]]; then
                _aud_runner=(runuser -u audiobooks --)
            elif [[ -n "$use_sudo" ]]; then
                _aud_runner=(sudo -u audiobooks)
            fi
            if [[ ${#_aud_runner[@]} -gt 0 ]]; then
                _aud_stage=$(_make_stage_dir) && install -m 644 "${project}/library/requirements-audible.txt" "$_aud_stage/requirements-audible.txt" \
                    && "${_aud_runner[@]}" "$audible_venv/bin/pip" install --quiet --upgrade -r "$_aud_stage/requirements-audible.txt" 2>/dev/null \
                    && echo -e "${GREEN}  audible-cli synced${NC}" \
                    || echo -e "${YELLOW}  audible-cli sync had warnings (non-fatal)${NC}"
            else
                "$audible_venv/bin/pip" install --quiet --upgrade -r "${project}/library/requirements-audible.txt" 2>/dev/null \
                    && echo -e "${GREEN}  audible-cli synced${NC}" \
                    || echo -e "${YELLOW}  audible-cli sync had warnings (non-fatal)${NC}"
            fi
        else
            echo -e "${YELLOW}  audible-cli venv not found at $audible_venv — run install.sh to create${NC}"
        fi
    fi

    # Apply database schema migrations
    if [[ "$DRY_RUN" == "false" ]]; then
        apply_schema_migrations "$target" "${use_sudo}"
    fi

    # Major version: config migration + service enablement
    # Config migrations are idempotent and always run — they're the only way
    # stale config drift from older install.sh versions gets corrected.
    apply_config_migrations "$project" "${use_sudo}"

    # Data-state migrations: reclassify/backfill DB rows when crossing
    # a version boundary that changed classification or enrichment logic.
    # Version-gated (only runs when upgrade crosses the boundary), idempotent.
    if [[ "$DRY_RUN" == "false" ]]; then
        apply_data_migrations "$project" "$target" "${use_sudo}" "true"
    else
        apply_data_migrations "$project" "$target" "${use_sudo}" "false"
    fi

    # Normalize ownership + permissions BEFORE enable_new_services, not after.
    # Audiobook-Manager-0q0: when enable_new_services started using `enable --now`
    # (Audiobook-Manager-hp2 in v8.3.10), the eager service-start hit a window
    # where apply_config_migrations + apply_data_migrations had left root-owned
    # files inside $target. audiobook-api's CHDIR into /opt/audiobooks/library/
    # backend then failed with "Permission denied", systemd hit StartLimitBurst,
    # and the smoke probe declared the upgrade broken even though the late-running
    # verify_installation_permissions corrected everything immediately afterwards.
    # Running the normalize BEFORE the eager enable closes the race entirely.
    verify_installation_permissions "$target"

    # Enable (and start, via `enable --now` for runtime units) the full audiobook
    # unit set on every upgrade — not just major bumps. systemctl enable is
    # idempotent; running it unconditionally cures the v8.3.1→8.3.2 class of bug
    # where new units shipped in a patch release were never enabled, causing 502s
    # after host reboot.
    enable_new_services "${use_sudo}"

    # Refresh /usr/local/bin symlinks to point to canonical scripts
    if [[ "$target" == "/opt/audiobooks" || "$target" == "/usr/local/lib/audiobooks" ]]; then
        refresh_bin_symlinks "$target" "${use_sudo}"
    fi

    # Purge Cloudflare CDN cache so visitors get fresh assets
    if [[ "$DRY_RUN" == "false" ]]; then
        purge_cloudflare_cache
    fi

    # Run audit & cleanup (every upgrade). Pass $project so the systemd-unit
    # orphan check has an authoritative source — the release being installed —
    # rather than falling back to $SCRIPT_DIR/systemd (which is absent when
    # upgrade.sh was copied to /tmp for a from-github bootstrap).
    audit_and_cleanup "$target" "$use_sudo" "$project"

    # UID/GID uniformity check. Prompt the operator if audiobooks UID != GID,
    # which is the configuration that requires a one-time chown on Docker
    # bind-mounts when the canonical in-container UID differs. If the operator
    # opts in, invoke scripts/migrate-audiobooks-uid.sh to realign. Skipped
    # entirely in --yes mode to avoid blocking unattended upgrades on the
    # prompt — operators running with --yes can invoke the migration script
    # manually. Also skipped if already matched (UID == GID).
    if getent passwd audiobooks >/dev/null 2>&1; then
        local _ab_uid _ab_gid
        _ab_uid=$(getent passwd audiobooks | cut -d: -f3)
        _ab_gid=$(getent passwd audiobooks | cut -d: -f4)
        if [[ "$_ab_uid" != "$_ab_gid" ]] && [[ "$AUTO_YES" != "true" ]] && [[ "$DRY_RUN" != "true" ]]; then
            echo ""
            echo -e "${YELLOW}=== Service-account UID/GID not matched ===${NC}"
            echo -e "  audiobooks UID=${_ab_uid} GID=${_ab_gid}"
            echo "  Matched UID:GID simplifies Docker bind-mount portability and"
            echo "  avoids the one-time host-side chown required when the canonical"
            echo "  in-container UID differs from your host's audiobooks GID."
            echo ""
            read -rp "Align audiobooks UID == GID now? (runs migrate-audiobooks-uid.sh) [y/N]: " _ab_resp
            if [[ "${_ab_resp,,}" == "y" || "${_ab_resp,,}" == "yes" ]]; then
                local _migrator="${project}/scripts/migrate-audiobooks-uid.sh"
                if [[ -x "$_migrator" ]]; then
                    echo -e "${BLUE}Running UID/GID migration (auto-pick matched pair)...${NC}"
                    sudo bash "$_migrator" || echo -e "${YELLOW}  migration returned nonzero — review above${NC}"
                else
                    echo -e "${YELLOW}  migrate-audiobooks-uid.sh not found — skipping${NC}"
                fi
            else
                echo "  Skipped. Run 'sudo bash scripts/migrate-audiobooks-uid.sh' later if you change your mind."
            fi
            echo ""
        fi
    fi

    # Reconcile filesystem against install manifest. Default is enforce: the
    # items the reconciler acts on (PHANTOM_PATHS, OBSOLETE_ROOT_PATHS, legacy config keys listed
    # in CONFIG_CANONICAL_DEFAULTS, ${VAR} references in path-valued config keys
    # (rewritten to concrete values after a backup), stale __pycache__) are explicitly marked
    # as obsolete in the manifest — the whole point of those arrays is "this
    # must not survive." Report-only meant drift accumulated release after
    # release. Users can still opt into report mode via `RECONCILE_MODE=report`.
    if [[ -f "${project}/scripts/reconcile-filesystem.sh" ]]; then
        local recon_lib_dir="$target"
        local recon_state="${AUDIOBOOKS_VAR_DIR:-/var/lib/audiobooks}"
        local recon_log="${AUDIOBOOKS_LOGS:-/var/log/audiobooks}"
        local recon_config="${AUDIOBOOKS_CONFIG_DIR:-/etc/audiobooks}"
        local recon_systemd="$SYSTEM_UNIT_LEGACY_DIR"
        local recon_units="$SYSTEM_UNIT_DIR"
        local recon_bin="/usr/local/bin"
        local recon_caddy
        recon_caddy=$(_resolve_caddy_dir "${recon_config}/audiobooks.conf")
        if [[ "$target" != "/opt/audiobooks" && "$target" != "/usr/local/lib/audiobooks" ]]; then
            # User install
            recon_state="${HOME}/.local/state/audiobooks"
            recon_log="${HOME}/.local/state/audiobooks/logs"
            recon_config="${HOME}/.config/audiobooks"
            recon_systemd="${HOME}/.config/systemd/user"
            recon_units="$recon_systemd"
            recon_bin="${HOME}/.local/bin"
            recon_caddy="" # no Caddy on a user install
        fi
        PROJECT_DIR="$project" \
            LIB_DIR="$recon_lib_dir" \
            STATE_DIR="$recon_state" \
            LOG_DIR="$recon_log" \
            CONFIG_DIR="$recon_config" \
            CONF_FILE="${recon_config}/audiobooks.conf" \
            USE_SUDO="$use_sudo" \
            SYSTEMD_DIR="$recon_systemd" \
            UNIT_DIR="$recon_units" \
            BIN_DIR="$recon_bin" \
            CADDY_DIR="$recon_caddy" \
            RECONCILE_MODE="${RECONCILE_MODE:-enforce}" \
            DRY_RUN="$DRY_RUN" \
            bash "${project}/scripts/reconcile-filesystem.sh" || true
    fi

    # Result. Return BEFORE set -e: both callers run do_upgrade as a plain
    # command and test $? themselves (the early returns above do the same).
    if ! _report_failed_upgrade_steps "${failed_steps[@]}"; then
        return 1
    fi
    echo ""
    echo -e "${GREEN}=== Upgrade Complete ===${NC}"
    echo "New version: $(get_version "$project")"

    set -e
}

_report_failed_upgrade_steps() {
    # do_upgrade's result: 0 when no installed-file step failed; otherwise list
    # each failed step and return 1, so "Upgrade Complete" is never printed
    # over a stale installed file (Audiobook-Manager-b49).
    (($# == 0)) && return 0
    echo ""
    echo -e "${RED}=== Upgrade incomplete: $# installed-file step(s) failed ===${NC}"
    local step
    for step in "$@"; do
        echo -e "${RED}  FAILED: ${step}${NC}"
    done
    return 1
}

# -----------------------------------------------------------------------------
# Cloudflare Cache Purge (post-deploy)
# -----------------------------------------------------------------------------

_purge_privileged() {
    # Run "$@" as root for the CDN purge's reads of root-only files, NEVER
    # prompting: `sudo -n` either runs the command at once (NOPASSWD, root, or a
    # sudo timestamp still valid from the upgrade's own privileged steps) or
    # fails at once. `command` bypasses this script's sudo() wrapper, which runs
    # plain sudo — and so can prompt — whenever a terminal is attached; a purge
    # must never stop to ask for a password or hang waiting for one. It grants
    # nothing new: it succeeds only for a user whose sudo already reaches root.
    #
    # Test seam: the tests put a recording `sudo` stub first on PATH (or
    # redefine this function) to prove the privileged and refused paths without
    # real privilege. Production callers never override it.
    command sudo -n "$@"
}

_conf_key_value() {
    # Print the last assignment of KEY ($1) in the config file ($2), with
    # surrounding whitespace and one layer of matching quotes removed. Accepts
    # `KEY=value` and `KEY = value`, as lib/audiobook-config.sh, library/config.py
    # and systemd's EnvironmentFile do. The file is never sourced (it is
    # arbitrary shell); ${...} is not expanded.
    #
    # Exit status: 0 = the file was read (the key's value printed, or nothing
    # when the key is absent) or does not exist; 2 = the file exists but could
    # not be read — the caller reports it by name, never as an unset key.
    #
    # With $3 = "privileged" and a config this user cannot read, the lines are
    # read through _purge_privileged (sudo -n). Only the lines assigning KEY
    # leave the privileged grep — never the rest of the file — and the value
    # travels through pipes, never through any process's argv.
    #
    # Why a sentinel: grep exits 1 for "no match", and sudo -n also exits 1
    # when it refuses the command (a sudoers rule allowing the `true` probe but
    # not grep). So grep also reads one sentinel line from stdin, which always
    # matches: a grep that ran and read the file exits 0, a grep that could not
    # read it exits 2, and any other status means grep never ran.
    local key="$1" conf="$2" via="${3:-}" out rc=0 line val=""
    local pattern="^[[:space:]]*${key}[[:space:]]*="
    local sentinel="__audiobooks_conf_read_ok__"
    local -a read_cmd=(grep -h -E -e "$pattern" -e "^${sentinel}\$" -- "$conf" -)
    if [[ -r "$conf" ]]; then
        out=$(printf '%s\n' "$sentinel" | "${read_cmd[@]}" 2>/dev/null) || rc=$?
    elif [[ "$via" == "privileged" ]]; then
        out=$(printf '%s\n' "$sentinel" | _purge_privileged "${read_cmd[@]}" 2>/dev/null) || rc=$?
    elif [[ -e "$conf" ]]; then
        return 2
    else
        return 0
    fi
    [[ "$rc" -eq 0 ]] || return 2
    while IFS= read -r line; do
        if [[ "$line" =~ $pattern ]]; then
            val="${line#*=}"
        fi
    done <<<"$out"
    val="${val#"${val%%[![:space:]]*}"}"
    val="${val%"${val##*[![:space:]]}"}"
    if [[ "$val" =~ ^\"(.*)\"$ || "$val" =~ ^\'(.*)\'$ ]]; then
        val="${BASH_REMATCH[1]}"
    fi
    printf '%s' "$val"
}

_install_api_derive_dropin() {
    # Render the API's derive-secrets drop-in template ($1) into directory $2
    # as derive-secrets.conf. $3 is the privilege prefix ("sudo" or empty). The
    # secret-store entry that holds the Cloudflare purge token is the
    # installation's: CLOUDFLARE_PURGE_TOKEN_STORE_VAR from the environment,
    # else from the installed config. Unset or malformed -> nothing is written
    # and a drop-in installed earlier stays as it is (derive-service-secret
    # fails closed, so renaming the entry under a running host would stop its
    # API). Never fatal: the stock *_FILE pointer stubs work without it.
    # (bd Audiobook-Manager-1c32)
    local src="$1" dir="$2" use_sudo="$3"
    local key="CLOUDFLARE_PURGE_TOKEN_STORE_VAR"
    local conf="${AUDIOBOOKS_CONF:-/etc/audiobooks/audiobooks.conf}"
    local var="${CLOUDFLARE_PURGE_TOKEN_STORE_VAR:-}" rc=0
    local dest="${dir}/derive-secrets.conf"
    local kept="; an installed drop-in is left unchanged"
    if [[ -z "$var" ]]; then
        var=$(_conf_key_value "$key" "$conf" privileged) || rc=$?
        if [[ "$rc" -ne 0 ]]; then
            echo "  Skipped derive-secrets drop-in: ${conf} could not be read, so ${key} is unknown${kept}"
            return 0
        fi
    fi
    if [[ -z "$var" ]]; then
        echo "  Skipped derive-secrets drop-in: ${key} is not set (name the secret-store entry holding the Cloudflare purge token in ${conf}${kept})"
        return 0
    fi
    if [[ ! "$var" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
        echo "  Skipped derive-secrets drop-in: ${key} is not a valid variable name${kept}"
        return 0
    fi
    if [[ "$DRY_RUN" == "true" ]]; then
        echo "  [DRY-RUN] Would install: ${dest}"
        return 0
    fi
    local rendered
    rendered=$(mktemp)
    sed "s|@CLOUDFLARE_PURGE_TOKEN_STORE_VAR@|${var}|g" "$src" >"$rendered"
    $use_sudo mkdir -p "$dir"
    $use_sudo install -m 0644 "$rendered" "$dest"
    rm -f "${rendered:?}"
    echo "  Installed: ${dest} (derive-service-secret detected)"
}

_purge_conf_read() {
    # purge_cloudflare_cache's config read: KEY ($1) into the variable named
    # $2, using the caller's locals conf, conf_via, conf_unreadable and
    # sudo_refused (bash dynamic scope). A failed read marks the config
    # unreadable — named in the skip message, never reported as an unset key —
    # and stops further reads of it (no repeated sudo calls).
    local _v _rc=0
    _v=$(_conf_key_value "$1" "$conf" "$conf_via") || _rc=$?
    if [[ "$_rc" -ne 0 ]]; then
        if [[ -z "$conf_unreadable" ]]; then
            if [[ "$conf_via" == "privileged" ]]; then
                conf_unreadable="$sudo_refused"
            else
                conf_unreadable="${conf} could not be read by $(id -un); supply CF_ZONE_ID and CLOUDFLARE_PURGE_TOKEN or CLOUDFLARE_PURGE_TOKEN_FILE in the environment"
            fi
        fi
        conf_via="unreadable"
        _v=""
    fi
    printf -v "$2" '%s' "$_v"
}

purge_cloudflare_cache() {
    # Purge Cloudflare CDN cache after deploying web assets — INLINE via curl.
    # Non-fatal: if the zone ID or the token isn't configured, log and continue.
    #
    # Configuration is the installation's, the same keys the API endpoint
    # (/api/system/purge-cache) reads: CF_ZONE_ID plus CLOUDFLARE_PURGE_TOKEN or
    # a CLOUDFLARE_PURGE_TOKEN_FILE pointer, a token scoped to Zone > Cache Purge.
    # Each key comes from the environment, else from the installed config
    # (${AUDIOBOOKS_CONF:-/etc/audiobooks/audiobooks.conf}). Precedence matches
    # library/common_utils/secret_resolver.py: inline token, then the file.
    # Nothing is read from any user's home directory; with the keys unset the
    # feature is simply off.
    #
    # (The Global API Key path — X-Auth-Key/X-Auth-Email — was removed in v8.4.3:
    # it grants full account access for an operation that needs only
    # Zone > Cache Purge.)
    #
    # A CLI upgrade runs as the invoking user, not root (only the web-UI path
    # runs it as root, through the helper), and the installed config (0640
    # root:audiobooks) and token file (0400 audiobooks) are not that user's to
    # read. When a key is still needed from a file the user cannot read, the
    # read goes through the same sudo the upgrade already uses, non-interactively
    # (_purge_privileged: sudo -n), so a CLI upgrade purges like a web-UI one.
    # If sudo -n is refused or the privileged read fails, the purge is skipped
    # with a message naming the file — an unreadable file never passes for an
    # unset key — and the upgrade's exit status is unaffected (an environment
    # CLOUDFLARE_PURGE_TOKEN_FILE is still used then, with a note naming the
    # unreadable config: bd Audiobook-Manager-3q1e). No privilege is
    # used when CF_ZONE_ID and CLOUDFLARE_PURGE_TOKEN are both in the
    # environment, when every file still consulted is readable, or as root.
    # CF_ZONE_ID + CLOUDFLARE_PURGE_TOKEN_FILE in the environment with an
    # unreadable config still read it through sudo -n: an inline
    # CLOUDFLARE_PURGE_TOKEN in the config beats the file.
    local conf="${AUDIOBOOKS_CONF:-/etc/audiobooks/audiobooks.conf}"
    local conf_via="" conf_unreadable=""
    local sudo_refused="${conf} not readable by $(id -un) and sudo -n could not read it; supply CF_ZONE_ID and CLOUDFLARE_PURGE_TOKEN or CLOUDFLARE_PURGE_TOKEN_FILE in the environment"
    if [[ -e "$conf" && ! -r "$conf" ]] &&
        [[ -z "${CF_ZONE_ID:-}" || -z "${CLOUDFLARE_PURGE_TOKEN:-}" ]]; then
        # Probe with `true`, not `-v` (see _require_sudo): a refused sudo is
        # known before any read. A privileged read can still fail after the
        # probe passes; _purge_conf_read reports that the same way.
        if [[ "$EUID" -ne 0 ]] && _purge_privileged true 2>/dev/null; then
            conf_via="privileged"
        else
            conf_unreadable="$sudo_refused"
        fi
    fi

    local zone="${CF_ZONE_ID:-}"
    [[ -n "$zone" ]] || _purge_conf_read CF_ZONE_ID zone
    if [[ -z "$zone" ]]; then
        if [[ -n "$conf_unreadable" ]]; then
            echo -e "${YELLOW}  CDN cache purge skipped (${conf_unreadable})${NC}"
        else
            echo -e "${YELLOW}  CDN cache purge skipped (CF_ZONE_ID not set)${NC}"
        fi
        return 0
    fi
    if [[ ! "$zone" =~ ^[A-Za-z0-9]+$ ]]; then
        echo -e "${YELLOW}  CDN cache purge skipped (CF_ZONE_ID is not a plain zone ID)${NC}"
        return 0
    fi

    local token="${CLOUDFLARE_PURGE_TOKEN:-}"
    [[ -n "$token" ]] || _purge_conf_read CLOUDFLARE_PURGE_TOKEN token
    if [[ -z "$token" ]]; then
        local token_file="${CLOUDFLARE_PURGE_TOKEN_FILE:-}"
        [[ -n "$token_file" ]] || _purge_conf_read CLOUDFLARE_PURGE_TOKEN_FILE token_file
        if [[ -n "$token_file" ]]; then
            if [[ -r "$token_file" ]]; then
                # || keeps a read error (e.g. a directory) from aborting under set -e.
                token=$(tr -d '[:space:]' <"$token_file" 2>/dev/null) || token=""
            elif [[ "$EUID" -ne 0 ]] && token=$(_purge_privileged cat -- "$token_file" 2>/dev/null); then
                # The token comes back on the substitution's pipe and is
                # stripped in-shell: it never reaches any process's argv.
                token="${token//[[:space:]]/}"
            else
                token=""
                echo -e "${YELLOW}  Cloudflare cache purge skipped (CLOUDFLARE_PURGE_TOKEN_FILE ${token_file} not readable by $(id -un) and sudo -n could not read it)${NC}"
                return 0
            fi
            # An inline token in the unreadable config would have outranked
            # this file: purging with the file is still right, but say so.
            if [[ -n "$token" && -n "$conf_unreadable" ]]; then
                echo -e "${YELLOW}  Note: ${conf} not readable by $(id -un); an inline CLOUDFLARE_PURGE_TOKEN in it was not considered, purging with the token from CLOUDFLARE_PURGE_TOKEN_FILE${NC}"
            fi
        fi
    fi
    if [[ -z "$token" ]]; then
        if [[ -n "$conf_unreadable" ]]; then
            echo -e "${YELLOW}  Cloudflare cache purge skipped (${conf_unreadable})${NC}"
        else
            echo -e "${YELLOW}  Cloudflare cache purge skipped (no CLOUDFLARE_PURGE_TOKEN or CLOUDFLARE_PURGE_TOKEN_FILE configured)${NC}"
        fi
        return 0
    fi
    # The token goes into a curl config line; refuse anything that could break
    # out of the quoted header value.
    if [[ ! "$token" =~ ^[A-Za-z0-9._~+/=-]+$ ]]; then
        echo -e "${YELLOW}  Cloudflare cache purge skipped (configured token has unexpected characters)${NC}"
        return 0
    fi

    echo -e "${BLUE}Purging Cloudflare CDN cache...${NC}"

    # The Authorization header reaches curl on stdin (-K -), never in argv, so
    # the token does not appear in /proc/<pid>/cmdline.
    local result
    result=$(printf 'header = "Authorization: Bearer %s"\n' "$token" |
        curl -s --max-time 60 -K - -X POST "https://api.cloudflare.com/client/v4/zones/${zone}/purge_cache" \
            -H "Content-Type: application/json" \
            --data '{"purge_everything":true}') || true
    if echo "$result" | python3 -c "import sys,json;sys.exit(0 if json.load(sys.stdin).get('success') else 1)" 2>/dev/null; then
        echo -e "${GREEN}  CDN cache purged${NC}"
    else
        echo -e "${YELLOW}  CDN cache purge failed (non-fatal)${NC}"
    fi
    return 0
}

# -----------------------------------------------------------------------------
# Auth Database Safety
# -----------------------------------------------------------------------------

backup_auth_db() {
    # Back up the auth database before any file operations
    local target="$1"
    local use_sudo="$2"

    # Try to find auth database
    local auth_db=""
    for candidate in \
        "${AUDIOBOOKS_VAR_DIR:-/var/lib/audiobooks}/auth.db" \
        "$target/../auth.db"; do
        if [[ -f "$candidate" ]]; then
            auth_db="$candidate"
            break
        fi
    done

    if [[ -z "$auth_db" ]]; then
        echo -e "${YELLOW}  No auth database found — skipping auth backup${NC}"
        return 0
    fi

    local backup="${auth_db}.pre-upgrade-$(date +%Y%m%d%H%M%S)"

    if [[ "$DRY_RUN" == "true" ]]; then
        echo -e "  [DRY-RUN] Would backup: $auth_db → $backup"
        return 0
    fi

    echo -e "${BLUE}Backing up auth database...${NC}"
    echo "  Source: $auth_db"
    echo "  Backup: $backup"
    if [[ -n "$use_sudo" ]]; then
        sudo cp -p "$auth_db" "$backup"
        sudo chmod 640 "$backup"
    else
        cp -p "$auth_db" "$backup"
        chmod 640 "$backup"
    fi
    echo -e "${GREEN}  Auth database backed up${NC}"

    # Retain only the 3 most recent backups
    local backup_dir
    backup_dir=$(dirname "$auth_db")
    local backup_base
    backup_base=$(basename "$auth_db")
    local old_backups
    mapfile -t old_backups < <(find "${backup_dir}" -maxdepth 1 -name "${backup_base}.pre-upgrade-*" -printf '%T@ %p\n' 2>/dev/null | sort -rn | tail -n +4 | cut -d' ' -f2-)
    if [[ ${#old_backups[@]} -gt 0 ]]; then
        echo "  Cleaning up ${#old_backups[@]} old backup(s)..."
        for old in "${old_backups[@]}"; do
            if [[ -n "$use_sudo" ]]; then
                sudo rm -f "${old:?}"
            else
                rm -f "${old:?}"
            fi
        done
    fi
}

validate_auth_post_upgrade() {
    # Verify auth database integrity after upgrade
    local target="$1"

    local auth_db=""
    for candidate in \
        "${AUDIOBOOKS_VAR_DIR:-/var/lib/audiobooks}/auth.db" \
        "$target/../auth.db"; do
        if [[ -f "$candidate" ]]; then
            auth_db="$candidate"
            break
        fi
    done

    if [[ -z "$auth_db" ]]; then
        return 0 # No auth DB — nothing to validate
    fi

    echo -e "${BLUE}Validating auth database post-upgrade...${NC}"

    # Check if API is responding
    local api_port="${API_PORT:-5001}"
    local max_wait=10
    local waited=0
    while [[ $waited -lt $max_wait ]]; do
        if curl -s "http://localhost:${api_port}/api/system/version" >/dev/null 2>&1; then
            break
        fi
        sleep 1
        waited=$((waited + 1))
    done

    if [[ $waited -ge $max_wait ]]; then
        echo -e "${YELLOW}  API not responding on port $api_port — skipping auth validation${NC}"
        return 0
    fi

    # Query user count via API (if auth enabled)
    local status_resp
    status_resp=$(curl -s "http://localhost:${api_port}/auth/status" 2>/dev/null)
    if [[ -n "$status_resp" ]]; then
        local auth_enabled
        auth_enabled=$(echo "$status_resp" | python3 -c "import sys,json; print(json.load(sys.stdin).get('auth_enabled',False))" 2>/dev/null || echo "unknown")
        echo "  Auth enabled: $auth_enabled"
        echo -e "${GREEN}  Auth database validated — API responding${NC}"
    else
        echo -e "${YELLOW}  Could not reach /auth/status — auth may not be configured${NC}"
    fi
}

# -----------------------------------------------------------------------------
# Post-Upgrade Verification
# -----------------------------------------------------------------------------

_resolve_caddy_dir() {
    # Caddy's static dir, resolved the same way the helper sees it (systemd
    # EnvironmentFile = the installed config): env first, then the installed
    # config, then /etc/caddy. upgrade.sh never sources the config (arbitrary
    # shell), so the key is read with grep like the web ports. Only a plain
    # absolute path is accepted: the value goes into a sed expression and a
    # Caddy `root`.
    local conf="${1:-/etc/audiobooks/audiobooks.conf}"
    local dir="${AUDIOBOOKS_CADDY_DIR:-}"
    if [[ -z "$dir" && -f "$conf" ]]; then
        dir=$(grep -oP '^AUDIOBOOKS_CADDY_DIR="?\K[^"]*' "$conf" 2>/dev/null | head -1)
    fi
    if [[ -n "$dir" && ! "$dir" =~ ^/[A-Za-z0-9._/-]+$ ]]; then
        echo -e "${YELLOW}  Ignoring unsafe AUDIOBOOKS_CADDY_DIR='${dir}' — using /etc/caddy${NC}" >&2
        dir=""
    fi
    echo "${dir:-/etc/caddy}"
}

# Services the CLI stops before an upgrade and starts after, in dependency order.
# MUST list the same members as services_stop_order in scripts/upgrade-helper-process
# (a test compares them): audiobook-scheduler is a long-running Python process on
# the venv that pip rewrites, so leaving it out lets pip run under a live process;
# audiobook-stream-translate (stream-translate-daemon.sh execs the venv python) and the
# translation-monitor timers (their services run the venv python) likewise.
AUDIOBOOK_STOP_ORDER=(
    audiobook-downloader.timer
    audiobook-translation-monitor-live.timer
    audiobook-translation-monitor-sampler.timer
    audiobook-shutdown-saver
    audiobook-scheduler
    audiobook-stream-translate
    audiobook-mover
    audiobook-converter
    audiobook-redirect
    audiobook-proxy
    audiobook-api
)
AUDIOBOOK_START_ORDER=()
for ((_i = ${#AUDIOBOOK_STOP_ORDER[@]} - 1; _i >= 0; _i--)); do
    AUDIOBOOK_START_ORDER+=("${AUDIOBOOK_STOP_ORDER[_i]}")
done
unset _i

stop_services() {
    # Stop audiobook services before upgrade
    local use_sudo="$1"

    echo -e "${BLUE}Stopping audiobook services...${NC}"

    if [[ "$DRY_RUN" == "true" ]]; then
        echo "  [DRY-RUN] Would stop audiobooks services"
        return 0
    fi

    # Check if systemd services exist
    if systemctl list-units --type=service --all 2>/dev/null | grep -q "audiobook-"; then
        # System-level services
        if [[ -n "$use_sudo" ]]; then
            sudo systemctl stop audiobook.target 2>/dev/null || true
            for svc in "${AUDIOBOOK_STOP_ORDER[@]}"; do
                sudo systemctl stop "$svc" 2>/dev/null || true
            done
        elif [[ $(id -u) -eq 0 ]]; then
            # Already running as root (e.g., via sudo upgrade.sh) — no sudo prefix needed
            systemctl stop audiobook.target 2>/dev/null || true
            for svc in "${AUDIOBOOK_STOP_ORDER[@]}"; do
                systemctl stop "$svc" 2>/dev/null || true
            done
        fi
        echo -e "${GREEN}  Services stopped${NC}"
    elif systemctl --user list-units --type=service --all 2>/dev/null | grep -q "audiobook-"; then
        # User-level services
        systemctl --user stop audiobook.target 2>/dev/null || true
        for svc in audiobook-api audiobook-proxy audiobook-redirect; do
            systemctl --user stop "$svc" 2>/dev/null || true
        done
        echo -e "${GREEN}  User services stopped${NC}"
    else
        echo "  No active audiobook services found"
    fi
}

start_services() {
    # Start audiobook services after upgrade
    local use_sudo="$1"

    echo -e "${BLUE}Starting audiobook services...${NC}"

    if [[ "$DRY_RUN" == "true" ]]; then
        echo "  [DRY-RUN] Would start audiobooks services"
        return 0
    fi

    # Reload systemd to pick up any service file changes
    if [[ -n "$use_sudo" ]]; then
        sudo systemctl daemon-reload
    elif [[ $(id -u) -eq 0 ]]; then
        systemctl daemon-reload
    else
        systemctl --user daemon-reload 2>/dev/null || true
    fi

    # Check if systemd services exist
    if systemctl list-units --type=service --all 2>/dev/null | grep -q "audiobook-"; then
        # System-level services
        if [[ -n "$use_sudo" ]]; then
            sudo systemctl start audiobook.target 2>/dev/null || {
                # Fallback: start individual services
                for svc in "${AUDIOBOOK_START_ORDER[@]}"; do
                    sudo systemctl start "$svc" 2>/dev/null || true
                done
            }
        elif [[ $(id -u) -eq 0 ]]; then
            # Already running as root — no sudo prefix needed
            systemctl start audiobook.target 2>/dev/null || {
                for svc in "${AUDIOBOOK_START_ORDER[@]}"; do
                    systemctl start "$svc" 2>/dev/null || true
                done
            }
        fi
        echo -e "${GREEN}  Services started${NC}"

        # Show service status summary
        echo ""
        echo -e "${BLUE}Service status:${NC}"
        for svc in audiobook-api audiobook-proxy audiobook-converter audiobook-mover audiobook-downloader.timer; do
            local svc_state
            svc_state=$(systemctl is-active "$svc" 2>/dev/null || echo "inactive")
            if [[ "$svc_state" == "active" ]]; then
                echo -e "  $svc: ${GREEN}$svc_state${NC}"
            else
                echo -e "  $svc: ${YELLOW}$svc_state${NC}"
            fi
        done
    elif systemctl --user list-units --type=service --all 2>/dev/null | grep -q "audiobook-"; then
        # User-level services
        systemctl --user start audiobook.target 2>/dev/null || {
            for svc in audiobook-api audiobook-proxy audiobook-redirect; do
                systemctl --user start "$svc" 2>/dev/null || true
            done
        }
        echo -e "${GREEN}  User services started${NC}"
    else
        echo "  No audiobook services to start"
    fi
}

_count_links_outside_prefix() {
    # Print how many audiobook-* symlinks in bin dir $1 resolve (readlink -f,
    # every hop followed) to a path outside install prefix $2. A link that
    # cannot be resolved counts as outside. The prefix is resolved too, so a
    # prefix reached through a symlink compares like the links do.
    local bin_dir="$1" prefix link resolved count=0
    prefix=$(readlink -f "$2" 2>/dev/null) || prefix="$2"
    for link in "$bin_dir"/audiobook-*; do
        [[ -L "$link" ]] || continue
        resolved=$(readlink -f "$link" 2>/dev/null) || resolved=""
        if [[ "$resolved" != "$prefix" && "$resolved" != "$prefix"/* ]]; then
            count=$((count + 1))
        fi
    done
    echo "$count"
}

# _live_cert_dir TARGET — the cert dir the proxy loads its key from: the
# installed config library sourced in a clean environment, as the proxy's
# config resolves it (same audiobooks.conf, same library/certs default). Prints
# nothing when it cannot be resolved.
_live_cert_dir() {
    local dir
    dir=$(sudo env -i PATH=/usr/bin:/bin HOME=/root bash -c \
        'source "$1/lib/audiobook-config.sh" >/dev/null 2>&1 || exit 1; printf "%s" "${AUDIOBOOKS_CERTS:-}"' \
        _ "$1" 2>/dev/null) || dir=""
    [[ "$dir" == /* ]] && printf '%s\n' "${dir%/}"
    return 0
}

# _tree_key_readable_by_proxy TARGET — after any chown of the root:root tree:
# the key the proxy uses, when it is inside the tree, is root:audiobooks 0640
# (the proxy runs as the service account); a key left in library/certs when the
# proxy loads one elsewhere is stale and becomes root:root 0600. If the cert dir
# cannot be resolved the in-tree key stays readable, so the proxy keeps working.
# A symlinked key or certs dir is never touched (chgrp/chmod would follow it).
# bd Audiobook-Manager-mnbr, ur75.5.
_tree_key_readable_by_proxy() {
    local target="$1" live intree_dir intree
    live=$(_live_cert_dir "$target")
    intree_dir="$target/library/certs"
    intree="$intree_dir/server.key"
    if [[ -n "$live" && "$live" == "$target"/* && "$live" != "$intree_dir" ]] &&
        [[ -f "$live/server.key" && ! -L "$live/server.key" && ! -L "$live" ]]; then
        sudo chgrp audiobooks "$live/server.key" && sudo chmod 640 "$live/server.key"
    fi
    [[ -f "$intree" && ! -L "$intree" && ! -L "$intree_dir" ]] || return 0
    if [[ -z "$live" || "$live" == "$intree_dir" ]]; then
        sudo chgrp audiobooks "$intree" && sudo chmod 640 "$intree"
    else
        sudo chown root:root "$intree" && sudo chmod 600 "$intree"
    fi
}

verify_installation_permissions() {
    # Verify that installed files have correct permissions and ownership
    local target_dir="$1"
    local issues_found=0

    echo ""
    echo -e "${BLUE}Verifying installation permissions and ownership...${NC}"

    # Determine if this is a system or user installation
    local is_system=false
    [[ "$target_dir" == /opt/* ]] || [[ "$target_dir" == /usr/* ]] && is_system=true

    # MANDATORY: unconditional full-tree ownership + permission normalization.
    # Runs for every system upgrade regardless of prior state, because cp/rsync
    # (especially from dev machine with differing UIDs) may leave files owned by
    # the wrong user or with mode 700 directories, which breaks audiobook-proxy.
    if [[ "$is_system" == "true" ]]; then
        echo -n "  Normalizing ownership + permissions (entire tree)... "
        # root:root, readable by all: root runs this tree (bd Audiobook-Manager-mnbr)
        sudo chown -R root:root "$target_dir"
        sudo find "$target_dir" -type d -exec chmod 755 {} +
        sudo find "$target_dir" -type f -exec chmod 644 {} +
        sudo find "$target_dir" -type f \( -name "*.sh" -o -name "launch*.sh" \) -exec chmod 755 {} +
        # Extension-less shebang scripts under scripts/ (e.g. audiobook-api).
        # These back the /usr/local/bin/audiobook-* symlinks. Left at 644 the
        # reconciler reports 20 "missing wrapper" drift items on every upgrade.
        # converter/ too: AAXtoMP3 is run by the converter (bd ur75.5).
        local _exec_dir
        for _exec_dir in "$target_dir/scripts" "$target_dir/converter"; do
            [[ -d "$_exec_dir" ]] || continue
            while IFS= read -r -d '' _f; do
                if sudo head -c 2 "$_f" 2>/dev/null | grep -q '^#!'; then
                    sudo chmod 755 "$_f"
                fi
            done < <(sudo find "$_exec_dir" -maxdepth 2 -type f -print0)
        done
        [[ -d "$target_dir/library/venv/bin" ]] && sudo find "$target_dir/library/venv/bin" -type f -exec chmod 755 {} +
        [[ -d "$target_dir/library/audible-venv/bin" ]] && sudo find "$target_dir/library/audible-venv/bin" -type f -exec chmod 755 {} +
        local _cert_dir="${AUDIOBOOKS_CERTS:-/etc/audiobooks/certs}"
        local _var_dir="${AUDIOBOOKS_VAR_DIR:-/var/lib/audiobooks}"
        local _config_dir="${AUDIOBOOKS_CONFIG_DIR:-/etc/audiobooks}"
        [[ -f "$_cert_dir/server.key" ]] && sudo chmod 640 "$_cert_dir/server.key"
        _tree_key_readable_by_proxy "$target_dir"
        # Certificate is public content, but 0644 is the correct install mode;
        # this pass corrects a cert left at 0755 by a permissive umask or a
        # mode-preserving copy. (Matches install.sh's normalization.)
        [[ -f "$_cert_dir/server.crt" ]] && sudo chmod 644 "$_cert_dir/server.crt"
        [[ -f "$_var_dir/auth.key" ]] && sudo chmod 600 "$_var_dir/auth.key"
        [[ -f "$_var_dir/auth.db" ]] && sudo chmod 640 "$_var_dir/auth.db"
        # v8.4.0.0+ — ensure stub credential files exist for the *_FILE
        # pointer pattern (SMTP_PASS_FILE / AUDIOBOOKS_RUNPOD_API_KEY_FILE /
        # AUDIOBOOKS_RUNPOD_API_KEY_FILE / CLOUDFLARE_PURGE_TOKEN_FILE).
        # Created empty; operator populates as needed. Never overwrites
        # existing operator-curated files.
        # Single canonical definition site: OPTIONAL_CREDENTIAL_FILES in
        # scripts/install-manifest.sh (path|owner:group|mode|env-var-name) —
        # sourced in a subshell so the manifest's other arrays stay out of
        # this scope (see Audiobook-Manager-be6). The manifest was synced
        # into the target's scripts/ earlier in this upgrade; fall back to
        # the project copy next to upgrade.sh when running pre-sync.
        local _stub_manifest=""
        local _stub_candidate
        for _stub_candidate in "${target_dir}/scripts/install-manifest.sh" \
            "${SCRIPT_DIR}/scripts/install-manifest.sh"; do
            if [[ -f "$_stub_candidate" ]]; then
                _stub_manifest="$_stub_candidate"
                break
            fi
        done
        if [[ -n "$_stub_manifest" ]]; then
            local _stub_path _stub_owner _stub_mode _stub_envvar
            while IFS='|' read -r _stub_path _stub_owner _stub_mode _stub_envvar; do
                [[ -z "$_stub_path" ]] && continue
                if [[ ! -f "$_stub_path" ]]; then
                    sudo install -m "$_stub_mode" -o "${_stub_owner%%:*}" -g "${_stub_owner##*:}" /dev/null "$_stub_path"
                fi
            done < <(
                LIB_DIR="$target_dir" \
                    STATE_DIR="$_var_dir" \
                    LOG_DIR="${AUDIOBOOKS_LOGS:-/var/log/audiobooks}" \
                    CONFIG_DIR="$_config_dir" \
                    bash -c 'source "$1" && printf "%s\n" "${OPTIONAL_CREDENTIAL_FILES[@]}"' _ \
                    "$_stub_manifest"
            )
        else
            echo -e "${YELLOW}  Warning: install-manifest.sh not found — skipping credential stub creation${NC}"
        fi
        # DB directory must be owned by audiobooks so the service can create
        # SQLite WAL/SHM sidecar files. Without this, a drifted db/ owned by
        # root:root under $AUDIOBOOKS_VAR_DIR silently blocks API startup with
        # "readonly database" the first time a new migration tries to
        # ALTER/INSERT. See QA VM 2026-04-18.
        if [[ -d "$_var_dir/db" ]]; then
            sudo chown audiobooks:audiobooks "$_var_dir/db"
            sudo chmod 0750 "$_var_dir/db"
            sudo find "$_var_dir/db" -maxdepth 1 -type f -exec chown audiobooks:audiobooks {} +
        fi
        echo -e "${GREEN}OK${NC}"
    fi

    # For system installations, verify ownership is root:root for ENTIRE installation
    if [[ "$is_system" == "true" ]]; then
        echo -n "  Checking ownership (root:root)... "
        # Check for files not owned by root in the entire installation (an
        # in-tree TLS key is root:audiobooks on purpose — not counted)
        local wrong_owner
        wrong_owner=$(sudo find "$target_dir" \( ! -user root -o ! -group root \) \
            ! \( -name server.key -user root -group audiobooks \) 2>/dev/null | wc -l)

        if [[ "$wrong_owner" -gt 0 ]]; then
            echo -e "${YELLOW}fixing $wrong_owner files/dirs${NC}"
            sudo chown -R root:root "$target_dir"
            _tree_key_readable_by_proxy "$target_dir"
            issues_found=$((issues_found + 1))
        else
            echo -e "${GREEN}OK${NC}"
        fi
    fi

    # Check directory permissions (should be 755, not 700)
    echo -n "  Checking directory permissions... "
    local bad_dirs=$(find "$target_dir" -type d -perm 700 2>/dev/null | wc -l)
    if [[ "$bad_dirs" -gt 0 ]]; then
        echo -e "${YELLOW}fixing $bad_dirs directories${NC}"
        if [[ "$is_system" == "true" ]]; then
            sudo find "$target_dir" -type d -perm 700 -exec chmod 755 {} \;
        else
            find "$target_dir" -type d -perm 700 -exec chmod 755 {} \;
        fi
        issues_found=$((issues_found + 1))
    else
        echo -e "${GREEN}OK${NC}"
    fi

    # Check file permissions (should be 644 for .py, .html, .css, .js, .sql, .json, .txt)
    echo -n "  Checking file permissions... "
    local bad_files=$(find "$target_dir" \( -name "*.py" -o -name "*.html" -o -name "*.css" -o -name "*.js" -o -name "*.sql" -o -name "*.json" -o -name "*.txt" \) \( -perm 600 -o -perm 700 -o -perm 711 \) 2>/dev/null | wc -l)
    if [[ "$bad_files" -gt 0 ]]; then
        echo -e "${YELLOW}fixing $bad_files files${NC}"
        if [[ "$is_system" == "true" ]]; then
            sudo find "$target_dir" \( -name "*.py" -o -name "*.html" -o -name "*.css" -o -name "*.js" -o -name "*.sql" -o -name "*.json" -o -name "*.txt" \) \( -perm 600 -o -perm 700 -o -perm 711 \) -exec chmod 644 {} \;
        else
            find "$target_dir" \( -name "*.py" -o -name "*.html" -o -name "*.css" -o -name "*.js" -o -name "*.sql" -o -name "*.json" -o -name "*.txt" \) \( -perm 600 -o -perm 700 -o -perm 711 \) -exec chmod 644 {} \;
        fi
        issues_found=$((issues_found + 1))
    else
        echo -e "${GREEN}OK${NC}"
    fi

    # Check shell script permissions (must be 755 — readable and executable by all)
    # Without world-readable, /etc/profile.d scripts can't source shared libs like audiobook-config.sh
    echo -n "  Checking executable permissions (.sh)... "
    local bad_scripts=$(find "$target_dir" -name "*.sh" \( ! -perm -u+x -o ! -perm -a+r \) 2>/dev/null | wc -l)
    if [[ "$bad_scripts" -gt 0 ]]; then
        echo -e "${YELLOW}fixing $bad_scripts scripts${NC}"
        if [[ "$is_system" == "true" ]]; then
            sudo find "$target_dir" -name "*.sh" \( ! -perm -u+x -o ! -perm -a+r \) -exec chmod 755 {} \;
        else
            find "$target_dir" -name "*.sh" \( ! -perm -u+x -o ! -perm -a+r \) -exec chmod 755 {} \;
        fi
        issues_found=$((issues_found + 1))
    else
        echo -e "${GREEN}OK${NC}"
    fi

    # Verify every /usr/local/bin/audiobook-* link resolves inside the install
    # prefix being upgraded ($target_dir). A link anywhere else — a source
    # checkout, wherever it lives — makes production depend on a tree upgrade.sh
    # does not manage. The reference is $target_dir, not $SCRIPT_DIR: when run
    # from /opt/audiobooks, $SCRIPT_DIR is the install itself.
    # Only the trees whose links refresh_bin_symlinks manages (the same
    # condition as its call in do_upgrade) are checked: for a user or staging
    # target, a system install's links resolve elsewhere by design.
    echo -n "  Checking for project source dependencies... "
    local project_links=0
    if [[ "$target_dir" != "/opt/audiobooks" && "$target_dir" != "/usr/local/lib/audiobooks" ]]; then
        echo "n/a (/usr/local/bin links are not managed for $target_dir)"
    else
        project_links=$(_count_links_outside_prefix /usr/local/bin "$target_dir")
        if [[ "$project_links" -gt 0 ]]; then
            echo -e "${RED}WARNING: $project_links audiobook-* links in /usr/local/bin resolve outside $target_dir!${NC}"
            issues_found=$((issues_found + 1))
        else
            echo -e "${GREEN}OK (independent)${NC}"
        fi
    fi

    if [[ "$issues_found" -gt 0 ]]; then
        echo -e "${YELLOW}  Fixed $issues_found permission/ownership issues.${NC}"
    else
        echo -e "${GREEN}  All permissions and ownership verified.${NC}"
    fi
}

# -----------------------------------------------------------------------------
# GitHub Release Functions
# -----------------------------------------------------------------------------

load_release_info() {
    # Load the GitHub repository from the installation's .release-info file.
    # The web upgrade helper runs this as root and installs what it downloads,
    # so the file counts only when root owns it and its directory and no one
    # else can write either (bd Audiobook-Manager-ur75.3); otherwise the
    # built-in repository is used. The API URL is always built from a
    # validated repository name, never taken from the file.
    local target="$1"

    local info_file="" loc
    for loc in "$target/.release-info" "$target/../.release-info" "/opt/audiobooks/.release-info"; do
        if [[ -f "$loc" ]]; then
            info_file="$loc"
            break
        fi
    done

    if [[ -z "$info_file" ]]; then
        echo -e "${YELLOW}No .release-info found, using defaults${NC}"
    elif [[ -L "$info_file" ]] \
        || [[ -z "$(find "$info_file" -maxdepth 0 -user root ! -perm /022 -print 2>/dev/null)" ]] \
        || [[ -z "$(find "$(dirname -- "$info_file")" -maxdepth 0 -user root ! -perm /022 -print 2>/dev/null)" ]]; then
        echo -e "${YELLOW}Ignoring ${info_file}: it or its directory is not root-owned and protected; using defaults${NC}"
    else
        local repo
        if command -v jq &>/dev/null; then
            repo=$(jq -r '.github_repo // empty' "$info_file" 2>/dev/null)
        else
            repo=$(grep '"github_repo"' "$info_file" | sed 's/.*: *"\([^"]*\)".*/\1/')
        fi
        if [[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
            GITHUB_REPO="$repo"
        elif [[ -n "$repo" ]]; then
            echo -e "${YELLOW}Ignoring invalid github_repo in ${info_file}; using defaults${NC}"
        fi
    fi
    GITHUB_API="https://api.github.com/repos/${GITHUB_REPO}"

    echo -e "${DIM:-}GitHub repo: ${GITHUB_REPO}${NC}"
}

get_latest_release() {
    # Query GitHub API for the latest release version
    local url="${GITHUB_API}/releases/latest"
    local http_code
    local temp_body=$(mktemp)

    # Write response body to file to keep JSON handling clean
    http_code=$(curl -sL --connect-timeout 10 -o "$temp_body" -w '%{http_code}' "$url") || {
        echo -e "${RED}Failed to connect to GitHub API${NC}" >&2
        echo -e "${RED}  URL: $url${NC}" >&2
        rm -f "${temp_body:?}"
        return 1
    }

    if [[ "$http_code" != "200" ]]; then
        echo -e "${RED}GitHub API returned HTTP $http_code${NC}" >&2
        echo -e "${RED}  URL: $url${NC}" >&2
        # Show API error message if present
        if command -v jq &>/dev/null; then
            local api_msg
            api_msg=$(jq -r '.message // empty' "$temp_body" 2>/dev/null)
            [[ -n "$api_msg" ]] && echo -e "${RED}  API message: $api_msg${NC}" >&2
        fi
        rm -f "${temp_body:?}"
        return 1
    fi

    local version
    if command -v jq &>/dev/null; then
        version=$(jq -r '.tag_name // empty' "$temp_body" 2>/dev/null)
    else
        version=$(grep '"tag_name"' "$temp_body" | head -1 | sed 's/.*: *"\([^"]*\)".*/\1/')
    fi

    rm -f "${temp_body:?}"

    # Remove 'v' prefix if present
    version="${version#v}"

    if [[ -z "$version" ]]; then
        echo -e "${RED}Could not determine latest version from GitHub${NC}" >&2
        echo -e "${RED}  Response had no tag_name field${NC}" >&2
        return 1
    fi

    echo "$version"
}

get_release_asset() {
    # Print "<download url> <sha256 hex or empty>" for a release's tarball.
    # The URL must be this repository's own release download; the digest is
    # GitHub's asset digest when the API gives one (download_and_extract_release
    # falls back to the release's .sha256 file).
    local version="${1#v}"
    # The version reaches URLs; it comes from a request the service account
    # writes, so only a plain dotted version passes (no "/", no "..").
    if [[ ! "$version" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]]; then
        echo -e "${RED}Invalid release version: ${version}${NC}" >&2
        return 1
    fi
    local temp_body
    temp_body=$(mktemp)
    local prefix="https://github.com/${GITHUB_REPO}/releases/download/"

    # Try with 'v' prefix first (v3.1.0), then without (3.1.0)
    local tag url tarball_url digest
    for tag in "v${version}" "${version}"; do
        url="${GITHUB_API}/releases/tags/${tag}"
        curl -sfL --connect-timeout 10 -o "$temp_body" "$url" || continue

        tarball_url="" digest=""
        if command -v jq &>/dev/null; then
            read -r tarball_url digest < <(jq -r '[.assets[] | select(.name | endswith(".tar.gz"))][0]
                | "\(.browser_download_url // "") \(.digest // "")"' "$temp_body" 2>/dev/null)
        else
            tarball_url="${prefix}${tag}/audiobook-manager-${version}.tar.gz"
        fi
        digest="${digest#sha256:}"
        [[ "$digest" =~ ^[0-9a-f]{64}$ ]] || digest=""

        if [[ -n "$tarball_url" ]]; then
            rm -f "${temp_body:?}"
            if [[ "$tarball_url" != "$prefix"* || "$tarball_url" == *"/../"* || "$tarball_url" == *"/./"* ]]; then
                echo -e "${RED}Release download is not from ${GITHUB_REPO}: ${tarball_url}${NC}" >&2
                return 1
            fi
            echo "$tarball_url $digest"
            return 0
        fi
    done

    rm -f "${temp_body:?}"
    echo -e "${RED}Could not find release tarball for version ${version}${NC}" >&2
    return 1
}

download_and_extract_release() {
    # Download release tarball, verify its sha256, extract to temp directory.
    # $3 is the expected sha256 (hex); empty → read the release's .sha256
    # file. Nothing is extracted unless the tarball matches (bd ur75.3).
    local url="$1"
    local temp_dir="$2"
    local expected="${3:-}"
    local tarball="${temp_dir}/release.tar.gz"

    # Status messages go to stderr so they don't pollute the return value
    echo -e "${BLUE}Downloading release...${NC}" >&2
    echo "  URL: $url" >&2

    if ! curl -sfL --connect-timeout 30 -o "$tarball" "$url"; then
        echo -e "${RED}Failed to download release${NC}" >&2
        return 1
    fi

    # Verify download
    if [[ ! -s "$tarball" ]]; then
        echo -e "${RED}Downloaded file is empty${NC}" >&2
        return 1
    fi

    local size
    size=$(du -h "$tarball" | cut -f1)
    echo "  Downloaded: $size" >&2

    if [[ -z "$expected" ]]; then
        expected=$(curl -sfL --connect-timeout 30 "${url}.sha256" 2>/dev/null | awk 'NR==1{print $1}')
    fi
    if [[ ! "$expected" =~ ^[0-9a-f]{64}$ ]]; then
        echo -e "${RED}No checksum published for this release; refusing to install it${NC}" >&2
        return 1
    fi
    local actual
    actual=$(sha256sum "$tarball" | cut -d' ' -f1)
    if [[ "$actual" != "$expected" ]]; then
        echo -e "${RED}Checksum mismatch: the download is not the published release${NC}" >&2
        echo "  expected: $expected" >&2
        echo "  actual:   $actual" >&2
        return 1
    fi
    echo "  Checksum verified (sha256)" >&2

    echo -e "${BLUE}Extracting...${NC}" >&2
    if ! tar -xzf "$tarball" -C "$temp_dir"; then
        echo -e "${RED}Failed to extract tarball${NC}" >&2
        return 1
    fi

    # Find the extracted directory (flexible pattern for self-healing upgrades)
    # Try multiple patterns to handle naming changes without bootstrap problems
    local extract_dir=""
    for pattern in "audiobook-manager-*" "audiobook-*" "Audiobook-Manager-*"; do
        extract_dir=$(find "$temp_dir" -maxdepth 1 -type d -name "$pattern" 2>/dev/null | head -1)
        [[ -n "$extract_dir" ]] && break
    done

    # Fallback: find any directory that looks like a versioned release
    if [[ -z "$extract_dir" ]]; then
        extract_dir=$(find "$temp_dir" -maxdepth 1 -type d -name "*-[0-9]*" ! -name "*.tar.gz" 2>/dev/null | head -1)
    fi

    if [[ -z "$extract_dir" ]] || [[ ! -d "$extract_dir" ]]; then
        echo -e "${RED}Could not find extracted directory${NC}" >&2
        echo "  Contents of temp dir:" >&2
        ls -la "$temp_dir" >&2
        return 1
    fi

    # Only the path goes to stdout (for capture)
    echo "$extract_dir"
}

do_github_upgrade() {
    # Perform upgrade from GitHub release
    local target="$1"
    local version="${REQUESTED_VERSION:-latest}"

    echo -e "${BLUE}=== GitHub Upgrade Mode ===${NC}"
    echo ""

    # Load GitHub configuration from target installation
    load_release_info "$target"
    echo ""

    # Get current version
    local current_version
    current_version=$(get_version "$target")
    echo "Current version: $current_version"

    # Determine version to install
    local install_version
    if [[ "$version" == "latest" ]] || [[ -z "$version" ]]; then
        echo -e "${BLUE}Fetching latest version from GitHub...${NC}"
        install_version=$(get_latest_release) || {
            echo -e "${RED}Failed to get latest version${NC}"
            return 1
        }
        echo "Latest version:  $install_version"
    else
        install_version="$version"
        echo "Target version:  $install_version"
    fi

    # Check if upgrade needed
    if [[ "$current_version" == "$install_version" ]]; then
        if [[ "$FORCE" == "true" ]]; then
            echo -e "${YELLOW}Already at version $install_version, but --force specified. Proceeding.${NC}"
        else
            echo ""
            echo -e "${GREEN}Already at version $install_version - no upgrade needed.${NC}"
            return 0
        fi
    fi

    # Version comparison
    set +e
    compare_versions "$current_version" "$install_version"
    local cmp_result=$?
    set -e

    if [[ $cmp_result -eq 1 ]]; then
        echo -e "${YELLOW}Warning: Target version ($install_version) is older than current ($current_version)${NC}"
        if [[ "$AUTO_YES" != "true" ]]; then
            echo -n "Continue with downgrade? [y/N]: "
            read -r confirm
            if [[ "${confirm,,}" != "y" ]]; then
                echo "Cancelled."
                return 0
            fi
        fi
    fi

    echo ""

    # Check only mode — write preflight report and return
    if [[ "$CHECK_ONLY" == "true" ]]; then
        echo -e "${GREEN}Update available: $current_version → $install_version${NC}"

        # Write preflight report so the web UI upgrade gate is satisfied.
        # In GitHub --check mode we haven't downloaded the tarball yet, so we
        # can't diff files.  Write the fields we DO know; the rest get safe
        # defaults that won't block the subsequent upgrade.
        local var_dir="${AUDIOBOOKS_VAR_DIR:-/var/lib/audiobooks}"
        local control_dir="${var_dir}/.control"
        local preflight_file="${control_dir}/upgrade-preflight.json"

        _ensure_preflight_control_dir "$var_dir" "$control_dir"

        local is_major="false"
        local cur_major new_major
        cur_major=$(echo "$current_version" | cut -d. -f1)
        new_major=$(echo "$install_version" | cut -d. -f1)
        if [[ "$cur_major" != "$new_major" ]] && [[ "$cur_major" != "unknown" ]] && [[ "$new_major" != "unknown" ]]; then
            is_major="true"
        fi

        local timestamp
        timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

        local tmp_file
        tmp_file=$(mktemp)
        printf '{
  "timestamp": "%s",
  "source": "github:%s",
  "current_version": "%s",
  "target_version": "%s",
  "is_major": %s,
  "venv_rebuild_needed": %s,
  "config_changes": false,
  "new_services": [],
  "files_changed": -1,
  "warnings": []
}\n' \
            "$timestamp" \
            "$install_version" \
            "$current_version" \
            "$install_version" \
            "$is_major" \
            "$is_major" >"$tmp_file"

        _write_preflight_report "$control_dir" "$preflight_file" "$tmp_file"

        echo -e "${BLUE}Preflight report written: $preflight_file${NC}"
        return 0
    fi

    # Get download URL
    echo -e "${BLUE}Getting release information...${NC}"
    local tarball_url tarball_digest asset
    asset=$(get_release_asset "$install_version") || {
        echo -e "${RED}Failed to find release tarball${NC}"
        return 1
    }
    read -r tarball_url tarball_digest <<<"$asset"

    # Create temp directory — always under /tmp: TMPDIR can come from
    # configuration the service account can write, and a directory it can
    # rename entries in would let it swap the verified release (bd ur75.3)
    local temp_dir
    temp_dir=$(TMPDIR=/tmp mktemp -d)
    trap 'rm -rf '"'${temp_dir:?}'"'; _cleanup_on_exit' EXIT

    # Download and extract
    local release_dir
    release_dir=$(download_and_extract_release "$tarball_url" "$temp_dir" "$tarball_digest") || {
        echo -e "${RED}Failed to download/extract release${NC}"
        return 1
    }

    echo ""
    [[ "$DRY_RUN" == "true" ]] && echo -e "${YELLOW}=== DRY RUN MODE ===${NC}" && echo ""

    # Confirm upgrade
    if [[ "$DRY_RUN" == "false" ]] && [[ "$AUTO_YES" != "true" ]]; then
        read -r -p "Upgrade from $current_version to $install_version? [y/N]: " confirm
        if [[ "${confirm,,}" != "y" ]] && [[ "${confirm,,}" != "yes" ]]; then
            echo "Upgrade cancelled."
            return 0
        fi
        echo ""
    fi

    # Determine if we need sudo — validate up front so a non-TTY run without
    # NOPASSWD fails here with one clear message, not mid-backup
    local use_sudo=""
    if [[ ! -w "$target" ]]; then
        use_sudo="sudo"
        _require_sudo || return 1
    fi

    # Always create backup before upgrade (rolling retention: last 5 kept)
    create_backup "$target"
    echo ""

    # Backup auth database before any changes
    backup_auth_db "$target" "$use_sudo"

    # Stop services before upgrade (trap ensures restart on failure)
    _SERVICES_USE_SUDO="$use_sudo"
    if [[ "$SKIP_SERVICE_LIFECYCLE" != "true" ]]; then
        stop_services "$use_sudo"
        _SERVICES_STOPPED=true
    fi
    echo ""

    # Use the existing do_upgrade function with the extracted release.
    # Same return-code-must-be-checked discipline as the local-project path:
    # do_upgrade has errexit disabled internally, so sudo/rsync/space failures
    # return nonzero without aborting; we must catch that here to avoid
    # printing "Successfully upgraded" when no files actually changed.
    do_upgrade "$release_dir" "$target"
    upgrade_rc=$?
    if [[ "$upgrade_rc" -ne 0 ]]; then
        echo ""
        echo -e "${RED}=== GitHub upgrade FAILED (do_upgrade returned $upgrade_rc) ===${NC}"
        echo -e "${RED}Release $install_version was downloaded and extracted, but file${NC}"
        echo -e "${RED}sync into $target did NOT complete. Target may be in a partial state —${NC}"
        echo -e "${RED}some files may be new while others are old. Restarting services so the${NC}"
        echo -e "${RED}machine doesn't stay offline, but do NOT treat this as a successful upgrade.${NC}"
        if [[ "$SKIP_SERVICE_LIFECYCLE" != "true" ]]; then
            start_services "$use_sudo"
            _SERVICES_STOPPED=false
        fi
        exit "$upgrade_rc"
    fi

    echo ""

    # Start services after upgrade
    if [[ "$SKIP_SERVICE_LIFECYCLE" != "true" ]]; then
        start_services "$use_sudo"
        _SERVICES_STOPPED=false
    fi

    # Validate auth database post-upgrade
    validate_auth_post_upgrade "$target"

    # Hard gate: validate release requirements AND run functional smoke probe
    # before declaring success. See scripts/release-requirements.sh and
    # scripts/smoke_probe.sh for what's checked. The v8.3.7.1 prod regression
    # that printed "Successfully upgraded" while streaming was dead is
    # specifically what this gate prevents.
    # Skipped in dry-run (nothing was actually installed, so validation would
    # flag the un-migrated state as a hard fail).
    if [[ "$DRY_RUN" != "true" ]]; then
        if [[ -f "${release_dir}/scripts/release-requirements.sh" ]]; then
            # shellcheck source=/dev/null
            source "${release_dir}/scripts/release-requirements.sh"
            local _conf_file="${AUDIOBOOKS_CONF:-/etc/audiobooks/audiobooks.conf}"
            local _db_path="${DB_PATH:-${AUDIOBOOKS_VAR_DIR:-/var/lib/audiobooks}/db/audiobooks.db}"
            if ! validate_release_requirements "$_conf_file" "$_db_path" "$use_sudo"; then
                echo ""
                echo -e "${RED}=== Release requirements NOT satisfied — upgrade aborted ===${NC}"
                exit 1
            fi
        fi
        # Smoke probe requires running services. When the caller manages the
        # service lifecycle (in-app upgrade via upgrade-helper-process), services
        # are still stopped at this point — the helper restarts them in its
        # Step 7 and runs its own `/api/system/health` poll in Step 8. Running
        # the smoke probe here would falsely report failure (services down,
        # API unreachable) and trigger the helper's "Restoring services after
        # upgrade failure..." UI even though the upgrade itself succeeded.
        # Reported on prod 2026-04-26 during v8.3.8.13 in-app upgrade.
        if [[ -f "${release_dir}/scripts/smoke_probe.sh" && "$SKIP_SERVICE_LIFECYCLE" != "true" ]]; then
            DB_PATH="${DB_PATH:-${AUDIOBOOKS_VAR_DIR:-/var/lib/audiobooks}/db/audiobooks.db}" \
                USE_SUDO="$use_sudo" \
                EXPECTED_VERSION="$install_version" \
                bash "${release_dir}/scripts/smoke_probe.sh" || {
                echo ""
                echo -e "${RED}=== Post-upgrade smoke probe FAILED — upgrade aborted ===${NC}"
                echo -e "${RED}The release files are in place, but functional verification${NC}"
                echo -e "${RED}detected that the system is not operating correctly.${NC}"
                echo -e "${YELLOW}Review the probe output above. Re-run the probe manually:${NC}"
                echo "  sudo bash ${release_dir}/scripts/smoke_probe.sh"
                exit 1
            }
        fi
    fi

    echo ""
    echo -e "${GREEN}Successfully upgraded to version $install_version${NC}"
}

# -----------------------------------------------------------------------------
# Parse Command Line Arguments
# -----------------------------------------------------------------------------

# Source-only guard: allow test harnesses to `source upgrade.sh` to exercise
# individual functions without triggering arg-parsing or main execution.
# Activate with `UPGRADE_SH_SOURCE_ONLY=1 source upgrade.sh`.
if [[ "${UPGRADE_SH_SOURCE_ONLY:-0}" == "1" ]]; then
    # shellcheck disable=SC2317  # `exit 0` is the executed-directly fallback
    return 0 2>/dev/null || exit 0
fi

# Show usage and exit if no arguments provided
if [[ $# -eq 0 ]]; then
    show_usage
    exit 0
fi

while [[ $# -gt 0 ]]; do
    case "$1" in
        --from-project)
            PROJECT_DIR="$2"
            shift 2
            ;;
        --from-github)
            UPGRADE_SOURCE="github"
            shift
            ;;
        --version)
            REQUESTED_VERSION="$2"
            shift 2
            ;;
        --target)
            TARGET_DIR="$2"
            shift 2
            ;;
        --check)
            CHECK_ONLY=true
            shift
            ;;
        --backup)
            # Backup now runs unconditionally on every upgrade; this flag is a no-op
            # kept for backwards compatibility.
            CREATE_BACKUP=true
            shift
            ;;
        --switch-to-modular)
            SWITCH_ARCHITECTURE="modular"
            shift
            ;;
        --switch-to-monolithic)
            SWITCH_ARCHITECTURE="monolithic"
            shift
            ;;
        --remote)
            REMOTE_HOST="$2"
            shift 2
            ;;
        --user)
            REMOTE_USER="$2"
            shift 2
            ;;
        --ssh-key)
            SSH_KEY="$2"
            shift 2
            ;;
        --yes | -y)
            AUTO_YES=true
            shift
            ;;
        --force)
            FORCE=true
            shift
            ;;
        --major-version | --mv)
            MAJOR_VERSION=true
            shift
            ;;
        --dry-run)
            DRY_RUN=true
            shift
            ;;
        --skip-service-lifecycle)
            # Internal flag: upgrade-helper-process manages service start/stop.
            # Not shown in --help — callers must know this flag explicitly.
            SKIP_SERVICE_LIFECYCLE=true
            shift
            ;;
        --help | -h)
            show_usage
            exit 0
            ;;
        *)
            echo -e "${RED}Unknown option: $1${NC}"
            echo "Use --help for usage information."
            exit 1
            ;;
    esac
done

# -----------------------------------------------------------------------------
# Main
# -----------------------------------------------------------------------------

print_header

# Remote upgrade mode — deploy to remote host via SSH
if [[ -n "$REMOTE_HOST" ]]; then
    if [[ -z "$PROJECT_DIR" ]]; then
        PROJECT_DIR=$(find_project_dir) || {
            echo -e "${RED}Error: --remote requires --from-project PATH${NC}"
            exit 1
        }
    fi
    do_remote_upgrade
    exit $?
fi

# GitHub upgrade mode - different flow
if [[ "$UPGRADE_SOURCE" == "github" ]]; then
    # Find target installation
    if [[ -z "$TARGET_DIR" ]]; then
        echo -e "${BLUE}Looking for installed application...${NC}"
        TARGET_DIR=$(find_installed_dir) || {
            echo -e "${RED}Error: Cannot find installed application${NC}"
            echo "Please specify with --target PATH"
            exit 1
        }
    fi

    if [[ ! -d "$TARGET_DIR" ]]; then
        echo -e "${RED}Error: Invalid target directory: $TARGET_DIR${NC}"
        exit 1
    fi

    echo "Target: $TARGET_DIR"
    echo ""

    # Perform GitHub upgrade
    do_github_upgrade "$TARGET_DIR"
    exit $?
fi

# Project-based upgrade mode (original behavior)

# Find project directory
if [[ -z "$PROJECT_DIR" ]]; then
    echo -e "${BLUE}Looking for project directory...${NC}"
    PROJECT_DIR=$(find_project_dir) || {
        echo -e "${RED}Error: Cannot find project directory${NC}"
        echo "Please specify with --from-project PATH or use --from-github"
        exit 1
    }
fi

if [[ ! -d "$PROJECT_DIR" ]] || [[ ! -f "$PROJECT_DIR/install.sh" ]]; then
    echo -e "${RED}Error: Invalid project directory: $PROJECT_DIR${NC}"
    exit 1
fi

echo "Project: $PROJECT_DIR"

# Find target installation
if [[ -z "$TARGET_DIR" ]]; then
    echo -e "${BLUE}Looking for installed application...${NC}"
    TARGET_DIR=$(find_installed_dir) || {
        echo -e "${RED}Error: Cannot find installed application${NC}"
        echo "Please specify with --target PATH"
        exit 1
    }
fi

if [[ ! -d "$TARGET_DIR" ]]; then
    echo -e "${RED}Error: Invalid target directory: $TARGET_DIR${NC}"
    exit 1
fi

echo "Target:  $TARGET_DIR"
echo ""

# ─── Production safety gate ─────────────────────────────────────────────────
# Deploying to local production (/opt/audiobooks) requires the current git
# HEAD to be a tagged release. This prevents dev/feature code from reaching
# production accidentally. Remote deploys (QA/test VMs) are unaffected —
# the --remote path exits before reaching this point.
if [[ "$TARGET_DIR" == "/opt/audiobooks" ]] && [[ -z "$REMOTE_HOST" ]] && [[ "$PROJECT_DIR" != /tmp/audiobook-upgrade-* ]]; then
    head_tag=$(git -C "$PROJECT_DIR" tag --points-at HEAD 2>/dev/null | grep -E '^v[0-9]' | head -1)
    if [[ -z "$head_tag" ]]; then
        echo -e "${RED}${BOLD}PRODUCTION SAFETY GATE${NC}"
        echo -e "${RED}Refusing to deploy to /opt/audiobooks — HEAD is not a tagged release.${NC}"
        echo ""
        echo -e "  Current HEAD: $(git -C "$PROJECT_DIR" log -1 --format='%h %s' 2>/dev/null)"
        echo -e "  Latest tag:   $(git -C "$PROJECT_DIR" describe --tags --abbrev=0 2>/dev/null || echo 'none')"
        echo ""
        echo -e "${YELLOW}Production only receives tagged releases created via /git-release.${NC}"
        echo -e "${YELLOW}To deploy to a test/QA VM, use: --remote HOST${NC}"
        exit 1
    fi
    echo -e "${GREEN}Production release tag: $head_tag${NC}"
fi

# Check for updates
if ! check_for_updates "$PROJECT_DIR" "$TARGET_DIR"; then
    # No upgrade needed — but still ensure schema + data migrations are applied
    # (handles cases where code was deployed but migrations didn't run, or
    # where a prior upgrade silently no-op'd a data migration and we need a
    # re-apply sweep to bring the DB into spec).
    local_use_sudo=""
    [[ ! -w "$TARGET_DIR" ]] && local_use_sudo="true"
    apply_schema_migrations "$TARGET_DIR" "$local_use_sudo"
    apply_data_migrations "$PROJECT_DIR" "$TARGET_DIR" "$local_use_sudo" "false"
    exit 0
fi

if [[ "$CHECK_ONLY" == "true" ]]; then
    # Generate preflight report during --check so the upgrade can proceed without re-running
    generate_preflight "$PROJECT_DIR" "$TARGET_DIR"
    exit 0
fi

echo ""
[[ "$DRY_RUN" == "true" ]] && echo -e "${YELLOW}=== DRY RUN MODE ===${NC}" && echo ""

# Validate preflight report before proceeding (--force bypasses)
if [[ "$DRY_RUN" == "false" ]]; then
    if ! validate_preflight "$PROJECT_DIR"; then
        echo ""
        echo -e "${YELLOW}Tip: Run with --force to skip preflight validation (not recommended).${NC}"
        exit 1
    fi
    echo ""
fi

# Confirm upgrade
if [[ "$DRY_RUN" == "false" ]] && [[ "$AUTO_YES" != "true" ]]; then
    read -r -p "Proceed with upgrade? [y/N]: " confirm
    if [[ "${confirm,,}" != "y" ]] && [[ "${confirm,,}" != "yes" ]]; then
        echo "Upgrade cancelled."
        exit 0
    fi
    echo ""
fi

# Re-run preflight to detect drift between --check and upgrade execution
# (catches cases where files changed or a different version was deployed in the gap)
if [[ "$DRY_RUN" == "false" ]] && [[ "$FORCE" != "true" ]]; then
    generate_preflight "$PROJECT_DIR" "$TARGET_DIR"
fi

# Always create backup before upgrade (rolling retention: last 5 kept)
create_backup "$TARGET_DIR"
echo ""

# Determine if we need sudo for service operations
use_sudo=""
if [[ ! -w "$TARGET_DIR" ]]; then
    use_sudo="true"
fi

# Backup auth database before any changes
backup_auth_db "$TARGET_DIR" "$use_sudo"

# Stop services before upgrade (trap ensures restart on failure)
_SERVICES_USE_SUDO="$use_sudo"
if [[ "$SKIP_SERVICE_LIFECYCLE" != "true" ]]; then
    stop_services "$use_sudo"
    _SERVICES_STOPPED=true
fi
echo ""

# Perform upgrade. `do_upgrade` disables errexit internally (functions like
# compare_versions return nonzero for flow control), so the return code must
# be captured and checked HERE — otherwise a mid-run failure (sudo credential
# prompt in a non-interactive shell, rsync permission error, out-of-disk)
# proceeds silently to "Upgrade complete!" with an unchanged target.
do_upgrade "$PROJECT_DIR" "$TARGET_DIR"
upgrade_rc=$?
if [[ "$upgrade_rc" -ne 0 ]]; then
    echo ""
    echo -e "${RED}=== Upgrade FAILED (do_upgrade returned $upgrade_rc) ===${NC}"
    echo -e "${RED}Target may be in a partial state — the installed version could still${NC}"
    echo -e "${RED}be the OLD version, or some files may be new while others are old.${NC}"
    echo -e "${RED}Restarting services to avoid leaving the machine offline, but do NOT${NC}"
    echo -e "${RED}treat this as a successful upgrade.${NC}"
    if [[ "$SKIP_SERVICE_LIFECYCLE" != "true" ]]; then
        start_services "$use_sudo"
        _SERVICES_STOPPED=false
    fi
    exit "$upgrade_rc"
fi

# Start services after upgrade
echo ""
if [[ "$SKIP_SERVICE_LIFECYCLE" != "true" ]]; then
    start_services "$use_sudo"
    _SERVICES_STOPPED=false
fi

# Validate auth database post-upgrade
validate_auth_post_upgrade "$TARGET_DIR"

# Handle architecture switching if requested
if [[ -n "$SWITCH_ARCHITECTURE" ]]; then
    echo ""
    switch_architecture "$TARGET_DIR" "$SWITCH_ARCHITECTURE" "$use_sudo"
fi

# Show current architecture
echo ""
current_arch=$(detect_architecture "$TARGET_DIR")
echo -e "${BLUE}API Architecture:${NC} $current_arch"

# Hard gate: validate release requirements AND run functional smoke probe
# before printing "Upgrade complete!". The project-tree upgrade path uses
# PROJECT_DIR's scripts since the source tree is authoritative here.
# Skipped in dry-run (nothing was actually installed, so validation would
# flag the un-migrated state as a hard fail).
if [[ "$DRY_RUN" != "true" ]]; then
    _new_version=$(get_version "$PROJECT_DIR")
    if [[ -f "${PROJECT_DIR}/scripts/release-requirements.sh" ]]; then
        # shellcheck source=/dev/null
        source "${PROJECT_DIR}/scripts/release-requirements.sh"
        _conf_file="${AUDIOBOOKS_CONF:-/etc/audiobooks/audiobooks.conf}"
        _db_path="${DB_PATH:-${AUDIOBOOKS_VAR_DIR:-/var/lib/audiobooks}/db/audiobooks.db}"
        if ! validate_release_requirements "$_conf_file" "$_db_path" "$use_sudo"; then
            echo ""
            echo -e "${RED}=== Release requirements NOT satisfied — upgrade aborted ===${NC}"
            exit 1
        fi
    fi
    # See companion comment above the release-tarball smoke probe — when
    # SKIP_SERVICE_LIFECYCLE=true the caller (upgrade-helper-process) is
    # responsible for service start AND post-start verification, so a
    # smoke probe run here (services still stopped) would fire a false
    # failure and surface "Restoring services after upgrade failure..." in
    # the in-app upgrade UI.
    if [[ -f "${PROJECT_DIR}/scripts/smoke_probe.sh" && "$SKIP_SERVICE_LIFECYCLE" != "true" ]]; then
        DB_PATH="${DB_PATH:-${AUDIOBOOKS_VAR_DIR:-/var/lib/audiobooks}/db/audiobooks.db}" \
            USE_SUDO="$use_sudo" \
            EXPECTED_VERSION="$_new_version" \
            bash "${PROJECT_DIR}/scripts/smoke_probe.sh" || {
            echo ""
            echo -e "${RED}=== Post-upgrade smoke probe FAILED — upgrade aborted ===${NC}"
            echo -e "${RED}Files are in place but functional verification detected broken state.${NC}"
            echo -e "${YELLOW}Review the probe output above. Re-run the probe:${NC}"
            echo "  sudo bash ${PROJECT_DIR}/scripts/smoke_probe.sh"
            exit 1
        }
    fi
fi

echo ""
echo -e "${GREEN}Upgrade complete!${NC}"
