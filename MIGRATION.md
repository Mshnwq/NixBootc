# Rebasing this laptop from Bazzite to fedora-bootc

Analysis of a real `bootc switch` from the published Bazzite-based image to
the `spike-fedora-bootc` image, measured on the target machine on
**2026-12-03**. Everything below is from that machine, not from the image
definitions.

> **Verdict: your data is safe and the rebase is reversible, but this is not
> a no-breakage migration.** One issue blocks it outright, three more break
> things that are in daily use. Fix the blocker and decide the three before
> switching.

> **Decided 2026-12-03: the NVIDIA GPU is dropped.** The MX250 will not be
> driven by a proprietary driver on this image, and that is accepted rather
> than worked around. The Intel iGPU drives the panel, so the machine is
> fully usable; what is given up is CUDA, GPU offload, and
> `nvidia-container-toolkit`. `ENABLE_NVIDIA=false` is the correct setting
> after rebasing. See "Why NVIDIA cannot work here" below for the mechanism.

---

## The machine as it stands

```
image     ghcr.io/mshnwq/bazzite-hyprland-nix-nvidia:latest
          sha256:1206f9df…  deployed 2026-09-06
os        Bazzite 44 (Kinoite), VARIANT_ID=bazzite-nvidia
kernel    6.18.48-ogc1.1.fc44        (Bazzite's own "ogc" kernel)
gpu       Intel CometLake-U UHD [8086:9b41]  +  NVIDIA GP108M MX250 [10de:1d13]
nvidia    proprietary 580.173.02, loaded (nvidia, _drm, _modeset, _uvm)
drm       both i915 and nvidia have cards; the panel runs on i915
secureboot DISABLED
selinux   Enforcing, policy "targeted"
```

Target: `ghcr.io/mshnwq/bazzite-hyprland-nix-spike-bootc:latest`, built on
`quay.io/fedora/fedora-bootc:45`, kernel **7.3.6-300.fc45**.

So the jump is Fedora 44 → 45, a custom kernel → stock, and KDE/Kinoite →
greetd + Hyprland-from-Nix.

---

## Blocker: `/boot` is too small

Measured, not estimated:

| | |
| --- | --- |
| one deployment's boot set | **~310 MB** (292 MB initramfs + 18 MB vmlinuz) |
| `/boot` | 974 MB total, 623 MB used by 2 deployments |
| free | **285 MB** |
| a third deployment needs | **~310 MB** |

`bootc switch` stages a third deployment before pruning the oldest, so it
will likely fail partway with `ENOSPC`. Clear space first:

```bash
sudo rpm-ostree cleanup -r      # drops the OLD rollback, frees ~310 MB
```

That keeps the currently booted deployment, which is the rollback you
actually want.

**Done 2026-12-03, and it worked:**

```
Bootloader updated; bootconfig swap: yes; deployment count change: -1
Pruned images: 0 (layers: 196)
Freed: 7.4 GB (pkgcache branches: 0)

/boot   310M used, 598M free   (was 623M used, 285M free)
```

598 MB free against ~310 MB needed, so the blocker is cleared with margin.
One deployment remains — the booted Bazzite image `sha256:1206f9df…` — which
is exactly the rollback target you want after the switch. The 7.4 GB figure
is mostly ostree repo objects; the number that mattered was `/boot`.

**Correction, measured after the first switch: the target needs ~130 MB, not
~310 MB.** The ~310 MB figure came from Bazzite's own boot set and was
applied to the target; the spike's initramfs is far smaller because it
carries no NVIDIA kmod:

```
bazzite deployment   309 MB
spike deployment     130 MB
```

So `/boot` was never as tight as this section implied, and `rpm-ostree
cleanup -r` is a tidiness step rather than a prerequisite. With both
deployments present (439 MB used, 469 MB free) a third still fits.

---

## Will break

### 1. NVIDIA disappears

The target ships `nvidia-gpu-firmware` only — GSP blobs, **not a driver**.
No `nvidia-smi`, no CUDA, no offload; `nouveau` binds the MX250 instead.

**You will still get a display**: the Intel iGPU drives the panel today, and
`intel-gpu-firmware` is present in the target. This is a capability loss,
not a bricked machine.

#### Confirmed after the rebase: nouveau does bind, and it oopses

