#!/usr/bin/env bash
# Generate the aggregate justfile that `ujust` reads.
#
# ublue's bases ship this; fedora-bootc does not. Runs after 20-system-files.sh
# has installed the tree, so it picks up every *.just that landed in
# /usr/share/ublue-os/just/ rather than hardcoding a list.
set -xeuo pipefail

JUST_DIR=/usr/share/ublue-os/just
OUT=/usr/share/ublue-os/justfile

shopt -s nullglob
files=("$JUST_DIR"/*.just)
if [[ ${#files[@]} -eq 0 ]]; then
  echo "25-ujust.sh: no .just files found in $JUST_DIR" >&2
  exit 1
fi

: >"$OUT"
for f in "${files[@]}"; do
  printf "import '%s'\n" "$f" >>"$OUT"
done

# Parse the recipes now, so a broken justfile fails the build instead of
# failing the first time a user runs ujust on real hardware.
just --justfile "$OUT" --working-directory / --summary >/dev/null
echo "ujust: aggregated ${#files[@]} just file(s)"
