#!/usr/bin/env bash
# Stage the Determinate Nix installer.
#
# Creating /nix at build time is the whole point: it lets `ujust install-nix`
# skip a kernel rebuild and an extra reboot on first run.
# https://gist.github.com/queeup/1666bc0a5558464817494037d612f094#with-roottransient-enabled
set -xeuo pipefail

mkdir -p /nix
curl --proto '=https' --tlsv1.2 -sSf -L \
  https://install.determinate.systems/nix \
  -o /nix/determinate-nix-installer.sh
chmod a+rx /nix/determinate-nix-installer.sh