The "may bind" above happened, and it is worse than a capability loss.
Dropping NVIDIA also dropped the driver's
`/usr/lib/modprobe.d/nvidia.conf`, whose first two lines were
`blacklist nouveau` / `blacklist nova-core` — put there precisely for
"Optimus laptops where the Nvidia card is not driving the main display".
With nothing holding it back, nouveau probes the MX250 and dies:

```
nouveau 0000:02:00.0: pmu: firmware unavailable
nouveau 0000:02:00.0: fb: 0 MiB GDDR5
nouveau 0000:02:00.0: bus: MMIO read of 00000000 FAULT at 6013d4 [ PRIVRING ]
BUG: unable to handle page fault for address: ffffcf61ca000000
RIP: 0010:ioread32+0x32/0x60
 gp102_acr_wpr_patch+0xe5/0x1c0 [nouveau]
 nouveau_drm_probe+0xce/0x200 [nouveau]
```

Every MMIO read returns zero and the framebuffer probes as 0 MiB — the card
is not answering on the bus — and nouveau faults on an unmapped BAR while
patching the ACR WPR region. This happens on **every** spike boot (boots 0,
-1 and -2 all carry the identical trace; the Bazzite boot before them does
not), and leaves `/proc/sys/kernel/tainted = 128` (`TAINT_DIE`).

The user-visible symptom is **suspend freezing the machine**. The dGPU keeps
a driver bound but, because probe died halfway, has no working PM path, so
the suspend walk faults again with interrupts already off: hard freeze, no
console, nothing flushed to the journal. That is why no boot's journal holds
a single suspend record despite the sleep key being pressed — the evidence is
destroyed by the power-button reset it forces.

Fixed by `system_files/usr/lib/modprobe.d/10-blacklist-nouveau.conf`, which
restores the two blacklist lines. Unbound is the right state: the PCI core
then suspends the device generically, with no MMIO at all.

### Why NVIDIA cannot work here

Not a Fedora limitation — Bazzite *is* Fedora. The driver on this machine is
a precompiled kernel module locked to Bazzite's kernel:

```
/lib/modules/6.18.48-ogc1.1.fc44.x86_64/extra/nvidia/nvidia.ko.xz
  owned by  kmod-nvidia-580.173.02-1.fc44.x86_64
  built by  _copr_ublue-os-akmods.repo  (+ ublue-os-nvidia-addons)
```

plus ~15 userspace packages (`nvidia-driver`, `nvidia-driver-cuda`,
`libnvidia-ml`, `nvidia-modprobe`, `nvidia-persistenced`, `nvidia-settings`,
`libva-nvidia-driver`, `nvidia-container-toolkit`).

Four reasons that does not carry over:

1. **Fedora does not ship it.** It is non-free, which is why it comes from a
   COPR and not `fedora.repo`. Stock Fedora offers `nouveau` only, and
   `nvidia-gpu-firmware` in the target is GSP blobs for nouveau, not a
   driver.
2. **The module is built per-kernel.** That kmod targets
   `6.18.48-ogc1.1.fc44`; the image runs `7.3.6-300.fc45`. A kmod from
   another kernel will not load — vermagic mismatch. This is the entire
   reason akmods and dkms exist.
3. **The image installs none of it.** `10-packages.sh` adds no NVIDIA
   package.
4. **It cannot be fixed post-boot.** `/usr` is read-only on bootc, so kernel
   modules must be baked in at image build time.

Adding it back would mean enabling RPMFusion nonfree or an akmods COPR in
the Containerfile, installing a `kmod-nvidia` matched to the image's exact
kernel, and the userspace stack — roughly 1.5-2 GB against a 1.403 GB
image, plus a rebuild every time the kernel moves. Note ublue's akmods are
built against *ublue* kernels, so the convenient path does not apply to a
fedora-bootc base.

Secure Boot being disabled on this machine is the one thing in its favour:
no kmod signing would be needed.

### 2. `/etc/bazzite/image_name` outlives the OS — and breaks Hyprland

This is the subtle one, and the most likely cause of "I rebased and my
desktop won't start".

`ostree admin config-diff` lists `bazzite/image_name` as `A` — a **local
`/etc` file**, so it survives the switch still containing `bazzite-nvidia`.
The dotfiles used to read it:

