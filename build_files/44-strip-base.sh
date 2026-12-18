#!/usr/bin/env bash
# Remove packages the fedora-bootc base ships that this machine never uses.
#
# Every other stage only ADDS. Until this file existed the build had no removal
# step at all, so all the slimming up to that point came from a leaner
# base and not installing things -- nothing was ever subtracted from the base
# itself. Measured on the booted image: 2.27 GiB installed across 801 packages,
# of which the six groups below are 569.8 MiB that nothing requires.
#
# Runs after the last stage that installs packages (15-desktop-base.sh) and
# just before 45-slim.sh, so nothing can pull a removed package back in.
#
# SAFETY: the guard at the bottom asserts that everything this machine needs to
# boot, log in and reach the network is still installed. `dnf5 remove` also
# removes newly-orphaned dependencies, so a removal here can cascade further
# than the list suggests -- the guard is what turns that into a failed build
# instead of a brick. It has already earned its keep once: see glycin-loaders
# under group 5, where one line took out 119 packages and 419 MiB including
# gtk3, Xwayland and mesa-dri-drivers. `--no-autoremove` shrinks the blast
# radius but is not a substitute -- that same removal still took out 18
# packages with it, because reverse dependencies are removed either way.
#
# Before adding a package here, dry-run it against a booted image:
#   sudo dnf5 remove --assumeno <pkg>
# and read the whole transaction, not just the package you named.
set -xeuo pipefail

before=$(rpm -qa --qf '%{SIZE}\n' | awk '{s+=$1} END {print s+0}')
before_n=$(rpm -qa | wc -l)

# ---------------------------------------------------------------------------
# 1. qemu-user-static -- 174.9 MiB, 18 packages, nothing requires it.
#
# binfmt_misc user-mode emulators for cross-architecture container builds:
# mips, sparc, xtensa, m68k, hppa, alpha, or1k and eleven more. This image
# builds for x86_64 only, and the virtualization stack was archived in
# 10-packages.sh, so these emulate guests that will never run.
#
# The meta package Requires all 17 arch subpackages, so they are listed
# explicitly rather than relying on orphan collection.
dnf5 remove -y \
  qemu-user-static \
  qemu-user-static-aarch64 \
  qemu-user-static-alpha \
  qemu-user-static-arm \
  qemu-user-static-hexagon \
  qemu-user-static-hppa \
  qemu-user-static-loongarch64 \
  qemu-user-static-m68k \
  qemu-user-static-microblaze \
  qemu-user-static-mips \
  qemu-user-static-or1k \
  qemu-user-static-ppc \
  qemu-user-static-riscv \
  qemu-user-static-s390x \
  qemu-user-static-sh4 \
  qemu-user-static-sparc \
  qemu-user-static-x86 \
  qemu-user-static-xtensa

# ---------------------------------------------------------------------------
# 2. The boto3 chain -- 124.6 MiB, nothing requires it.
#
# The AWS SDK for Python. fedora-bootc carries it for cloud provisioning;
# this is a laptop. python3-boto3 is top-level (no requirer), and botocore
# alone is 121.3 MiB -- the second-largest package in the whole image after
# llvm-libs.
dnf5 remove -y \
  python3-boto3 \
  python3-botocore \
  python3-s3transfer

# ---------------------------------------------------------------------------
# 3. nvidia-gpu-firmware -- 101.0 MiB, nothing requires it.
#
# GSP blobs for nouveau. This image blacklists nouveau outright
# (system_files/usr/lib/modprobe.d/10-blacklist-nouveau.conf) because it
# oopsed on the MX250 and froze suspend, so no driver here ever loads them.
#
# REVERSIBILITY: if that blacklist is ever lifted, this must come back in the
# same change -- nouveau on Pascal needs the signed ACR/GR firmware.
dnf5 remove -y nvidia-gpu-firmware

