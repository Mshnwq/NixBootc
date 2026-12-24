#!/usr/bin/env bash
# Rebuild the initramfs with our dracut settings (no splash, a slimmer module set).
#
# Runs last: it copies in firmware and modprobe.d, so every
# stage that adds or removes those has to be done. The settings are the base's
# own (/usr/lib/dracut/dracut.conf.d) plus our 60-splash.conf.
set -xeuo pipefail

# Set by build.sh for rpm and dnf. dracut would stamp it into the image, which
# then changed with every new base even if nothing in it had.
unset SOURCE_DATE_EPOCH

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

# Early microcode for this laptop's CPU only. With --no-hostonly dracut puts all
# 154 Intel microcode files (17 MB, uncompressed) in the early archive, and GRUB
# reads all of it from disk on every boot. The i7-10510U is family 6, model
# 0x8e (Kaby/Whiskey/Comet Lake U), stepping 0x0c; the four 06-8e-* steppings
# are 0.5 MB. The other files are moved aside while dracut runs and put back,
# so the image's microcode_ctl files stay complete. Another Intel CPU still
# boots this image, without its early microcode update.
ucode=/usr/lib/firmware/intel-ucode
ucode_aside="$(mktemp -d /tmp/intel-ucode.XXXXXX)"
restore_ucode() { find "$ucode_aside" -mindepth 1 -maxdepth 1 -exec mv -t "$ucode" {} +; }

# The same for i915's firmware: dracut copies every file modinfo lists for
# i915, the GuC/HuC/DMC/GSC blobs of every Intel GPU generation (3.3 MB, xz,
# so their full size). This laptop's Comet Lake GPU loads only
# kbl_dmc_ver1_04.bin (GuC/HuC stay off on gen9 by default). The kbl_* files
# stay. Another Intel GPU still works with this image, without its firmware
# in the initrd (no DMC power saving until the next i915 load).
i915_fw=/usr/lib/firmware/i915
i915_aside="$(mktemp -d /tmp/i915-fw.XXXXXX)"
restore_i915_fw() { find "$i915_aside" -mindepth 1 -maxdepth 1 -exec mv -t "$i915_fw" {} +; }

# And OpenSSL's FIPS provider. The crypt module installs it with the default
# and legacy providers for dm-crypt, but it is only used when booting with
# fips=1, which this image does not: 4.8 MB that GRUB read on every boot.
fips_so=/usr/lib64/ossl-modules/fips.so
fips_aside="$(mktemp -d /tmp/fips.XXXXXX)"
restore_fips() { find "$fips_aside" -mindepth 1 -maxdepth 1 -exec mv -t "${fips_so%/*}" {} +; }
restore_all() { restore_accounts; restore_ucode; restore_i915_fw; restore_fips; }
trap restore_all EXIT
find "$ucode" -mindepth 1 -maxdepth 1 ! -name '06-8e-*' -exec mv -t "$ucode_aside" {} +
ls "$ucode"/06-8e-0c >/dev/null
find "$i915_fw" -mindepth 1 -maxdepth 1 ! -name 'kbl_*' -exec mv -t "$i915_aside" {} +
ls "$i915_fw"/kbl_dmc_ver1_04.bin* >/dev/null
mv -t "$fips_aside" "$fips_so"
awk -F: 'NR == FNR { seen[$1] = 1; next } !seen[$1]' /tmp/group.orig /usr/lib/group >> /etc/group
awk -F: 'NR == FNR { seen[$1] = 1; next } !seen[$1]' /tmp/passwd.orig /usr/lib/passwd >> /etc/passwd

# --kver is required: dracut would otherwise ask for the build host's kernel.
dracut --force --no-hostonly --reproducible --kver "$kver" "$img"
chmod 0600 "$img"

restore_all
trap - EXIT
rmdir "$ucode_aside" "$i915_aside" "$fips_aside"
[[ -f $fips_so ]] || { echo "50-initramfs.sh: $fips_so was not put back" >&2; exit 1; }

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

# Early microcode: only this CPU's family/model (see above), and it is there.
early="$(mktemp -d /tmp/initramfs-early.XXXXXX)"
(cd "$early" && lsinitrd --unpackearly "$img" >/dev/null)
ucode_bin="$early/kernel/x86/microcode/GenuineIntel.bin"
[[ -s $ucode_bin ]] || fail "the early microcode is missing"
(( $(stat -c %s "$ucode_bin") <= 1048576 )) ||
  fail "the early microcode is $(stat -c %s "$ucode_bin") bytes: all Intel CPUs' got in again"
python3 -I -c 'import sys; sys.exit(open(sys.argv[2], "rb").read() not in open(sys.argv[1], "rb").read())' \
  "$ucode_bin" "$ucode/06-8e-0c" || fail "the early microcode lacks this CPU's (06-8e-0c)"
rm -rf "$early"
(( $(find "$ucode" -mindepth 1 -maxdepth 1 | wc -l) > 100 )) ||
  fail "intel-ucode lost its files: they were not put back after dracut"