```nix
hasNvidia = builtins.pathExists /etc/bazzite/image_name
  && lib.strings.hasInfix "nvidia" (builtins.readFile /etc/bazzite/image_name);
```

On a rebased machine that is **true while the driver is gone**, so nixGL
installs `nvidiaPrime` / `nixGLNvidia` wrappers that cannot work.

**Fixed** — `hasNvidia` is now an explicit `ENABLE_NVIDIA` environment
variable, declared in the dotfiles' `flake.nix` next to `useSops` and
defaulting to **false**. `setup/hm.sh` sets it `true` for this machine;
flip that line to `false` as part of the migration. Deleting `/etc/bazzite`
is then optional rather than required.

### 3. Virtualisation is gone

`virsh`, `virt-install` and `qemu-system-x86_64` are all **absent** from the
target. `/var/lib/libvirt` and the `archlinux` domain survive on disk but
become unrunnable, and the VM-based image testing workflow stops working
entirely.

This is a decision, not a fix: un-archive the virt stack in
`build_files/10-packages.sh`, or accept losing it.

### 4. Audio may break

`snd_sof_pci_intel_cnl` is loaded today, though the card is running the
legacy HDA path (`HDA-Intel - HDA Intel PCH`). The target has **no
`alsa-sof-firmware`** — `/usr/lib/firmware/intel/sof` is empty — and the
kernel jumps to 7.3.6, which may prefer the SOF path for Comet Lake. If it
does, there is no firmware for it to load.

### Also absent

`distrobox`, `pavucontrol`, `blueman`, `cups`, `tuned`, and the whole KDE
stack (`plasmashell`, `dolphin`, `konsole`) — this machine is Kinoite today.

---

## Safe — verified on the machine

| | why |
| --- | --- |
| `/var/home` **72 GB** | `/var` is not touched by a rebase |
| `/var/lib/nix` **70 GB** | preserved **and still works**: the store is in `/var`, and `nix-daemon.service`/`.socket` are in `/etc/systemd/system`, which is local |
| `/var/lib/flatpak` **14 GB**, 14 apps | preserved; `flatpak` is in the target |
| `/var/lib/containers` 3.3 GB | preserved; `podman` is in the target |
| account, password, groups | `/etc/{passwd,shadow,group,gshadow,subuid,subgid}` are all local modifications |
| `machine-id`, `zshrc`, `bashrc` | local, survive |
| **image signing** | not a blocker: the `docker` transport has an `insecureAcceptAnything` catch-all, and the target carries a cosign `.sig` tag |
| Secure Boot | disabled, so no kmod-signing problem |
| rollback | two deployments exist; `bootc rollback` works |

`/etc` carries **217 added, 35 modified, 7 deleted** files in total. All of
them persist, including a lot of now-meaningless Bazzite state
(`/etc/bazzite/fixups/*`, akmods signing certs, flatpak-manager markers).
Harmless, but worth a sweep afterwards.

### Firmware matches this hardware

| device | needs | in target |
| --- | --- | --- |
| Intel CNVi WiFi `[8086:02f0]` | `iwlwifi-mvm-firmware` | yes |
| Realtek RTL8111 `[10ec:8168]` | `realtek-firmware` | yes |
| Intel UHD `[8086:9b41]` | `intel-gpu-firmware` | yes |
| — | full `linux-firmware` | yes |
| Intel HD Audio `[8086:02c8]` | `alsa-sof-firmware` | **no** |

---

## Found live on the new image

The first successful boot (wifi fixed) surfaced three more things. Two are
**local `/etc` leftovers**, not image bugs — this is the part of the
217-file `/etc` carry-over that is not harmless after all.

### `systemd-remount-fs.service` failed

```
mount: /: fsconfig() failed: overlay: No changes allowed in reconfigure.
```

`/etc/fstab` is a local file (`A fstab` in config-diff), written by Bazzite's
anaconda and maintained by its `bootc-fstab-edit.service`. It carries a `/`
entry for `btrfs subvol=root`, but on this image `/` is a **composefs
overlay**, which refuses reconfiguration. This image ships no
`bootc-fstab-edit`, so nothing corrects it.

