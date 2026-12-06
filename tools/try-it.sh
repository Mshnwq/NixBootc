#!/usr/bin/env bash
#
# "Does this actually work?" in one command -- run the cheap checks, build the
# image, and boot it in a VM, before pushing anything.
#
#   ./tools/try-it.sh           checks, then build + boot a VM   (the usual one)
#   ./tools/try-it.sh --fast    checks, then a rootless build only, no VM
#   ./tools/try-it.sh --reuse   skip the build, boot what is already in root storage
#   ./tools/try-it.sh --iso     installer ISO instead of a directly bootable qcow2
#
# WHY THE DEFAULT DOES NOT CALL build-os FIRST. build-vm.sh builds with `sudo
# podman` on purpose: bootc-image-builder runs as root, and root podman has its
# own image store. Running build-os first would build the same image a second
# time in the rootless store -- correct, but it pays for the base layer twice
# and proves nothing the root build is not about to prove anyway. `--fast` is
# the inverse: rootless build, no VM, for when the question is only "does the
# image build".
#
# Tiers, and what each one actually catches, are in README.md under
# "Verifying before you push". This script is the chain, not a replacement for
# running a single tier when that is all you need.
set -euo pipefail

cd "${DEVENV_ROOT:-$(git rev-parse --show-toplevel 2>/dev/null || echo .)}"

MODE=vm
VM_TYPE=qcow2
while [[ $# -gt 0 ]]; do
  case "$1" in
  --fast) MODE=fast; shift ;;
  --reuse) MODE=reuse; shift ;;
  --iso) VM_TYPE=iso; shift ;;
  -h | --help)
    sed -n '2,21p' "$0"
    exit 0
    ;;
  *)
    echo "unknown argument: $1" >&2
    exit 2
    ;;
  esac
done

step=0
started=$SECONDS
step() {
  step=$((step + 1))
  printf '\n\033[1m==> [%d] %s\033[0m\n' "$step" "$1"
}
elapsed() { printf '%dm%02ds' $(((SECONDS - started) / 60)) $(((SECONDS - started) % 60)); }

trap 'printf "\n\033[31mtry-it: failed after %s at step %d\033[0m\n" "$(elapsed)" "$step" >&2' ERR

# Disk, before an hour of work discovers there is none. BIB writes the disk
# image AND a copy of the container into root storage, so the figure is not
# just the size of output/.
if [[ $MODE != fast ]]; then
  avail_gib=$(( $(df --output=avail -k . | tail -1) / 1048576 ))
  if (( avail_gib < 15 )); then
    echo "try-it: only ${avail_gib} GiB free here; a VM build wants ~15 GiB" >&2
    echo "try-it: free some space, or use --fast to skip the VM" >&2
    exit 1
  fi
fi

step "Preflight -- shell, layout, configs, workflow YAML (instant, offline)"
./tools/preflight.sh

case "$MODE" in
fast)
  step "Build the image, rootless (podman reuses the base after the first run)"
  if ! command -v build-os >/dev/null; then
    echo "try-it: build-os not on PATH -- run this inside the devenv shell" >&2
    exit 127
  fi
  build-os
  printf '\n\033[32mtry-it: image builds. %s elapsed.\033[0m\n' "$(elapsed)"
  echo "Next: ./tools/try-it.sh   (to boot it in a VM as well)"
  ;;
reuse)
  step "Boot the image already in root storage (no rebuild)"
  ./tools/build-vm.sh --type "$VM_TYPE" --no-build --run
  printf '\n\033[32mtry-it: VM launched from the existing image. %s elapsed.\033[0m\n' "$(elapsed)"
  ;;
vm)
  step "Build the image and turn it into a bootable ${VM_TYPE} (root podman + BIB)"
  ./tools/build-vm.sh --type "$VM_TYPE" --run
  printf '\n\033[32mtry-it: VM launched. %s elapsed.\033[0m\n' "$(elapsed)"
  cat <<'NEXT'

In the VM, the things worth checking by hand:

  systemctl --failed                 nothing should be listed
  systemctl is-active greetd         the greeter came up
  journalctl -p err -b --no-pager    errors this boot
  rpm -qa | wc -l                    package count matches what you expect

The committed disk_config/disk.toml deliberately carries no credentials, so a
graphical greeter has no account to log into. Point OS_DISK_CONFIG at a local
config with a user if you need to get past it -- and keep that file out of the
repo.
NEXT
  ;;
esac
