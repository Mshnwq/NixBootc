#!/usr/bin/env bash
# Make /usr/local and /opt writable at runtime, the way ostree expects.
#
# ublue's bases ship /usr/local as a symlink to ../var/usrlocal, so writes land
# in /var. Upstream fedora-bootc leaves it as a real directory under /usr,
# which is READ-ONLY on a deployed bootc system.
#
# This breaks `ujust install-nix`: the Determinate installer writes
# /usr/local/bin/determinate-nixd and fails. The failure is also confusing --
# it half-installs, writes /nix/receipt.json, bind-mounts /var/lib/nix over
# /nix (hiding the staged installer script), and leaves an empty /nix/store.
#
# Verified on a booted VM before this fix:
#   Action `provision_determinate_nixd` errored
#   Remove file `/usr/local/bin/determinate-nixd`
#
# Runs first, before anything installs into /usr/local.
set -xeuo pipefail

if [[ -L /usr/local ]]; then
  echo "/usr/local is already a symlink -> $(readlink /usr/local)"
  exit 0
fi

# fedora-bootc ships it empty; refuse rather than silently discard content.
if [[ -d /usr/local ]] && [[ -n "$(find /usr/local -mindepth 1 -type f -print -quit)" ]]; then
  echo "05-ostree-layout.sh: /usr/local has files; not replacing it blindly" >&2
  find /usr/local -mindepth 1 -type f | head >&2
  exit 1
fi

# shellcheck disable=SC2114  # intentional: replacing an empty /usr/local with
# the ostree-standard symlink, inside an image build, after the guard above
# has confirmed it contains no files.
rm -rf /usr/local
ln -s ../var/usrlocal /usr/local
echo "/usr/local -> $(readlink /usr/local)"

# Same story for /opt.
#
# ublue's bases ship /opt as a symlink to var/opt; upstream fedora-bootc leaves
# it a real directory under the read-only root. Anything already installed into
# /opt on this machine therefore became unreachable after the rebase, because
# its files live in /var/opt (shared across deployments) while /opt is an empty
# read-only directory belonging to the image.
#
# /var/opt is already created by the base's
# /usr/lib/tmpfiles.d/rpm-ostree-autovar.conf, so no tmpfiles entry is needed.
if [[ -L /opt ]]; then
  echo "/opt is already a symlink -> $(readlink /opt)"
else
  if [[ -d /opt ]] && [[ -n "$(find /opt -mindepth 1 -print -quit)" ]]; then
    echo "05-ostree-layout.sh: /opt is not empty; not replacing it blindly" >&2
    find /opt -mindepth 1 | head >&2
    exit 1
  fi
  rmdir /opt
  # Relative, resolved from /, to match what ublue and Bazzite ship.
  ln -s var/opt /opt
  echo "/opt -> $(readlink /opt)"
fi
