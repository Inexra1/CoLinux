# Building CoLinux

This document gets you from a clean checkout to a bootable
`colinux-bookworm-amd64.iso`. Everything is driven by `make iso`, which is a
thin wrapper around `scripts/build-iso.sh`, which in turn wraps
[live-build](https://live-team.pages.debian.net/live-manual/) (`lb config` +
`lb build`). No manual steps exist outside these entry points.

## 1. Host requirements

| Requirement | Notes |
|---|---|
| Host OS | Debian 12 recommended; Ubuntu 22.04+ also works |
| Disk | ~10 GB free in the checkout (package cache + squashfs + ISO) |
| Network | Access to your Debian mirror during the build |
| Privileges | `sudo` (live-build builds a chroot) |
| RAM | 2 GB is enough; 4 GB is comfortable |

Host packages (installed by `make deps-install`):

```sh
sudo apt-get update
sudo apt-get install -y live-build debootstrap xorriso squashfs-tools shellcheck
```

`shellcheck` is not needed to build the ISO — only for `make test`.

## 2. Build

```sh
git clone https://github.com/Inexra1/CoLinux.git
cd CoLinux
make deps-install   # once
make iso            # 10–25 minutes, mostly mirror download
```

On success you get, in the repository root:

```
colinux-bookworm-amd64.iso        bootable BIOS+EFI hybrid ISO
colinux-bookworm-amd64.iso.sha256 SHA-256 checksum
colinux-build.log                 full lb build log (also on screen via tee)
```

Verify the checksum and test-boot it:

```sh
sha256sum -c colinux-bookworm-amd64.iso.sha256
make qemu                                  # 1 GB RAM VM, KVM if available
make qemu RAM=512                          # minimum target hardware
```


Write it to USB the usual way (double-check the device with `lsblk` — `dd`
does not ask for confirmation):

```sh
sudo dd if=colinux-bookworm-amd64.iso of=/dev/sdX bs=4M status=progress conv=fsync
```

## 3. What `make iso` actually does

`scripts/build-iso.sh` performs, in order:

1. **Privilege/dependency checks** — re-runs itself under `sudo` if needed
   (forwarding all `COLINUX_*` variables), then verifies `lb`,
   `debootstrap`, `xorriso`, and `mksquashfs` exist, printing the exact
   `apt-get install` line if not.
2. **`lb config`** with the CoLinux option set (below). live-build reads the
   rest from `config/`: package lists, `includes.chroot/`, `hooks/normal/`,
   and bootloader defaults are merged at this stage.
3. **Optional-flag probing** — live-build releases differ in option names
   (e.g. `--squashfs-compression` vs `--compression`). The script probes the
   installed `man lb_config` (falling back to `lb config --help`) and only
   passes flags the local `lb` understands, so `make iso` works across
   live-build versions instead of dying on an unknown option.
4. **`lb build`** — debootstrap → chroot package install → hooks (service
   masking, cleanup) → squashfs → bootloader → ISO via xorriso.
5. **Rename + checksum** — live-build's `live-image-amd64.hybrid.iso` becomes
   `colinux-<distro>-<arch>.iso` with a `.sha256` sidecar.

Useful sub-commands:

```sh
make config                 # lb config only — validates every option in seconds
scripts/build-iso.sh --dry-run   # print lb commands, touch nothing (no root/deps needed)
make clean                  # lb clean --purge + remove ISO(s)/logs
make distclean              # clean + purge generated config/* state
```

`make config` is the fastest way to check a change to `build-iso.sh` or
`config/` without downloading Debian.

## 4. Configuration knobs

All knobs are environment variables (prefix `COLINUX_`); the Makefile also
exposes `DISTRO`, `ARCH`, and `RAM`.

