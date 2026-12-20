#!/usr/bin/env bash
# systemd unit state. Runs after packages and config files are in place.
set -xeuo pipefail

# Some units exist on one base and not another -- ublue ships plymouth, and
# upstream fedora-bootc does not. `systemctl disable` on a missing unit is a
# hard error under `set -e`, which failed this build on fedora-bootc.
#
# Guard with an existence check rather than `|| true`: a blanket `|| true`
# would also swallow a genuine failure to disable a unit that IS present,
# which is exactly the kind of silent drift this repo tries to avoid.
# NOTE: `systemctl cat` is NOT a usable existence test here -- it exits 0 for
# a unit that does not exist, verified against fedora-bootc:45. Only
# list-unit-files distinguishes them: empty output means absent.
disable_if_present() {
  local unit="$1"
  if [[ -n "$(systemctl list-unit-files --no-legend "$unit" 2>/dev/null)" ]]; then
    systemctl disable "$unit"
  else
    echo "skip: ${unit} is not present on this base"
  fi
}

# Copy a vendor unit to /etc/systemd/system with exactly one line changed. A
# drop-in can add ordering but never remove it, so this is the only way to
# drop an After= or Before= entry. The copy is made from the unit in this
# image at build time, and the build fails unless that line appears exactly
# once. A systemd update that rewrites the unit is then noticed, not shadowed
# by a stale copy.
replace_unit_line() {
  local unit="$1" old="$2" new="$3"
  local src="/usr/lib/systemd/system/${unit}" dst="/etc/systemd/system/${unit}"
  if [[ "$(grep -cxF -- "$old" "$src")" != 1 ]]; then
    echo "replace_unit_line: '${old}' is not in ${src} exactly once" >&2
    exit 1
  fi
  awk -v old="$old" -v new="$new" '$0 == old { $0 = new } 1' "$src" > "$dst"
  [[ "$(diff "$src" "$dst" | grep -c '^[<>]')" == 2 ]]
}

# greetd replaces SDDM on this variant. Its unit aliases display-manager.service,
# which graphical.target pulls in at boot.
systemctl enable greetd

# Use wpa_supplicant, not iwd (backend selected in NetworkManager/conf.d).
# Unmasked but not enabled: NetworkManager starts it through D-Bus
# (fi.w1.wpa_supplicant1, SystemdService=wpa_supplicant.service) as soon as NM
# starts, as on stock Fedora. Enabled, it was in multi-user.target as
# Type=dbus, and graphical.target waited +418 ms for its bus name (laptop,
# 2026-12-20). Wi-Fi still connects the same way.
systemctl unmask wpa_supplicant
systemctl disable wpa_supplicant

# Tailscale. Enabled, unlike bluetooth below -- the distinction is cost. An
# idle tailscaled holds no radio and draws no power worth measuring until a
# node is brought up, and bringing it up is `sudo tailscale up` against state
# in /var/lib/tailscale that survives image upgrades. Shipping 50.5 MiB of
# binaries disabled would mean every fresh install has a mesh daemon that does
# nothing until someone remembers it exists.
#
# If a machine was hand-enabled before this line existed, it carries a local
# symlink in /etc/systemd/system/multi-user.target.wants/ that shadows the
# image's. `systemctl is-enabled tailscaled` reads "enabled" either way -- even
# when the symlink target does not exist, because systemd resolves the
# dependency by unit NAME and finds the packaged unit in /usr/lib. Check what
# the symlink points at before trusting it.
systemctl enable tailscaled

# Bluetooth is deliberately NOT enabled here. Turn it on per machine:
#
#   sudo systemctl enable --now bluetooth   # every boot
#   sudo systemctl start bluetooth          # this boot only
#
# The hardware and the whole stack have always been present and working: an
# Intel CNVi controller behind btusb, hci0, neither soft- nor hard-blocked,
# with bluez, iwlbluetooth-firmware and the pipewire bluez5 SPA plugin (A2DP,
# LDAC, AAC, LC3, mSBC) installed from the start. The service had just never
# been started, so every boot since this image existed had an idle controller
# and not one journal entry about it -- a disabled unit is silent, and silence
# reads like absent hardware. Verified on hardware 2026-12-05 after enabling
# it by hand: `bluetoothctl show` reports Powered: yes with the A2DP and
# handsfree UUIDs, and `bluetoothctl scan on` finds devices.
#
# Left off by choice, not by oversight: radio that is on by default is a
# battery and attack-surface cost on a laptop that does not always need it.
# This comment exists so the next person does not rediscover the stack from
# scratch -- the finding was real, the enablement is the user's call.
#
# iwlbluetooth-firmware is on the 44-strip-base.sh guard list for this
# reason -- the firmware for this controller ships in the same family as the
# WiFi firmware that a removal already broke once.
# systemctl enable bluetooth