# ---------------------------------------------------------------------------
# 4. Firmware for hardware this machine does not have -- 139.8 MiB, 11
# packages, none with a reverse dependency.
#
# This laptop is an Acer Aspire A515-54G:
#   00:02.0 Intel CometLake-U GT2 [UHD Graphics]      -> intel-gpu-firmware
#   00:14.3 Intel 400 Series CNVi WiFi (iwlmvm)       -> iwlwifi-mvm-firmware
#   00:1f.3 Intel HD Audio, Realtek ALC269 codec      -> no blob; the codec is
#                                                        driven by
#                                                        snd_hda_codec_realtek_lib
#   Bluetooth: intel/ibt-19-0-4.sfi                   -> iwlbluetooth-firmware
#   02:00.0 NVIDIA GP108M [MX250]                     -> blacklisted, see above
#
# Everything below targets silicon that is not in this machine. Note that
# realtek-firmware is for Realtek *network and Bluetooth* chips -- it has
# nothing to do with the Realtek audio codec, which loads no firmware.
#
# THE RISK, STATED PLAINLY: atheros, realtek and mt7xxx are the three most
# common chipsets in USB WiFi/Bluetooth dongles. After this change a dongle
# will fail silently -- no driver, and no message anyone is likely to read.
#
# TO RESTORE ONE: delete it from the list below. Do NOT add it back via
# dnf_install in an earlier stage -- this stage runs after every install stage
# and would simply remove it again.
#
# NOT removed, although it looks like 30.7 MiB of free saving:
#   iwlwifi-mld-firmware
# mld is the wrong iwlwifi generation for this card -- but
# iwlwifi-mvm-firmware *Requires* it:
#   rpm -qR iwlwifi-mvm-firmware | grep mld
#     -> iwlwifi-mld-firmware = 20261124-1.fc45
# so removing mld takes mvm with it and kills WiFi. Checking reverse
# dependencies before removing is not optional: checking that firmware is
# PRESENT is not the same as checking that the feature WORKS.
dnf5 remove -y \
  atheros-firmware \
  mt7xxx-firmware \
  amd-gpu-firmware \
  brcmfmac-firmware \
  realtek-firmware \
  tiwilink-firmware \
  cirrus-audio-firmware \
  nxpwireless-firmware \
  intel-npu-firmware \
  amd-ucode-firmware \
  qcom-wwan-firmware

# ---------------------------------------------------------------------------
# 5. Leftovers with no requirer and nothing on this machine to serve --
# 21.7 MiB. Small, because after groups 1-4 plus the rechunk there is
# very little fat left: the remaining ~970 MiB is kernel, firmware, mesa/llvm,
# container tooling and dnf, all load-bearing.
#
#   toolbox          Nothing requires it, `toolbox list` is empty, and no
#                    build script asks for it. podman stays regardless --
#                    bootc requires it. Capability loss, not a breakage:
#                    re-add it or use a Nix devshell.
#   nvme-cli         This machine has no NVMe disk. /dev/nvme-fabrics exists
#                    but is the NVMe-over-fabrics control node, not a device.
#                    The root filesystem is /dev/sdb6, SATA.
#   jetbrains-mono-fonts
#                    Added on a mistaken premise -- the checklist claimed no
#                    monospace font shipped, but adwaita-mono-fonts is in the
#                    base and `fc-match monospace` resolves to it. Nothing
#                    asks for plain "JetBrains Mono" either: the dotfiles want
#                    "JetBrainsMono Nerd Font" / "JetBrainsMono NF", which Nix
#                    supplies from nerd-fonts-jetbrains-mono.
#
# DELIBERATELY NOT REMOVED, each checked and each a trap:
#
#   glycin-loaders (15.0 MiB)
#                          Tried, and it failed this guard. glycin is NOT
#                          GTK4-only: `gdk-pixbuf2` links libglycin-2.so.0
#                          and Requires glycin-libs >= 2.1.0, so the whole
#                          GTK stack sits on it. glycin-loaders is the only
#                          consumer of glycin-libs, so removing the loaders
#                          orphans the lib, and removing the lib takes
#                          gdk-pixbuf2 -> gtk2 + gtk3 -> lxpolkit, librsvg2,
#                          flatpak, xdg-desktop-portal(-gtk) and Xwayland
#                          with it. Measured: 18 packages / 98 MiB with
#                          --no-autoremove, 119 packages / 419 MiB without,
#                          the latter reaching mesa-dri-drivers and llvm-libs.
#                          `rpm -q --whatrequires glycin-loaders` says "no
#                          package requires" it, which is true and useless --
#                          the dependency runs through glycin-libs.
#   gtk2 (13.0 MiB)        lxpolkit links libgtk-x11-2.0.so.0, and lxpolkit is
#                          this session's polkit agent (10-packages.sh:104).
#                          Removing gtk2 kills every authentication dialog.
#   google-noto-color-emoji-fonts (4.8 MiB)
#                          The ONLY colour emoji font on the system. Nix ships
#                          898 Noto files but no colour emoji, so `fc-match
#                          emoji` resolves to /usr/share/fonts/... here. This
#                          cannot move to Nix today.
#   cracklib-dicts (9.4 MiB)
#                          libpwquality is installed and these are its
#                          dictionaries. Not worth risking password changes.
#   gstreamer1-plugins-base (7.5 MiB)
#                          No requirer, but GStreamer plugins are discovered
#                          by dlopen, so a reverse-dependency check cannot
#                          prove it is unused. Left alone deliberately.
#   git-core (27.7 MiB)    Nix provides git, but `ujust install-nix` and
#                          install-dotfiles both `git clone` BEFORE Nix
#                          exists. Removing it breaks first-boot bootstrap.
#   zsh (8.3 MiB)          The login shell in /etc/passwd. Pointing that at a
#                          Nix store path breaks login when the path changes.
dnf5 remove -y \
  toolbox \
  nvme-cli \
  jetbrains-mono-fonts

