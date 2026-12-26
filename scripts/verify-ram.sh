#!/usr/bin/env bash
# verify-ram.sh — measure idle RAM usage and compare against the CoLinux
# target (roughly 300–400 MB at a freshly booted desktop).
#
# Method (stated so numbers are comparable): "used" = MemTotal − MemAvailable
# from /proc/meminfo. MemAvailable estimates memory available for new
# allocations without swapping; unlike the `free` "used" column it does not
# count reclaimable page cache as busy, and unlike "free" it does not hide
# real consumption. Both figures are reported.
#
# Typical use — boot the ISO (VM with 512 MB–1 GB is ideal), let the desktop
# settle, then measure:
#   ./scripts/verify-ram.sh --wait 30
#   ./scripts/verify-ram.sh --wait 30 --strict-desktop --threshold 400
#   ./scripts/verify-ram.sh --json     # machine-readable (CI, scripts)
#
# Exit codes: 0 = within threshold, 1 = over threshold,
#             2 = error (bad args, or --strict-desktop but no LXQt session).
set -euo pipefail

THRESHOLD_MB=400
WAIT_SECONDS=0
JSON=0
STRICT_DESKTOP=0

log() { printf '[verify-ram] %s\n' "$*" >&2; }
die() {
    printf '[verify-ram] ERROR: %s\n' "$*" >&2
    exit 2
}

usage() {
    cat <<'EOF'
Usage: scripts/verify-ram.sh [--wait SECONDS] [--threshold MB] [--json]
                               [--strict-desktop] [--help]

Measures current RAM usage (MemTotal − MemAvailable) and the combined RSS
of the desktop/system process groups, then compares with the target.

  --wait SECONDS      sleep first, letting the desktop settle (default: 0)
  --threshold MB      pass/fail threshold in MiB (default: 400)
  --json              emit one JSON object (logs still go to stderr)
  --strict-desktop    fail (exit 2) if no LXQt session is running — use
                      this on the booted ISO so a build host cannot
                      "pass" by accident
  -h, --help          show this help

Exit codes: 0 within threshold · 1 over threshold · 2 error/not-a-desktop.
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --wait) shift; [ "$#" -gt 0 ] || die "--wait requires a number"; WAIT_SECONDS="$1" ;;
        --wait=*) WAIT_SECONDS="${1#--wait=}" ;;
        --threshold) shift; [ "$#" -gt 0 ] || die "--threshold requires a number"; THRESHOLD_MB="$1" ;;
        --threshold=*) THRESHOLD_MB="${1#--threshold=}" ;;
        --json) JSON=1 ;;
        --strict-desktop) STRICT_DESKTOP=1 ;;
        -h|--help) usage; exit 0 ;;
        *) printf '[verify-ram] ERROR: unknown argument: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

case "$WAIT_SECONDS" in ''|*[!0-9]*) die "--wait must be a non-negative integer (got '$WAIT_SECONDS')" ;; esac
case "$THRESHOLD_MB" in ''|*[!0-9]*) die "--threshold must be a non-negative integer (got '$THRESHOLD_MB')" ;; esac
[ -r /proc/meminfo ] || die "/proc/meminfo not readable — are you on Linux?"

if [ "$WAIT_SECONDS" -gt 0 ]; then
    log "waiting ${WAIT_SECONDS}s for the desktop to settle…"
    sleep "$WAIT_SECONDS"
fi

# --- memory totals -------------------------------------------------------------
MEM_TOTAL_KB=0 MEM_AVAIL_KB=0 SWAP_TOTAL_KB=0 SWAP_FREE_KB=0
while read -r key value _rest; do
    case "$key" in
        MemTotal:) MEM_TOTAL_KB="$value" ;;
        MemAvailable:) MEM_AVAIL_KB="$value" ;;
        SwapTotal:) SWAP_TOTAL_KB="$value" ;;
        SwapFree:) SWAP_FREE_KB="$value" ;;
    esac
done < /proc/meminfo

MEM_TOTAL_MB=$((MEM_TOTAL_KB / 1024))
MEM_AVAIL_MB=$((MEM_AVAIL_KB / 1024))
USED_MB=$(((MEM_TOTAL_KB - MEM_AVAIL_KB) / 1024))
SWAP_USED_MB=$(((SWAP_TOTAL_KB - SWAP_FREE_KB) / 1024))

FREE_USED_MB=0
if command -v free >/dev/null 2>&1; then
    FREE_USED_MB="$(free -m 2>/dev/null | awk 'NR == 2 { print $3 + 0 }')"
    case "$FREE_USED_MB" in ''|*[!0-9]*) FREE_USED_MB=0 ;; esac
fi