Fix — comment out the `/` line only; the initramfs mounts root from the
`ostree=` karg. `/boot`, `/boot/efi` and `/var` lines are correct and match
the real mounts.

### `auto-cpufreq.service` failed

```
ExecStart=/opt/auto-cpufreq/venv/bin/python ... (code=exited, status=203/EXEC)
```

`/etc/systemd/system/auto-cpufreq.service` is a local unit from Bazzite,
still enabled, pointing at a venv that does not exist here. Pure leftover.

Settled on 2026-12-05: not repaired, replaced. `cpu-power.service` caps the
CPU's burst power in two sysfs writes and needs no daemon, no venv and no
Python; `ujust boost` lifts the cap on demand. The measurements that chose the
limits are in SPIKE.md under "Replacing auto-cpufreq".

### Audio was dead — `pipewire` was missing

`pipewire-alsa`, `pipewire-libs`, `pipewire-pulseaudio` and `wireplumber`
were all installed, but **`/usr/bin/pipewire` and `pipewire.service` come
from the `pipewire` package**, which none of those require. The user unit
`pipewire-pulse.socket` failed at login as a result.

The kernel side was fine: card 0 (`HDA Intel PCH`, ALC269) came up on the
legacy `snd_hda_intel` path. **The `alsa-sof-firmware` risk this document
flagged was a false alarm** — SOF was never in play on this machine.

### And a wider gap: no Bluetooth, no portal backend, no battery

`bluez` was absent entirely, despite `iwlbluetooth-firmware` shipping and a
local `/etc/bluetooth/main.conf` surviving. `xdg-desktop-portal` was present
but backendless, so Flatpak file dialogs had nothing to talk to. `upower`
was absent, so nothing could report battery.

All four added in `10-packages.sh`: `pipewire` 200 KiB, `bluez` 2 MiB,
`xdg-desktop-portal-gtk` 143 KiB, `upower` 476 KiB.

**The pattern, for the fourth time:** a runtime component that nothing
*requires* is invisible until the feature is used. `qt6-qtwayland`,
`NetworkManager-wifi`, `wireless-regdb`, now `pipewire`. Checking that the
kernel driver and firmware are present says nothing about the userspace that
drives them.

## Procedure

```bash
# 1. clear the blocker
sudo rpm-ostree cleanup -r

# 2. record state, so "what changed" is answerable afterwards
bootc status                      > ~/pre-rebase-bootc.txt
rpm -qa | sort                    > ~/pre-rebase-rpms.txt
flatpak list                      > ~/pre-rebase-flatpaks.txt
sudo ostree admin config-diff     > ~/pre-rebase-etc-diff.txt

# 3. flip the dotfiles for a machine without the driver
#    setup/hm.sh:  ENABLE_NVIDIA="${ENABLE_NVIDIA:-false}"

# 4. stage, and check before rebooting
sudo bootc switch ghcr.io/mshnwq/bazzite-hyprland-nix-spike-bootc:latest
bootc status

# 5. reboot, then tidy the stale markers
sudo rm -rf /etc/bazzite

# if anything is wrong:
sudo bootc rollback && sudo systemctl reboot
```

Rebuild the home-manager generation after the switch so the nixGL wrappers
match the new reality: `ENABLE_NVIDIA=false ~/Documents/.dotfiles/setup/hm.sh`.

---

## What this analysis does *not* cover

**Updated 2026-12-03: it has now run on real hardware once, and wifi
failed.** The cause was found and fixed — `NetworkManager-wifi` and
`wireless-regdb` were both absent, so NetworkManager could not manage the
AX201 and cfg80211 had no regulatory domain, even though the driver and
firmware were correct. 279 KiB, added to `10-packages.sh`. The rollback
worked exactly as designed.

That is one capability verified-and-fixed out of several. Audio, Bluetooth
and the panel on this machine remain unverified. What was
verified here is that firmware *packages* exist for each device in this
laptop — not that WiFi associates, that audio plays, or that the panel comes
up. Those are only answerable by booting it.

The rollback deployment is the mitigation, and it is why step 1 keeps the
booted deployment rather than the older one.

Two open decisions before this is ready:

- **Do you need VMs?** If yes, the image needs the virt stack back first.
- **Do you need the NVIDIA GPU?** If yes, this image is the wrong target —
  it has no path to a proprietary driver.
