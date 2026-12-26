# RAM optimisation ledger

Every memory saving in CoLinux, in one place: **what** changed, **why** it
helps, **how much** it typically saves, and the **exact revert**. Nothing in
the image happens by hand — each row points at the file or script that
implements it, so you can rebuild a variant with any row switched off.

Savings figures are idle-RSS ranges for those processes on Debian 12/amd64.
They are deliberately ranges, not promises: kernel version, hardware-driven
drivers and your own session contents move the numbers. Measure on your
hardware with `scripts/verify-ram.sh --wait 30 --strict-desktop` (see
[Measuring](#measuring)).

**Target reminder:** freshly booted desktop, nothing launched,
`MemTotal − MemAvailable` ≈ 300–400 MB total for kernel + systemd + SDDM/X +
LXQt session. The optimisations below are how that budget is met; the
[Architecture budget](ARCHITECTURE.md#where-the-300400-mb-goes) shows the
full accounting.

---

## 1. Non-essential services are masked, not merely disabled

**Where:** `config/hooks/normal/0300-colinux-disable-services.chroot`
(build), `scripts/disable-services.sh` (running system).
**Why mask (symlink → `/dev/null`) instead of disable:** a disabled unit can
still be pulled in by another package's `[Install]` section or activated by
D-Bus. A masked unit cannot start at all. Masking lives in
`/etc/systemd/system/` and wins over vendor units in `/usr/lib/systemd`.

| Unit | Why it is trimmed | Idle RSS saved |
|---|---|---|
| `cups.service` + `cups.socket` + `cups-browsed.service` | Printing stack; CoLinux ships no printer support by default | ~15–30 MB (+ socket activation overhead) |
| `avahi-daemon.service` + socket | mDNS/DNS-SD discovery; not needed for ordinary browsing/networking | ~5–10 MB |
| `ModemManager.service` | WWAN modem control; irrelevant on Ethernet/Wi-Fi desktops | ~10–20 MB |
| `bluetooth.service` | Bluetooth stack for a desktop image that omits bluez/blueman | ~5–15 MB |
| `systemd-resolved.service` | Replaced by NetworkManager + dnsmasq (§3) | ~10–20 MB |
| `rsyslog.service` | Replaced by journald alone (§2); also not installed | ~5–10 MB |
| `snapd.service` + socket + seeded | Not in Debian by default and not installed; masked so a stray install cannot autostart | (~30–50 MB + background refresh machinery if it were present) |
| `packagekit.service` | Software-centre backend daemon; CoLinux uses apt/synaptic on demand | ~10–25 MB when active |
| `colord.service` | Colour-profile daemon, D-Bus activated; no colour-managed workflow by default | ~5–10 MB when active |
| `switcheroo-control.service` | GPU switching daemon; single-GPU target hardware | ~3–8 MB |
| `geoclue.service` | Location service; desktops rarely need it, privacy win too | ~3–8 MB when active |
| `tracker-miner-fs-3.service`, `tracker-extract-3.service` | GNOME file indexer; indexing an ephemeral live home is pure waste | ~15–40 MB + CPU bursts |
| `gnome-software.service` | Store backend; not installed, masked for safety | (large if present) |

Timers disabled the same way: `apt-daily.timer`, `apt-daily-upgrade.timer`
(updates on an ephemeral live overlay vanish at reboot; on installed
systems `apt` is a deliberate manual action in CoLinux) and `man-db.timer`.

**Revert (all at once):**

```sh
scripts/disable-services.sh --restore     # unmask + enable + (for timers) start
# or per-unit:
sudo systemctl unmask cups.service && sudo systemctl enable --now cups.service
```

Masked-but-not-installed units stay absent until you install their package
(`sudo apt install cups` etc.) — unmasking alone does not conjure binaries.

## 2. Logging: journald only, volatile, hard-capped. No rsyslog.

**Where:** `config/package-lists/colinux.list.chroot` (rsyslog omitted),
`config/includes.chroot/etc/systemd/journald.conf.d/00-colinux.conf`.

```ini
[Journal]
Storage=volatile
Compress=yes
SystemMaxUse=50M
RuntimeMaxUse=50M
MaxRetentionSec=7day
ForwardToSyslog=no
```

**Why:** two loggers (journald + rsyslog) duplicate every line into two
buffers. CoLinux keeps journald only. `volatile` stores under `/run`, which
matches the live system (root is ephemeral anyway). The 50M caps bound
journal memory/disk even if a chatty service misbehaves.
`ForwardToSyslog=no` stops journald trying to forward to the absent rsyslog.
**Saved:** rsyslog RSS (~5–10 MB) plus unbounded journal growth.

**Revert:**

```ini
# /etc/systemd/journald.conf.d/00-colinux.conf → Storage=persistent, SystemMaxUse=100M
sudo apt install rsyslog   # optional, if you want /var/log/*.log again
sudo systemctl restart systemd-journald
```

## 3. DNS: NetworkManager + dnsmasq instead of systemd-resolved

**Where:** `config/includes.chroot/etc/NetworkManager/conf.d/10-colinux.conf`
(`dns=dnsmasq`), `dnsmasq-base` in the base package list, resolved masked
by hook 0300.

**Why:** `systemd-resolved` is a permanently resident resolver (cache,
LLMNR/mDNS responder, stub listener on 127.0.0.53). NetworkManager already
runs; its dnsmasq plugin gives the same per-connection DNS handling with a
tiny forking helper that only exists while connections do. One less
always-on daemon, and no stub-listener surprises for software that reads
`/etc/resolv.conf` directly.
**Saved:** ~10–20 MB idle RSS.

**Revert:**

```sh
# delete dns=dnsmasq from /etc/NetworkManager/conf.d/10-colinux.conf (or the file)
echo -e '[main]\ndns=default' | sudo tee /etc/NetworkManager/conf.d/10-colinux.conf
sudo systemctl unmask systemd-resolved
sudo systemctl enable --now systemd-resolved
sudo systemctl restart NetworkManager
```

## 4. Sysctl: swap reluctantly, cache mildly, write back gently

**Where:** `config/includes.chroot/etc/sysctl.d/99-colinux-lowram.conf`,
applier `scripts/tune-memory.sh`.

| Key | Debian default | CoLinux | Why |
|---|---|---|---|
| `vm.swappiness` | 60 | **10** | Keep working pages resident; swap (now mostly ZRAM) only under real pressure instead of steady-state leaking |
| `vm.page-cluster` | 3 | **0** | No swap readahead: with ZRAM/small swapfiles, fetching neighbour pages decompresses RAM/CPU for pages that may never fault in |
| `vm.vfs_cache_pressure` | 100 | **50** | Reclaim idle dentry/inode cache a bit sooner so metadata doesn't crowd out apps on 512 MB–1 GB; mild enough that file browsing stays instant |
| `vm.dirty_background_ratio` | 10 | **5** | Start writeback earlier, in smaller generations |
| `vm.dirty_ratio` | 20 | **10** | Avoid the giant flush stall when a dirty backlog finally writes to a slow disk |

**Saved:** not RSS directly — avoids the *effective* memory loss of pages
parked in swap/cache while the desktop feels starved. On ZRAM systems this
is the difference between smooth and thrashing at 512 MB.

**Revert (whole set):**

```sh
scripts/tune-memory.sh --restore
# manual equivalent:
sudo sysctl -w vm.swappiness=60 vm.page-cluster=3 vm.vfs_cache_pressure=100 \
              vm.dirty_background_ratio=10 vm.dirty_ratio=20
sudo rm /etc/sysctl.d/99-colinux-lowram.conf
```

## 5. Swap strategy: ZRAM first (live), swapfile second (installed only)

**Where:** `etc/default/zramswap` (`ALGO=lz4`, `PERCENT=50`), enabled by
hook 0300; `etc/systemd/system/colinux-swap.service` +
`usr/libexec/colinux/colinux-swap.sh`; runtime applier
`scripts/tune-memory.sh`.

**Why ZRAM:** a compressed-RAM swap device (lz4) turns otherwise-idle
capacity into emergency swap at RAM speeds, with no disk file. On the live
system a swap*file* would sit on the tmpfs-backed overlay — i.e. it would
consume the very RAM it pretends to add. That is why the first-boot script
explicitly no-ops on live/overlay roots and when ZRAM is already active.

**Why also a swapfile on installed systems:** once CoLinux lives on a real
disk, a 1 GiB `/swapfile` at *lower* priority than ZRAM provides deep
overflow for the odd memory spike (compiles, image edits) without forcing
the kernel to reclaim at gunpoint. ZRAM absorbs the everyday pressure;
disk absorbs the exceptional.

**Saved:** no idle RSS change; large *headroom* change — the machine stays
responsive at 512 MB under loads that would OOM/thrash with no swap.

**Revert:**

```sh
sudo swapoff /swapfile && sudo rm /swapfile
sudo sed -i '\|/swapfile|d' /etc/fstab
sudo systemctl disable --now zramswap     # and/or: swapoff /dev/zram0
sudo systemctl disable --now colinux-swap # stop first-boot unit managing it
```

Tune the sizes instead of removing: edit `PERCENT`/`ALGO` in
`/etc/default/zramswap`, or `COLINUX_SWAP_MB=2048 scripts/tune-memory.sh`.

## 6. LXQt autostart trimming

**Where:** `config/hooks/normal/0400-colinux-autostart.chroot` (removes
entries) + `Hidden=true` overrides in
`config/includes.chroot/etc/xdg/autostart/` for `blueman` and
`update-notifier`.

Removed if present: Tracker indexers, GNOME Software/packagekit updaters,
update-notifier, blueman applet (no Bluetooth), onboard on-screen keyboard,
evolution alarm daemon, gnome-initial-setup.

Kept (these *are* the visible desktop): pcmanfm-qt desktop, lxqt-panel,
lxqt-session helpers, nm-applet, qlipper, lxqt-powermanagement.

**Why:** every autostart entry that survives is a process for the session's
whole life. Indexers/updaters are the classic silent occupants. **Saved:**
~20–60 MB depending on what a given package set would have autostarted,
plus the CPU bursts that make low-RAM machines feel slower than their
memory figure suggests.

**Revert:** delete the `Hidden=true` override for that entry
(`sudo rm /etc/xdg/autostart/blueman.desktop`), and/or reinstall the owning
package to restore files the hook removed:
`sudo apt-get install --reinstall tracker-miner-fs-3` (example).

## 7. Package-set discipline: `--apt-recommends false` + build cleanup

**Where:** `scripts/build-iso.sh` (`--apt-recommends false`),
`config/hooks/normal/0500-colinux-cleanup.chroot`.

Recommends are where Debian desktops accumulate stalkers: install a file
manager, silently gain an indexer, a software store and a printer helper.
Building with recommends off means only `Depends:` enter the image, and the
package lists then *explicitly* name the extras CoLinux wants. The cleanup
hook purges orphaned build-time packages, residual configs, apt lists and
`.deb` caches, and truncates build logs.

**Honest bookkeeping:** the cleanup hook shrinks the ISO/squashfs (hundreds
of MB); apt caches are not resident, so it saves ~0 MB idle RSS by itself.
The RAM win is the *absence of the daemons* those recommends would have
installed and autostarted (§1, §6).

**Revert:**

```sh
COLINUX_APT_RECOMMENDS=true make iso    # rebuild with recommends (bigger, busier)
# on a running system simply: sudo apt install <whatever-was-recommended>
```

## 8. Application choices with idle cost in mind

**Where:** `config/package-lists/lxqt.list.chroot`.

- **LXQt/Openbox only.** No GNOME/KDE/Xfce layer underneath LXQt "for the
  icons": a second desktop's session, settings daemon and portal stack
  would idle at several hundred MB before you open anything.
- **SDDM autologin** (`etc/sddm.conf.d/10-colinux.conf`): the greeter
  process is replaced by the session (Relogin), rather than lingering as a
  second Qt GUI next to your desktop. Small saving, better UX on live media.
- **Firefox ESR, Synaptic, mpv installed but never autostarted:** idle cost
  exactly 0 MB. They are in the image for usability; the budget counts the
  desktop at rest, not your future browsing. (Firefox *running* will use
  150 MB+ on any distribution — CoLinux does not repeal physics.)
- **PipeWire stack** instead of PulseAudio + module cascades: one modern
  audio server, session-managed by WirePlumber. Similar RSS to PulseAudio;
  chosen to avoid extra compatibility shims.

**Revert (SDDM autologin):** remove the `[Autologin]` section from
`/etc/sddm.conf.d/10-colinux.conf` on an installed system.

## 9. Display defaults

**Where:** `etc/X11/xorg.conf.d/10-colinux-libinput.conf` (tap-to-click
on, middle emulation on, natural scrolling off). No RAM effect; included
here because it lives with the other session defaults. Revert by deleting
the file.

---

## Measuring

```sh
# On the booted ISO (the only measurement that counts for the target):
./scripts/verify-ram.sh --wait 30 --strict-desktop --threshold 400

# Machine-readable:
./scripts/verify-ram.sh --json

# Process-level attribution while you investigate:
ps -eo rss=,comm= --sort=-rss | head -20
```

Notes on comparisons: boot the *same* ISO, same VM size, same settle time.
To A/B a single optimisation on the live system, apply it the same way a
revert would (e.g. `scripts/disable-services.sh --restore`, wait, measure,
then re-disable) — cleaner than rebuilding for every hypothesis.

## Considered and deliberately not done

- **`toram` boot flag:** copies the squashfs into RAM. On a 512 MB target
  that *spends* the scarcest resource to save USB seeks. Documented in
  `config/bootloaders/README.md` for completeness, off by default.
- **earlyoom / oomd:** a userspace OOM killer fights the kernel's global
  OOM and adds a daemon to babysit daemons. CoLinux's answer to pressure is
  ZRAM + swappiness, not pre-emptive killing. Install manually if you want it.
- **zswap:** complementary to ZRAM, but on the live overlay there is no
  backing swap device to compress *into* — ZRAM alone is the right tool.
- **Removing documentation/manpages from packages:** saves ISO megabytes,
  zero RAM, and hurts the "just a Debian" promise. Kept.