| Variable | Default | Meaning |
|---|---|---|
| `COLINUX_DISTRO` | `bookworm` | Debian suite (`trixie` works once its LXQt stack matches) |
| `COLINUX_ARCH` | `amd64` | `amd64` (arm64 needs bootloader/kernel flavour work — see below) |
| `COLINUX_MIRROR` | `https://deb.debian.org/debian` | main/chroot/binary mirror |
| `COLINUX_SECURITY_MIRROR` | `https://deb.debian.org/debian-security` | security mirrors |
| `COLINUX_INSTALLER` | `none` | `none`, `live` (Debian Installer in live mode), or `netinst` |
| `COLINUX_USERNAME` | `colinux` | live user; **must match SDDM autologin** (see note) |
| `COLINUX_HOSTNAME` | `colinux` | live hostname |
| `COLINUX_PERSISTENCE` | `0` | `1` adds live persistence support (USB label `colinux-persistence`) |
| `COLINUX_APT_RECOMMENDS` | `false` | keep `false` for the RAM/size target |
| `COLINUX_LB_EXTRA_ARGS` | *(empty)* | extra `lb config` args, e.g. `"--squashfs-compression zstd --apt-options ..."` |

Key fixed `lb config` choices, for reference:

```sh
lb config \
  --mode debian --architecture amd64 --distribution bookworm \
  --archive-areas "main contrib non-free-firmware" \
  --debian-installer none --binary-images iso-hybrid \
  --memtest none --apt-recommends false --security true --updates true
```

Notes:

- **`non-free-firmware`** is a bookworm archive area; firmware blobs are
  needed for most laptop Wi-Fi. Dropping it (and the `firmware-linux-nonfree`
  package line) shrinks the ISO by roughly 100 MB at the cost of hardware
  support — fine for pure-VM images.
- **Username coupling:** SDDM autologin in
  `config/includes.chroot/etc/sddm.conf.d/10-colinux.conf` hard-codes
  `User=colinux`. If you change `COLINUX_USERNAME`, update that file too.
- **Reproducible mirrors:** point `COLINUX_MIRROR` /
  `COLINUX_SECURITY_MIRROR` at a dated snapshot (e.g. snapshot.debian.org
  archive URLs) to pin the exact package set. Bit-for-bit reproducibility
  additionally depends on live-build/xorriso versions; the checksum file is
  there so you can verify what *you* built.
- **arm64:** live-build supports it, but the SDDM/X driver package lists and
  EFI handling need a pass. Not a default target yet.

## 5. Persistence builds

```sh
COLINUX_PERSISTENCE=1 make iso
```

The ISO then honours a volume labelled `colinux-persistence` (ext4, created
by you on the USB stick) as an overlay for `/home` and other writable paths.
Full instructions: [USAGE.md](USAGE.md#persistence-optional).

## 6. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `missing host tools: lb ...` | Run `make deps-install`. |
| `E: Unknown option` from `lb config` | Your live-build is older/newer than the probed flags. The probe covers known renames; as a fallback set `COLINUX_LB_EXTRA_ARGS=""` and remove the compression flags, or upgrade `live-build` from backports. |
| `Failed to fetch ... 404` during bootstrap | Mirror drift or missing `non-free-firmware` area on an old mirror. Use a current `deb.debian.org` mirror or a dated snapshot that contains the area. |
| `mount: permission denied` / chroot errors | You are not running as root — `make iso` re-execs via `sudo`; ensure your user has sudo and that `COLINUX_*` vars are exported (the script forwards them explicitly). |
| Build host runs out of disk | `make clean`, then free space; the chroot + squashfs + ISO need ~10 GB simultaneously near the end. |
| ISO boots to black screen in QEMU | Use `-vga std` (already in `make qemu`); for very old hardware pick the fail-safe boot entry (`--nomodeset`). |
| `make qemu` says no ISO | Build first (`make iso`) or pass an explicit path: `make qemu ISO=/path/to.iso`. |
| Desktop works, Wi-Fi missing on real hardware | Firmware not in the image's set — install from Debian (`sudo apt install firmware-iwlwifi` etc.) on the live system, or add the package to `config/package-lists/colinux.list.chroot` and rebuild. |

## 7. Cleaning up

```sh
make clean       # removes working tree + ISO; keeps config/ sources
make distclean   # additionally removes lb-generated config/* state
git status       # should be clean apart from anything you edited
```

Generated `lb config` state under `config/` is covered by `.gitignore`, so a
build never dirties the tracked tree.
