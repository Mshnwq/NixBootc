# Extra: boot, splash and fingerprint work

Checkpoint, 2026-12-17.

| # | Task | Status |
| --- | --- | --- |
| 1 | Fingerprint packages | Written, **not built or tested** |
| 2a | Splash logo under the Acer logo | Written, **not built or tested** |
| 2b | Smaller initramfs | Not started |
| 3 | Login waits and GRUB countdown | Measured, not started |
| 4 | GRUB theme | Parked, optional |

Tasks 1 and 2a are not committed or pushed. A local build was stopped before it reached any of the new
steps. `preflight --packages` and shellcheck pass, which proves the scripts parse and the packages
exist, not that the image boots.

## 1. Fingerprint

The reader is an ELAN `04f3:0c03`, on libfprint's supported list (`elan` driver). PAM was already set up
for it (`with-fingerprint`); only the software was missing, so every `sudo` logged
`unable to dlopen pam_fprintd.so`.

- `10-packages.sh` installs `fprintd` and `fprintd-pam`.
- No prints are enrolled. Once per user: `fprintd-enroll && fprintd-verify`.
- Not tested: whether tuigreet shows the finger prompt properly. PAM asks for the finger before the
  password.

## 2a. Splash logo

The firmware leaves the Acer logo in an ACPI table (BGRT, 768x432 here). Plymouth's `bgrt` theme redraws
it and puts `watermark.png` below. Bazzite does the same with its own PNG.

| File | Change |
| --- | --- |
| `build_files/10-packages.sh` | installs `plymouth`, `plymouth-system-theme` |
| `build_files/30-services.sh` | no longer disables `plymouth-quit-wait`: kmscon needs the display plymouth holds |
| `build_files/44-strip-base.sh` | new packages added to the guard list |
| `build_files/50-initramfs.sh` | new last stage: rebuilds the initramfs, then checks it |
| `system_files/usr/lib/bootc/kargs.d/20-plymouth.toml` | adds `rhgb`, without which there is no splash |
| `system_files/usr/lib/dracut/dracut.conf.d/60-splash.conf` | adds plymouth and btrfs, leaves out unused GPU drivers |
| `system_files/usr/share/plymouth/themes/spinner/watermark.png` | "NixBootc" wordmark, 168x35, a placeholder |
| `README.md` | documents both features |

`50-initramfs.sh` fails the build if a dracut module from the base's initramfs is lost, if btrfs, ostree,
bootc, plymouth or i915 is missing, or if nouveau gets in. btrfs matters more now, see
[Laptop state](#laptop-state).

### Trying it on the laptop

1. Commit and push to `main`. CI builds the image, and publishes it only if the build passes.
2. `sudo bootc upgrade && systemctl reboot`
3. Expect the Acer logo with the wordmark below it, then the normal greeter.
4. Enrol a finger, log out, and try it at the greeter.

If it goes wrong:

- **No boot, or a black screen:** pick the second Fedora entry in GRUB, then `sudo bootc rollback`.
- **Only the splash is broken:** press `e` in GRUB and add `plymouth.enable=0` to the `linux` line.

## 2b. Smaller initramfs

It is 116 MB and carries NFS, LVM, RAID, NVMe-oF, clevis and cloud modules from the base. Leaving out
what this laptop does not use might save about 1 s in GRUB (an estimate).

The guard in `50-initramfs.sh` rejects any lost module, so it needs an explicit list of allowed
removals first. Never remove `btrfs`, `ostree` or `bootc`.

## 3. Boot time

Measured with `systemd-analyze`: **17.8 s**. A realistic target is 13 to 14 s (an estimate).

| Stage | Time | Notes |
| --- | --- | --- |
| Firmware | 3.7 s | BIOS |
| GRUB | 5.6 s | 3 s of it is the menu countdown |
| Kernel and initrd | 2.5 s | |
| Userspace, to the greeter | 5.6 s | two waits of about 1 s each |

| Change | Might save | Cost |
| --- | --- | --- |
| `set timeout=1` in `/boot/grub2/custom.cfg` | 2 s | less time to pick a rollback |
| Stop greetd waiting for NetworkManager | up to 1 s | greetd waits on `systemd-user-sessions`, which is `After=network.target`. A drop-in cannot remove `After=`, so it needs a replacement unit |
| Stop `systemd-backlight@` holding up boot | up to 1.2 s | masking it loses the saved brightness |

The savings may overlap. The 2.3 s `.device` lines at the top of `systemd-analyze blame` are waiting,
not work. `menu_auto_hide=1` is set, but nothing on this image sets `boot_success`, so the menu always
shows.

## 4. GRUB theme

The full notes are in `GRUB.md` in the dotfiles. Option A there (a fixed theme, loaded from
`custom.cfg`) still holds: ship the theme in this image, and copy it to `/boot` with a `ujust` recipe,
because `bootc upgrade` does not touch `/boot/grub2`. It would be visible for only 1 to 3 s.

Those notes are out of date on two points:

- Arch and Ubuntu are gone from the disk and from the menu.
- `grub2-mkconfig` does not work here: `grub2-probe` fails on the composefs root.

## Laptop state

Changed on the laptop on 2026-12-17. None of it is part of the image.

- **Disk:** the old Ubuntu partitions were deleted and the space was merged into the system. The btrfs
  root now spans `sdb6` (286.6 GB) and `sdb1` (177.6 GB), 464 GB in total. **Both are needed to boot.
  Never format or delete `sdb1`**, even if a tool shows it as unmounted.
- **GRUB menu:** the Arch and Ubuntu entries were cut out of `/boot/grub2/grub.cfg` by hand. The old file
  is `/boot/grub2/grub.cfg.bak-2026-12-17`.
- **Firmware boot list:** the `ubuntu` entry was removed.
- **Result:** rebooted fine, with no disk errors. Boot went from 18.8 s to 17.8 s.
- **Waydroid:** Android 13 is active. An older Android 11 setup is kept beside it, as `waydroid.a11` in
  `/var/lib` and `~/.local/share`.
