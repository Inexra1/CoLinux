# CoLinux

**A minimal, low-RAM, Debian-based Linux distribution with the LXQt desktop.**

CoLinux boots a fully interactive LXQt desktop from a live ISO while idling at
**roughly 300–400 MB of RAM**, yet remains 100% Debian-compatible: same package
repositories, same `apt`, same systemd, same configuration layout. If you can
use Debian, you can use CoLinux.

> RAM target is measured on a freshly booted system, sitting at the desktop
> with nothing launched: `MemTotal − MemAvailable` from `/proc/meminfo`
> (see `scripts/verify-ram.sh`). Open applications — a browser, an office
> suite — add their own memory on top of that baseline, on any distribution.

## Why CoLinux?

Old laptops, thin clients, classroom PCs, and forgotten netbooks often have
512 MB–2 GB of RAM. A stock desktop image idles at 800 MB–1.5 GB and swaps
itself to death. CoLinux takes Debian stable and *removes* everything that
is not needed for a usable desktop:

- **No GNOME, KDE, or Xfce** — LXQt only (the lightest full desktop).
- **No printing stack, no Bluetooth, no modem manager, no telemetry daemons**
  (no `cups`, `avahi-daemon`, `ModemManager`, `bluetooth`) — masked at build time.
- **No `rsyslog`, no `systemd-resolved`** — journald (volatile, capped) and
  NetworkManager + dnsmasq handle logging/DNS, saving two permanent daemons.
- **No recommends bloat** — the image is built with `--apt-recommends false`.
- **ZRAM swap** (lz4, 50% of RAM) plus aggressive-but-safe sysctl tuning
  (`vm.swappiness=10`), and an on-disk swapfile only once CoLinux is installed
  to a real disk, where a file is actually useful.
- **No snapd, no PackageKit, no GNOME Software, no Tracker indexer** — fewer
  autostart processes, fewer things phoning home, fully offline-capable.

The result is a recognisably ordinary Debian system — install anything from
the Debian repositories — that simply *does less* by default.

## Quick start

On a Debian 12 (or Ubuntu 22.04+) host with ~10 GB free disk:

```sh
git clone https://github.com/Inexra1/CoLinux.git
cd CoLinux

# 1. Install host build dependencies (once)
make deps-install          # or: sudo apt-get install live-build debootstrap xorriso squashfs-tools

# 2. Build the ISO (~10–25 min depending on mirror/network)
make iso                   # produces colinux-bookworm-amd64.iso

# 3. Try it in a VM with 1 GB RAM (needs qemu-system-x86)
make qemu                  # COLINUX_RAM_MB=512 make qemu  for the minimum

# 4. Inside the booted desktop, open a terminal and check idle RAM:
./scripts/verify-ram.sh --wait 30
```

Write the ISO to a USB stick like any Debian live image:

```sh
sudo dd if=colinux-bookworm-amd64.iso of=/dev/sdX bs=4M status=progress conv=fsync
# (replace /dev/sdX with your USB device — check with `lsblk` first!)
```

Full instructions, options, and troubleshooting: [docs/BUILD.md](docs/BUILD.md).

## Default credentials (live system)

| Item | Value |
|---|---|
| User | `colinux` (auto-logged in via SDDM) |
| Password | *(empty — passwordless `sudo` on the live system)* |
| Hostname | `colinux` |

The live image is ephemeral: changes are lost on reboot unless you add a
persistence volume (see [docs/USAGE.md](docs/USAGE.md#persistence-optional)).
Installing CoLinux to disk is covered in USAGE.md as well.

## Repository layout

```
CoLinux/
├── README.md                  # this file
├── LICENSE                    # GPL-3.0-or-later
├── Makefile                   # build · iso · config · clean · test · qemu · verify-ram
├── docs/
│   ├── ARCHITECTURE.md        # how the image is assembled, RAM budget breakdown
│   ├── BUILD.md               # host deps, make iso internals, env vars, troubleshooting
│   ├── RAM_OPTIMIZATION.md    # every optimisation: what, why, saving, how to revert
│   └── USAGE.md               # booting, persistence, installing, verifying RAM
├── config/                    # everything live-build consumes
│   ├── package-lists/         # colinux.list.chroot (base) · lxqt.list.chroot (desktop)
│   ├── includes.chroot/       # files copied verbatim into the live system
│   │   ├── etc/               #   sysctl, journald/logind drop-ins, SDDM, NetworkManager…
│   │   ├── usr/libexec/colinux/  #   first-boot swap setup
│   │   └── usr/share/wallpapers/colinux/
│   ├── hooks/normal/          # build-time chroot hooks (mask services, trim autostart…)
│   └── bootloaders/           # bootloader notes + grub.cfg example (defaults are version-templated)
├── scripts/
│   ├── build-iso.sh           # wraps `lb config` + `lb build` (supports --dry-run)
│   ├── install-lxqt.sh        # put LXQt onto an existing minimal Debian instead
│   ├── disable-services.sh    # mask/restore the trimmed services on a running system
│   ├── tune-memory.sh         # apply sysctl + ZRAM/swap tuning on a running system
│   └── verify-ram.sh          # measure idle RAM and compare with the 400 MB target
└── tests/
    └── smoke-test.sh          # static checks: files, lists, scripts, configs (no build needed)
```

## Documentation

- **[ARCHITECTURE.md](docs/ARCHITECTURE.md)** — live-build stages, component
  choices, and where the 300–400 MB budget goes.
- **[BUILD.md](docs/BUILD.md)** — building `make iso` from a clean checkout,
  every environment variable, and fixing common build failures.
- **[RAM_OPTIMIZATION.md](docs/RAM_OPTIMIZATION.md)** — the full optimisation
  ledger: each change, why it helps, how much it saves, and the exact command
  to revert it.
- **[USAGE.md](docs/USAGE.md)** — booting the ISO, persistence, installing to
  disk, updating, and troubleshooting at runtime.

## Design principles

1. **Debian-native tooling.** `live-build`, `apt`, `systemd`, `dpkg-deb`
   conventions — no custom image format, no bespoke package manager.
2. **Reproducible by construction.** The ISO is a function of this repo plus
   the Debian mirror: `make iso` from a clean checkout, nothing by hand.
3. **Optimisations are scripts/config, not rituals.** Every RAM saving lives
   in `config/` or `scripts/` and can be reverted on a running system.
4. **Nothing proprietary.** Every component is DFSG-free Debian software.
5. **Honest numbers.** RAM figures state the measurement method; size-only
   wins (apt caches, documentation) are never dressed up as RAM wins.

## License

CoLinux is free software, distributed under the **GNU General Public License
v3.0 or later** (see [LICENSE](LICENSE)). Debian, LXQt, and the other upstream
projects CoLinux is built from are trademarks/properties of their respective
owners; CoLinux is an independent project and is not affiliated with or
endorsed by the Debian Project or the LXQt project.