# ---------------------------------------------------------------------------
# 6. Base packages with no requirer and no job on this machine -- 7.8 MiB.
#
# From a full 765-package audit of the booted image. It found 139 leaf
# packages worth 349 MiB and concluded only ~41 MiB of it is genuinely
# removable, because "nothing requires it" is a statement about the rpm graph
# and not about whether the system boots: sudo, dbus-broker, systemd-pam,
# shim-x64 and btrfs-progs are all leaves too.
#
#   sos      (4.6 MiB)  Red Hat's support-case collector. It gathers diagnostics
#                       into a tarball for a support ticket that will not be
#                       filed. Nothing requires it and nothing runs it.
#   chunkah  (3.2 MiB)  Container-layer optimiser. It belongs in CI, where the
#                       rechunk step runs, not on a booted laptop -- and the
#                       rechunk runs rpm-ostree in a container anyway.
#
# Dry-run first, as the header says to: this one removes exactly these two and
# nothing else (`dnf5 remove --assumeno sos chunkah` -> 2 packages, 8 MiB).
dnf5 remove -y \
  sos \
  chunkah

# ---------------------------------------------------------------------------
# Guard. A removal that cascaded into something load-bearing fails the build
# here rather than at first boot. iwlwifi-mvm-firmware and NetworkManager-wifi
# are on this list because a missing WiFi capability has already cost one
# failed boot and a rollback: firmware being present is not the same as the
# feature working.
required=(
  kernel-core kernel-modules systemd bootc podman
  NetworkManager NetworkManager-wifi wireless-regdb
  iwlwifi-mvm-firmware iwlwifi-mld-firmware iwlbluetooth-firmware
  linux-firmware intel-gpu-firmware
  greetd kmscon util-linux glibc-langpack-en
  pipewire pipewire-libs wireplumber bluez upower
  mesa-dri-drivers xorg-x11-server-Xwayland
  lxpolkit gtk2 gtk3 gdk-pixbuf2 glycin-libs
  google-noto-color-emoji-fonts adwaita-mono-fonts
  git-core zsh just podman libpwquality
  fprintd fprintd-pam plymouth plymouth-system-theme dracut btrfs-progs
)
missing=()
for pkg in "${required[@]}"; do
  rpm -q "$pkg" >/dev/null 2>&1 || missing+=("$pkg")
done
if (( ${#missing[@]} )); then
  echo "44-strip-base.sh: removal cascaded into required packages:" >&2
  printf '  %s\n' "${missing[@]}" >&2
  exit 1
fi

# tuigreet is not an RPM in this image: 0.11.2 is built patched from source in
# the Containerfile's tuigreet-build stage and copied to /usr/bin/tuigreet.
if [[ ! -x /usr/bin/tuigreet ]]; then
  echo "44-strip-base.sh: /usr/bin/tuigreet is missing or not executable" >&2
  exit 1
fi

after=$(rpm -qa --qf '%{SIZE}\n' | awk '{s+=$1} END {print s+0}')
after_n=$(rpm -qa | wc -l)
echo "strip-base: $(( before / 1048576 )) MiB / ${before_n} pkgs -> $(( after / 1048576 )) MiB / ${after_n} pkgs"
