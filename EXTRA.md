# Extra: boot, splash and fingerprint work

Checkpoint, 2026-12-18.

| # | Task | Status |
| --- | --- | --- |
| 1 | Fingerprint | **Removed** 2026-12-18: the swipe sensor failed most scans, see 1 |
| 2a | Splash logo under the Acer logo | Published, running on the laptop |
| 2b | Smaller initramfs | Written, see below |
| 3 | Login waits and GRUB countdown | Login waits written; GRUB countdown waits on one check |
| 4 | GRUB theme | Published (`0637940`), running on the laptop; one glitch to check in a VM, see 4 |

The laptop still runs the image from 2026-12-17. Upgrade once, after 2b and 3 are in, and try everything
together, see [Trying it on the laptop](#trying-it-on-the-laptop).

## 1. Fingerprint

The reader is an ELAN `04f3:0c03`, on libfprint's supported list (`elan` driver). PAM was already set up
for it (`with-fingerprint`); only the software was missing, so every `sudo` logged
`unable to dlopen pam_fprintd.so`.

- `10-packages.sh` installed `fprintd` and `fprintd-pam` (`04041ea`), and `b7e4edc` turned on
  `with-fingerprint` in the image.
- **Removed 2026-12-18.** It is a *swipe* sensor ("ElanTech Fingerprint Sensor (swipe)"). At the greeter
  it took several attempts before tuigreet fell back to the password. fprintd's journal shows why: the
  `elan` driver failed the scan with "Calibration failed!" and then "protocol error with the device".
  The driver calibrates at the start of every scan, so there is nothing to tune, and re-enrolling does
  not change it.
- On the laptop: `sudo authselect disable-feature with-fingerprint` (done 2026-12-18), so PAM no longer
  loads `pam_fprintd`. The one enrolled print is still in `/var/lib/fprint`; `sudo fprintd-delete mshnwq`
  would remove it, but fprintd is gone from the image, so it can stay as it is.

## 2a. Splash logo

Removed again on 2026-12-20 to cut boot time: see `.claude/BOOT.md` and `README.md`.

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

The first CI build of this failed. `nvmf` (root over NVMe-over-Fabrics) was gone from the rebuilt
initramfs: dracut includes it only when `nvme` is installed, and `44-strip-base.sh` removes `nvme-cli`.
A probe build that listed every lost module found `nvmf` alone. The guard now has an `expected_gone`
list, each entry with its reason, and still fails on anything else (`531e132`).

### Trying it on the laptop

1. `sudo bootc upgrade && systemctl reboot`
2. Expect the Acer logo with the wordmark below it, then the normal greeter.
3. Run `systemd-analyze` and `systemd-analyze critical-chain greetd.service`, and compare with
   [Boot time](#3-boot-time).

If it goes wrong:

- **No boot, or a black screen:** pick the second Fedora entry in GRUB, then `sudo bootc rollback`.
- **Only the splash is broken:** press `e` in GRUB and add `plymouth.enable=0` to the `linux` line.

## 2b. Smaller initramfs

With the splash it is 117.5 MiB. `system_files/usr/lib/dracut/dracut.conf.d/61-slim.conf` leaves out
what this laptop does not use, and `50-initramfs.sh` lists the same modules as expected to be gone:

| Left out | Why |
| --- | --- |
| `nfs`, `lunmask` | Root over NFS, or on a Fibre Channel or SAS SAN |
| `lvm`, `mdraid`, `nvdimm` | Root on LVM, software RAID or persistent memory |
| `walinuxagent` | Azure's provisioning agent |
| `nvmf` | Already gone with `nvme-cli`, see 2a |

Kept on purpose: everything LUKS needs (`crypt`, `dm`, `clevis` with the network modules its tang pin
uses, `fido2`, `pkcs11`, `tpm2-tss`), and `qemu`, `qemu-net`, `virtfs`, `virtiofs` for booting this
image as a VM guest. Never remove `btrfs`, `ostree` or `bootc`.

Changing dracut's compression is not worth it. Measured on the published image, on a 4 vCPU runner:

| Compression | dracut time | Size | Decompress at boot |
| --- | --- | --- | --- |
| zstd, as shipped | 20 s | 117.5 MiB | 0.18 s |
| zstd -3 | 13 s | 121.9 MiB | 0.16 s |
| zstd -1 | 13 s | 128.0 MiB | 0.16 s |
| zstd -19 | 40 s | 113.5 MiB | 0.20 s |
| none | 13 s | 188.9 MiB | 0.09 s |

About 13 s is dracut collecting files. Decompression costs about 0.2 s whichever is used.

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

Measured again on 2026-12-18: 17.3 s (firmware 3.7, GRUB 4.3, kernel 0.9, initrd 1.7, userspace 6.8). The
greeter's critical chain was, in order:

1. `systemd-backlight@intel_backlight`, 1.1 s, holding `sysinit.target`
2. `NetworkManager`, 1.0 s, then `network.target`
3. `gssproxy`, pulled in by `nfs-client.target`, then `remote-fs.target`
4. `systemd-user-sessions`
5. `greetd`

Written in `30-services.sh`; it needs the upgrade to measure:

- **Login waits:** `systemd-user-sessions` no longer waits for `network.target` and `remote-fs.target`.
  Logins and `/home` are local.
- **Backlight:** `systemd-backlight@` no longer holds `sysinit.target`. It still restores the saved
  brightness, in parallel, so the screen can change brightness just after the greeter appears.

Neither change can be made with a drop-in, which can add ordering but not remove it. A helper copies
each vendor unit to `/etc/systemd/system` with one line changed, at build time, and fails the build if
the line is not there exactly once.

## 4. GRUB theme

Built 2026-12-18, Option B in `GRUB.md` in the dotfiles: the menu follows the pywal palette and
wallpaper, like the greeter. Not tested in a VM, at the user's request; untested on the laptop until
`ujust grub-theme` is run.

| Piece | Where |
|---|---|
| Inputs, written by the user's wal hook | `/var/lib/greetd-pywal/{colors,grub.jpg,wall.ppm}`; `grub.jpg` (1920x1080, baseline 4:2:0) comes from `programs/greetd.nix` in the dotfiles. A `grub.ppm` from before is used when there is no `grub.jpg`. |
| Root script: validates, copies the JPEG as it is (a PPM is re-encoded as a PNG), writes `theme.txt` and the box images | `/usr/libexec/mshnwq-os/grub-theme apply / off / status` |
| GRUB side, the only switch | `/boot/grub2/custom.cfg`: no menu (`timeout_style=hidden`, `timeout=0`), the wallpaper as `background_image`, the theme for when the menu is shown (Esc) |
| Theme files | `/boot/grub2/themes/nixbootc/` |
| GRUB modules for `background_image` (`gfxterm_background` and four it loads) | taken from `grub2-efi-x64-modules` at the exact version of the GRUB in the image by `build_files/46-grub-modules.sh`, into `/usr/share/mshnwq-os/grub/modules`; `grub-theme` copies them to `/boot/grub2/x86_64-efi` only while `GRUB_VERSION` is the GRUB bootupd installs, and `bootloader-update.service` runs it again after each update |
| Fonts | JetBrains Mono as `.pf2`, made in the `grub-fonts-build` stage (`build-grub-fonts.sh`) |
| Automatic updates | `grub-theme.path` watches `/var/lib/greetd-pywal`; does nothing until `ujust grub-theme` has run once |
| Commands | `ujust grub-theme`, `ujust grub-theme off`, `ujust grub-theme status` |

- `/boot` must be read-write. It is on the laptop (its `/etc/fstab`), not on a fresh bootc install.
- `bootc upgrade` and rollback never touch `/boot/grub2`: `ujust grub-theme off` is the undo.
- Recovery if GRUB or the image will not boot: the menu is hidden, and tapping Esc at start shows it (the
  hidden style looks at the keyboard once; confirmed on the laptop 2026-12-20, where Shift is not seen by
  the firmware). Otherwise a USB stick: delete `/boot/grub2/custom.cfg`, and GRUB shows its own 3 s menu.
  Nothing rolls back by itself: there is no boot counter (greenboot) in the image.
- The earlier 2 s menu (`timeout=2`) became no menu on 2026-12-20: GRUB's own work is ~1 s, the menu was
  most of the loader time.

**To check in a VM (next session):** after Enter on an entry, a black box appears in the middle of the
screen, slightly bigger than the menu, until the kernel takes over. Likely cause, not confirmed: GRUB
clears the gfxterm *terminal* area to print its boot messages, and `theme.txt` sets no `terminal-box`
or `terminal-left/top/width/height`, so that area is drawn as a plain black box over the background.
To try: give the terminal the menu's box images (`terminal-box: "menu_*.png"`), or place it off the
menu; screenshot the moment after Enter in the VM (`~/VMs/nixbootc`, `shot.sh`).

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