# CPU thermal policy, re-applied on every boot and every resume. See
# /usr/libexec/mshnwq-os/cpu-power for the measurements that chose the limits,
# and `ujust boost` to lift the cap when you want the full 44 W turbo.
#
# Unlike bluetooth above, this one IS enabled: it protects the hardware from a
# thermal-throttle loop that was already happening (17,404 events in one
# session), and `ujust boost` makes the opt-out a single command.
systemctl enable cpu-power.service

# GRUB wallpaper updates after every wal run (/usr/libexec/mshnwq-os/grub-wallpaper).
# Enabled for every machine, but it only touches /boot where someone ran
# `ujust grub-wallpaper` first: grub-wallpaper.service needs /boot/grub2/custom.cfg.
systemctl enable grub-wallpaper.path

# mDNS/DNS-SD off. avahi-daemon was enabled by the base and listening on
# 0.0.0.0:5353 and [::]:5353, which is a service advertised to every network
# this laptop joins in exchange for `.local` name resolution nothing here uses.
# Both the service AND the socket have to go: leaving the socket enabled would
# let the first lookup socket-activate the daemon straight back.
#
# Nothing depends on it -- `systemctl list-dependencies --reverse
# avahi-daemon.service` reaches only multi-user.target, and no file in this
# repo mentions avahi or mDNS. Printer or network-share discovery is what you
# would miss; CUPS browsing and some SMB discovery use it.
#
# Note the README already called out LLMNR=no for closing port 5355. This is
# the same decision, for the port that was still open next to it.
disable_if_present avahi-daemon.service
disable_if_present avahi-daemon.socket

# sshd is NOT disabled here, and not left alone either: it gets
# ConditionVirtualization=vm from
# system_files/usr/lib/systemd/system/sshd.service.d/10-vm-only.conf, so it
# runs in a test VM and is skipped on bare metal. The reasoning, and the
# escape hatch for running it on the laptop anyway, are in that file.

# Waydroid's container, deliberately off at boot. The RPM's unit is
# WantedBy=multi-user.target, so the preset would start a privileged LXC
# container, a dnsmasq and a NAT bridge on every boot of a machine that may
# never open an Android app. Bazzite disables it too (12-finalize.sh).
#
# DISABLE, NOT MASK, and the difference matters here. The RPM ships
# /usr/share/dbus-1/system-services/id.waydro.Container.service with
#   Exec=/usr/bin/waydroid -w container start
#   User=root
#   SystemdService=waydroid-container.service
# so `waydroid session start` reaches ContainerManager.Start on the system bus
# and D-Bus activation starts the unit on demand -- which is exactly the
# behaviour wanted, and it works while the unit is disabled. Masking it would
# break activation and leave Waydroid unable to start at all.
disable_if_present waydroid-container.service

# NO automatic updates. fedora-bootc's preset enables this timer, which on a
# default install fetches a new image and REBOOTS to it on its own schedule:
# OnBootSec=1h, then OnUnitInactiveSec=8h with RandomizedDelaySec=2h. On a
# laptop that means the machine can reboot out from under whatever is running,
# at a time nothing announced -- observed 2026-12-09, armed for 17:56 with no
# prompt and no warning.
#
# Updates stay manual and deliberate:
#
#   sudo bootc upgrade && systemctl reboot    # when it suits you
#   bootc upgrade --check                     # is there anything new?
#
# Disabled here rather than only on the machine, because the enablement
# symlink lives in the image's /etc
# (/etc/systemd/system/timers.target.wants/), not in /usr. A local
# `systemctl disable` removes it from the running deployment and ostree's /etc
# merge does carry that deletion forward -- but it is a local modification
# standing against an image that still wants the timer on, and the cost of
# that going wrong is an unannounced reboot. Removing it at build time means
# no deployment ever has it.
disable_if_present bootc-fetch-apply-updates.timer

