#!/usr/bin/env bash
# Orchestrator: runs every numbered stage in order.
# Each stage is standalone and can be run by hand inside a debug container.
set -xeuo pipefail

SCRIPT_DIR="$(dirname "$(readlink -f "$0")")"

echo "Building on Fedora $(rpm -E %fedora)"

# rpm records when each package was installed and dnf when each transaction ran,
# so two builds of the same packages had different databases, and the layers that
# hold them (25 MiB) were downloaded again on every update. Both take the time
# from this variable. The value is the newest install time in the base image: the
# same for every build on one base, and still a real date in `rpm -qa --last`.
# 48-reproducible.sh and 50-initramfs.sh unset it, see there. dnf also sorts each
# transaction by name because of it, which can change the order in which packages
# create users, and so their IDs: see waydroid in 10-packages.sh.
SOURCE_DATE_EPOCH="$(rpm -qa --qf '%{INSTALLTIME}\n' | sort -n | tail -1)"
[[ ${SOURCE_DATE_EPOCH} =~ ^[0-9]+$ ]]
export SOURCE_DATE_EPOCH

for stage in "${SCRIPT_DIR}"/[0-9][0-9]-*.sh; do
  echo "::group::=== $(basename "$stage") ==="
  "$stage"
  echo "::endgroup::"
done
