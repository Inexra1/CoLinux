#!/usr/bin/env bash
# disable-services.sh — mask CoLinux's non-essential services on a running
# system (or a staged root), and restore them again with --restore.
#
# This is the runtime counterpart of config/hooks/normal/0300-*.chroot: the
# ISO build masks the same units during the build; this script lets you
# apply or undo the policy on an already-installed Debian/CoLinux system,
# e.g. after `scripts/install-lxqt.sh --tune`.
#
# Usage:
#   scripts/disable-services.sh                  mask + stop on this system
#   scripts/disable-services.sh --restore        unmask + enable again
#   scripts/disable-services.sh --root DIR       operate on a staged tree
#   scripts/disable-services.sh --dry-run        print actions, change nothing
#
# Keep MASK_UNITS / DISABLE_TIMERS in sync with the 0300 hook.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

MASK_UNITS=(
    cups.service cups.socket cups-browsed.service
    avahi-daemon.service avahi-daemon.socket
    ModemManager.service
    bluetooth.service
    systemd-resolved.service
    rsyslog.service
    snapd.service snapd.socket snapd.seeded.service
    packagekit.service colord.service switcheroo-control.service geoclue.service
    tracker-miner-fs-3.service tracker-extract-3.service
    gnome-software.service
)
DISABLE_TIMERS=(
    apt-daily.timer apt-daily-upgrade.timer man-db.timer
)

ROOT="/"
DRY_RUN=0
RESTORE=0

log() { printf '[disable-services] %s\n' "$*"; }
die() {
    printf '[disable-services] ERROR: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<'EOF'
Usage: scripts/disable-services.sh [--restore] [--root DIR] [--dry-run] [--help]

Masks (or with --restore, unmasks) the CoLinux-trimmed systemd units:
cups, avahi-daemon, ModemManager, bluetooth, systemd-resolved, rsyslog,
snapd, packagekit, colord, switcheroo-control, geoclue, tracker, and
disables the apt-daily/man-db timers.

  --restore     undo masking; re-enable the units (also stops the timers
                from being disabled: they are re-enabled)
  --root DIR    operate on a staged filesystem tree instead of "/"
                (manual symlink method; no root privileges needed)
  --dry-run     print what would happen, change nothing
  -h, --help    show this help

On the running system (no --root) this uses systemctl to stop/disable/
mask, so daemons stop immediately without a reboot. With --root it only
edits the tree (symlinks in <DIR>/etc/systemd/system), which is how the
ISO build hook behaves; changes apply at next boot of that tree.
EOF
}

ORIG_ARGS=("$@")
while [ "$#" -gt 0 ]; do
    case "$1" in
        --restore) RESTORE=1 ;;
        --dry-run) DRY_RUN=1 ;;
        --root) shift; [ "$#" -gt 0 ] || die "--root requires a directory argument"; ROOT="$1" ;;
        --root=*) ROOT="${1#--root=}" ;;
        -h|--help) usage; exit 0 ;;
        *) printf '[disable-services] ERROR: unknown argument: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

# Normalise: ROOT="/" means the running system.
if [ "$ROOT" = "/" ]; then
    LIVE=1
else
    LIVE=0
    ROOT="${ROOT%/}"
    [ -d "$ROOT" ] || die "root directory does not exist: $ROOT"
fi
if [ "$LIVE" -eq 1 ]; then SYS_DIR="/etc/systemd/system"; else SYS_DIR="$ROOT/etc/systemd/system"; fi

print_cmd() {
    local arg
    printf '  +'
    for arg in "$@"; do
        printf ' %q' "$arg"
    done
    printf '\n'
}