(( $(find "$i915_fw" -mindepth 1 -maxdepth 1 | wc -l) > 50 )) ||
  fail "firmware/i915 lost its files: they were not put back after dracut"
if grep -E 'firmware/i915/' <<<"$files" | grep -vE 'firmware/i915/kbl_'; then
  fail "i915 firmware of other GPUs is in the initramfs"
fi
[[ -n $modules && -n $files && -n $accounts ]] || fail "could not read the unpacked initramfs"

if ! cmp -s /etc/group /tmp/group.orig || ! cmp -s /etc/passwd /tmp/passwd.orig; then
  fail "/etc/group or /etc/passwd was not restored after dracut"
fi

# Every group and user the base's initramfs had must still be there, except
# the NFS client's, which went with the nfs module (61-slim.conf). That module
# was also what put `nobody` in; systemd synthesizes it anyway. `dbus` went
# with the dbus module, which only network-manager needed. `tss` (user and
# group) went with tpm2-tss, which owns the TPM device nodes for it.
expected_gone_accounts=(rpc rpcuser nfsnobody nobody dbus tss)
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
#         needs: the crypt module installs them itself (fips.so excepted, see
#         above).
#   tpm2-tss clevis clevis-pin-tpm2 clevis-pin-sss clevis-pin-null
#   clevis-pin-file systemd-pcrextend
#         TPM unlock and measurement, left out by 61-slim.conf.
expected_gone=(nvmf nfs lunmask lvm mdraid nvdimm walinuxagent
               clevis-pin-tang network network-manager kernel-network-modules qemu-net
               fips fips-crypto-policies i18n hwdb
               net-lib dbus dbus-broker openssl
               tpm2-tss clevis clevis-pin-tpm2 clevis-pin-sss clevis-pin-null
               clevis-pin-file systemd-pcrextend
               plymouth drm)
while read -r m; do
  [[ $m =~ ^[a-z0-9-]+$ ]] || continue
  [[ " ${expected_gone[*]} " == *" $m "* ]] && continue
  grep -qxF -- "$m" <<<"$modules" || fail "dracut module '$m' was in the base initramfs and is gone"
done <<<"$modules_before"

for m in ostree bootc btrfs; do
  grep -qxF "$m" <<<"$modules" || fail "dracut module '$m' is missing"
done
# No splash: plymouth and drm stay out (60-splash.conf).
for m in plymouth drm; do
  if grep -qxF "$m" <<<"$modules"; then
    fail "dracut module '$m' is in the initramfs; 60-splash.conf leaves it out"
  fi
done
grep -qF usr/lib/udev/rules.d/64-btrfs.rules <<<"$files" || fail "64-btrfs.rules is missing"
# i915 comes from our dracut module mshnwq-i915 (drm, which brought it with the
# splash, is left out); udev loads it from coldplug.
grep -qE '/i915\.ko$' <<<"$files" || fail "i915 is missing, or compressed again"
grep -qE 'firmware/i915/kbl_dmc_ver1_04\.bin' <<<"$files" || fail "i915's DMC firmware is missing"
python3 -I /ctx/build_files/elf-mcount.py check "$unpacked/$(grep -E '/i915\.ko$' <<<"$files")" ||
  fail "i915 in the initramfs still has its ftrace records or its signature"
if grep -qE 'modprobe\.d/mshnwq-i915-initrd\.conf|i915-early\.service' <<<"$files"; then
  fail "the old i915-early pieces are in the initramfs"
fi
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
# TPM unlock and the FIPS provider stay out (61-slim.conf, fips.so above);
# crypt and systemd-cryptsetup stay in.
if grep -E 'ossl-modules/fips\.so$|/libtss2-|/clevis-pin-tpm2$|/systemd-pcrextend$' <<<"$files"; then
  fail "the TPM unlock stack or OpenSSL's FIPS provider is in the initramfs"
fi
for m in crypt systemd-cryptsetup; do
  grep -qxF "$m" <<<"$modules" || fail "dracut module '$m' is missing"
done

# One of each group 61-slim.conf's second list drops; seeing one means that
# list stopped matching.
if grep -E '/(raid456|dm-thin-pool|mmc_core|sdhci|ufshcd-core|iTCO_wdt|nbd|libceph|mac80211|cxgb4|ums-realtek|fusb302|nls_cp1251|hid-nintendo|hid-roccat)\.ko' <<<"$files"; then
  fail "a driver 61-slim.conf's second list leaves out is in the initramfs"
fi
if grep -E '/(nouveau|nova_core|nova-core)\.ko' <<<"$files"; then
  fail "nouveau/nova got into the initramfs; it freezes suspend on this laptop"
fi
rm -rf "$unpacked"

echo "initramfs: $(( before / 1048576 )) MiB -> $(( $(stat -c %s "$img") / 1048576 )) MiB"
