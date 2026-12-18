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
modules="$(lsinitrd --mod "$img")"
files="$(lsinitrd "$img")"
accounts="$(lsinitrd -f etc/group "$img" | cut -d: -f1; lsinitrd -f etc/passwd "$img" | cut -d: -f1)"
fail() { echo "50-initramfs.sh: $*" >&2; exit 1; }

if ! cmp -s /etc/group /tmp/group.orig || ! cmp -s /etc/passwd /tmp/passwd.orig; then
  fail "/etc/group or /etc/passwd was not restored after dracut"
fi

# Every group and user the base's initramfs had must still be there, except
# the NFS client's, which went with the nfs module (61-slim.conf). That module
# was also what put `nobody` in; systemd synthesizes it anyway.
expected_gone_accounts=(rpc rpcuser nfsnobody nobody)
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
#         left out by dracut.conf.d/61-slim.conf, which gives the reasons.
expected_gone=(nvmf nfs lunmask lvm mdraid nvdimm walinuxagent)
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
grep -qE '/i915\.ko' <<<"$files" || fail "i915 is missing"
if grep -E '/(nouveau|nova_core|nova-core)\.ko' <<<"$files"; then
  fail "nouveau/nova got into the initramfs; it freezes suspend on this laptop"
fi

# The theme must be ours, not the fedora-logos one.
cmp /ctx/system_files/usr/share/plymouth/themes/spinner/watermark.png \
  <(lsinitrd -f usr/share/plymouth/themes/spinner/watermark.png "$img") ||
  fail "the watermark in the initramfs is not the one in system_files"

echo "initramfs: $(( before / 1048576 )) MiB -> $(( $(stat -c %s "$img") / 1048576 )) MiB"
