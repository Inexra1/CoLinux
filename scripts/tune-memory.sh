#!/usr/bin/env bash
# tune-memory.sh — apply (or restore) CoLinux memory tuning on a running
# system: sysctl (swappiness & friends), ZRAM swap, and an on-disk swapfile
# for installed systems.
#
# This is the runtime counterpart of the ISO configuration in
# config/includes.chroot/etc/sysctl.d/99-colinux-lowram.conf,
# etc/default/zramswap and usr/libexec/colinux/colinux-swap.sh. On a CoLinux
# ISO these are already in place; this script exists for systems where LXQt
# was installed afterwards (scripts/install-lxqt.sh --tune calls it) and for
# verifying/reverting tuning anywhere.
#
# Usage:
#   scripts/tune-memory.sh                    apply to this system (root)
#   scripts/tune-memory.sh --check            report current tuning, change nothing
#   scripts/tune-memory.sh --restore          back to Debian defaults
#   scripts/tune-memory.sh --root DIR         write config into a staged tree
#   scripts/tune-memory.sh --dry-run          print actions, change nothing
#
# Tunables (environment): COLINUX_SWAPPINESS (10), COLINUX_SWAP_MB (1024),
# COLINUX_ZRAM_PERCENT (50), COLINUX_ZRAM_ALGO (lz4).
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
SYSCTL_SRC="$REPO_ROOT/config/includes.chroot/etc/sysctl.d/99-colinux-lowram.conf"

SWAPPINESS="${COLINUX_SWAPPINESS:-10}"
SWAP_MB="${COLINUX_SWAP_MB:-1024}"
ZRAM_PERCENT="${COLINUX_ZRAM_PERCENT:-50}"
ZRAM_ALGO="${COLINUX_ZRAM_ALGO:-lz4}"

ROOT="/"
DRY_RUN=0
CHECK_ONLY=0
RESTORE=0

log() { printf '[tune-memory] %s\n' "$*"; }
die() {
    printf '[tune-memory] ERROR: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<'EOF'
Usage: scripts/tune-memory.sh [--check] [--restore] [--root DIR] [--dry-run] [--help]

Applies CoLinux low-RAM tuning to the running system (or a staged tree):

  * /etc/sysctl.d/99-colinux-lowram.conf (vm.swappiness=10, page-cluster=0,
    vfs_cache_pressure=50, dirty ratios 5/10), applied live via sysctl
  * ZRAM swap (lz4, 50% of RAM) via zram-tools when available, else manual
    /dev/zram0 setup; /etc/default/zramswap written either way
  * a swapfile for installed systems, via the shipped colinux-swap.sh
    when present (it no-ops on the live system and when ZRAM is active)

  --check       report current swappiness/swap/ZRAM and exit (no changes)
  --restore     restore Debian default sysctl values and remove the
                CoLinux sysctl file (ZRAM/swapfile are left in place;
                see docs/RAM_OPTIMIZATION.md for the exact undo steps)
  --root DIR    write configuration files under DIR only (for staged
                trees / chroots); live sysctl/ZRAM commands are skipped
  --dry-run     print actions, change nothing (no root required)

Environment: COLINUX_SWAPPINESS=10 COLINUX_SWAP_MB=1024
             COLINUX_ZRAM_PERCENT=50 COLINUX_ZRAM_ALGO=lz4
EOF
}

ORIG_ARGS=("$@")
while [ "$#" -gt 0 ]; do
    case "$1" in
        --check) CHECK_ONLY=1 ;;
        --restore) RESTORE=1 ;;
        --dry-run) DRY_RUN=1 ;;
        --root) shift; [ "$#" -gt 0 ] || die "--root requires a directory argument"; ROOT="$1" ;;
        --root=*) ROOT="${1#--root=}" ;;
        -h|--help) usage; exit 0 ;;
        *) printf '[tune-memory] ERROR: unknown argument: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

for pair in "SWAPPINESS:$SWAPPINESS" "SWAP_MB:$SWAP_MB" "ZRAM_PERCENT:$ZRAM_PERCENT"; do
    name="${pair%%:*}"; value="${pair#*:}"
    case "$value" in ''|*[!0-9]*) die "$name must be a non-negative integer (got '$value')" ;; esac
done
case "$ZRAM_ALGO" in lz4|lzo|lz4hc|zstd) ;; *) die "COLINUX_ZRAM_ALGO must be one of: lz4 lzo lz4hc zstd (got '$ZRAM_ALGO')" ;; esac

if [ "$ROOT" = "/" ]; then
    LIVE=1
