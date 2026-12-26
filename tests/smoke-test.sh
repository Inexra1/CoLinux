#!/usr/bin/env bash
# smoke-test.sh — fast, hermetic checks over the CoLinux tree.
#
# No ISO build, no network, no root: verifies required files exist, package
# lists are sane (LXQt present, no GNOME/KDE/Xfce, no duplicates), key
# configs carry their CoLinux values, every script parses, the shipped
# hooks behave correctly against a staged root, and the runtime scripts'
# dry-run/report modes work. Run via `make test` (lint + this).
#
# Optional, deeper check (needs live-build + root, skipped by default):
#   SMOKE_LB_CONFIG=1 tests/smoke-test.sh   # also runs build-iso.sh --config-only
set -uo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT" || exit 1

PASS=0 FAIL=0 SKIP=0
FAILED=()

ok()   { PASS=$((PASS + 1)); printf 'ok   - %s\n' "$1"; }
bad()  { FAIL=$((FAIL + 1)); FAILED+=("$1"); printf 'not ok - %s\n' "$1"; }
skip() { SKIP=$((SKIP + 1)); printf 'skip - %s (%s)\n' "$1" "$2"; }

check_true() { # check_true "description" command...
    local desc="$1"; shift
    if "$@" >/dev/null 2>&1; then ok "$desc"; else bad "$desc"; fi
}

contains() { # contains "description" file pattern
    local desc="$1" file="$2" pat="$3"
    if [ -f "$file" ] && grep -q -- "$pat" "$file" 2>/dev/null; then
        ok "$desc"
    else
        bad "$desc"
    fi
}

# Package-list lines with comments stripped (inline comments included)
# and trailing whitespace removed (lists use aligned inline comments).
stripped_list() {
    sed -e 's/#.*$//' -e 's/[[:space:]][[:space:]]*$//' "$1" 2>/dev/null | grep -vE '^[[:space:]]*$' || true
}

echo "CoLinux smoke test — $REPO_ROOT"
echo "=========================================================="

# --- 1. Required files -------------------------------------------------------
REQUIRED_FILES=(
    README.md LICENSE Makefile .gitignore
    docs/ARCHITECTURE.md docs/BUILD.md docs/RAM_OPTIMIZATION.md docs/USAGE.md
    scripts/build-iso.sh scripts/install-lxqt.sh scripts/disable-services.sh
    scripts/tune-memory.sh scripts/verify-ram.sh
    config/package-lists/colinux.list.chroot
    config/package-lists/lxqt.list.chroot
    config/includes.chroot/etc/sysctl.d/99-colinux-lowram.conf
    config/includes.chroot/etc/systemd/journald.conf.d/00-colinux.conf
    config/includes.chroot/etc/systemd/logind.conf.d/00-colinux.conf
    config/includes.chroot/etc/systemd/system/colinux-swap.service
    config/includes.chroot/usr/libexec/colinux/colinux-swap.sh
    config/includes.chroot/etc/sddm.conf.d/10-colinux.conf
    config/includes.chroot/etc/default/zramswap
    config/includes.chroot/etc/default/locale
    config/includes.chroot/etc/NetworkManager/conf.d/10-colinux.conf
    config/bootloaders/README.md
    config/bootloaders/grub/grub.cfg.example
    tests/smoke-test.sh
)
for f in "${REQUIRED_FILES[@]}"; do
    check_true "exists: $f" test -f "$f"
done
check_true "LICENSE is the GPL-3 text" grep -q "GNU GENERAL PUBLIC LICENSE" LICENSE