# --- manual (staged-tree) implementation -------------------------------------
mask_tree() {
    local unit="$1"
    if [ "$DRY_RUN" -eq 1 ]; then
        print_cmd ln -sf /dev/null "$SYS_DIR/$unit"
        return 0
    fi
    mkdir -p "$SYS_DIR"
    ln -sf /dev/null "$SYS_DIR/$unit"
    log "masked $unit"
}
unmask_tree() {
    local unit="$1"
    if [ "$DRY_RUN" -eq 1 ]; then
        print_cmd rm -f "$SYS_DIR/$unit"
        return 0
    fi
    if [ -L "$SYS_DIR/$unit" ] && [ "$(readlink "$SYS_DIR/$unit")" = "/dev/null" ]; then
        rm -f "$SYS_DIR/$unit"
        log "unmasked $unit"
    fi
}
disable_timer_tree() {
    local unit="$1" wants
    if [ "$DRY_RUN" -eq 1 ]; then
        print_cmd rm -f "$SYS_DIR"/*.wants/"$unit"
        return 0
    fi
    for wants in "$SYS_DIR"/*.wants; do
        [ "$wants" = "$SYS_DIR/*.wants" ] && continue
        rm -f "$wants/$unit"
    done
    log "disabled timer $unit"
}

# --- privilege handling --------------------------------------------------------
# Needed only when editing the live system (or a tree we cannot write).
if [ "$DRY_RUN" -eq 0 ] && [ "$LIVE" -eq 1 ] && [ "$(id -u)" -ne 0 ]; then
    if command -v sudo >/dev/null 2>&1; then
        log "root privileges are required — re-running with sudo"
        exec sudo "$SCRIPT_DIR/disable-services.sh" "${ORIG_ARGS[@]}"
    fi
    die "please re-run as root: sudo $0 ${ORIG_ARGS[*]}"
fi

if [ "$LIVE" -eq 1 ] && [ "$DRY_RUN" -eq 0 ] && ! command -v systemctl >/dev/null 2>&1; then
    die "systemctl not found; use --root DIR for manual (symlink) masking"
fi

# --- apply ---------------------------------------------------------------------
if [ "$DRY_RUN" -eq 1 ]; then
    log "dry-run mode — nothing will be changed (target: $ROOT, restore: $RESTORE)"
fi

if [ "$RESTORE" -eq 1 ]; then
    log "restoring CoLinux-masked units (target: $ROOT)"
    if [ "$LIVE" -eq 1 ]; then
        for unit in "${MASK_UNITS[@]}" "${DISABLE_TIMERS[@]}"; do
            if [ "$DRY_RUN" -eq 1 ]; then
                print_cmd systemctl unmask "$unit"
                print_cmd systemctl enable "$unit"
            else
                systemctl unmask "$unit" 2>/dev/null || true
                systemctl enable "$unit" 2>/dev/null || log "WARNING: could not enable $unit (not installed?)"
            fi
        done
    else
        for unit in "${MASK_UNITS[@]}"; do unmask_tree "$unit"; done
        log "note: staged-tree restore only removed mask symlinks; re-enabling"
        log "      units' [Install] wants links is left to the package/boot logic"
    fi
else
    log "masking non-essential services (target: $ROOT)"
    if [ "$LIVE" -eq 1 ]; then
        for unit in "${MASK_UNITS[@]}"; do
            if [ "$DRY_RUN" -eq 1 ]; then
                print_cmd systemctl stop "$unit"
                print_cmd systemctl disable "$unit"
                print_cmd systemctl mask "$unit"
            else
                systemctl stop "$unit" >/dev/null 2>&1 || true
                systemctl disable "$unit" >/dev/null 2>&1 || true
                if systemctl mask "$unit" >/dev/null 2>&1; then
                    log "masked $unit"
                else
                    # Fall back to the symlink systemctl itself creates.
                    mkdir -p "$SYS_DIR"
                    ln -sf /dev/null "$SYS_DIR/$unit"
                    log "masked $unit (symlink fallback)"
                fi
            fi
        done
        for unit in "${DISABLE_TIMERS[@]}"; do
            if [ "$DRY_RUN" -eq 1 ]; then
                print_cmd systemctl disable --now "$unit"
            else
                systemctl disable --now "$unit" >/dev/null 2>&1 || true
                log "disabled timer $unit"
            fi
        done
    else
        for unit in "${MASK_UNITS[@]}"; do mask_tree "$unit"; done
        for unit in "${DISABLE_TIMERS[@]}"; do disable_timer_tree "$unit"; done
    fi
fi

if [ "$DRY_RUN" -eq 1 ]; then
    log "dry-run complete — no changes made"
else
    if [ "$LIVE" -eq 1 ]; then
        log "done. Revert with: scripts/disable-services.sh --restore"
    else
        log "done. Revert with: scripts/disable-services.sh --restore --root $ROOT"
    fi
fi
