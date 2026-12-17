#!/usr/bin/env bash
#
# Boot the qcow2 that build-vm.sh made, on plain qemu from nixpkgs. No libvirt:
# `build-vm.sh --run` needs virt-install, which this laptop does not have.
#
#   OS_DISK_CONFIG=disk_config/disk-vm.toml ./tools/build-vm.sh
#   ./tools/run-vm.sh [extra qemu arguments]
#
# The greeter opens in a window. This terminal is the VM's serial console: log
# in here too, so there is a way in when the greeter is broken. Ctrl-A X quits.
#
# A read-only FAT drive carries a palette, a wallpaper and setup.sh. In the VM:
#   sudo mount /dev/vdb1 /mnt && sudo bash /mnt/setup.sh
set -euo pipefail

cd "${DEVENV_ROOT:-$(git rev-parse --show-toplevel 2>/dev/null || echo .)}"

disk=output/qcow2/disk.qcow2
vars=output/OVMF_VARS.fd
share=output/vm-share
[[ -f $disk ]] || { echo "no $disk -- run tools/build-vm.sh first" >&2; exit 1; }

echo "==> fetching qemu and OVMF from nixpkgs (about 40 MiB the first time)"
qemu=$(nix build --no-link --print-out-paths 'nixpkgs#qemu_kvm^out')
ovmf=$(nix build --no-link --print-out-paths 'nixpkgs#OVMF.fd^fd')/FV
[[ -f $vars ]] || install -m 600 "$ovmf/OVMF_VARS.fd" "$vars"

rm -rf "$share"
mkdir -p "$share"
# The current pywal palette when there is a valid one, else a fixed one.
if ! { [[ $(grep -cE '^#[0-9a-fA-F]{6}$' ~/.cache/wal/colors 2>/dev/null) == 16 ]] &&
  cp ~/.cache/wal/colors "$share/colors"; }; then
  printf '#%s\n' 101418 c05050 50a070 c0a050 5080c0 a060b0 50a0b0 d0d4d8 \
    606468 e07070 70c090 e0c070 70a0e0 c080d0 70c0d0 f0f4f8 >"$share/colors"
fi
# 480x270 binary PPM: a dim gradient, enough to see that a wallpaper is drawn.
LC_ALL=C awk 'BEGIN {
  printf "P6\n480 270\n255\n"
  for (y = 0; y < 270; y++) for (x = 0; x < 480; x++)
    printf "%c%c%c", 1 + x / 6, 1 + y / 4, 60
}' >"$share/wall.ppm"

cat >"$share/setup.sh" <<'GUEST'
#!/usr/bin/env bash
# Runs in the VM as root: install the palette, add a compositor, themed greeter.
set -eu
here=$(dirname "$0")
install -d -o mshnwq -g mshnwq /var/lib/greetd-pywal
install -m 0644 -o mshnwq -g mshnwq "$here/colors" "$here/wall.ppm" /var/lib/greetd-pywal/
# Hyprland comes from Nix and is not in the image. sway takes the display the
# same way, so it shows whether kmscon let go. Gone again after a reboot.
if ! command -v sway >/dev/null; then
  bootc usr-overlay || true
  dnf5 install -y --setopt=install_weak_deps=False sway foot ||
    echo "setup: sway did not install, so the session test is not possible" >&2
fi
rm -f /run/greetd-pywal/kmscon-failed
systemctl restart greetd
echo "setup: done, look at the VM window"
GUEST

# Nix's qemu must not load libraries from the nixGL session environment.
exec env -u LD_LIBRARY_PATH -u LIBGL_DRIVERS_PATH "$qemu/bin/qemu-system-x86_64" \
  -name nixbootc-test \
  -machine q35,accel=kvm -cpu host -smp 2 -m "${OS_VM_MEMORY:-3072}" \
  -drive "if=pflash,format=raw,unit=0,readonly=on,file=$ovmf/OVMF_CODE.fd" \
  -drive "if=pflash,format=raw,unit=1,file=$vars" \
  -drive "if=none,id=disk0,format=qcow2,file=$disk,discard=unmap" \
  -device virtio-blk-pci,drive=disk0,bootindex=0 \
  -drive "if=none,id=share,format=raw,readonly=on,file=fat:$share" \
  -device virtio-blk-pci,drive=share \
  -device virtio-vga -display gtk,zoom-to-fit=off \
  -device qemu-xhci -device usb-tablet \
  -netdev user,id=net0 -device virtio-net-pci,netdev=net0 \
  -device virtio-rng-pci \
  -serial mon:stdio \
  "$@"
