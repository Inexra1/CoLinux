# CoLinux architecture

How a checkout of this repository becomes a bootable ISO, why each piece is
the way it is, and where the 300–400 MB idle-RAM budget goes.

## The short version

```
this repo ──lb config──▶ config/* state ──lb build──▶ ISO
                                                      ├── BIOS: isolinux/syslinux
                                                      ├── EFI:  GRUB (grub-efi)
                                                      ├── live/vmlinuz-<kernel>
                                                      ├── live/initrd.img-<kernel>
                                                      └── live/filesystem.squashfs
                                                              (= the whole live rootfs)
```

At boot: bootloader → kernel + initramfs (live-boot finds the squashfs) →
systemd (PID 1, `graphical.target`) → SDDM autologin → `lxqt-session` →
Openbox + panel + pcmanfm-qt desktop. One squashfs, one overlay, no
installer magic in the default path.

## Build pipeline (live-build stages)

`scripts/build-iso.sh` drives three live-build commands; everything else is
configuration they consume.

| Stage | Command | What happens | CoLinux inputs |
|---|---|---|---|
| Configure | `lb config …` | Writes build state under `config/` (bootstrap/chroot/binary options; git-ignored) | option set in `build-iso.sh`, incl. version-probed compression flags |
| Bootstrap | `lb bootstrap` | `debootstrap` creates the minimal Debian 12 rootfs from `COLINUX_MIRROR` | `--distribution bookworm`, `main contrib non-free-firmware` |
| Chroot | `lb chroot` | Installs package lists, copies `includes.chroot/`, runs `hooks/normal/*.chroot` in lexical order | `package-lists/`, `includes.chroot/`, `hooks/normal/0100…0600` |
| Binary | `lb build` | Kernel + initramfs installed, squashfs packed, bootloaders written, ISO assembled with xorriso | bootloader defaults (see below), `--binary-images iso-hybrid`, `--debian-installer none` |

`build-iso.sh` always runs `lb config` first; `lb build` then executes
stages 2–4. `--config-only` stops after stage 1, which is why `make config`
validates option changes in seconds without touching the network.

### Hook order (chroot stage)

| Hook | Job |
|---|---|
| `0100-colinux-branding` | `/usr/lib/os-release` overrides (NAME/PRETTY_NAME change; **ID stays `debian`** so Debian tooling keeps working), hostname fallback, live user → `sudo` group |
| `0200-colinux-locale` | Generate `en_US.UTF-8` to match `/etc/default/locale` |
| `0300-colinux-disable-services` | Mask trimmed units, disable timers, enable SDDM/NM/zramswap/colinux-swap, `default.target → graphical.target` |
| `0400-colinux-autostart` | Remove heavy XDG autostart entries (indexers, updaters, applets) |
| `0500-colinux-cleanup` | `apt autoremove --purge`, autoclean, purge residual configs, clear apt lists/caches, truncate logs |
| `0600-colinux-verify` | Write `/root/colinux-build-summary.txt`; warn if GNOME/KDE/Xfce packages leaked in or `lxqt-core` is missing |

Hooks are POSIX `sh`, are executable, and accept `COLINUX_HOOK_ROOT` to run
against a staging tree — which is how `tests/smoke-test.sh` exercises them
without building an ISO.

### `includes.chroot/` precedence

Files here are copied over the package-installed tree before hooks run, so
drop-ins win over vendor defaults by systemd's normal rules
(`/etc/systemd/*.conf.d` > `/usr/lib/systemd/*.conf`). The directory is a
mirror of the target path `etc/…`, `usr/libexec/…`, `usr/share/…` — what
you see is exactly where it lands in the ISO.

## Component choices and why

| Decision | Choice | Why (and what was rejected) |
|---|---|---|
| Image builder | **live-build** | Debian-native; templated bootloaders (kernel-version safe), standard hooks/includes, installer variants. A hand-rolled debootstrap recipe would re-implement bootloader generation badly. |
| Base | **Debian 12 bookworm, amd64, `--apt-recommends false`** | Stable, huge package pool; recommends-off is the single biggest anti-bloat lever. |
| Desktop | **LXQt + Openbox** | Lightest *complete* desktop (session, panel, file manager, settings). GNOME/KDE idle several× the budget; Xfce is heavier than LXQt and was excluded by requirement. |
| Display manager | **SDDM + autologin** | LXQt-native Qt greeter; autologin means the greeter is replaced by the session instead of coexisting with it. LightDM was the alternative (GTK greeter stack). |
| Networking | **NetworkManager + dnsmasq plugin** | One manager for Ethernet/Wi-Fi/VPN + one tiny DNS helper, replacing both `ifupdown`+`systemd-networkd` ambiguity and the always-on `systemd-resolved`. |
| Logging | **journald only** (`Storage=volatile`, 50M caps) | No second logger duplicating every line (rsyslog omitted from the package list, masked if pulled in). |
| Audio | **PipeWire + wireplumber** | Current Debian default direction; one server, ALSA/PulseAudio compatibility via shims, no GNOME sound stack. |
| Swap | **ZRAM (lz4, 50% RAM) + installed-only swapfile** | RAM-speed compressed swap for the live system, where a file on the tmpfs overlay would be self-defeating; disk overflow once installed. See RAM_OPTIMIZATION §5. |
| Browser/apps | **firefox-esr, synaptic, mpv installed, never autostarted** | Usable out of the box at zero idle cost. RAM is spent when *you* launch them, like any desktop. |
| Bootloaders | **live-build defaults** (isolinux + grub-efi) | Generated with the exact kernel version templated in. A committed static `grub.cfg` breaks on the first kernel update — see `config/bootloaders/README.md`. |
| Installer | **`none` by default** (`COLINUX_INSTALLER` knob) | Live-only keeps the default ISO small and single-purpose; `live`/`netinst` variants are one env var away. Disk install paths: USAGE.md. |

