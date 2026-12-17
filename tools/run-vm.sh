#!/usr/bin/env bash
#
# Boot the qcow2 that build-vm.sh made, on plain qemu from nixpkgs. No libvirt:
# `build-vm.sh --run` needs virt-install, which this laptop does not have.
#
# A fresh VM of the published image, without building it here:
#   sudo podman pull ghcr.io/mshnwq/nixbootc:latest
#   OS_IMAGE_TAG=ghcr.io/mshnwq/nixbootc:latest \
#     OS_DISK_CONFIG=disk_config/disk-vm.toml ./tools/build-vm.sh --no-build
#   ./tools/run-vm.sh [extra qemu arguments]
#
# The greeter opens in a window. This terminal is the VM's serial console: log
# in here too, so there is a way in when the greeter is broken. Ctrl-A X quits.
#
# Env:
#   OS_VM_MEMORY   MiB (default 6144; evaluating home-manager needs about 4 GiB)
set -euo pipefail

cd "${DEVENV_ROOT:-$(git rev-parse --show-toplevel 2>/dev/null || echo .)}"

disk=output/qcow2/disk.qcow2
vars=output/OVMF_VARS.fd
[[ -f $disk ]] || { echo "no $disk -- run tools/build-vm.sh first" >&2; exit 1; }

echo "==> fetching qemu and OVMF from nixpkgs (about 40 MiB the first time)"
qemu=$(nix build --no-link --print-out-paths 'nixpkgs#qemu_kvm^out')
ovmf=$(nix build --no-link --print-out-paths 'nixpkgs#OVMF.fd^fd')/FV
[[ -f $vars ]] || install -m 600 "$ovmf/OVMF_VARS.fd" "$vars"

# Hyprland needs a GL device in the guest, so qemu needs the host's GL. Nix's
# qemu finds it through the nixGL variables that a Hyprland session passes on;
# from anywhere else (ssh, a VT), run this script under nixGLIntel.
exec "$qemu/bin/qemu-system-x86_64" \
  -name nixbootc-test \
  -machine q35,accel=kvm -cpu host -smp 4 -m "${OS_VM_MEMORY:-6144}" \
  -device virtio-balloon-pci,free-page-reporting=on \
  -drive "if=pflash,format=raw,unit=0,readonly=on,file=$ovmf/OVMF_CODE.fd" \
  -drive "if=pflash,format=raw,unit=1,file=$vars" \
  -drive "if=none,id=disk0,format=qcow2,file=$disk,discard=unmap,detect-zeroes=unmap" \
  -device virtio-blk-pci,drive=disk0,bootindex=0 \
  -device virtio-vga-gl -display gtk,gl=on,grab-on-hover=on,zoom-to-fit=off \
  -device qemu-xhci -device usb-tablet \
  -netdev user,id=net0 -device virtio-net-pci,netdev=net0 \
  -device virtio-rng-pci \
  -serial mon:stdio \
  "$@"
