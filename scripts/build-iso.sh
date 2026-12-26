#!/usr/bin/env bash
# build-iso.sh — configure and build the CoLinux live ISO with live-build.
#
# This is the single entry point for image builds: `make iso` calls it, and
# it can also be run directly. It wraps `lb config` + `lb build` using the
# configuration under config/ (package lists, hooks, includes).
#
# Useful modes:
#   scripts/build-iso.sh             full build (needs root + host deps)
#   scripts/build-iso.sh --dry-run   print the lb commands, change nothing
#   scripts/build-iso.sh --config-only   run `lb config` only (fast sanity check)
#
# All knobs are environment variables; see docs/BUILD.md for the full table.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

ORIG_ARGS=("$@")

DISTRO="${COLINUX_DISTRO:-bookworm}"
ARCH="${COLINUX_ARCH:-amd64}"
MIRROR="${COLINUX_MIRROR:-https://deb.debian.org/debian}"
SECURITY_MIRROR="${COLINUX_SECURITY_MIRROR:-https://deb.debian.org/debian-security}"
INSTALLER="${COLINUX_INSTALLER:-none}"
LB_USERNAME="${COLINUX_USERNAME:-colinux}"
LB_HOSTNAME="${COLINUX_HOSTNAME:-colinux}"
PERSISTENCE="${COLINUX_PERSISTENCE:-0}"
APT_RECOMMENDS="${COLINUX_APT_RECOMMENDS:-false}"
EXTRA_ARGS_STR="${COLINUX_LB_EXTRA_ARGS:-}"
HOST_DEPS="live-build debootstrap xorriso squashfs-tools"

DRY_RUN=0
CONFIG_ONLY=0
CLEAN_FIRST=0

log() { printf '[build-iso] %s\n' "$*"; }
die() {
    printf '[build-iso] ERROR: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<'EOF'
Usage: scripts/build-iso.sh [--dry-run] [--config-only] [--clean] [--help]

Wraps live-build (`lb config` + `lb build`) to produce a bootable
CoLinux ISO from the configuration in config/.

Options:
  --dry-run       print the lb commands that would run, then exit
                  (no root, no host dependencies required)
  --config-only   run `lb config` and stop (validates options quickly)
  --clean         run `lb clean --purge` before building
  -h, --help      show this help

Environment (see docs/BUILD.md):
  COLINUX_DISTRO            Debian suite          (default: bookworm)
  COLINUX_ARCH              architecture          (default: amd64)
  COLINUX_MIRROR            main mirror           (default: deb.debian.org)
  COLINUX_SECURITY_MIRROR   security mirror       (default: deb.debian.org)
  COLINUX_INSTALLER         none|live|netinst     (default: none)
  COLINUX_USERNAME          live user name        (default: colinux)
  COLINUX_HOSTNAME          live hostname         (default: colinux)
  COLINUX_PERSISTENCE       1 = USB persistence   (default: 0)
  COLINUX_APT_RECOMMENDS    true|false            (default: false)
  COLINUX_LB_EXTRA_ARGS     extra args for `lb config`, e.g. "--squashfs-compression zstd"
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --config-only) CONFIG_ONLY=1 ;;
        --clean) CLEAN_FIRST=1 ;;
        -h|--help) usage; exit 0 ;;
        *)
            printf '[build-iso] ERROR: unknown argument: %s\n' "$1" >&2
            usage >&2
            exit 2
            ;;
    esac
    shift
done

[ -d config/package-lists ] || die "config/package-lists/ not found — run from a CoLinux checkout"

# ---------------------------------------------------------------------------
# live-build option probing.
#
# live-build has renamed/added options between releases (for example the
# squashfs compression knob). Passing an option a given `lb` build does not
# understand aborts `lb config`, so probe the locally installed man page /
# --help text and only add optional flags that are actually supported.
# ---------------------------------------------------------------------------
lb_supports_option() {
    local opt="$1" text=""
    if command -v man >/dev/null 2>&1; then
        text="$(man lb_config 2>/dev/null | col -b 2>/dev/null || true)"
    fi
    if [ -z "$text" ] && command -v lb >/dev/null 2>&1; then
        text="$(lb config --help 2>&1 || true)"
    fi
    [ -n "$text" ] && grep -q -- "$opt" <<<"$text"
}

LB_ARGS=(
    --architecture "$ARCH"
    --distribution "$DISTRO"
    --mode debian
    --archive-areas "main contrib non-free-firmware"
    --mirror-bootstrap "$MIRROR"
    --mirror-binary "$MIRROR"
    --mirror-chroot "$MIRROR"
    --mirror-binary-security "$SECURITY_MIRROR"
    --mirror-chroot-security "$SECURITY_MIRROR"
    --debian-installer "$INSTALLER"
    --binary-images iso-hybrid
    --iso-application "CoLinux"
    --iso-volume "CoLinux"
    --iso-publisher "CoLinux project"
    --hostname "$LB_HOSTNAME"
    --username "$LB_USERNAME"
    --memtest none
    --apt-recommends "$APT_RECOMMENDS"
    --security true
    --updates true
)