# --- desktop/system process RSS --------------------------------------------------
# Sum RSS of the process groups that make up an idle CoLinux desktop.
# `comm` is truncated to 15 chars by the kernel; all names below fit.
DESKTOP_RSS_KB=0
LXQT_SESSION=0
if command -v ps >/dev/null 2>&1; then
    while read -r rss comm; do
        case "$rss" in ''|*[!0-9]*) continue ;; esac
        case "$comm" in
            lxqt-session) LXQT_SESSION=1; DESKTOP_RSS_KB=$((DESKTOP_RSS_KB + rss)) ;;
            sddm|NetworkManager|dbus-daemon|systemd-journald|pipewire|pipewire-pulse|\
            wireplumber|Xorg|lxqt-panel|lxqt-runner|pcmanfm-qt|openbox|nm-applet|\
            qlipper|lxqt-powermanagement|lxqt-notificationd|polkitd|udisksd|upowerd|\
            systemd-timesyncd|dnsmasq)
                DESKTOP_RSS_KB=$((DESKTOP_RSS_KB + rss)) ;;
        esac
    done < <(ps -eo rss=,comm= 2>/dev/null || true)
fi
DESKTOP_RSS_MB=$((DESKTOP_RSS_KB / 1024))

DESKTOP_RUNNING=false
[ "$LXQT_SESSION" -eq 1 ] && DESKTOP_RUNNING=true

ZRAM_PRESENT=false
if [ -r /proc/swaps ] && awk 'NR > 1 && $1 ~ /zram/ { found = 1 } END { exit(found ? 0 : 1) }' /proc/swaps; then
    ZRAM_PRESENT=true
fi

COLINUX_HOST=false
if [ -r /etc/os-release ] && grep -q '^NAME="CoLinux"' /etc/os-release; then
    COLINUX_HOST=true
fi

# --- verdict ---------------------------------------------------------------------
VERDICT="PASS"
if [ "$USED_MB" -gt "$THRESHOLD_MB" ]; then
    VERDICT="FAIL"
fi

if [ "$JSON" -eq 1 ]; then
    printf '{\n'
    printf '  "colinux_host": %s,\n' "$COLINUX_HOST"
    printf '  "desktop_running": %s,\n' "$DESKTOP_RUNNING"
    printf '  "mem_total_mb": %s,\n' "$MEM_TOTAL_MB"
    printf '  "mem_available_mb": %s,\n' "$MEM_AVAIL_MB"
    printf '  "mem_used_mb": %s,\n' "$USED_MB"
    printf '  "free_used_mb": %s,\n' "$FREE_USED_MB"
    printf '  "swap_used_mb": %s,\n' "$SWAP_USED_MB"
    printf '  "zram_swap_active": %s,\n' "$ZRAM_PRESENT"
    printf '  "desktop_rss_mb": %s,\n' "$DESKTOP_RSS_MB"
    printf '  "threshold_mb": %s,\n' "$THRESHOLD_MB"
    printf '  "verdict": "%s",\n' "$VERDICT"
    printf '  "timestamp_epoch": %s\n' "$(date +%s)"
    printf '}\n'
else
    echo "CoLinux idle-RAM check"
    echo "======================"
    if [ "$COLINUX_HOST" = "true" ]; then
        echo "host:            CoLinux (os-release verified)"
    else
        echo "host:            NOT a CoLinux system (os-release has no CoLinux NAME)"
        echo "                 — figures below describe THIS host, not a CoLinux boot."
    fi
    printf 'MemTotal:        %s MiB\n' "$MEM_TOTAL_MB"
    printf 'MemAvailable:    %s MiB\n' "$MEM_AVAIL_MB"
    printf 'Used (T−Avail):  %s MiB\n' "$USED_MB"
    printf 'Used (free -m):  %s MiB\n' "$FREE_USED_MB"
    printf 'Swap used:       %s MiB (zram active: %s)\n' "$SWAP_USED_MB" "$ZRAM_PRESENT"
    printf 'Desktop RSS sum: %s MiB (lxqt-session running: %s)\n' "$DESKTOP_RSS_MB" "$DESKTOP_RUNNING"
    echo "------------------------------"
    if [ "$VERDICT" = "PASS" ]; then
        printf 'Verdict: PASS — %s MiB used is within the %s MiB target.\n' "$USED_MB" "$THRESHOLD_MB"
    else
        printf 'Verdict: FAIL — %s MiB used exceeds the %s MiB target.\n' "$USED_MB" "$THRESHOLD_MB"
        echo "Tips: close other apps, re-run with --wait 30 --strict-desktop on the"
        echo "booted ISO, and compare against docs/RAM_OPTIMIZATION.md."
    fi
fi

if [ "$STRICT_DESKTOP" -eq 1 ] && [ "$DESKTOP_RUNNING" != "true" ]; then
    log "strict-desktop: no lxqt-session process found — this is not a booted CoLinux desktop"
    exit 2
fi

[ "$VERDICT" = "PASS" ] && exit 0 || exit 1