## Where the 300–400 MB goes

Idle-RSS attribution for a freshly booted CoLinux desktop (nothing
launched). Ranges span kernel/driver variance; `scripts/verify-ram.sh`
prints the live numbers (`MemTotal − MemAvailable` total, plus a desktop
RSS sum for attribution — note RSS sums count shared libraries once per
process, so they overstate unique memory and are for *comparison*, while
the MemAvailable figure is the verdict).

| Component | Typical idle RSS |
|---|---|
| Kernel resident (slab, page tables, drivers touched at boot) | 40–70 MB |
| systemd PID 1 + early services (udev, tmpfiles, sysctl…) | 30–50 MB |
| journald (volatile, capped) | 10–25 MB |
| D-Bus + polkitd + udisks2 + upower + timesyncd | 25–45 MB |
| NetworkManager (+ dnsmasq helper when connected) | 15–30 MB |
| Xorg (server + libinput + mesa stubs), after login | 50–90 MB |
| LXQt session: `lxqt-session`, panel, runner, pcmanfm-qt desktop, Openbox, qlipper, nm-applet, powermanagement, notificationd | 60–100 MB |
| PipeWire + WirePlumber (idle graph) | 15–30 MB |
| **Total (MemTotal − MemAvailable)** | **≈ 300–400 MB** |

The levers that keep the total inside the band are in
[RAM_OPTIMIZATION.md](RAM_OPTIMIZATION.md): roughly, *not installing* the
big daemons (§1, §7) is worth more than any tuning knob; sysctl/ZRAM (§4–5)
keep the total *feeling* like its number under pressure.

## Runtime shape

```
 isolinux / GRUB EFI
        │  kernel + initramfs (live-boot)
        ▼
 squashfs loop-mounted read-only ──▶ overlay (tmpfs upper) ──▶ /
        │
 systemd (graphical.target)
        ├── NetworkManager ── dnsmasq (DNS) ── systemd-timesyncd
        ├── zramswap (lz4 /dev/zram0)          ← swap, live case
        ├── colinux-swap.service ── no-op on live (see RAM doc §5)
        ├── journald (volatile, ≤50M)
        └── sddm ── autologin(colinux) ── lxqt-session
                                        ├── openbox, lxqt-panel, pcmanfm-qt
                                        ├── nm-applet, qlipper, powermanagement
                                        └── pipewire-pulse + wireplumber
```

Everything writable lives in the overlay RAM layer on the live system —
which is why (a) changes vanish at reboot without persistence, and (b) the
swapfile logic refuses to create a file there.

## Security posture

- The live image grants passwordless sudo to the `sudo` group and
  autologins the live user. That is correct for trusted boot media and
  wrong for a disk install — USAGE.md lists the three-line hardening
  (remove NOPASSWD drop-in, set a user password, drop SDDM autologin).
- Trimming is done by *masking*, not by deleting packages: every removed
  service remains installable from the Debian archive, so the hardened
  live defaults never become a one-way door.
- No proprietary components anywhere; firmware is the standard
  `non-free-firmware` Debian set, listed explicitly in the base package list.
- **Secure Boot:** the EFI GRUB that live-build generates for a local build
  is not shim-signed by this project, so Secure Boot hosts may refuse it.
  Disable Secure Boot for the USB stick, or install via the
  `COLINUX_INSTALLER=live` path on signed media. Stated plainly because it
  surprises people.

## Extending CoLinux

- **Add a package:** add a line to `colinux.list.chroot` (base) or
  `lxqt.list.chroot` (desktop). Keep comments explaining non-obvious picks.
  Re-run `make test`, then `make iso`.
- **Trim a service:** add the unit to hook `0300` *and*
  `scripts/disable-services.sh` (the smoke test cross-checks the critical
  units), document it in RAM_OPTIMIZATION.md.
- **Change the live user:** set `COLINUX_USERNAME` *and* update
  `User=` in `etc/sddm.conf.d/10-colinux.conf` (they must match).
- **arm64:** live-build supports the architecture; what needs work is the
  X driver list (x86-specific), kernel flavour defaults in
  `build-iso.sh` probing, and EFI handling on the target board. The
  package-list split is designed to make that a contained change.

## Known limitations

1. **Live-only by default.** Disk installation today means either the
   `COLINUX_INSTALLER=live` build variant or installing Debian + running
   `scripts/install-lxqt.sh --tune` (both documented in USAGE.md). There is
   no Calamares-style guided installer in the default image — deliberately,
   to protect the RAM/size budget.
2. **No Secure Boot signing** (see above).
3. **Compression fallback.** Older live-build releases without
   `--squashfs-compression`/`--compression` probing support produce a
   larger (gzip) ISO; boot and RAM behaviour are unaffected.
4. **Idle ≠ loaded.** The 300–400 MB figure is a booted, untouched desktop.
   Launching Firefox/LibreOffice-class applications adds their normal
   memory on top — ZRAM gives headroom, not magic.
