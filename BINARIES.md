# BINARIES.md — what is installed, and what can go

A full audit of all 765 packages in the image, done by building the complete
RPM dependency graph rather than by reading package names and guessing.

**Headline: 765 packages, 1762 MiB installed. 139 packages are leaves — nothing
in the image requires them — totalling 349 MiB. Only about 41 MiB of that is
actually removable.** The gap between those two numbers is the whole point of
this document.

---

## The method, and why the obvious check lies

The useful question is "what requires this?", and the obvious way to ask it is
wrong:

```console
$ rpm -q --whatrequires llvm-libs
no package requires llvm-libs
```

146 MiB, apparently free. It is not:

```console
$ rpm -q --whatrequires 'libLLVM.so.23.1()(64bit)'
mesa-dri-drivers-26.2.8-1.fc45.x86_64
```

`--whatrequires <name>` matches only dependencies written as the package
*name*. Real dependencies are mostly **sonames**, and some are **file paths**.
Three separate near-misses in this repo came from exactly this:

| what was nearly removed | what the name check said | what actually required it |
|---|---|---|
| `glycin-loaders` | "no package requires" | `gdk-pixbuf2` → `libglycin-2.so.0`, i.e. the whole GTK stack |
| `llvm-libs` | "no package requires" | `mesa-dri-drivers` → `libLLVM.so.23.1` |
| `iwlwifi-mld-firmware` | — | `iwlwifi-mvm-firmware`, by name, which killed WiFi once |

So this audit builds the graph from three kinds of edge at once — `PROVIDENAME`,
sonames, and `FILENAMES` for path-style requires — and only then asks which
packages have no inbound edge.

---

## "Nothing requires it" does not mean "it is not needed"

This is the trap that matters, and it is bigger than the soname one. Of the 139
leaves, these are all leaves — and removing any of them breaks the machine:

| package | MiB | what it actually is |
|---|---|---|
| `sudo` | 5.04 | yes, really. Nothing *rpm-requires* sudo |
| `dbus-broker` | 0.39 | **the system D-Bus.** `systemctl is-active dbus.service` → active, via this |
| `systemd-pam` | 1.40 | `pam_systemd`; referenced from `/etc/pam.d/`. No logind sessions without it |
| `shim-x64` | 1.94 | Secure Boot first-stage loader |
| `bootupd` | 3.26 | what updates the bootloader across image upgrades |
| `btrfs-progs` | 6.47 | root **is** btrfs |
| `e2fsprogs` | 4.64 | `/boot` is ext4 |
| `dosfstools` | 0.22 | `/boot/efi` is vfat |
| `tar`, `openssl`, `efibootmgr` | 5.0 | base plumbing nothing declares a dependency on |

A leaf is a statement about the dependency graph, not about whether the system
boots. Anything a human invokes directly — a shell tool, a daemon started by a
unit, a binary called from a script — is a leaf by construction. The guard in
`44-strip-base.sh` exists because of this.

Three more leaves that are deliberate and documented elsewhere: `stow`,
`cliphist` and `ydotool` are all installed on purpose by `10-packages.sh`, and
`chrony` is the time sync. An audit that trusted leaf status would have
proposed all four.

---

## Actually removable — 40.7 MiB across 31 packages

### A. Enterprise identity, support and cloud tooling — 7.9 MiB

`sos` (4.61), `sssd-ipa` (0.70), `bind-utils` (0.65), `nfs-utils` (0.62),
`sssd-ad` (0.44), `adcli` (0.36), `sssd-ldap` (0.20),
`NetworkManager-cloud-setup` (0.13), `sssd-krb5` (0.09), `adcli-selinux` (0.08).

A single-user laptop joins no Active Directory domain, mounts no NFS, files no
Red Hat support cases and runs on no cloud metadata service. `sos` is the
largest single win in this group and the least ambiguous.

### B. Tooling for filesystems this machine does not have — 11.0 MiB

`xfsprogs` (4.30), `lvm2` (3.51), `ntfsprogs` (0.98), `f2fs-tools` (0.56),
`nilfs-utils` (0.45), `udftools` (0.43), `exfatprogs` (0.37), `ntfs-3g` (0.31),
`kpartx` (0.09).

Verified against what is actually mounted:

