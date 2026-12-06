#!/usr/bin/env bash
#
# Tier 4: turn the image into something you can actually boot.
#
# Uses bootc-image-builder (BIB) to produce either a directly-bootable VM disk
# or an installer ISO.
#
#   ./tools/build-vm.sh                 qcow2 -- boots straight in a VM (default)
#   ./tools/build-vm.sh --type iso      Anaconda installer ISO
#   ./tools/build-vm.sh --run           build a qcow2 and boot it via virt-install
#   ./tools/build-vm.sh --no-build      reuse the image already in root storage
#
# Prefer qcow2 for "does it work": no install flow, no kickstart, just boot.
# Use iso when you specifically want to test installation or real hardware.
#
# Env:
#   OS_SOURCE_SUFFIX   base variant (default "" -- no NVIDIA; see note below)
#   OS_IMAGE_TAG       image to build/use (default localhost/mshnwq-os:vm)
#   OS_ROOTFS          filesystem for the disk image (default btrfs, as Bazzite)
#   OS_VM_MEMORY       MiB for --run (default 4096)
#   OS_DISK_CONFIG     BIB config to use, overriding the per-type default.
#                      Use this for a local-only config that creates a user
#                      account -- the committed disk.toml deliberately has no
#                      credentials in it, which leaves you at an SDDM greeter
#                      you cannot log into.
#   OS_BIB_PULL        pull policy for the builder image (default "missing").
#                      "missing" reuses a cached BIB; "newer" re-downloads ~1GB
#                      whenever upstream moves, which on a metered link hurts.
#
# NOTE ON STORAGE: BIB must run as root, and root podman uses a *different*
# image store than your rootless `build-os`. So this script builds with `sudo
# podman build` on purpose, keeping image and BIB in the same store. It does
# mean the VM image is a separate copy from anything `build-os` produced.
set -euo pipefail

cd "${DEVENV_ROOT:-$(git rev-parse --show-toplevel 2>/dev/null || echo .)}"

TYPE=qcow2
DO_RUN=0
DO_BUILD=1
while [[ $# -gt 0 ]]; do
  case "$1" in
    --type) TYPE="${2:?--type needs a value}"; shift 2 ;;
    --run)  DO_RUN=1; shift ;;
    --no-build) DO_BUILD=0; shift ;;
    -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

case "$TYPE" in
  qcow2|raw) CONFIG=disk_config/disk.toml ;;
  iso)       CONFIG=disk_config/iso-full.toml ;;
  *) echo "unsupported --type '$TYPE' (use qcow2, raw or iso)" >&2; exit 2 ;;
esac
CONFIG="${OS_DISK_CONFIG:-$CONFIG}"

# Only override the Containerfile's own ARG defaults when explicitly asked.
# A branch that defaults to a different base (minimal-image -> base-main) must
# not be silently rebuilt against this script's idea of the base.
build_args=()
[[ -n ${OS_SOURCE_IMAGE-}  ]] && build_args+=(--build-arg "SOURCE_IMAGE=${OS_SOURCE_IMAGE}")
[[ -n ${OS_SOURCE_SUFFIX-} ]] && build_args+=(--build-arg "SOURCE_SUFFIX=${OS_SOURCE_SUFFIX}")
[[ -n ${OS_SOURCE_TAG-}    ]] && build_args+=(--build-arg "SOURCE_TAG=${OS_SOURCE_TAG}")
: "${OS_IMAGE_TAG:=localhost/mshnwq-os:vm}"
: "${OS_ROOTFS:=btrfs}"
: "${OS_VM_MEMORY:=4096}"

BIB="${OS_BIB_IMAGE:-quay.io/centos-bootc/bootc-image-builder:latest}"
: "${OS_BIB_PULL:=missing}"

command -v podman >/dev/null || { echo "podman not found" >&2; exit 127; }
[[ -f $CONFIG ]] || { echo "missing config: $CONFIG" >&2; exit 1; }

# BIB output plus a root-store copy of the image needs real room.
avail=$(df --output=avail -BG . | tail -1 | tr -dc '0-9')
if [[ -n $avail && $avail -lt 15 ]]; then
  echo "WARNING: only ${avail}G free here. A base pull + image + ${TYPE} output"
  echo "         wants ~15G. Free some space or this will fail late."
  echo
