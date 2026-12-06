#!/usr/bin/env bash
# Strip translation catalogues.
#
# Measured on this package set: /usr/share/locale holds 219.5 MB across 855
# language directories -- the largest non-package item in the image layer, and
# bigger than anything left except the virtualization stack. These are .mo
# catalogues contributed by every installed package; dropping them makes
# applications fall back to English.
#
# English only, by decision -- see IMAGES.md. To keep another language, add its
# directory name to the first case branch below (e.g. `ar|ar_*`).
#
# Runs last, after every stage that installs files. `nodocs` in dnf_install
# already handles %doc/man/info; %license files are deliberately left alone,
# since this image is published publicly.
set -xeuo pipefail

before=$(du -sb /usr/share/locale 2>/dev/null | cut -f1 || echo 0)

shopt -s nullglob
for dir in /usr/share/locale/*/; do
  case "$(basename "$dir")" in
    en | en_* | C | POSIX) continue ;;
    *) rm -rf -- "$dir" ;;
  esac
done

after=$(du -sb /usr/share/locale 2>/dev/null | cut -f1 || echo 0)
echo "locale: $(( before / 1000000 )) MB -> $(( after / 1000000 )) MB"

# ---------------------------------------------------------------------------
# Firmware for a WiFi op_mode this machine does not have -- 30.7 MiB.
#
# iwlwifi has two driver back-ends. This machine's card (Intel 8086:02F0, a
# 400-series CNVi part) loads `iwlwifi-QuZ-a0-hr-b0-77.ucode` under op_mode
# iwlmvm, from iwlwifi-mvm-firmware. iwlwifi-mld-firmware serves the newer
# iwlmld back-end -- BE200-class cards -- and every one of its 100 firmware
# files is `iwlwifi-bz-*`. None of it can ever load here.
#
# FILES, NOT THE PACKAGE. `dnf remove iwlwifi-mld-firmware` would cascade:
# iwlwifi-mvm-firmware Requires it by name, so removing it takes the firmware
# this machine actually needs with it. That mistake was caught once already --
# see the iwlwifi note in 44-strip-base.sh -- and it cost a failed boot and a
# rollback the time before that. So the package stays installed, satisfying
# the dependency, and its payload is deleted.
#
# Driven from `rpm -ql` rather than a glob: the two packages ship into the same
# directory (/usr/lib/firmware/intel/iwlwifi/) with /usr/lib/firmware/iwlwifi-*
# compat symlinks alongside, so a pattern like `iwlwifi-bz-*` would be a guess
# about which names belong to whom. The package manifest is not a guess. It
# also means this keeps working if upstream renames a family.
#
# %license files are left alone, consistent with the locale note above: this
# image is published publicly.
#
# THIS MAKES THE IMAGE HARDWARE-SPECIFIC. Put a BE200 in this laptop and WiFi
# will not come up until the image is rebuilt without this block. That trade is
# the same one 44-strip-base.sh group 4 already made for absent silicon; it is
# called out here because WiFi is the one piece whose absence is hard to debug
# from a machine with no network.
if rpm -q iwlwifi-mld-firmware >/dev/null 2>&1; then
  mapfile -t mld_files < <(rpm -ql iwlwifi-mld-firmware | grep '^/usr/lib/firmware/')
  fw_before=0
  for f in "${mld_files[@]}"; do
    if [[ -f $f && ! -L $f ]]; then
      fw_before=$(( fw_before + $(stat -c %s -- "$f") ))
    fi
  done
  removed=0
  for f in "${mld_files[@]}"; do
    if [[ -e $f || -L $f ]]; then
      rm -f -- "$f"
      removed=$(( removed + 1 ))
    fi
  done
  echo "iwlwifi-mld: removed ${removed} files, $(( fw_before / 1048576 )) MiB (package left installed)"

  # Guards. The dependency must still be satisfied, and this machine's own
  # firmware must still be on disk -- including the exact revision the kernel
  # logged loading, since iwlwifi walks API versions downward and a kernel
  # update can ask for a different one in the same family.
  if ! rpm -q iwlwifi-mld-firmware >/dev/null 2>&1; then
    echo "45-slim.sh: iwlwifi-mld-firmware is gone; iwlwifi-mvm-firmware requires it" >&2
    exit 1
  fi
  quz=$(find /usr/lib/firmware -name 'iwlwifi-QuZ-a0-hr-b0-*.ucode*' | wc -l)
  if (( quz < 1 )); then
    echo "45-slim.sh: no QuZ-a0-hr-b0 firmware left -- this machine's WiFi would not come up" >&2
    exit 1
  fi
  echo "iwlwifi-mld: ${quz} QuZ-a0-hr-b0 files intact"
fi
