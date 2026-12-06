#!/usr/bin/env bash
# Orchestrator: runs every numbered stage in order.
# Each stage is standalone and can be run by hand inside a debug container.
set -xeuo pipefail

SCRIPT_DIR="$(dirname "$(readlink -f "$0")")"

echo "Building on Fedora $(rpm -E %fedora)"

for stage in "${SCRIPT_DIR}"/[0-9][0-9]-*.sh; do
  echo "::group::=== $(basename "$stage") ==="
  "$stage"
  echo "::endgroup::"
done
