# CoLinux — top-level build interface.
#
#   make iso        build the live ISO (scripts/build-iso.sh)
#   make config     only run `lb config` (fast validation of the config tree)
#   make clean      remove build artifacts and ISO(s)
#   make qemu       boot the ISO in QEMU (RAM=512 for minimum)
#   make deps       print the host dependency install command
#
# Tunables (environment or make variables):
#   DISTRO=bookworm ARCH=amd64 RAM=1024
#   COLINUX_MIRROR=... COLINUX_PERSISTENCE=1 ... (forwarded to build-iso.sh)

DISTRO   ?= bookworm
ARCH     ?= amd64
RAM      ?= 1024
ISO      ?= $(firstword $(wildcard colinux-*.iso live-image-$(ARCH).hybrid.iso live-image-$(ARCH).iso))

export COLINUX_DISTRO ?= $(DISTRO)
export COLINUX_ARCH   ?= $(ARCH)

BUILD_SCRIPT := ./scripts/build-iso.sh

.PHONY: help all build iso config clean distclean qemu deps deps-install test lint smoke verify-ram

help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*## "}; {printf "  %-14s %s\n", $$1, $$2}'

all: iso ## Build the ISO (default target)

build: iso ## Alias for `make iso`

iso: ## Build the CoLinux live ISO (-> colinux-$(DISTRO)-$(ARCH).iso)
	$(BUILD_SCRIPT)

config: ## Run `lb config` only (validate options/config without building)
	$(BUILD_SCRIPT) --config-only

clean: ## Remove live-build working tree, built ISO(s) and logs
	@if command -v lb >/dev/null 2>&1; then sudo lb clean --purge || lb clean --purge || true; fi
	rm -rf .build binary cache chroot
	rm -f live-image-*.iso live-image-*.hybrid.iso colinux-*.iso colinux-*.iso.sha256 colinux-build.log

distclean: clean ## Clean + remove every ignored/generated file under config/
	git clean -fdX config || true

qemu: ## Boot $(ISO) in QEMU with $(RAM) MB RAM (needs qemu-system-x86)
	@test -f "$(ISO)" || { echo "No ISO found. Run 'make iso' first (or set ISO=path)."; exit 1; }
	@command -v qemu-system-x86_64 >/dev/null 2>&1 || { echo "qemu-system-x86_64 not found. Install: sudo apt-get install qemu-system-x86"; exit 1; }
	@KVM=""; [ -r /dev/kvm ] && KVM="-enable-kvm"; \
	exec qemu-system-x86_64 $$KVM -m $(RAM) -smp 2 -cdrom "$(ISO)" -boot order=d \
	  -nic user,model=virtio-net-pci -vga std

test: lint smoke ## Run lint + smoke tests (no ISO build, no network, no root)

lint: ## ShellCheck all scripts/hooks (falls back to syntax checks if absent)
	@if command -v shellcheck >/dev/null 2>&1; then \
		shellcheck scripts/*.sh tests/*.sh && \
		shellcheck -s sh config/hooks/normal/*.chroot config/includes.chroot/usr/libexec/colinux/colinux-swap.sh; \
	else \
		echo "shellcheck not found - running syntax checks only (install: sudo apt-get install shellcheck)"; \
		for f in scripts/*.sh tests/*.sh; do bash -n $$f || exit 1; done; \
		for f in config/hooks/normal/*.chroot config/includes.chroot/usr/libexec/colinux/colinux-swap.sh; do sh -n $$f || exit 1; done; \
	fi

smoke: ## Run tests/smoke-test.sh (files, lists, hooks on a staged root, dry-runs)
	./tests/smoke-test.sh

verify-ram: ## Measure idle RAM (VERIFY_WAIT=30 VERIFY_THRESHOLD=400 to tune)
	./scripts/verify-ram.sh --wait $${VERIFY_WAIT:-0} --threshold $${VERIFY_THRESHOLD:-400}

deps: ## Print the host packages needed to build CoLinux
	@echo "sudo apt-get update && sudo apt-get install -y live-build debootstrap xorriso squashfs-tools shellcheck"

deps-install: ## Install host build dependencies (sudo apt-get)
	sudo apt-get update && sudo apt-get install -y live-build debootstrap xorriso squashfs-tools shellcheck