```console
$ findmnt -t btrfs,ext4,vfat,xfs -o TARGET,FSTYPE --noheadings
/sysroot      btrfs      /boot       ext4
/var          btrfs      /boot/efi   vfat
/nix          btrfs
```

btrfs, ext4 and vfat are in use, so `btrfs-progs`, `e2fsprogs` and `dosfstools`
**stay** — an earlier pass had all three on the candidate list, which would have
left `/boot` with no `fsck`. No LVM, XFS, NTFS, UDF, F2FS or NILFS is present.

Caveat worth stating: `ntfs-3g` and `exfatprogs` are about **removable media**,
not this disk. Removing them means a USB stick formatted NTFS or exFAT will not
mount. That is a judgement call, not dead weight.

### C. A build-time tool that shipped in the image — 3.2 MiB

`chunkah` (3.18). A container-layer optimiser. It belongs in CI, where the
rechunk runs; nothing on a booted system calls it.

### D. Console, legacy and self-defeating — 8.9 MiB

`man-db` (2.86), `gawk-all-langpacks` (1.82), `vim-minimal` (1.80),
`kmscon` (1.53), `net-tools` (0.82), `polkit-pkla-compat` (0.08).

`man-db` is the interesting one: `45-slim.sh` already strips the man pages, so
the image carries an indexer for documentation it deleted. `vim-minimal` is
safe to drop only because `nano` is present and `vi` comes from it — check
`ls /usr/bin/nano` before believing that. `net-tools` is `ifconfig`/`netstat`,
superseded by `iproute`. `polkit-pkla-compat` is the pre-2013 polkit rules
format.

### E. Decisions, not cruft — 9.7 MiB

`7zip` (3.34), `openssh-server` (1.92), `avahi` (1.58), `socat` (1.43),
`zram-generator` (0.85), `lsof` (0.57).

These are listed separately because "nothing requires it" is true and
irrelevant — each is a capability someone might want:

- **`openssh-server`** — remote access *into* this laptop. It came from the
  base, not from `10-packages.sh`, so it is on by accident rather than by
  choice. Worth deciding either way.
- **`zram-generator`** — compressed swap in RAM. Removing it changes memory
  behaviour under pressure on a 15 W laptop.
- **`avahi`** — mDNS/`.local` discovery; printers and local hostnames.
- **`socat`, `lsof`, `7zip`** — debugging and archive convenience. Cheap to
  re-add from Nix, where they arguably belong.

---

## The bigger win is not packages at all — 97.4 MiB of firmware files

Package-level removal has nearly run out. File-level pruning has not, and
firmware is the place, for a reason that matters when estimating:

**firmware ships as `.xz`, so deleting it saves close to 1:1 in the compressed
image, where deleting binaries saves roughly a third.**

| | installed | why |
|---|---|---|
| `iwlwifi-mvm-firmware`, minus this device's family | 59.6 MiB | the card loads `QuZ-a0-hr-b0-77.ucode`; its whole family is **3.0 MiB across 14 files**. The other 59.6 MiB is for Intel cards this machine does not have |
| `iwlwifi-mld-firmware`, all of it | 30.7 MiB | this device uses the `iwlmvm` op_mode, not `iwlmld`. The **package must stay installed** — `iwlwifi-mvm-firmware` requires it — but its files serve nothing here |
| `fwupd-plugin-uefi-capsule-data` | 7.1 MiB | UEFI capsule payload data |

Evidence for the first two:

```console
$ dmesg | grep 'loaded firmware'
iwlwifi 0000:00:14.3: loaded firmware version 77.3cda2a2c.0 QuZ-a0-hr-b0-77.ucode op_mode iwlmvm

$ dmesg | grep -oE 'firmware[: ]+[^ ,]*\.(bin|sfi)' | sort -u
i915/kbl_dmc_ver1_04.bin
intel/ibt-19-0-4.sfi
```

Two firmware blobs and one ucode, out of 183 MiB of `/usr/lib/firmware`.

**This makes the image hardware-specific.** Swap the WiFi card and WiFi stops
working until the image is rebuilt. Firmware has already cost one failed boot
and a rollback in this repo, so any such pruning needs a build-time guard
asserting the exact file still exists, and should keep the whole device family
rather than the single file the kernel happens to load today — `iwlwifi` walks
API versions downward, and a kernel update can ask for a different one.