fi

cat <<INFO
==> building a bootable ${TYPE}
    base image : ${OS_SOURCE_IMAGE-<Containerfile default>}${OS_SOURCE_SUFFIX-}${OS_SOURCE_TAG:+:$OS_SOURCE_TAG}
    image tag  : ${OS_IMAGE_TAG}
    bib config : ${CONFIG}
    rootfs     : ${OS_ROOTFS}
    output     : ./output/

    Base defaults come from the Containerfile unless you set OS_SOURCE_*.
    For VM testing prefer a non-NVIDIA base: a VM has no NVIDIA GPU, so the
    driver is ~600MB of boot risk for nothing.

INFO

if [[ $DO_BUILD -eq 1 ]]; then
  echo "==> [1/2] building image into ROOT podman storage (sudo)"
  sudo podman build "${build_args[@]+"${build_args[@]}"}" -t "$OS_IMAGE_TAG" .
else
  echo "==> [1/2] skipped (--no-build); using $OS_IMAGE_TAG from root storage"
  sudo podman image exists "$OS_IMAGE_TAG" \
    || { echo "no such image in root storage: $OS_IMAGE_TAG" >&2; exit 1; }
fi

echo
echo "==> [2/2] running bootc-image-builder"
mkdir -p output
# -it only when there is a terminal: podman refuses `-i` with no TTY on
# stdin ("the input device is not a TTY"), which makes this script unusable
# from a background shell, a CI job or any non-interactive caller.
tty_args=()
[ -t 0 ] && [ -t 1 ] && tty_args=(-it)
sudo podman run --rm "${tty_args[@]+"${tty_args[@]}"}" --privileged --pull="$OS_BIB_PULL" \
  --security-opt label=type:unconfined_t \
  -v "$PWD/output":/output \
  -v "$PWD/$CONFIG":/config.toml:ro \
  -v /var/lib/containers/storage:/var/lib/containers/storage \
  "$BIB" \
  --type "$TYPE" \
  --rootfs "$OS_ROOTFS" \
  --local \
  --config /config.toml \
  "$OS_IMAGE_TAG"

# BIB writes as root; make the artefacts usable without sudo.
sudo chown -R "$(id -u):$(id -g)" output 2>/dev/null || true

echo
echo "==> artefacts:"
find output -type f \( -name '*.qcow2' -o -name '*.iso' -o -name '*.raw' \) \
  -printf '    %p  (%s bytes)\n' 2>/dev/null || find output -type f

disk=$(find output -name '*.qcow2' -o -name '*.raw' | head -1)
iso=$(find output -name '*.iso' | head -1)

if [[ $DO_RUN -eq 1 && -n $disk ]]; then
  echo
  echo "==> booting with virt-install"
  exec sudo virt-install --name mshnwq-os-test \
    --memory "$OS_VM_MEMORY" --vcpus 4 --cpu host-passthrough \
    --import --disk "path=$PWD/$disk,format=qcow2,bus=virtio" \
    --boot uefi --graphics spice --os-variant fedora-rawhide --noautoconsole
fi

echo
if [[ -n $disk ]]; then
  cat <<NEXT
Boot it:
  sudo virt-install --name mshnwq-os-test \\
    --memory ${OS_VM_MEMORY} --vcpus 4 --cpu host-passthrough \\
    --import --disk path=$PWD/$disk,format=qcow2,bus=virtio \\
    --boot uefi --graphics spice --os-variant fedora-rawhide

Clean up afterwards:
  sudo virsh destroy mshnwq-os-test; sudo virsh undefine --nvram mshnwq-os-test
NEXT
elif [[ -n $iso ]]; then
  cat <<NEXT
Boot the installer ISO:
  sudo virt-install --name mshnwq-os-iso \\
    --memory ${OS_VM_MEMORY} --vcpus 4 --cpu host-passthrough \\
    --cdrom $PWD/$iso --disk size=30,bus=virtio \\
    --boot uefi --graphics spice --os-variant fedora-rawhide
NEXT
fi