hook_count=0
for h in config/hooks/normal/*.chroot; do
    [ -f "$h" ] && hook_count=$((hook_count + 1))
done
if [ "$hook_count" -ge 6 ]; then ok "chroot hooks present ($hook_count)"; else bad "chroot hooks present (found $hook_count, need >= 6)"; fi

# --- 2. Scripts parse + are executable ---------------------------------------
for s in scripts/build-iso.sh scripts/install-lxqt.sh scripts/disable-services.sh \
         scripts/tune-memory.sh scripts/verify-ram.sh tests/smoke-test.sh; do
    check_true "bash -n: $s" bash -n "$s"
    check_true "executable: $s" test -x "$s"
done
for h in config/hooks/normal/*.chroot config/includes.chroot/usr/libexec/colinux/colinux-swap.sh; do
    check_true "sh -n: $h" sh -n "$h"
done
check_true "executable: colinux-swap.sh (shipped)" test -x config/includes.chroot/usr/libexec/colinux/colinux-swap.sh

# --- 3. Key config values ------------------------------------------------------
contains "sysctl: vm.swappiness = 10" \
    config/includes.chroot/etc/sysctl.d/99-colinux-lowram.conf '^vm\.swappiness[[:space:]]*=[[:space:]]*10$'
contains "sysctl: vm.page-cluster = 0" \
    config/includes.chroot/etc/sysctl.d/99-colinux-lowram.conf '^vm\.page-cluster[[:space:]]*=[[:space:]]*0$'
contains "journald: Storage=volatile" \
    config/includes.chroot/etc/systemd/journald.conf.d/00-colinux.conf '^Storage=volatile$'
contains "journald: SystemMaxUse=50M" \
    config/includes.chroot/etc/systemd/journald.conf.d/00-colinux.conf '^SystemMaxUse=50M$'
contains "zramswap: ALGO=lz4" \
    config/includes.chroot/etc/default/zramswap '^ALGO=lz4$'
contains "zramswap: PERCENT=50" \
    config/includes.chroot/etc/default/zramswap '^PERCENT=50$'
contains "sddm: autologin user colinux" \
    config/includes.chroot/etc/sddm.conf.d/10-colinux.conf '^User=colinux$'
contains "sddm: autologin session lxqt.desktop" \
    config/includes.chroot/etc/sddm.conf.d/10-colinux.conf '^Session=lxqt\.desktop$'
contains "NetworkManager: dns=dnsmasq" \
    config/includes.chroot/etc/NetworkManager/conf.d/10-colinux.conf '^dns=dnsmasq$'
contains "colinux-swap.service runs the shipped script" \
    config/includes.chroot/etc/systemd/system/colinux-swap.service 'colinux-swap\.sh'
contains "gitignore covers ISO output" .gitignore '^\*\.iso$'

# --- 4. Package lists ------------------------------------------------------------
BASE_LIST="config/package-lists/colinux.list.chroot"
LXQT_LIST="config/package-lists/lxqt.list.chroot"
BASE_CONTENT="$(stripped_list "$BASE_LIST")"
LXQT_CONTENT="$(stripped_list "$LXQT_LIST")"
for pkg in network-manager dnsmasq-base zram-tools live-boot polkitd; do
    if grep -qx "$pkg" <<<"$BASE_CONTENT"; then ok "base list has $pkg"; else bad "base list has $pkg"; fi
done
for pkg in lxqt-core sddm pcmanfm-qt qterminal firefox-esr xserver-xorg-video-modesetting pipewire; do
    if grep -qx "$pkg" <<<"$LXQT_CONTENT"; then ok "lxqt list has $pkg"; else bad "lxqt list has $pkg"; fi
done

FORBIDDEN='^(gnome-session|gnome-shell|kde-plasma-desktop|plasma-desktop|xfce4|task-gnome-desktop|task-kde-desktop|task-xfce-desktop|task-lxqt-desktop|cinnamon|mate-desktop)$'
for lst in "$BASE_LIST" "$LXQT_LIST"; do
    lst_content="$(stripped_list "$lst")"
    if grep -Eq "$FORBIDDEN" <<<"$lst_content"; then
        bad "no forbidden desktop packages in $lst"
    else
        ok "no forbidden desktop packages in $lst (LXQt-only image)"
    fi
done
# Trim-target packages must not be *installed* by the lists (comments excluded).
for pkg in cups avahi-daemon rsyslog systemd-resolved snapd packagekit tracker-miner-fs-3; do
    for lst in "$BASE_LIST" "$LXQT_LIST"; do
        lst_content="$(stripped_list "$lst")"
        if grep -qx "$pkg" <<<"$lst_content"; then bad "$pkg not installed by $lst"; fi
    done
done
ok "trim-target packages (cups/avahi/rsyslog/resolved/snapd/…) not in package lists"

dupes="$(comm -12 <(stripped_list "$BASE_LIST" | tr ' ' '\n' | grep -v '^$' | sort -u) \
                 <(stripped_list "$LXQT_LIST" | tr ' ' '\n' | grep -v '^$' | sort -u))"
if [ -z "$dupes" ]; then ok "no duplicate packages across base+lxqt lists"; else bad "no duplicate packages across lists (dupes: $dupes)"; fi

# --- 5. Hook/script unit-list sync ---------------------------------------------
for u in cups.service avahi-daemon.service ModemManager.service bluetooth.service \
         systemd-resolved.service rsyslog.service snapd.service; do
    if grep -q -- "$u" config/hooks/normal/0300-colinux-disable-services.chroot \
       && grep -q -- "$u" scripts/disable-services.sh; then
        ok "unit sync hook<->script: $u"
    else
        bad "unit sync hook<->script: $u"
    fi
done

# --- 6. Makefile ---------------------------------------------------------------
for target in iso config clean test qemu; do
    contains "Makefile has '$target' target" Makefile "^${target}:"
done
if command -v make >/dev/null 2>&1; then
    check_true "make help runs (tabs/recipes parse)" make help
else
    skip "make help runs" "make not installed"
fi

# --- 7. Script dry-runs / reports -----------------------------------------------
out="$(scripts/build-iso.sh --dry-run 2>&1)" && code=0 || code=$?
if [ "$code" -eq 0 ] && grep -q 'lb config' <<<"$out" \
   && grep -q -- '--distribution bookworm' <<<"$out" \
   && grep -q -- '--apt-recommends false' <<<"$out"; then
    ok "build-iso.sh --dry-run prints sane lb config"
else
    bad "build-iso.sh --dry-run prints sane lb config"
fi

out="$(scripts/install-lxqt.sh --dry-run 2>&1)" && code=0 || code=$?
if [ "$code" -eq 0 ] && grep -q 'lxqt-core' <<<"$out"; then
    ok "install-lxqt.sh --dry-run includes lxqt-core"
else
    bad "install-lxqt.sh --dry-run includes lxqt-core"
fi

out="$(scripts/tune-memory.sh --dry-run 2>&1)" && code=0 || code=$?
if [ "$code" -eq 0 ] && grep -q 'sysctl' <<<"$out"; then
    ok "tune-memory.sh --dry-run plans sysctl"
else
    bad "tune-memory.sh --dry-run plans sysctl"
fi
check_true "tune-memory.sh --check reports" bash -c 'scripts/tune-memory.sh --check 2>/dev/null | grep -q "vm.swappiness"'

out="$(scripts/disable-services.sh --dry-run 2>&1)" && code=0 || code=$?
if [ "$code" -eq 0 ] && grep -q 'mask cups.service' <<<"$out"; then
    ok "disable-services.sh --dry-run plans masks"
else
    bad "disable-services.sh --dry-run plans masks"
fi

# verify-ram: JSON must parse (exit 0/1 both acceptable on an arbitrary host).
out="$(scripts/verify-ram.sh --json 2>/dev/null)" || true
if command -v python3 >/dev/null 2>&1; then
    if printf '%s' "$out" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert "mem_used_mb" in d and "verdict" in d' 2>/dev/null; then
        ok "verify-ram.sh --json emits valid JSON"
    else
        bad "verify-ram.sh --json emits valid JSON"
    fi
else
    check_true "verify-ram.sh --json emits mem_used_mb" bash -c 'scripts/verify-ram.sh --json 2>/dev/null | grep -q mem_used_mb'
fi
scripts/verify-ram.sh --threshold 0 >/dev/null 2>&1; code=$?
if [ "$code" -eq 1 ]; then ok "verify-ram.sh --threshold 0 fails as expected (exit 1)"; else bad "verify-ram.sh --threshold 0 fails as expected (exit $code)"; fi
PS_COMMS="$(ps -eo comm= 2>/dev/null || true)"
if grep -qx 'lxqt-session' <<<"$PS_COMMS"; then
    skip "verify-ram.sh --strict-desktop on non-desktop host" "lxqt-session present on this host"
else
    scripts/verify-ram.sh --strict-desktop >/dev/null 2>&1; code=$?
    if [ "$code" -eq 2 ]; then ok "verify-ram.sh --strict-desktop rejects non-desktop host (exit 2)"; else bad "verify-ram.sh --strict-desktop rejects non-desktop host (exit $code)"; fi
fi

# colinux-swap.sh dry-run must exit 0 and explain its decision either way.
out="$(sh config/includes.chroot/usr/libexec/colinux/colinux-swap.sh --dry-run 2>&1)" && code=0 || code=$?
if [ "$code" -eq 0 ] && grep -qE 'ZRAM|swapfile' <<<"$out"; then
    ok "colinux-swap.sh --dry-run"
else
    bad "colinux-swap.sh --dry-run"
fi

# --- 8. Hooks against a staged root (functional) ---------------------------------
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/usr/lib/systemd/system" "$STAGE/usr/lib" "$STAGE/etc" \
         "$STAGE/etc/xdg/autostart" "$STAGE/var/log" \
         "$STAGE/var/lib/apt/lists" "$STAGE/var/cache/apt/archives"
printf 'PRETTY_NAME="Debian GNU/Linux 12 (bookworm)"\nID=debian\n' > "$STAGE/usr/lib/os-release"
printf '# en_US.UTF-8 UTF-8\n' > "$STAGE/etc/locale.gen"
printf '[Install]\nWantedBy=graphical.target\n' > "$STAGE/usr/lib/systemd/system/sddm.service"
printf '[Install]\nWantedBy=multi-user.target\n' > "$STAGE/usr/lib/systemd/system/NetworkManager.service"
printf 'x\n' > "$STAGE/etc/xdg/autostart/tracker-miner-fs-3.desktop"
printf 'x\n' > "$STAGE/etc/xdg/autostart/nm-applet.desktop"
printf 'log-line\n' > "$STAGE/var/log/build.log"
printf 'junk\n' > "$STAGE/var/lib/apt/lists/pkgcache.bin"

hook_fail=0
for h in 0100-colinux-branding 0200-colinux-locale 0300-colinux-disable-services \
         0400-colinux-autostart 0500-colinux-cleanup 0600-colinux-verify; do
    COLINUX_HOOK_ROOT="$STAGE" sh "config/hooks/normal/$h.chroot" >/dev/null 2>&1 || hook_fail=1
done
if [ "$hook_fail" -eq 0 ]; then ok "all hooks exit 0 against staged root"; else bad "all hooks exit 0 against staged root"; fi

markers="$(grep -c 'CoLinux overrides' "$STAGE/usr/lib/os-release" 2>/dev/null || echo 0)"
COLINUX_HOOK_ROOT="$STAGE" sh config/hooks/normal/0100-colinux-branding.chroot >/dev/null 2>&1
markers2="$(grep -c 'CoLinux overrides' "$STAGE/usr/lib/os-release" 2>/dev/null || echo 0)"
if [ "$markers" = "1" ] && [ "$markers2" = "1" ]; then ok "0100 branding is idempotent"; else bad "0100 branding is idempotent (markers: $markers/$markers2)"; fi

contains "0200 locale.gen uncommented (staged)" "$STAGE/etc/locale.gen" '^en_US\.UTF-8 UTF-8$'
check_true "0300 masks systemd-resolved.default.target" \
    bash -c '[ "$(readlink "$1/etc/systemd/system/systemd-resolved.service" 2>/dev/null)" = "/dev/null" ]' _ "$STAGE"
check_true "0300 default.target -> graphical.target" \
    bash -c 'readlink "$1/etc/systemd/system/default.target" 2>/dev/null | grep -q graphical' _ "$STAGE"
# The wants link is absolute (in-image path /usr/lib/...), which does not
# resolve on the test host — assert the symlink itself, not its target.
check_true "0300 enables sddm (graphical.target.wants)" \
    test -L "$STAGE/etc/systemd/system/graphical.target.wants/sddm.service"
check_true "0400 removes tracker autostart" test ! -e "$STAGE/etc/xdg/autostart/tracker-miner-fs-3.desktop"
check_true "0400 keeps nm-applet autostart" test -e "$STAGE/etc/xdg/autostart/nm-applet.desktop"
check_true "0500 truncates staged logs" test ! -s "$STAGE/var/log/build.log"
check_true "0500 clears staged apt lists" test ! -e "$STAGE/var/lib/apt/lists/pkgcache.bin"
contains "0600 summary lists masked units" "$STAGE/root/colinux-build-summary.txt" 'systemd-resolved'

# --- 9. Optional checks ------------------------------------------------------------
if command -v shellcheck >/dev/null 2>&1; then
    check_true "shellcheck: scripts" shellcheck scripts/*.sh tests/*.sh
    check_true "shellcheck: hooks (sh)" shellcheck -s sh config/hooks/normal/*.chroot \
        config/includes.chroot/usr/libexec/colinux/colinux-swap.sh
else
    skip "shellcheck" "shellcheck not installed (apt-get install shellcheck)"
fi

if [ "${SMOKE_LB_CONFIG:-0}" = "1" ]; then
    if command -v lb >/dev/null 2>&1; then
        if [ "$(id -u)" -eq 0 ]; then
            check_true "lb config validates (SMOKE_LB_CONFIG=1)" scripts/build-iso.sh --config-only
        elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
            check_true "lb config validates via sudo (SMOKE_LB_CONFIG=1)" sudo scripts/build-iso.sh --config-only
        else
            skip "lb config validates" "needs root or passwordless sudo"
        fi
    else
        skip "lb config validates" "live-build not installed"
    fi
else
    skip "lb config validates" "set SMOKE_LB_CONFIG=1 (CI runs it under sudo)"
fi

# --- summary ------------------------------------------------------------------------
echo "=========================================================="
printf 'smoke test: %s passed, %s failed, %s skipped\n' "$PASS" "$FAIL" "$SKIP"
if [ "$FAIL" -gt 0 ]; then
    printf 'failures:\n'
    for f in "${FAILED[@]}"; do printf '  - %s\n' "$f"; done
    exit 1
fi
echo "ALL SMOKE CHECKS PASSED"
exit 0