---

## Dead ends, measured

Recorded so nobody re-derives them:

| package | MiB | why it cannot go |
|---|---|---|
| `llvm-libs` | 146.1 | `mesa-dri-drivers` requires `libLLVM.so.23.1`. Removing it takes GL with it |
| `mesa-dri-drivers` | 53.3 | one megadriver, `libgallium-26.2.8.so` (53 MB). The Apple/Asahi/AMD drivers are *inside* that `.so`, so the unused ones cannot be deleted |
| `libicu` | 37.8 | `gtk3` → `libtinysparql` → `libicu` |
| `skopeo` | 27.0 | required by **both** `bootc` and `rpm-ostree` |
| `python3-libs` | 48.3 | the `dnf5` stack. Removable only with `rpm -e` after the last dnf-using build stage, and it costs on-host package inspection — the tooling this audit was done with |
| `microcode_ctl` | 16.3 | Intel CPU microcode. Security updates land here |
| `kernel-core` + `kernel-modules*` | 235.5 | it is an operating system |
| `git-core` | 27.7 | `install-nix` and `install-dotfiles` `git clone` **before** Nix exists |

---

## Acted on

Not everything above was done. What landed:

| change | where | MiB |
|---|---|---|
| `sos`, `chunkah` removed | `44-strip-base.sh` group 6 | −7.8 |
| `cliphist`, `brightnessctl`, `ydotool` moved to Nix | `10-packages.sh`, dotfiles `hypr.nix` | −2.6 |
| `/dev/uinput` rule + module load added | `system_files/usr/lib/{udev/rules.d,modules-load.d}` | +0.002 |
| `iwlwifi-mld-firmware` payload deleted, package kept | `45-slim.sh` | −30.7 |
| `iwlwifi-mvm-firmware` pruned to this card's family, package kept | `45-slim.sh` | −59.6 |

The three moved tools are why this section is short: **the audit's own
conclusion was that package removal has run out.** 31 candidate packages are
worth ~15 MiB in the compressed image; the firmware pruning in the section
above is worth ~93 MiB and is now **done**: both `iwlwifi-mld-firmware` (30.7
MiB) and the non-QuZ part of `iwlwifi-mvm-firmware` (59.6 MiB) are deleted at
build time with their packages left installed. See "Firmware pruning" in
IMAGES.md. `/usr/lib/firmware` went from 183 MiB to 88 MiB.

What is left in firmware is `linux-firmware` (35.6 MiB), which is the catch-all
for hardware that might be plugged in later — only two of its blobs were
requested this boot, but pruning it trades "a USB device works" for ~30 MiB.
That is the next candidate and deliberately not taken.

Groups A, B, D and most of E are therefore still *candidates*, not decisions.
They are left here rather than removed because each costs a capability for
about a megabyte: `ntfs-3g` is removable media, `openssh-server` is remote
access, `lsof` and `socat` are what you debug with. The two that went, `sos`
and `chunkah`, cost nothing — a support-case collector for tickets that will
not be filed, and a CI tool on a laptop.

### The ordering trap in the ydotool move

`ydotool` is the only one of the three that needed something added back, and
the two halves cannot land in either order:

- the image stops shipping `/usr/bin/ydotoold`
- the dotfiles start providing it, as a user unit, needing the image's udev rule

So **switch home-manager before upgrading the image**. Upgrade first and
`procs.sh --ydotoold` has no binary to launch until the next
`home-manager switch`; switch first and the user unit simply fails on
`/dev/uinput` permissions until the image lands, which is the recoverable
direction.

---

## What it adds up to

| | installed | ≈ compressed | image would show |
|---|---|---|---|
| today | 1762 MiB | 963.8 MiB | **1010.6 MB** |
| + 31 packages (A–E) | −40.7 | ≈ −15 | ~995 MB |
| + firmware file pruning | −97.4 | ≈ −93 | **~898 MB** |

The MiB/MB split is worth keeping in mind when reading any of these numbers:
963.8 MiB and 1010.6 MB are the same bytes. `bootc` and registries divide by
1000, this document's "installed" figures come from the rpmdb and divide by
1024.

Firmware pruning is where the result lives. Groups A–E are 31 packages for
about 15 MiB in the image — worth doing for tidiness, not for size.
