#!/usr/bin/env bash
# The hardware database in /usr, so udev does not wait for it to be rebuilt.
#
# systemd-udev's scriptlet compiles hwdb.d into /etc/udev/hwdb.bin, which
# ostree ships as /usr/etc/udev/hwdb.bin and every deployment gets as
# /etc/udev/hwdb.bin. systemd-hwdb-update.service runs when
#   ConditionNeedsUpdate=/etc            (first boot of every deployment)
# and any of
#   ConditionPathExists=|!/usr/lib/udev/hwdb.bin
#   ConditionPathExists=|/etc/udev/hwdb.bin
#   ConditionDirectoryNotEmpty=|/etc/udev/hwdb.d/
# The image had no /usr copy and an /etc copy, so it rebuilt the 13 MiB
# database on the first boot after every update, and systemd-udevd is ordered
# after it: 0.82 s before any disk could be mounted (.claude/BOOT.md §3.6).
#
# Compiled into /usr instead, and the /etc copy removed, none of the three
# holds. Runs after every stage that installs packages (one could add hwdb.d
# files) and before 50-initramfs.sh. The output is byte-identical between
# builds (checked 2026-12-19), so it does not undo 48-reproducible.sh.
#
# A machine that already has a locally rebuilt /etc/udev/hwdb.bin keeps it
# through ostree's /etc merge, and udev prefers it to the /usr one: delete it
# once by hand (`sudo rm /etc/udev/hwdb.bin`).
set -xeuo pipefail

# --strict: fail the build on a hwdb.d parse error instead of shipping a
# database with entries silently missing.
systemd-hwdb update --usr --strict
rm -f /etc/udev/hwdb.bin

[[ -s /usr/lib/udev/hwdb.bin ]] || { echo "47-hwdb.sh: /usr/lib/udev/hwdb.bin was not written" >&2; exit 1; }
[[ ! -e /etc/udev/hwdb.bin ]] || { echo "47-hwdb.sh: /etc/udev/hwdb.bin is still there" >&2; exit 1; }
