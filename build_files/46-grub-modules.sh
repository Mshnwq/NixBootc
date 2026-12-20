#!/usr/bin/env bash
# The GRUB modules `background_image` needs: Fedora's signed grubx64.efi has
# gfxterm, gfxmenu, png and jpeg built in, but not gfxterm_background (and what
# it loads). With Secure Boot off GRUB loads them from $prefix/x86_64-efi on
# /boot, where grub-wallpaper (/usr/libexec/mshnwq-os/grub-wallpaper) copies them.
#
# They have to come from the build of GRUB this image installs, so the package
# is fetched at that exact version, and only these files are taken out of it:
# the package itself (all of GRUB's modules, ~8 MB) stays out of the image.
# grub-wallpaper copies them to /boot only while GRUB_VERSION is the version of
# the GRUB bootupd puts on the ESP.
#
# If the repositories no longer have that version (the base image is behind
# them) this warns and leaves the image without modules: GRUB then has its
# menu but no wallpaper behind it, until the next build.
set -euo pipefail

mods=(gfxterm_background video_colors extcmd bufio bitmap_scale)   # = MODULES in grub-wallpaper
out=/usr/share/mshnwq-os/grub/modules

evr="$(rpm -q --qf '%{EPOCH}:%{VERSION}-%{RELEASE}' grub2-efi-x64)"
nvr="${evr#*:}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

if ! command -v rpm2cpio >/dev/null || ! command -v cpio >/dev/null; then
  echo "::warning::46-grub-modules.sh: no rpm2cpio or cpio, the image has no GRUB wallpaper modules"
  exit 0
fi
if ! dnf5 download --destdir "$tmp" "grub2-efi-x64-modules-${nvr}"; then
  echo "::warning::46-grub-modules.sh: grub2-efi-x64-modules-${nvr} is not in the repositories, the image has no GRUB wallpaper modules"
  exit 0
fi

cd "$tmp"
members=()
for m in "${mods[@]}"; do members+=("./usr/lib/grub/x86_64-efi/$m.mod"); done
rpm2cpio ./grub2-efi-x64-modules-*.rpm | cpio --quiet -idm "${members[@]}"
mkdir -p "$out"
for m in "${mods[@]}"; do
  # An ELF file, as GRUB's loader wants.
  [[ "$(head -c 4 "usr/lib/grub/x86_64-efi/$m.mod" | od -An -c | tr -d ' ')" == '177ELF' ]] || {
    echo "46-grub-modules.sh: $m.mod is not an ELF file" >&2
    exit 1
  }
  install -Dm0644 "usr/lib/grub/x86_64-efi/$m.mod" "$out/$m.mod"
done
printf '%s\n' "$evr" > "$out/GRUB_VERSION"
ls -l "$out"
