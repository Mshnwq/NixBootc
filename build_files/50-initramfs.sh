#!/usr/bin/env bash
# Rebuild the initramfs, so the boot splash starts before the root is mounted.
#
# Runs last: it copies in firmware, modprobe.d and the plymouth theme, so every
# stage that adds or removes those has to be done. The settings are the base's
# own (/usr/lib/dracut/dracut.conf.d) plus our 60-splash.conf.
set -xeuo pipefail

# Exactly one kernel, or it is not clear which one boots.
mapfile -t kernels < <(find /usr/lib/modules -mindepth 2 -maxdepth 2 -name vmlinuz -printf '%h\n')
if (( ${#kernels[@]} != 1 )); then
  echo "50-initramfs.sh: expected one kernel, found ${#kernels[@]}" >&2
  exit 1
fi
kver="$(basename "${kernels[0]}")"
img="/usr/lib/modules/${kver}/initramfs.img"

# i915 stored uncompressed. The kernel decompresses .ko.xz modules itself
# (/sys/module/compression: xz), single-threaded, inside the load the boot
# waits for: ~0.15 s of CPU for i915 (12.6 MB unpacked; timed with xe, the
# same size, on the laptop, 2026-12-20). Unpacked here, before dracut copies
# it. The base image hard-links identical files (ostree), and `xz -d` refuses
# a file with more than one link, so write a new file and drop this link.
i915_ko="$(modinfo -k "$kver" -n i915)"
if [[ $i915_ko == *.ko.xz ]]; then
  xz -dc "$i915_ko" > "${i915_ko%.xz}"
  chmod 0644 "${i915_ko%.xz}"
  rm -f "$i915_ko"
  depmod -a "$kver"
fi
if [[ "$(modinfo -k "$kver" -n i915)" != *.ko ]]; then
  echo "50-initramfs.sh: i915 is still compressed: $(modinfo -k "$kver" -n i915)" >&2
  exit 1
fi
# And without its ftrace record list: ftrace checked each of i915's 6895
# records against all 24045 of its symbols at load, ~0.9 s of CPU. The module
# ends up unsigned (it still loads: signatures are not enforced here, but
# Secure Boot would refuse it). See build_files/elf-mcount.py.
python3 -I /ctx/build_files/elf-mcount.py strip "$(modinfo -k "$kver" -n i915)"

before=$(stat -c %s "$img")
modules_before="$(lsinitrd --mod "$img")"
accounts_before="$(lsinitrd -f etc/group "$img" | cut -d: -f1; lsinitrd -f etc/passwd "$img" | cut -d: -f1)"

# dracut copies the accounts the initrd needs by reading /etc/group and
# /etc/passwd. In this image most system accounts live in /usr/lib/group and
# /usr/lib/passwd (nss-altfiles), which dracut does not read. Without this the
# initramfs lost disk, lp, tty, video, render and others, and udev and tmpfiles
# in the initrd logged "Failed to resolve group" (found in a test VM,
# 2026-12-18). Show dracut the full lists while it runs, then put /etc back
# exactly as it was.
cp -a /etc/group /tmp/group.orig
cp -a /etc/passwd /tmp/passwd.orig
restore_accounts() { cp -a /tmp/group.orig /etc/group; cp -a /tmp/passwd.orig /etc/passwd; }
trap restore_accounts EXIT
awk -F: 'NR == FNR { seen[$1] = 1; next } !seen[$1]' /tmp/group.orig /usr/lib/group >> /etc/group
awk -F: 'NR == FNR { seen[$1] = 1; next } !seen[$1]' /tmp/passwd.orig /usr/lib/passwd >> /etc/passwd

# --kver is required: dracut would otherwise ask for the build host's kernel.
dracut --force --no-hostonly --reproducible --kver "$kver" "$img"
chmod 0600 "$img"

restore_accounts
trap - EXIT

# Guard. A broken initramfs is an unbootable image, so fail here instead.
# Unpacked once and read from disk: five lsinitrd calls each decompressed the
# whole image again (about 4s against 1s). modules.txt is the list that
# `lsinitrd --mod` prints, and every path of the main archive is in `files`.
# The early (microcode) archive is not unpacked; nothing below looks in it.
unpacked="$(mktemp -d /tmp/initramfs.XXXXXX)"
(cd "$unpacked" && lsinitrd --unpack "$img")
modules="$(cat "$unpacked/usr/lib/dracut/modules.txt")"
files="$(cd "$unpacked" && find . -mindepth 1 | sed 's|^\./||')"
accounts="$(cut -d: -f1 "$unpacked/etc/group"; cut -d: -f1 "$unpacked/etc/passwd")"
fail() { echo "50-initramfs.sh: $*" >&2; exit 1; }
[[ -n $modules && -n $files && -n $accounts ]] || fail "could not read the unpacked initramfs"

if ! cmp -s /etc/group /tmp/group.orig || ! cmp -s /etc/passwd /tmp/passwd.orig; then
  fail "/etc/group or /etc/passwd was not restored after dracut"
fi

# Every group and user the base's initramfs had must still be there, except
# the NFS client's, which went with the nfs module (61-slim.conf). That module
# was also what put `nobody` in; systemd synthesizes it anyway. `dbus` went
# with the dbus module, which only network-manager needed.
expected_gone_accounts=(rpc rpcuser nfsnobody nobody dbus)
while read -r a; do
  [[ -n $a ]] || continue
  [[ " ${expected_gone_accounts[*]} " == *" $a "* ]] && continue
  grep -qxF -- "$a" <<<"$accounts" || fail "account '$a' was in the base initramfs and is gone"
done <<<"$accounts_before"

# Nothing the base's initramfs could do may be lost, except what was removed
# on purpose:
#   nvmf  root over NVMe-over-Fabrics. dracut includes it only when `nvme` is
#         installed, and 44-strip-base.sh removes nvme-cli: no NVMe disk here.
#   nfs lunmask lvm mdraid nvdimm walinuxagent
#   clevis-pin-tang network network-manager kernel-network-modules qemu-net
#   fips fips-crypto-policies i18n hwdb
#         left out by dracut.conf.d/61-slim.conf, which gives the reasons.
#   net-lib dbus dbus-broker
#         only network-manager pulled these in.
#   openssl
#         only fips pulled it in. dm-crypt still gets the OpenSSL providers it
#         needs: the crypt module installs them itself.
expected_gone=(nvmf nfs lunmask lvm mdraid nvdimm walinuxagent
               clevis-pin-tang network network-manager kernel-network-modules qemu-net
               fips fips-crypto-policies i18n hwdb
               net-lib dbus dbus-broker openssl)
while read -r m; do
  [[ $m =~ ^[a-z0-9-]+$ ]] || continue
  [[ " ${expected_gone[*]} " == *" $m "* ]] && continue
  grep -qxF -- "$m" <<<"$modules" || fail "dracut module '$m' was in the base initramfs and is gone"
done <<<"$modules_before"

for m in ostree bootc btrfs plymouth; do
  grep -qxF "$m" <<<"$modules" || fail "dracut module '$m' is missing"
done
for f in usr/lib/udev/rules.d/64-btrfs.rules \
         usr/share/plymouth/themes/spinner/watermark.png \
         usr/share/plymouth/themes/bgrt/bgrt.plymouth; do
  grep -qF "$f" <<<"$files" || fail "$f is missing"
done
grep -qE '/i915\.ko$' <<<"$files" || fail "i915 is missing, or compressed again"
python3 -I /ctx/build_files/elf-mcount.py check "$unpacked/$(grep -E '/i915\.ko$' <<<"$files")" ||
  fail "i915 in the initramfs still has its ftrace records or its signature"
# Keeps the disks known across the switch to the real root (62-udev-db-persist.conf).
cmp /ctx/system_files/usr/lib/udev/rules.d/70-mshnwq-db-persist.rules \
  "$unpacked/usr/lib/udev/rules.d/70-mshnwq-db-persist.rules" ||
  fail "70-mshnwq-db-persist.rules in the initramfs is not the one in system_files"

# 61-slim.conf trims kernel modules by name and filesystem list. These must
# survive it: the drivers that find and open a root disk on this laptop, in a
# QEMU guest and on a USB stick, LUKS, the laptop's I2C HID input devices, and
# the filesystems a bootc root and ostree's composefs use. ahci, virtio_blk,
# ext4, btrfs and the PS/2 keyboard are built into the Fedora kernel, so not
# listed.
for k in nvme virtio_scsi usb-storage uas dm-crypt xfs erofs overlay \
         hid-multitouch i2c-hid-acpi; do
  grep -qE "/${k}\.ko" <<<"$files" || fail "kernel module $k is missing"
done
# And the trimmed groups must really be gone, or 61-slim.conf stopped matching.
if grep -E '/(lpfc|qla2xxx|mpt3sas|megaraid_sas|intel-ish-ipc|r8169|mlx5_core)\.ko' <<<"$files"; then
  fail "a driver 61-slim.conf leaves out is in the initramfs"
fi
if grep -E '^usr/bin/NetworkManager$|^usr/lib/kbd/keymaps/|^usr/lib/udev/hwdb\.bin$' <<<"$files"; then
  fail "NetworkManager, keymaps or hwdb.bin is in the initramfs; 61-slim.conf leaves them out"
fi
if grep -E '/(nouveau|nova_core|nova-core)\.ko' <<<"$files"; then
  fail "nouveau/nova got into the initramfs; it freezes suspend on this laptop"
fi

# The theme must be ours, not the fedora-logos one.
cmp /ctx/system_files/usr/share/plymouth/themes/spinner/watermark.png \
  "$unpacked/usr/share/plymouth/themes/spinner/watermark.png" ||
  fail "the watermark in the initramfs is not the one in system_files"

# plymouth must wait for i915 instead of starting on simpledrm, or the
# simpledrm -> i915 handover stalls the boot (system_files/etc/plymouth/plymouthd.conf).
cmp /ctx/system_files/etc/plymouth/plymouthd.conf \
  "$unpacked/etc/plymouth/plymouthd.conf" ||
  fail "plymouthd.conf in the initramfs is not the one in system_files"
rm -rf "$unpacked"

echo "initramfs: $(( before / 1048576 )) MiB -> $(( $(stat -c %s "$img") / 1048576 )) MiB"