# No boot splash. plymouth stays installed (removing it from the dnf
# transaction can shift system UIDs, see 10-packages.sh), so its units are
# masked: even without `rhgb`, plymouth-read-write held sysinit.target for
# 0.57 s, and greetd waited for plymouth-quit-wait. dracut leaves plymouth out of
# the initramfs (60-splash.conf).
for u in plymouth-start plymouth-read-write plymouth-quit plymouth-quit-wait \
         plymouth-switch-root plymouth-switch-root-initramfs plymouth-halt \
         plymouth-reboot plymouth-poweroff plymouth-kexec; do
  [[ -e /usr/lib/systemd/system/$u.service ]] || continue
  systemctl mask "$u.service"
done

# BOOT OPTIMIZATION FIXES
disable_if_present NetworkManager-wait-online.service

# greetd waits for systemd-user-sessions, which lifts /run/nologin. Upstream
# orders that after network.target and remote-fs.target, for network logins
# and remote home directories. Here logins and /home are local. On the laptop
# those two put NetworkManager's 1.0 s start, and gssproxy through
# nfs-client.target, between sysinit and the greeter (systemd-analyze
# critical-chain greetd.service, 2026-12-18).
replace_unit_line systemd-user-sessions.service \
  'After=remote-fs.target nss-user-lookup.target network.target home.mount' \
  'After=nss-user-lookup.target home.mount'

# That alone did not take NetworkManager off the greeter's path. The unit is
# still After=systemd-pcrphase.service, and that one is After=remote-fs.target
# (it orders itself so even when skipped). remote-fs-pre.target in turn waits
# for nfs-client.target, which wants auth-rpcgss-module and so gssproxy, which
# is After=network.target. Measured on the laptop 2026-12-19 (.claude/BOOT.md
# §3.4): greetd started ~1.0 s after its last real dependency, right after
# NetworkManager finished. Nothing here mounts NFS (no NFS in fstab, and
# 61-slim.conf already leaves nfs out of the initramfs), so the target goes.
# This cuts the chain at its source; an NFS mount added later still works, as
# mount.nfs starts what it needs. The preset enables it (90-default.preset).
disable_if_present nfs-client.target

# systemd-backlight@ restores the saved brightness, ordered Before=
# sysinit.target, so on the laptop its 1.1 s held up everything after sysinit.
# Without that ordering it restores the same value, in parallel.
# StateDirectory= still orders it after the mount that holds the saved value.
# The cost: the brightness can change a moment after the greeter appears.
replace_unit_line systemd-backlight@.service \
  'Before=sysinit.target shutdown.target' \
  'Before=shutdown.target'

# Legacy sync point that serializes device probing.
# https://discourse.ubuntu.com/t/long-boot-time-disable-systemd-udev-settle-service/69391
# https://askubuntu.com/questions/888010/slow-booting-systemd-udev-settle-service
systemctl mask systemd-udev-settle.service

# Started at boot by the preset, D-Bus activated on first use. Both are
# Type=dbus and WantedBy=graphical.target, so the target waited for them, and
# they started with ~20 other services right after basic.target (udisks2
# 0.88 s, accounts-daemon 1.06 s on the laptop, 2026-12-19). Nothing here
# needs them at boot: tuigreet does not use AccountsService and nothing
# automounts through udisks. Their D-Bus activation files stay, so the first
# client that asks starts them.
# upower stays enabled: nothing in the session is sure to call it, and its
# CriticalPowerAction only runs if the daemon is up.
disable_if_present accounts-daemon.service
disable_if_present udisks2.service

# bootupd's bootloader update, every boot, 0.94 s. It only has work to do
# after an update brought a newer bootloader, so it moves to a timer two
# minutes after boot (system_files/usr/lib/systemd/system/bootloader-update.timer).
disable_if_present bootloader-update.service
systemctl enable bootloader-update.timer

# Generators that have nothing to do on this image. All of them run, in
# parallel, every time systemd starts: right after the switch to the real root,
# with nothing cached yet, and systemd loads its units only once the last has
# finished (laptop, 2026-12-19: 0.56 s from systemd starting in the real root
# to "Loaded units"). A symlink to /dev/null in /etc/systemd/system-generators
# masks one, as for units.
#   zram-generator             no zram-generator.conf, so it makes no swap
#   nfsroot, nfs-server,       no NFS root, no exports, no NFS client mounts
#   rpc-pipefs                 (nfs-client.target is disabled above)
#   kdump-dep-generator.sh     kdump.service is not enabled
#   systemd-clonesetup,        no clonetab, integritytab or veritytab, and no
#   -integritysetup,           kernel arguments for them
#   -veritysetup
#   systemd-factory-reset      factory reset is not used
#   systemd-bless-boot         boot counting for systemd-boot; this is GRUB
# Kept: cryptsetup (an install on an encrypted disk needs /etc/crypttab),
# hibernate-resume (hibernation), podman-system (system quadlets), and the rest.
# Turning one back on is removing its symlink.
mkdir -p /etc/systemd/system-generators
for g in zram-generator nfsroot-generator nfs-server-generator rpc-pipefs-generator \
         kdump-dep-generator.sh systemd-clonesetup-generator \
         systemd-integritysetup-generator systemd-veritysetup-generator \
         systemd-factory-reset-generator systemd-bless-boot-generator; do
  if [[ -e /usr/lib/systemd/system-generators/$g ]]; then
    ln -sf /dev/null "/etc/systemd/system-generators/$g"
  else
    echo "skip: generator $g is not present on this base"
  fi
