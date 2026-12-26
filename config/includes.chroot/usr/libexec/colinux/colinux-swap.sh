#!/bin/sh
# colinux-swap.sh — CoLinux first-boot swap setup.
#
# Installed as /usr/libexec/colinux/colinux-swap.sh and run by
# colinux-swap.service. Policy:
#   1. If ZRAM swap is already active, do nothing (ZRAM is the CoLinux
#      default — see /etc/default/zramswap).
#   2. On the live system (boot=live cmdline, or overlay rootfs) do nothing:
#      a swap *file* would live on a tmpfs/overlay and consume the very RAM
#      it is meant to protect. ZRAM covers the live case.
#   3. On an installed system with a real, writable disk root, create
#      /swapfile (COLINUX_SWAP_MB, default 1024 MiB), mkswap, swapon at a
#      lower priority than ZRAM, and persist it in /etc/fstab.
#
# Idempotent: safe to run any number of times. --dry-run (or
# COLINUX_DRY_RUN=1) prints the plan without touching anything. Intended to
# run as root from the systemd unit; COLINUX_ROOT prefixes paths for testing.
set -eu

ROOT="${COLINUX_ROOT:-}"
SWAP_MB="${COLINUX_SWAP_MB:-1024}"
DRY_RUN="${COLINUX_DRY_RUN:-0}"
[ "${1:-}" = "--dry-run" ] && DRY_RUN=1

case "$SWAP_MB" in
    ''|*[!0-9]*) echo "colinux-swap: COLINUX_SWAP_MB must be a number (got '$SWAP_MB')" >&2; exit 2 ;;
esac

log() { printf '[colinux-swap] %s\n' "$*" ; }
run() {
    if [ "$DRY_RUN" = "1" ]; then
        printf '+'
        for a in "$@"; do printf ' %s' "$a"; done
        printf '\n'
    else
        "$@"
    fi
}

# --- 1. ZRAM already provides swap? -------------------------------------------
if [ -r /proc/swaps ] && awk 'NR > 1 && $1 ~ /zram/ { found = 1 } END { exit(found ? 0 : 1) }' /proc/swaps; then
    log "ZRAM swap already active — nothing to do"
    exit 0
fi

# --- 2. Live system? -----------------------------------------------------------
is_live=0
if grep -qw 'boot=live' /proc/cmdline 2>/dev/null; then
    is_live=1
elif [ -z "$ROOT" ] && command -v findmnt >/dev/null 2>&1; then
    [ "$(findmnt -n -o FSTYPE / 2>/dev/null || true)" = "overlay" ] && is_live=1
fi
if [ "$is_live" = "1" ]; then
    log "live system detected — skipping swapfile (it would use RAM, not disk); ZRAM is the live swap"
    exit 0
fi

# --- 3. Installed system: ensure a swapfile ------------------------------------
if [ "$DRY_RUN" != "1" ] && [ -z "$ROOT" ] && [ "$(id -u)" -ne 0 ]; then
    echo "colinux-swap: must run as root (or use --dry-run)" >&2
    exit 1
fi

SWAPFILE="$ROOT/swapfile"

if [ -r /proc/swaps ] && awk -v f="$SWAPFILE" 'NR > 1 && $1 == f { found = 1 } END { exit(found ? 0 : 1) }' /proc/swaps; then
    log "$SWAPFILE already active — nothing to do"
    exit 0
fi

# Free-space check (skip actual check in dry-run: print it instead).
NEED_KB=$((SWAP_MB * 1024))
if [ "$DRY_RUN" = "1" ]; then
    printf '+ check at least %s KiB free on %s\n' "$NEED_KB" "${ROOT:-/}"
else
    AVAIL_KB="$(df -Pk "${ROOT:-/}" | awk 'NR == 2 { print $4 }')"
    case "$AVAIL_KB" in ''|*[!0-9]*) AVAIL_KB=0 ;; esac
    if [ "$AVAIL_KB" -lt "$NEED_KB" ]; then
        log "WARNING: only ${AVAIL_KB} KiB free, need ${NEED_KB} KiB for a ${SWAP_MB} MiB swapfile — skipping"
        exit 0
    fi
fi

if [ ! -f "$SWAPFILE" ]; then
    log "creating ${SWAP_MB} MiB swapfile at $SWAPFILE"
    if [ "$DRY_RUN" != "1" ]; then
        rm -f "$SWAPFILE"
        fallocate -l "${SWAP_MB}M" "$SWAPFILE" 2>/dev/null \
            || dd if=/dev/zero of="$SWAPFILE" bs=1M count="$SWAP_MB" status=none
        chmod 600 "$SWAPFILE"
    else
        run fallocate -l "${SWAP_MB}M" "$SWAPFILE"
        run chmod 600 "$SWAPFILE"
    fi
fi

# mkswap is a no-op conceptually if the file is already a swap area, but it
# is cheap and makes re-runs self-healing after a truncated file.
run mkswap "$SWAPFILE"
run swapon --priority 10 "$SWAPFILE"

# Persist in fstab (installed systems). Create a minimal fstab if absent.
FSTAB="$ROOT/etc/fstab"
if [ "$DRY_RUN" = "1" ]; then
    printf '+ ensure "%s none swap sw,pri=10 0 0" in %s\n' "$SWAPFILE" "$FSTAB"
else
    touch "$FSTAB"
    if ! grep -q '^[^#].*[[:space:]]swap[[:space:]]' "$FSTAB" 2>/dev/null; then
        printf '%s none swap sw,pri=10 0 0\n' "$SWAPFILE" >> "$FSTAB"
        log "added swapfile entry to $FSTAB"
    fi
fi

log "done"