else
    LIVE=0
    ROOT="${ROOT%/}"
    [ -d "$ROOT" ] || die "root directory does not exist: $ROOT"
    [ -w "$ROOT" ] || die "root directory is not writable: $ROOT"
fi

# Path prefix: empty for the live system (avoids "//etc/..." noise), the
# staged tree otherwise.
if [ "$LIVE" -eq 1 ]; then PFX=""; else PFX="$ROOT"; fi
SYSCTL_FILE="$PFX/etc/sysctl.d/99-colinux-lowram.conf"
ZRAM_DEFAULTS="$PFX/etc/default/zramswap"

run_cmd() {
    if [ "$DRY_RUN" -eq 1 ]; then
        local arg
        printf '  +'
        for arg in "$@"; do printf ' %q' "$arg"; done
        printf '\n'
    else
        "$@"
    fi
}

# --- reporting (--check) -------------------------------------------------------
report_check() {
    echo "CoLinux memory tuning — current state (target root: $ROOT)"
    echo "=========================================================="
    if [ "$LIVE" -eq 1 ]; then
        printf 'vm.swappiness:        %s (target %s)\n' "$(cat /proc/sys/vm/swappiness 2>/dev/null || echo '?')" "$SWAPPINESS"
        printf 'vm.page-cluster:      %s (target 0)\n' "$(cat /proc/sys/vm/page-cluster 2>/dev/null || echo '?')"
        printf 'vm.vfs_cache_pressure:%s (target 50)\n' "$(cat /proc/sys/vm/vfs_cache_pressure 2>/dev/null || echo '?')"
        echo "-- swaps (/proc/swaps):"
        cat /proc/swaps 2>/dev/null || echo "  (unreadable)"
        if command -v zramctl >/dev/null 2>&1; then
            echo "-- zramctl:"
            zramctl 2>/dev/null || echo "  (no zram devices)"
        fi
        if command -v free >/dev/null 2>&1; then
            echo "-- free -m:"
            free -m | sed 's/^/  /'
        fi
    else
        echo "staged tree — reading config files only:"
        if [ -f "$SYSCTL_FILE" ]; then
            echo "-- $SYSCTL_FILE:"; grep -E '^vm\.' "$SYSCTL_FILE" | sed 's/^/  /'
        else
            echo "-- $SYSCTL_FILE: (absent)"
        fi
        if [ -f "$ZRAM_DEFAULTS" ]; then
            echo "-- $ZRAM_DEFAULTS:"; grep -E '^(ALGO|PERCENT|SIZE)=' "$ZRAM_DEFAULTS" | sed 's/^/  /'
        else
            echo "-- $ZRAM_DEFAULTS: (absent)"
        fi
    fi
}

if [ "$CHECK_ONLY" -eq 1 ]; then
    report_check
    exit 0
fi

# --- privileges ------------------------------------------------------------------
# Root is required to change the live system; writing a staged tree only
# needs write permission on that tree (checked above).
if [ "$DRY_RUN" -eq 0 ] && [ "$LIVE" -eq 1 ] && [ "$(id -u)" -ne 0 ]; then
    if command -v sudo >/dev/null 2>&1; then
        log "root privileges are required — re-running with sudo"
        exec sudo env \
            COLINUX_SWAPPINESS="$SWAPPINESS" COLINUX_SWAP_MB="$SWAP_MB" \
            COLINUX_ZRAM_PERCENT="$ZRAM_PERCENT" COLINUX_ZRAM_ALGO="$ZRAM_ALGO" \
            "$SCRIPT_DIR/tune-memory.sh" "${ORIG_ARGS[@]}"
    fi
    die "please re-run as root: sudo $0 ${ORIG_ARGS[*]}"
fi

if [ "$DRY_RUN" -eq 1 ]; then
    log "dry-run mode — nothing will be changed (target: $ROOT, restore: $RESTORE)"
fi

