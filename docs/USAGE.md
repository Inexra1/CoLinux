# Using CoLinux

From the ISO in your hand to a running, low-RAM LXQt desktop — and, when
you are ready, to a disk installation you can keep.

## Booting the live system

```sh
# USB stick (check the device first with lsblk — dd is unforgiving):
sudo dd if=colinux-bookworm-amd64.iso of=/dev/sdX bs=4M status=progress conv=fsync

# or in QEMU/KVM:
make qemu                 # 1024 MB VM
make qemu RAM=512         # minimum target hardware
```

Boot entries: **CoLinux (live)** is the default; **(live, fail-safe
graphics)** adds `nomodeset` for very old GPUs. If Secure Boot refuses the
stick, disable Secure Boot for that boot (see
[ARCHITECTURE.md](ARCHITECTURE.md#security-posture)).

You land directly in the LXQt desktop — SDDM autologins the live user:

| Item | Value |
|---|---|
| User | `colinux` |
| Password | empty (passwordless `sudo` on the live system) |
| Hostname | `colinux` |

**The live system is ephemeral.** Files, settings and `apt install`s live
in a RAM overlay and vanish at reboot, unless you use a persistence volume
(below). That is a feature for try-before-you-install — and a trap if you
treat the USB stick like a hard disk.

## First five minutes

1. **Network:** click the NetworkManager tray applet → your Wi-Fi/Ethernet
   → connect. DNS is served by NetworkManager's dnsmasq plugin; there is
   no `systemd-resolved` stub to confuse tools.
2. **Check the headline number:** open QTerminal and run
   ```sh
   ./scripts/verify-ram.sh --wait 30 --strict-desktop
   ```
   Expect PASS at 512 MB–1 GB VM sizes. `--json` gives the same data for scripts.
3. **Confirm swap:** `zramctl` (lz4 device, ~50% of RAM) and
   `scripts/tune-memory.sh --check` (swappiness should read 10).
4. **Look around:** pcmanfm-qt file manager, Featherpad editor, QTerminal,
   Firefox ESR, Synaptic for installing more, mpv for media. Printing and
   Bluetooth are intentionally absent (see [Adding things back](#adding-things-back)).

## Persistence (optional)

Bootable changes survive reboot if you build with persistence and give the
stick a labelled volume:

```sh
COLINUX_PERSISTENCE=1 make iso

# On the USB stick (adjust device/partitions to yours), create e.g. a
# second partition and label it exactly colinux-persistence:
sudo parted /dev/sdX mkpart primary ext4 2100MiB 100%
sudo mkfs.ext4 -L colinux-persistence /dev/sdX2
```

live-boot then mounts that volume as the writable overlay: installed
packages, settings and files persist across reboots *of that stick*. Keep
the volume on the same device you boot from, and back it up like any disk —
it is a filesystem, with a filesystem's failure modes.

## Installing to disk

There is no graphical guided installer in the default image (a deliberate
budget choice — see ARCHITECTURE.md). You have three supported paths:

### Option A — Debian + `install-lxqt.sh` (recommended)

Install a minimal Debian 12 any way you like (netinst without a desktop),
log in, then from a CoLinux checkout on the machine:

```sh
git clone https://github.com/Inexra1/CoLinux.git ~/colinux && cd ~/colinux
./scripts/install-lxqt.sh --tune     # LXQt + SDDM + all RAM optimisations
sudo reboot
```

This installs the *identical* package list and applies the *identical*
tuning as the ISO. Then do the hardening checklist below.

### Option B — `COLINUX_INSTALLER=live` ISO

```sh
COLINUX_INSTALLER=live make iso
```

The resulting ISO carries the Debian Installer in live mode: boot it, and
the installer's "graphical install in live environment" path copies the
live system to disk. Slower to build (whole installer + system), familiar
to Debian users.

### Option C — manual copy (advanced)

Mount the target disk, unpack `live/filesystem.squashfs` onto it, write a
bootloader (grub-install), fix `/etc/fstab` UUIDs, and apply the hardening
checklist. Documented here for completeness; Options A/B are less
error-prone.

### Hardening checklist (any option)

```sh
# 1. Real user password, and sudo that asks for it:
passwd                                   # set the colinux password
sudo rm /etc/sudoers.d/010-colinux-live  # drop passwordless sudo

# 2. No autologin on a disk system:
sudo edit /etc/sddm.conf.d/10-colinux.conf   # delete the [Autologin] section

# 3. Logs that survive reboots (optional but sensible):
#    in /etc/systemd/journald.conf.d/00-colinux.conf set
#      Storage=persistent   SystemMaxUse=100M
sudo systemctl restart systemd-journald

# 4. Confirm first-boot swapfile (created by colinux-swap.service):
swapon --show     # expect /dev/zram0 AND /swapfile (pri 10) on an installed system
```

## Day to day

### Updating

- **Live (no persistence):** `sudo apt update && sudo apt install …` works
  for the session, then evaporates. Rebuild the ISO to ship updates.
- **Live with persistence / installed:** normal Debian updates. Note that
  `apt-daily.timer` is disabled by design — *you* choose the cadence:
  `sudo apt update && sudo apt full-upgrade` whenever suits you (weekly
  is a sane default; `scripts/tune-memory.sh` is not involved).
- After a kernel update on an installed system, reboot and re-run
  `scripts/verify-ram.sh --wait 30 --strict-desktop` out of habit.

### Adding things back

Everything trimmed is one apt install + unmask away:

```sh
# Printing:
sudo apt install cups system-config-printer
sudo systemctl unmask cups.service cups.socket && sudo systemctl enable --now cups

# Bluetooth:
sudo apt install bluez blueman
sudo systemctl unmask bluetooth.service && sudo systemctl enable --now bluetooth

# Everything the trim removed, in one go (undo):
./scripts/disable-services.sh --restore
```

For the per-service rationale and surgical reverts, see
[RAM_OPTIMIZATION.md](RAM_OPTIMIZATION.md).

### Applications in the image

pcmanfm-qt, QTerminal, Featherpad, LXImage, LXQt Archiver, Firefox ESR,
mpv, Synaptic, Pavucontrol. Anything in Debian's repositories installs the
normal way. Flatpak/Snap are not included — CoLinux is a Debian system,
and its package discipline is the point.

## Troubleshooting

| Symptom | Likely cause / fix |
|---|---|
| Black screen after boot | Boot the fail-safe entry (`nomodeset`), or in QEMU use `-vga std` (the `make qemu` default). |
| No network / Wi-Fi list empty | `nmcli device status`; `journalctl -u NetworkManager -b`. Confirm no `ifupdown` fighting NM (CoLinux ships NM only). |
| DNS failures but IP reachable | Check `resolv.conf` points at the NM/dnsmasq stub; `systemctl status systemd-resolved` should be *masked/inactive* by design. |
| No sound | `pactl info` (PipeWire-Pulse), check Pavucontrol levels; `journalctl -u wireplumber -b`. |
| RAM higher than expected | `./scripts/verify-ram.sh --json`; `ps -eo rss=,comm= --sort=-rss \| head`; `zramctl`; `scripts/tune-memory.sh --check`. A browser window left open is the usual answer. |
| Changes gone after reboot | Expected without persistence — see [Persistence](#persistence-optional). |
| Lid close suspends / doesn't | By design it does *not* suspend (`HandleLidSwitch=ignore` drop-in). Edit `/etc/systemd/logind.conf.d/00-colinux.conf` to change. |
| Clock drifting | `timedatectl` — systemd-timesyncd is enabled; check network/DNS first. |
| Session crashes / panel gone | SDDM `Relogin=true` restarts it; `journalctl --user -b` for the story. |
| Boot refused with Secure Boot on | Known limitation of self-built images — disable Secure Boot for the stick or install via Option A/B media. See ARCHITECTURE.md. |

Stuck? The build log (`colinux-build.log` from `make iso`) and the in-image
`/root/colinux-build-summary.txt` (masked/enabled units, contamination
check) answer most "why is/isn't X running?" questions.