# Optional flags, added only when the installed live-build supports them.
if lb_supports_option '--squashfs-compression'; then
    LB_ARGS+=(--squashfs-compression xz)
    log "live-build supports --squashfs-compression (using xz)"
elif lb_supports_option '--compression'; then
    LB_ARGS+=(--compression xz)
    log "live-build supports --compression (using xz)"
else
    log "no squashfs compression option detected; live-build default will be used"
fi
if lb_supports_option '--initramfs-compression'; then
    LB_ARGS+=(--initramfs-compression xz)
fi

if [ "$PERSISTENCE" = "1" ]; then
    LB_ARGS+=(
        --persistence
        --persistence-media usb
        --persistence-label colinux-persistence
    )
    log "USB persistence enabled (label: colinux-persistence)"
fi

EXTRA_ARGS=()
if [ -n "$EXTRA_ARGS_STR" ]; then
    # Intentional word splitting: COLINUX_LB_EXTRA_ARGS is a space-separated
    # list of extra `lb config` arguments supplied by the user.
    read -r -a EXTRA_ARGS <<<"$EXTRA_ARGS_STR"
    LB_ARGS+=("${EXTRA_ARGS[@]}")
fi

print_command() {
    local arg
    printf '+'
    for arg in "$@"; do
        printf ' %q' "$arg"
    done
    printf '\n'
}

if [ "$DRY_RUN" -eq 1 ]; then
    log "dry-run mode — no commands will be executed"
    [ "$CLEAN_FIRST" -eq 1 ] && print_command lb clean --purge
    print_command lb config "${LB_ARGS[@]}"
    [ "$CONFIG_ONLY" -eq 0 ] && print_command lb build
    exit 0
fi

# ---------------------------------------------------------------------------
# Privilege + dependency checks (skipped for --dry-run above).
# ---------------------------------------------------------------------------
ensure_root() {
    [ "$(id -u)" -eq 0 ] && return 0
    if command -v sudo >/dev/null 2>&1; then
        log "root privileges are required — re-running with sudo"
        exec sudo env \
            COLINUX_DISTRO="$DISTRO" \
            COLINUX_ARCH="$ARCH" \
            COLINUX_MIRROR="$MIRROR" \
            COLINUX_SECURITY_MIRROR="$SECURITY_MIRROR" \
            COLINUX_INSTALLER="$INSTALLER" \
            COLINUX_USERNAME="$LB_USERNAME" \
            COLINUX_HOSTNAME="$LB_HOSTNAME" \
            COLINUX_PERSISTENCE="$PERSISTENCE" \
            COLINUX_APT_RECOMMENDS="$APT_RECOMMENDS" \
            COLINUX_LB_EXTRA_ARGS="$EXTRA_ARGS_STR" \
            "$SCRIPT_DIR/build-iso.sh" "${ORIG_ARGS[@]}"
    fi
    die "please re-run as root, e.g.: sudo $0 ${ORIG_ARGS[*]}"
}

check_deps() {
    local missing=() cmd
    for cmd in lb debootstrap xorriso mksquashfs; do
        command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
    done
    if [ "${#missing[@]}" -gt 0 ]; then
        printf '[build-iso] ERROR: missing host tools: %s\n' "${missing[*]}" >&2
        printf '[build-iso] Install them with:\n  sudo apt-get update && sudo apt-get install -y %s\n' "$HOST_DEPS" >&2
        printf '[build-iso] (or run: make deps-install)\n' >&2
        exit 1
    fi
}

ensure_root
check_deps

if [ "$CLEAN_FIRST" -eq 1 ]; then
    log "cleaning previous build tree (lb clean --purge)"
    lb clean --purge
fi

log "configuring image: distro=$DISTRO arch=$ARCH mirror=$MIRROR installer=$INSTALLER"
print_command lb config "${LB_ARGS[@]}"
lb config "${LB_ARGS[@]}"

if [ "$CONFIG_ONLY" -eq 1 ]; then
    log "config-only mode: configuration written to config/ — skipping build"
    log "inspect config/*, then build with: make iso"
    exit 0
fi

BUILD_LOG="$REPO_ROOT/colinux-build.log"
log "building ISO (this downloads the Debian package set; log: $BUILD_LOG)"
# pipefail (set at the top) propagates lb's exit status through tee.
lb build 2>&1 | tee "$BUILD_LOG"

ISO_SRC=""
for candidate in "live-image-$ARCH.hybrid.iso" "live-image-$ARCH.iso"; do
    if [ -f "$candidate" ]; then
        ISO_SRC="$candidate"
        break
    fi
done
[ -n "$ISO_SRC" ] || die "build finished but no live-image ISO was found in $REPO_ROOT"

DEST="colinux-$DISTRO-$ARCH.iso"
mv -f "$ISO_SRC" "$DEST"
sha256sum "$DEST" >"$DEST.sha256"

log "done: $DEST ($(du -h "$DEST" | cut -f1))"
log "checksum: $DEST.sha256"
log "test it with: make qemu   (or dd it to a USB stick, see docs/BUILD.md)"