# --- sysctl ----------------------------------------------------------------------
write_sysctl_file() {
    if [ -f "$SYSCTL_SRC" ]; then
        run_cmd mkdir -p "$PFX/etc/sysctl.d"
        if [ "$DRY_RUN" -eq 1 ]; then
            print_cmd_copy
        else
            cp "$SYSCTL_SRC" "$SYSCTL_FILE"
        fi
    else
        # Standalone fallback (script copied without the repo): same keys as
        # config/includes.chroot/etc/sysctl.d/99-colinux-lowram.conf.
        log "repo sysctl source not found — writing embedded copy"
        if [ "$DRY_RUN" -eq 1 ]; then
            printf '  + write %s (embedded sysctl values)\n' "$SYSCTL_FILE"
        else
            mkdir -p "$PFX/etc/sysctl.d"
            cat > "$SYSCTL_FILE" <<EOF
# CoLinux low-RAM sysctl tuning (written by tune-memory.sh, embedded copy).
vm.swappiness = $SWAPPINESS
vm.page-cluster = 0
vm.vfs_cache_pressure = 50
vm.dirty_background_ratio = 5
vm.dirty_ratio = 10
EOF
        fi
    fi
}
print_cmd_copy() {
    printf '  + cp %s %s\n' "$SYSCTL_SRC" "$SYSCTL_FILE"
}

# --- ZRAM ------------------------------------------------------------------------
write_zram_defaults() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '  + write %s with ALGO=%s PERCENT=%s\n' "$ZRAM_DEFAULTS" "$ZRAM_ALGO" "$ZRAM_PERCENT"
        return 0
    fi
    mkdir -p "$PFX/etc/default"
    cat > "$ZRAM_DEFAULTS" <<EOF
# Written by tune-memory.sh — CoLinux ZRAM swap (see docs/RAM_OPTIMIZATION.md).
ALGO=$ZRAM_ALGO
PERCENT=$ZRAM_PERCENT
#SIZE=256
EOF
    log "wrote $ZRAM_DEFAULTS (ALGO=$ZRAM_ALGO PERCENT=$ZRAM_PERCENT)"
}

setup_zram_live() {
    # Already active? (zram-tools service or manual setup from a prior run)
    if [ -r /proc/swaps ] && awk 'NR > 1 && $1 ~ /zram/ { found = 1 } END { exit(found ? 0 : 1) }' /proc/swaps; then
        log "ZRAM swap already active — leaving as is"
        return 0
    fi
    if command -v systemctl >/dev/null 2>&1 && systemctl list-unit-files zramswap.service >/dev/null 2>&1; then
        log "zram-tools detected — enabling zramswap.service"
        run_cmd systemctl daemon-reload
        if ! run_cmd systemctl enable --now zramswap.service; then
            log "WARNING: zramswap.service failed to start — check 'journalctl -u zramswap'"
        fi
        return 0
    fi
    # Manual fallback: /dev/zram0 via sysfs (needs the zram kernel module).
    log "zram-tools not found — setting up /dev/zram0 manually"
    run_cmd modprobe zram
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '  + set comp_algorithm=%s, disksize=%s%% of RAM, mkswap + swapon -p 100 /dev/zram0\n' "$ZRAM_ALGO" "$ZRAM_PERCENT"
        return 0
    fi
    if [ ! -e /sys/block/zram0 ]; then
        log "WARNING: /sys/block/zram0 missing after modprobe — kernel may lack zram; skipping"
        return 0
    fi
    local total_kb size_bytes
    total_kb="$(awk '/^MemTotal:/ { print $2 }' /proc/meminfo)"
    size_bytes=$((total_kb * 1024 * ZRAM_PERCENT / 100))
    echo "$ZRAM_ALGO" > /sys/block/zram0/comp_algorithm || log "WARNING: could not set zram algo (already initialized?)"
    echo "$size_bytes" > /sys/block/zram0/disksize || { log "WARNING: could not size zram device"; return 0; }
    mkswap --label zramswap /dev/zram0 >/dev/null || true
    swapon --priority 100 /dev/zram0 || log "WARNING: swapon /dev/zram0 failed"
    log "manual ZRAM active (${ZRAM_ALGO}, ${size_bytes} bytes device)"
}

