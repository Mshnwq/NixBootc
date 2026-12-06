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

# ---------------------------------------------------------------------------
# Firmware for Intel WiFi cards this machine does not have -- 59.6 MiB.
#
# The companion to the iwlwifi-mld block above, and a narrower cut. That one
# deleted a package whose every file was for another driver back-end. This one
# deletes most of the package the card DOES use: iwlwifi-mvm-firmware is
# 62.7 MiB covering every iwlmvm-era Intel card, of which this machine's family
# is 14 files and 3.0 MiB.
#
#   $ dmesg | grep 'loaded firmware'
#   iwlwifi 0000:00:14.3: loaded firmware version 77.3cda2a2c.0 \
#       QuZ-a0-hr-b0-77.ucode op_mode iwlmvm
#
# KEEP THE WHOLE FAMILY, not just -77. iwlwifi asks for the highest API
# revision its driver supports and walks downward until a file answers, so a
# kernel update can request -78 or fall back to -73. All seven revisions are
# 3.0 MiB together; keeping one to save 2.5 MiB would be a bad trade against
# a kernel bump taking WiFi out.
#
# Checked before writing: every non-.ucode file in this package is a .pnvm for
# another family (bz, gl, ma, so, ty), so there is no shared or generic blob
# that the QuZ path needs. The match is on basename, which covers both the real
# files in /usr/lib/firmware/intel/iwlwifi/ and the compat symlinks beside them.
if rpm -q iwlwifi-mvm-firmware >/dev/null 2>&1; then
  mapfile -t mvm_drop < <(rpm -ql iwlwifi-mvm-firmware |
    grep '^/usr/lib/firmware/' | grep -v 'QuZ-a0-hr-b0')
  mvm_before=0
  for f in "${mvm_drop[@]}"; do
    if [[ -f $f && ! -L $f ]]; then
      mvm_before=$(( mvm_before + $(stat -c %s -- "$f") ))
    fi
  done
  mvm_removed=0
  for f in "${mvm_drop[@]}"; do
    if [[ -e $f || -L $f ]]; then
      rm -f -- "$f"
      mvm_removed=$(( mvm_removed + 1 ))
    fi
  done
  echo "iwlwifi-mvm: removed ${mvm_removed} files, $(( mvm_before / 1048576 )) MiB (package left installed)"

  # Guards, tighter than the mld block's because this package is load-bearing:
  # the exact revision the kernel logs must survive, and so must the family.
  if ! rpm -q iwlwifi-mvm-firmware >/dev/null 2>&1; then
    echo "45-slim.sh: iwlwifi-mvm-firmware is gone -- this machine has no WiFi firmware" >&2
    exit 1
  fi
  if [[ ! -e /usr/lib/firmware/intel/iwlwifi/iwlwifi-QuZ-a0-hr-b0-77.ucode.xz ]]; then
    echo "45-slim.sh: the revision this machine loads (QuZ-a0-hr-b0-77) was deleted" >&2
    exit 1
  fi
  quz_left=$(find /usr/lib/firmware -name 'iwlwifi-QuZ-a0-hr-b0-*' | wc -l)
  if (( quz_left < 7 )); then
    echo "45-slim.sh: only ${quz_left} QuZ-a0-hr-b0 files left, expected 14 (7 files + 7 symlinks)" >&2
    exit 1
  fi
  echo "iwlwifi-mvm: ${quz_left} QuZ-a0-hr-b0 paths intact, including -77"
fi