done

# Measured-boot units. Each one runs only with ConditionSecurity=measured-os
# (pcrlock.socket: measured-uki), a boot through systemd-stub that measured
# the OS into the TPM. GRUB never does that, so all of them are skipped on
# every boot. A skipped unit still waits for its After= dependencies, though,
# and these are After=tpm2.target, which waits for udev to find /dev/tpm0
# during coldplug. Through systemd-pcrphase-sysinit (Before=basic.target) and
# systemd-pcrphase (Before=systemd-user-sessions, so greetd) that put the TPM
# device on the boot path: basic.target at 5.07 s, right after tpm2.target at
# 5.06 s, once the disks no longer held local-fs.target back (laptop,
# 2026-12-19, after 70-mshnwq-db-persist.rules). Masked, they and their
# ordering go. The build fails if one of them stops being measured-boot only,
# so a unit that would really run is never masked by this list.
# A move to a signed UKI with measured boot has to unmask them.
for u in systemd-pcrphase-sysinit.service systemd-pcrphase.service \
         systemd-pcrmachine.service systemd-pcrproduct.service \
         systemd-pcrlogin@.service systemd-tpm2-setup-early.service \
         systemd-tpm2-setup.service systemd-pcrextend.socket systemd-pcrlock.socket; do
  if [[ -z "$(systemctl list-unit-files --no-legend "$u" 2>/dev/null)" ]]; then
    echo "skip: ${u} is not present on this base"
    continue
  fi
  if ! grep -qxE 'ConditionSecurity=measured-(os|uki)' "/usr/lib/systemd/system/${u}"; then
    echo "30-services.sh: ${u} no longer has ConditionSecurity=measured-os/uki" >&2
    exit 1
  fi
  systemctl mask "$u"
done

# systemd-homed: no homed users here (homectl list: none; pam_systemd_home is
# not in the authselect profile's PAM stack), but greetd waited for it through
# systemd-user-sessions: homed started 0.06-0.23 s right before greetd on every
# boot (laptop, 2026-12-20). Masked with its activation and first-boot units.
for u in systemd-homed.service systemd-homed-activate.service systemd-homed-firstboot.service; do
  if [[ -z "$(systemctl list-unit-files --no-legend "$u" 2>/dev/null)" ]]; then
    echo "skip: ${u} is not present on this base"
    continue
  fi
  systemctl mask "$u"
done

# systemd-update-utmp writes the boot record to /var/log/wtmp (and an audit
# message), ordered right before sysinit.target, after tmpfiles-setup: 125 ms
# on the boot path (laptop, 2026-12-20). Masked, `last reboot` has no new
# records and wtmp no shutdown ones; logins and `who` go through logind.
systemctl mask systemd-update-utmp.service

# Journal headroom for the next boot's flush (journal-headroom.service).
systemctl enable journal-headroom.service

# sssd: not used (authselect profile "local", no /etc/sssd/sssd.conf), so its
# conditions skip it on every boot. But its default dependencies put that
# check after basic.target, and nss-user-lookup.target and
# systemd-user-sessions (so logind and greetd) are ordered after it: 0.12 s
# after basic.target (laptop, 2026-12-20). Masked, the ordering goes. A move
# to sssd (an authselect sssd profile) has to unmask it.
if [[ -e /etc/sssd/sssd.conf ]]; then
  echo "30-services.sh: /etc/sssd/sssd.conf exists, sssd is in use; not masking it" >&2
  exit 1
fi
systemctl mask sssd.service

# rtkit-daemon: Type=dbus and enabled into multi-user.target, so
# graphical.target waited for its bus name, +238 ms as the last link
# (2026-12-20). Only PipeWire uses it, after login, and D-Bus starts it on
# demand (org.freedesktop.RealtimeKit1.service: SystemdService=).
disable_if_present rtkit-daemon.service