# --- swapfile fallback (when the shipped colinux-swap.sh is absent) --------------
setup_swapfile_fallback() {
    # Keep in sync with config/includes.chroot/usr/libexec/colinux/colinux-swap.sh:
    # skip when ZRAM swapped-in, when live (boot=live / overlay), else ensure
    # /swapfile exists, is in fstab, and is active.
    if [ -r /proc/swaps ] && awk 'NR > 1 && $1 ~ /zram/ { found = 1 } END { exit(found ? 0 : 1) }' /proc/swaps; then
        log "ZRAM active — swapfile not needed"
        return 0
    fi
    local fstype=""
    if grep -qw 'boot=live' /proc/cmdline 2>/dev/null; then
        log "live system — swapfile skipped (would consume RAM); ZRAM is the live swap"
        return 0
    fi
    if command -v findmnt >/dev/null 2>&1; then
        fstype="$(findmnt -n -o FSTYPE / 2>/dev/null || true)"
        if [ "$fstype" = "overlay" ]; then
            log "overlay root — swapfile skipped (would consume RAM)"
            return 0
        fi
    fi
    local swapfile="$PFX/swapfile"
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '  + ensure %s MiB swapfile at %s (+ fstab, swapon -p 10)\n' "$SWAP_MB" "$swapfile"
        return 0
    fi
    if [ ! -f "$swapfile" ]; then
        fallocate -l "${SWAP_MB}M" "$swapfile" 2>/dev/null \
            || dd if=/dev/zero of="$swapfile" bs=1M count="$SWAP_MB" status=none
        chmod 600 "$swapfile"
        mkswap "$swapfile" >/dev/null
    fi
    swapon --priority 10 "$swapfile" 2>/dev/null || log "swapfile already active or swapon failed (see swapon --show)"
    touch "$PFX/etc/fstab"
    if ! grep -q '^[^#].*[[:space:]]swap[[:space:]]' "$PFX/etc/fstab" 2>/dev/null; then
        printf '%s none swap sw,pri=10 0 0\n' "$swapfile" >> "$PFX/etc/fstab"
    fi
    log "swapfile ready: $swapfile (${SWAP_MB} MiB)"
}

# --- apply / restore ---------------------------------------------------------------
if [ "$RESTORE" -eq 1 ]; then
    log "restoring Debian default sysctl values (target: $ROOT)"
    if [ "$LIVE" -eq 1 ]; then
        if [ "$DRY_RUN" -eq 1 ]; then
            run_cmd sysctl -w vm.swappiness=60
            run_cmd sysctl -w vm.page-cluster=3
            run_cmd sysctl -w vm.vfs_cache_pressure=100
            run_cmd sysctl -w vm.dirty_background_ratio=10
            run_cmd sysctl -w vm.dirty_ratio=20
            run_cmd rm -f "$SYSCTL_FILE"
        else
            sysctl -w vm.swappiness=60 vm.page-cluster=3 vm.vfs_cache_pressure=100 \
                   vm.dirty_background_ratio=10 vm.dirty_ratio=20 >/dev/null \
                || log "WARNING: sysctl restore partially failed"
            if [ -f "$SYSCTL_FILE" ]; then
                cp "$SYSCTL_FILE" "$SYSCTL_FILE.bak" 2>/dev/null || true
                rm -f "$SYSCTL_FILE"
                log "removed $SYSCTL_FILE (backup: $SYSCTL_FILE.bak)"
            fi
        fi
    else
        if [ "$DRY_RUN" -eq 1 ]; then
            run_cmd rm -f "$SYSCTL_FILE"
        else
            rm -f "$SYSCTL_FILE"
            log "removed $SYSCTL_FILE from staged tree"
        fi
    fi
    log "note: ZRAM/swapfile intentionally left running — undo with:"
    log "  sudo swapoff /dev/zram0 /swapfile 2>/dev/null; sudo systemctl disable --now zramswap 2>/dev/null; true"
    exit 0
fi

log "applying CoLinux memory tuning (target: $ROOT)"
write_sysctl_file

if [ "$LIVE" -eq 1 ]; then
    if [ "$DRY_RUN" -eq 1 ]; then
        run_cmd sysctl -p "$SYSCTL_FILE"
    elif [ -f "$SYSCTL_FILE" ]; then
        sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || log "WARNING: could not apply sysctl file live (applies at next boot)"
    fi
fi

write_zram_defaults

if [ "$LIVE" -eq 1 ]; then
    setup_zram_live
    SHIPPED_SWAP="$PFX/usr/libexec/colinux/colinux-swap.sh"
    if [ -x "$SHIPPED_SWAP" ]; then
        log "running shipped swap setup: $SHIPPED_SWAP"
        if [ "$DRY_RUN" -eq 1 ]; then
            run_cmd env COLINUX_SWAP_MB="$SWAP_MB" "$SHIPPED_SWAP" --dry-run
        else
            COLINUX_SWAP_MB="$SWAP_MB" "$SHIPPED_SWAP" || log "WARNING: colinux-swap.sh failed (see above)"
        fi
    else
        setup_swapfile_fallback
    fi
else
    log "staged tree: swapfile creation deferred to first boot (colinux-swap.service)"
fi

if [ "$DRY_RUN" -eq 1 ]; then
    log "dry-run complete — no changes made"
else
    log "done. Verify with: scripts/tune-memory.sh --check && scripts/verify-ram.sh --wait 10"
fi
