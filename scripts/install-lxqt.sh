#!/usr/bin/env bash
# install-lxqt.sh — install the CoLinux LXQt desktop on a minimal,
# already-running Debian system.
#
# The ISO build does this automatically via config/package-lists/lxqt.list.chroot
# and live-build hooks. This script is the equivalent for a machine that
# already has a minimal Debian 12 installed: it reads the *same* package list
# file (single source of truth — no duplicated package names here), selects
# SDDM as the display manager, and installs with --no-install-recommends.
#
# Usage:
#   scripts/install-lxqt.sh           install LXQt (needs root/sudo)
#   scripts/install-lxqt.sh --dry-run print the commands, change nothing
#   scripts/install-lxqt.sh --tune    also apply RAM tuning afterwards
#                                     (disable-services.sh + tune-memory.sh)
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
LIST_FILE="$REPO_ROOT/config/package-lists/lxqt.list.chroot"

DRY_RUN=0
TUNE=0

log() { printf '[install-lxqt] %s\n' "$*"; }
die() {
    printf '[install-lxqt] ERROR: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<'EOF'
Usage: scripts/install-lxqt.sh [--dry-run] [--tune] [--help]

Installs the CoLinux LXQt package set (from config/package-lists/lxqt.list.chroot)
onto the running Debian system, with SDDM as display manager.

  --dry-run  print commands instead of executing (no root required)
  --tune     afterwards run disable-services.sh and tune-memory.sh to apply
             the CoLinux RAM optimisations to the running system
  -h, --help show this help
EOF
}

ORIG_ARGS=("$@")
while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --tune) TUNE=1 ;;
        -h|--help) usage; exit 0 ;;
        *) printf '[install-lxqt] ERROR: unknown argument: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

[ -f "$LIST_FILE" ] || die "package list not found: $LIST_FILE"

# Read the package list: strip comments/blank lines. This file is the single
# source of truth shared with the ISO build — edit it there, not here.
mapfile -t PACKAGES < <(sed -e 's/#.*$//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^$/d' "$LIST_FILE")
[ "${#PACKAGES[@]}" -gt 0 ] || die "no packages parsed from $LIST_FILE"
log "parsed ${#PACKAGES[@]} packages from config/package-lists/lxqt.list.chroot"

print_command() {
    local arg
    printf '+'
    for arg in "$@"; do
        printf ' %q' "$arg"
    done
    printf '\n'
}

if [ "$DRY_RUN" -eq 1 ]; then
    print_command bash -c 'echo "sddm shared/default-x-display-manager select sddm" | debconf-set-selections'
    print_command apt-get update
    print_command apt-get install -y --no-install-recommends "${PACKAGES[@]}"
    print_command systemctl enable sddm.service
    print_command systemctl set-default graphical.target
    [ "$TUNE" -eq 1 ] && log "(--tune would then run disable-services.sh and tune-memory.sh)"
    exit 0
fi

# --- privileges -----------------------------------------------------------------
if [ "$(id -u)" -ne 0 ]; then
    if command -v sudo >/dev/null 2>&1; then
        log "root privileges are required — re-running with sudo"
        exec sudo "$SCRIPT_DIR/install-lxqt.sh" "${ORIG_ARGS[@]}"
    fi
    die "please re-run as root: sudo $0 ${ORIG_ARGS[*]}"
fi

export DEBIAN_FRONTEND=noninteractive

# Select SDDM before installing so sddm's postinst registers it as the
# default display manager without an interactive debconf prompt.
if command -v debconf-set-selections >/dev/null 2>&1; then
    printf '%s\n' 'sddm shared/default-x-display-manager select sddm' | debconf-set-selections
else
    log "WARNING: debconf-set-selections not found; SDDM will be enabled manually"
fi

log "apt-get update"
apt-get update

log "installing LXQt package set (${#PACKAGES[@]} packages, no recommends)"
apt-get install -y --no-install-recommends "${PACKAGES[@]}"

if command -v systemctl >/dev/null 2>&1; then
    systemctl enable sddm.service || log "WARNING: could not enable sddm.service (is systemd running?)"
    systemctl set-default graphical.target || log "WARNING: could not set graphical.target as default"
fi

if [ "$TUNE" -eq 1 ]; then
    log "--tune: applying CoLinux RAM optimisations to the running system"
    if [ -x "$REPO_ROOT/scripts/disable-services.sh" ]; then
        "$REPO_ROOT/scripts/disable-services.sh"
    else
        log "WARNING: scripts/disable-services.sh not found, skipping"
    fi
    if [ -x "$REPO_ROOT/scripts/tune-memory.sh" ]; then
        "$REPO_ROOT/scripts/tune-memory.sh"
    else
        log "WARNING: scripts/tune-memory.sh not found, skipping"
    fi
fi

log "done — reboot to start the LXQt session (sddm, graphical.target)"
