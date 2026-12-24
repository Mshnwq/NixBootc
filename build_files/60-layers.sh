#!/usr/bin/env bash
# Which files get a layer of their own when CI rechunks the image.
#
# rpm-ostree packs every file no RPM owns into one layer: 61 MiB compressed, of
# which the initramfs is 31. Any change to a config file or script in this repo
# changed that layer, so a one-line edit made every machine download all of it.
# A `user.component` xattr on a file, or on a directory for everything in it,
# moves it to the layer of that name; see "Assigning files to specific layers" in
# rpm-ostree's docs/build-chunked-oci.md. Runs last, on the final files.
#
# It has no effect on the initramfs, which rpm-ostree handles itself. That one
# stays in the old layer, and what changes more often is moved out.
#
# The rechunk step's --max-layers counts these layers: change it there when
# adding or removing one.
set -xeuo pipefail

component() {
  local name="$1" f
  shift
  for f in "$@"; do
    # A file that moved, or was never installed.
    [[ -e $f ]] || { echo "60-layers.sh: no $f" >&2; exit 1; }
    setfattr -n user.component -v "$name" "$f"
  done
}

# What a commit to this repo changes: all of /etc, where the build stages put
# their unit and generator links (a symlink cannot carry the xattr itself), and
# every file that system_files/ installs elsewhere.
mapfile -t files < <(cd /ctx/system_files && find . -path ./etc -prune -o -type f -printf '/%P\n' | sort)
(( ${#files[@]} > 0 ))
component mshnwq-config /etc /usr/share/mshnwq-os/ca-trust-sources.sha256 "${files[@]}"

# A new base image (its rpmdb copy, hwdb: 12 + 3 MiB) and, weekly at most, a new
# greeter build (2 MiB).
component mshnwq-generated \
  /usr/lib/sysimage/rpm-ostree-base-db \
  /usr/lib/udev/hwdb.bin \
  /usr/bin/tuigreet
