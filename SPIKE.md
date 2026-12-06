# Spike: fedora-bootc instead of the ublue base

Branch `spike-fedora-bootc`. Question being answered: **how much of the image
is ublue, and what breaks without it?**

---

## Why

Measured compressed sizes:

| | layers | compressed |
| --- | --- | --- |
| `ghcr.io/ublue-os/base-main:latest` | 259 | **3.107 GB** |
| `quay.io/fedora/fedora-bootc:45` | 65 | **1.069 GB** |

Our own layer is **483.5 MB — 13.5%** of `minimal-tty`'s 3.590 GB. Trimming
packages cannot be drastic; only the base can. Difference: **2.04 GB**.

---

## Where ublue's extra ~2 GB goes

Its own label says it: *"A base Universal Blue base image with batteries
included"*. Neither image ships a desktop — that is not the difference.

**Firmware is the single biggest item.** Fedora 45 splits firmware into 17
packages totalling **620.5 MB**. fedora-bootc ships 16 of them totalling
**~309 MB**; ublue ships effectively everything. base-main's largest layer is
799.2 MB (25.7% of the image), which lines up with firmware — inferred from
size, not proven.

Present in F45 but **absent from fedora-bootc**:

```
175.8 MB  qcom-firmware
 74.7 MB  mrvlprestera-firmware      Marvell switch ASICs
 65.7 MB  iwlwifi-mvm-firmware       Intel wireless  <-- we need this
          iwlwifi-dvm-firmware
          qed-firmware
```

The rest of the gap is RPMFusion codecs (upstream Fedora cannot legally ship
them), mesa-freeworld, and container tooling.

---

## What fedora-bootc actually contains

Verified with `rpm -q` inside the image. 540 packages total.

| | present |
| --- | --- |
| `podman` 6.2.1, `toolbox` 0.3 | yes |
| `bootc` 1.17.1 | yes |
| `kernel-core` / `kernel-modules-core` 7.3.6 | yes |
| `linux-firmware` 20261124 | yes |
| `NetworkManager` 1.58.1, `systemd` 262.1, `dnf5` 5.4.8.0 | yes |
| `ffmpeg-free` | **no** |
| `mesa-freeworld` | **no** (RPMFusion only) |
| `distrobox` | **no** |
| `flatpak` | **no** |
| `just` / `ujust` | **no** |
| `mesa-dri-drivers`, `wpa_supplicant`, `greetd`, `tuigreet` | no — already on our install list |

So podman and the bootc tooling come for free.

---

## Changes on this branch

1. **Base swapped.** `SOURCE_REGISTRY` is a new `ARG` — fedora-bootc does not
   live under `ghcr.io/ublue-os`.
2. **`ujust` reimplemented.** `system_files/usr/bin/ujust` wraps plain `just`;
   `build_files/25-ujust.sh` aggregates `/usr/share/ublue-os/just/*.just` into
   `/usr/share/ublue-os/justfile` and **validates the recipes parse at build
   time**, so a broken justfile fails CI rather than a user's machine. Recipe
   names, arguments and behaviour are unchanged.
3. **`just` + `flatpak` re-added.** flatpak is required by the
   `install-custom-flatpaks` recipe and the `custom-flatpaks-*.list` files.
4. **`iwlwifi-mvm-firmware` re-added — the critical one.** This machine's
   wireless is an Intel CNVi `[8086:02f0]` on `iwlwifi` (`wlp0s20f3`).
   Without it the laptop boots with **no wifi**, and on a bootc system there
   is no network left to fix it from. Ethernet (`r8169`) would survive.
5. **`mesa-vulkan-drivers` dropped** (187.8 MB installed, the largest single
   package the image pulled). aquamarine renders with OpenGL ES, and Bazzite's
   gaming stack went with the base swap.

---

## Build findings (first CI run)

The first build failed at `30-services.sh`:

```
+ systemctl disable plymouth-quit-wait.service
Failed to disable unit: Unit plymouth-quit-wait.service does not exist
```

**fedora-bootc ships no plymouth at all** (0 plymouth units) -- another ublue
addition. Disabling a missing unit is a hard error under `set -e`, so the
build died. Fixed with a `disable_if_present` guard rather than `|| true`,
which would also have swallowed genuine failures.

The first attempt at that guard used `systemctl cat`, which **does not work**:
verified against fedora-bootc:45, it exits 0 for a unit that does not exist,
so the guard passed straight through and the build failed identically. Only
`systemctl list-unit-files --no-legend <unit>` distinguishes them — empty
output means absent. Test any unit-existence check against the actual base
before trusting it.

Two things the same run confirmed, both previously untested:

- `systemctl enable greetd` created
  `/etc/systemd/system/display-manager.service -> greetd.service`, so greetd
  **does** alias display-manager and `graphical.target` will pull it in
- `25-ujust.sh` ran clean, so aggregating the justfile and validating it with
  `just --summary` both work on a base with no ublue tooling

Also verified present in fedora-bootc: `curl` (needed by `40-nix.sh`),
`setcap`, `rpm`, `dnf5`, and `NetworkManager-wait-online.service`.

---

## Still lost, not yet decided

- **Codecs.** No `ffmpeg-free`, no RPMFusion, no mesa-freeworld. Hardware video
  decode and most media playback will be worse or absent. Fixable via Flatpak
  (which bundles codecs), via Nix, or by adding `ffmpeg-free` back.
- **distrobox.** Not currently in our package list, so nothing regresses — but
  it was available on the ublue base and will not be here.
- **Whatever else ublue layered on that we never noticed.** This is the real
  risk of the spike and the reason to boot it before trusting it.

---

## Boot findings

### The `libvirt` group disappears with the virt stack

The first attempt to build a bootable disk from the spike image failed in four
seconds:

```
useradd --root /run/osbuild/tree --groups wheel,libvirt ... mshnwq
returned non-zero exit status 6
```

`useradd` exit 6 is *group does not exist*. The `libvirt` group is created by
the libvirt packages, which this variant archives, so **any image
customisation that puts a user in the `libvirt` group now fails the entire
build** — not at boot, but at image-assembly time.

This affects kickstarts, `disk.toml` customisations and anything else that
assigns groups. Groups that still exist: `wheel`, `kvm`, `greetd`, `video`,
`render`, `input`. Notably **`kvm` survives** — it comes from systemd, not the
virt packages, which is consistent with a Nix-provided qemu still being able
to use KVM.

Nothing committed to this repo is affected; the only reference was in the
gitignored local VM config. Worth knowing before anyone writes one.

No amount of resolving dnf transactions would have surfaced this. It took
trying to build a disk.

### `/usr/local` is read-only on fedora-bootc — this breaks `install-nix`

The most consequential finding of the spike, and it only appeared on a booted
system.

```
ublue base-main :  /usr/local -> ../var/usrlocal    symlink, writes land in /var
fedora-bootc    :  /usr/local                        real dir under READ-ONLY /usr
```

The Determinate Nix installer writes `/usr/local/bin/determinate-nixd`. On
ublue that works. On fedora-bootc it fails:

```
Action `provision_determinate_nixd` errored
Remove file `/usr/local/bin/determinate-nixd`
```

`ujust install-nix` is the foundation of the whole Hyprland setup, so without
a fix this image cannot reach a desktop at all.

The failure is also *silent and confusing*. It half-installs: writes
`/nix/receipt.json`, bind-mounts `/var/lib/nix` over `/nix`, leaves
`/nix/store` empty — and the bind mount **shadows** the
`determinate-nix-installer.sh` that `40-nix.sh` staged, so re-running gives

```
/nix/determinate-nix-installer.sh: No such file or directory   (exit 127)
```

which says nothing about the real cause. (Confirmed: `nix-installer
uninstall` removes the mount and the staged script reappears.)

**Fixed** by `build_files/05-ostree-layout.sh`, which replaces `/usr/local`
with the ostree-standard symlink to `../var/usrlocal` before anything installs
into it, plus a tmpfiles entry creating `/var/usrlocal`. It runs first and
refuses to act if `/usr/local` contains files.

**Verified on a booted VM** from the fixed image (commit `f96eedb`):

```
Nix was installed successfully!

/usr/local/bin/determinate-nixd -> /var/usrlocal/bin/determinate-nixd
/nix/store entries : 82          (was 0)
nix-daemon         : active
nix                : Determinate Nix 3.24.3 / 2.35.6
/nix mount         : /dev/vda4[...deploy/default/var/lib/nix] btrfs
```

The write that previously failed now resolves through the symlink into `/var`.

### `git` is absent, and the recipes assume `~/.config` exists

`ujust install-dotfiles` failed on two counts:

```
git NOT present
install-dotfiles: /var/home/mshnwq/.config/dotdir: No such file or directory
```

**`git` is not in fedora-bootc at all** — ublue's bases provided it. Two
recipes `git clone`: `install-dotfiles` and `install-cpu-governor`. Fixed by
adding **`git-core`** (29 MB, 1 package) rather than full `git` (49 MB, 7
packages); it provides the binary, and nothing here uses the porcelain.

Separately, the recipes do `echo ... > "$HOME/.config/<file>"` without
creating `~/.config`. On a fresh account that directory does not exist until
something makes it — on the ublue images a desktop session always had. On a
slim image nothing has, so the redirect fails before the clone is even
attempted. **This is a latent bug on every variant**, including `main`; it
was simply never reachable there. Fixed with `mkdir -p "$HOME/.config"` in
both recipes.

### `ujust install-nix` is not re-runnable — unfixed

Independent of the above, and present on **every** variant including `main`:
the recipe runs a script that the install itself hides behind a bind mount, so
a second run fails with a misleading "No such file or directory". It should
detect an existing install and repair or report, rather than exit 127.

### Reaching a desktop: three more problems, none of them the image

With `install-nix` and `install-dotfiles` working, the remaining failures were
all outside the image. Recorded because they cost real time to find.

**1. The VM had no 3D acceleration — my error, not a defect.**

Hyprland got past DRM this time (`drm: gpu /dev/dri/card1 becomes primary
drm`) and then died one layer up:

```
Couldn't open a GBM device at fd 27
Cannot create a GBM Allocator: gbm failed to create a device
```

The image's mesa is complete — 66 DRI drivers including `virtio_gpu_dri.so`
and `kms_swrast_dri.so`. The VM simply had no GL-capable device, because it
was created without virgl:

```xml
<video><model type='virtio'/></video>     <!-- no accel3d -->
<graphics type='spice'/>                  <!-- no <gl enable='yes'/> -->
```

Recreate with `--video virtio,accel3d=yes --graphics spice,gl.enable=yes`.
The guest then reports `[drm] features: +virgl +edid` instead of falling back
to `simpledrm`. Note `gl.enable=yes` implies `listen=none`, so SPICE has no
socket and plain `virt-viewer` reports "No graphical display found" —
use `virt-viewer --attach`, or set `listen=socket`.

**2. nixGL configuration lived inside the mpv module.**

`programs/mpv/default.nix` is the only file setting
`targets.genericLinux.nixGL`. Commenting out `mpv` to get a build through
therefore removed `nixGL.packages` — and **`config.lib.nixGL.wrap` is the
identity function when that is unset**. No warning, no error: Hyprland simply
built unwrapped, with nothing matching `/nix/store/*nixGL*` and
`start-hyprland` resolving to the raw binary.

Global GPU configuration should not be coupled to whether a media player is
enabled. Worth lifting out of that module.

**3. `pcre` has TWO paths into nixGL, and `follows` only fixes one.**

```nix
targets.genericLinux.nixGL.packages = inputs.nixgl.packages;   # follows fixes this
home.packages = [ nixgl.auto.nixGLDefault nixgl.nixGLIntel ];  # comes from the OVERLAY
```

The overlay (`inputs.nixgl.overlay`) instantiates nixGL against the *user's*
`pkgs`, which follows `nixpkgs-unstable` — where `pcre` was removed on
2026-10-25. Changing `inputs.nixpkgs.follows` has no effect on that path, so
the same error returns with a different stack trace
(`home.activation.installPackages` rather than the hyprland module).

Resolved by moving the `nixgl` input to upstream `guibou/nixGL`, which does
not have the problem. An overlay restoring `pcre` from `nixpkgs-stable` would
also work and fixes the whole class.

---

### The root filesystem is composefs, so the `/` line in `/etc/fstab` is a lie

`systemd-remount-fs.service` fails on every boot:

```
mount: /: fsconfig() failed: overlay: No changes allowed in reconfigure.
```

`/etc/fstab` is inherited from the Bazzite install (anaconda wrote it in
September 2025, `bootc-fstab-edit.service` touched it later) and still says

```
UUID=eb154abc-… / btrfs subvol=root,…,ro 0 0
```

but on this image `/` is a composefs overlay, not that btrfs subvolume.
`systemd-remount-fs` reads fstab, tries to re-apply those options to the
mounted `/`, and overlayfs refuses any reconfigure. Harmless — it fails
*after* the root is already mounted correctly — but it is a permanent red
`systemctl --failed` entry. Commenting the `/` line out is the fix; `/boot`,
`/boot/efi`, `/home` and `/var` lines must stay.

This is **per-deployment**: `/etc` is not shared, so the edit only affects the
deployment it is made from, and ostree's 3-way `/etc` merge carries it into
later deployments built from that one. Rolling back to Bazzite gets Bazzite's
own untouched fstab.

### `/opt` is a real directory, so anything installed there breaks

Exactly the `/usr/local` problem in `05-ostree-layout.sh`, one directory over.
ublue ships `/opt -> var/opt`; fedora-bootc leaves `/opt` a real, empty,
read-only directory. `/var/opt` is shared across deployments and still holds
everything installed under Bazzite, but nothing can reach it.

auto-cpufreq is the visible casualty — its installer-written unit in
`/etc/systemd/system` fails five times then hits the start limit:

```
auto-cpufreq.service: Unable to locate executable '/opt/auto-cpufreq/venv/bin/python'
auto-cpufreq.service: Main process exited, code=exited, status=203/EXEC
auto-cpufreq.service: Start request repeated too quickly.
```

while `/var/opt/auto-cpufreq/venv/bin/auto-cpufreq` is sitting right there.
Fixed in `05-ostree-layout.sh` by making `/opt` the same symlink ublue uses;
`/var/opt` is already created by the base's `rpm-ostree-autovar.conf`, so no
tmpfiles entry is needed.

**That fixes the path, not auto-cpufreq.** The venv is stale — `pyvenv.cfg`
says `version = 3.14.0` and `lib/` holds `python3.13`/`python3.14`, while the
image ships 3.15.2 and `venv/bin/python3 -> /usr/sbin/python3 -> python3.15`.
Once `/opt` resolves, the unit clears 203/EXEC and fails on imports instead.
It needs reinstalling under the new interpreter, or replacing with something
the image provides. Disabling the unit is the right move until then.

**Replaced, not reinstalled** — see "Replacing auto-cpufreq" below. The venv
and the `/opt` symlink that makes it reachable both stay, because removing
state from `/var/opt` is not this branch's business, but nothing in the image
runs them any more.

### Replacing auto-cpufreq: two sysfs writes beat a Python daemon

**Resolved 2026-12-05.** auto-cpufreq is gone and nothing was reinstalled in
its place. The replacement is `/usr/libexec/mshnwq-os/cpu-power`, run by
`cpu-power.service` at boot and after every resume.

The machine was genuinely overheating, and the counters say so rather than the
fans:

```console
$ for c in 0 1 2 3; do cat /sys/devices/system/cpu/cpu$c/thermal_throttle/core_throttle_count; done
2134
7246
1805
6219
```

17,404 throttle events across four cores in one 4h53m session, sitting at
71–75 °C. This is an i7-10510U: a **15 W** part that firmware lets burst to
**44 W** in a 2.4 ms window, boosting to 4.9 GHz. A thin chassis cannot answer
a 44 W spike, so the die reaches PROCHOT, drops to ~700 MHz, cools, and
repeats.

Both relevant knobs turned out to be writable — worth checking first, because
firmware locks them on plenty of machines:

| knob | path | state |
|---|---|---|
| PL1, sustained | `intel-rapl:0/constraint_0_power_limit_uw` | 15 W, writable |
| PL2, burst | `intel-rapl:0/constraint_1_power_limit_uw` | 44 W, writable |
| EPP | `cpu*/cpufreq/energy_performance_preference` | `balance_performance`, writable |

The policy caps **PL2 to 30 W and sets EPP to `balance_power`, leaving PL1
alone**. That matters: a long compile is limited by the sustained budget, so
capping the burst costs it nothing measurable, and the burst is what was
producing the heat. Measured immediately after, under a `nix` build pinned at
100%:

```
package 75 °C -> 70–73 °C,  0 throttle events in 60 s
```

`ujust boost [MINUTES]` lifts the cap to the firmware default; `ujust cool`
puts it back, as does the next suspend or reboot. `thermald` stays enabled and
remains the safety net underneath.

**Revised 2026-12-06, after a build hit 92 C.** The policy now caps PL1, the
sustained budget, as well as PL2. Two observations and the arithmetic between
them:

| observation | implied thermal resistance |
|---|---|
| build at PL1 15 W settling at 92 C | **4.47 C/W** |
| idle sample, 4.46 W at 78 C | 11.88 C/W |

Those disagree by 2.7x, and the loaded figure is the trustworthy one: 4.5 C/W
is normal-to-mildly-poor for a thin U-series chassis, where healthy is 3-5.
The idle sample was taken five minutes after a hot session and was **heat soak
decaying, not a steady state** — a conclusion of "the cooling is broken" was
drawn from it and then withdrawn. A real idle baseline needs ~20 minutes of
quiet; if it settles above ~60 C, then dust or paste is the answer.

From 4.5 C/W over a 25 C ambient, with Tjmax 100 C for this part:

| mode | PL1 | predicted under sustained load | cost |
|---|---|---|---|
| `boost` | 15 W (firmware default) | ~92 C | none; 8 C from Tjmax |
| `cool` (default) | 12 W | ~79 C | ~1/5 off a long compile |
| `cooler` | 10 W + 60% max freq | ~70 C | ~1/3 off |

Interactive feel does **not** scale with PL1 — that comes from the PL2 burst,
which stays at 30 W in `cool`. This is why a 12 W ceiling costs a fifth of a
compile but changes very little about using the machine.

PL1's firmware default, unlike PL2's, *is* discoverable
(`constraint_0_max_power_uw` reads 15 W), so `boost` restores the real value
instead of a hardcoded one.

Three things this turned up that are worth keeping:

- **`constraint_1_max_power_uw` reads 0 on this machine**, so the firmware
  default PL2 is not discoverable at runtime. The 44 W restore value had to be
  read off the machine *before* changing anything and hardcoded. Read defaults
  before you overwrite them.
- **`core_throttle_count` is per physical core, and every SMT sibling exposes
  its own copy.** Summing `/sys/devices/system/cpu/cpu*/` blindly reported
  exactly twice the real figure on this 4-core/8-thread part. The script keys
  on `package:core` and counts each core once.
- **A unit that must also run on resume cannot use `RemainAfterExit=yes`.**
  With it the unit stays `active (exited)` and systemd treats the start on
  resume as a no-op, so the policy would never be re-applied after the first
  suspend. `After=` plus `WantedBy=` the sleep targets, and no
  `RemainAfterExit`, is the combination that works.

### Dropping NVIDIA let nouveau bind the MX250 — and it oopses

The one that actually costs something. Full write-up in `MIGRATION.md`; the
short version:

The proprietary driver's `/usr/lib/modprobe.d/nvidia.conf` opened with
`blacklist nouveau` / `blacklist nova-core`, commented *"for example on
Optimus laptops where the Nvidia card is not driving the main display"*.
Dropping NVIDIA dropped that file, nothing replaced it, and nouveau now probes
a GP108M that answers every MMIO read with zero:

```
nouveau 0000:02:00.0: fb: 0 MiB GDDR5
nouveau 0000:02:00.0: bus: MMIO read of 00000000 FAULT at 6013d4 [ PRIVRING ]
BUG: unable to handle page fault for address: ffffcf61ca000000
RIP: 0010:ioread32+0x32/0x60
 gp102_acr_wpr_patch+0xe5/0x1c0 [nouveau]
 nouveau_drm_probe+0xce/0x200 [nouveau]
```

Every spike boot carries this trace and ends up with
`/proc/sys/kernel/tainted = 128` (`TAINT_DIE`); the Bazzite boot before them
does not. The dGPU keeps a half-initialised driver bound and therefore has no
working PM path, so **suspend hard-freezes the machine** — and because the
freeze happens after journald is frozen, not one boot's journal contains a
suspend record even though the sleep key was pressed repeatedly. The symptom
destroys its own evidence.

Fixed by `system_files/usr/lib/modprobe.d/10-blacklist-nouveau.conf`.

The generalisable lesson, and a sibling of the WiFi one: **removing a driver
also removes the configuration that driver shipped.** The checklist asked what
NVIDIA *provided* (CUDA, offload, `nvidia-smi`) and answered honestly. It did
not ask what NVIDIA *suppressed*.

---

## Downstream findings (dotfiles, not the image)

Getting from "image boots" to "desktop works" surfaced a series of problems in
the *configuration*, not the image. Recorded because they all share one shape
and will bite on any fresh install.

### Evaluation-time reads of runtime state

Three instances of the same bug class. Each works on a machine where the state
happens to exist, and fails on a clean one:

| where | problem |
| --- | --- |
| `programs/obsidian/plugins.nix:171` | `builtins.readFile` of a **sops secret** that only exists after activation — and the recipe runs with `ENABLE_SOPS=false` |
| `programs/pywal.nix:23` | `builtins.pathExists` is **true for directories**; a stray empty `~/.config/builddir` made `readFile` fail with "is not a regular file" |
| `programs/mpv/default.nix` | `config.lib.nixGL.wrap` is the **identity function** when `nixGL.packages` is unset — no warning |

The nixGL one was the most expensive: the only `targets.genericLinux.nixGL`
block lived inside the mpv module, so commenting out mpv silently stopped
wrapping Hyprland, which then failed with `gbm failed to create a device`.
**Moved to `user.nix`** beside `targets.genericLinux.enable`.

### `pcre` reaches nixGL by two routes

`inputs.nixpkgs.follows` fixes only one of them:

```nix
targets.genericLinux.nixGL.packages = inputs.nixgl.packages;   # follows fixes this
home.packages = [ nixgl.auto.nixGLDefault nixgl.nixGLIntel ];  # comes from the OVERLAY
```

The overlay instantiates nixGL against the user's `pkgs` (unstable, where
`pcre` was removed 2026-10-25), so the same error returns with a different
stack trace. Resolved by moving the input to upstream `guibou/nixGL`.

### Binary caches evict; patched packages never hit them

| package | behaviour |
| --- | --- |
| `hyprland` v0.56.0 (2026-07-20) | **evicted** from cachix — rebuilt from source |
| `hyprland` v0.57.2 (2026-11-09) | cached: 160 paths fetched, 0 built |
| `yazi` v26.1.4 (`3c39a32`) | **not in `yazi.cachix.org`** (404) — rebuilt from source, dragging in the whole Rust toolchain |
| `yazi` v26.9.1 (`8dd895c`) | cached: `nix build --dry-run` has nothing to build, narinfo 200 |

Bumping hyprland turned a ~40 minute compile into a 196 MiB download.

**yazi had TWO independent causes, and fixing either alone is not enough.**

1. **The config patched the source.** `programs/yazi/default.nix` set
   `package = patched-yazi`, an `overrideAttrs` that rewrites
   `yazi-fs/src/cha/kind.rs` (to show Obsidian's `_templates` /
   `_attachments`). Any patch changes the derivation hash, so no upstream
   cache can ever hit. Switching to the plain
   `inputs.yazi.packages.<sys>.default` removes this cause -- at the price of
   losing the dotfile-visibility patch.
2. **The pinned tag is not in the cache anyway.** Measured 2026-12-01 against
   the *unpatched* package straight from the yazi flake:

   ```
   nix build --dry-run github:sxyazi/yazi/v26.1.4#default   -> 5 derivations will be built
   nix build --dry-run github:sxyazi/yazi/v26.9.1#default   -> nothing to build
   ```

   Confirmed by narinfo, independent of local store state:

   ```
   v26.1.4 out -> yazi.cachix.org : HTTP 404
   v26.9.1 out -> yazi.cachix.org : HTTP 200
   ```

   v26.8.15 (60 to build) and v26.5.6 (109 to build) are *not* covered, so
   this is not simply "newer is better" -- it has to be probed per tag, the
   same way hyprland was.

So the fix is unpatched **and** on v26.9.1. It matters more than it looks:
yazi is the only thing in the *minimal* profile that needs `rustc`, so a
cached yazi removes the Rust toolchain from that closure entirely.

Measured end to end on the minimal profile with yazi at v26.9.1, sops
secrets empty and `ENABLE_SOPS=false`, the whole generation needs only
home-manager's own glue built:

```
these 8 derivations will be built:
  hm-session-vars.sh  hm_.configzsh.zshenv  home-manager-path
  activation-script   hm_.configzsh.zprofile  home-manager-files
  hm-putter.json      home-manager-generation
```

Nothing else -- no yazi, no rustc, no `sops-install-secrets`.

**Metric warning.** `nix-store -q --requisites <drv>` is the wrong way to
check this. A derivation's closure always contains its compilers whether or
not the outputs get substituted -- it reported 30 rust paths both before and
after the bump. Use `nix build --dry-run` and read "will be built" versus
"will be fetched".

**Method note, worth remembering.** An earlier revision of this section
claimed `patched-yazi` was dead code "referenced nowhere". That was wrong:
the grep ran against a working tree where the line had already been edited
to `.default`, while the committed file still said `package = patched-yazi`.
Grep `git show HEAD:<path>`, not the working tree, when the question is what
the configuration has actually been doing.

### dunst: package installed, service never enabled

`notify-send`/`dunstify` failed with
`GDBus.Error:org.freedesktop.DBus.Error.ServiceUnknown`. The D-Bus service
file declares `SystemdService=dunst.service`, so D-Bus delegates activation to
systemd — and no such unit existed, because the config installed the *package*
without `services.dunst.enable`. `XDG_DATA_DIRS` was correct all along.

Note the home-manager module only writes `dunstrc` when `settings != {}`, so
leaving `settings` unset lets the pywal-generated file keep ownership.

### sops-nix has a cache, and `follows` can defeat it

`sops-install-secrets` was building from source. sops-nix does publish a
binary cache, declared in its own `flake.nix`:

```nix
nixConfig.extra-substituters = [ "https://cache.thalheim.io" ];
nixConfig.extra-trusted-public-keys = [
  "cache.thalheim.io-1:R7msbosLEZKrxk/lKxf9BTjOOH7Ax3H0Qj0/6wiHOgc="
];
```

**Those have to be added to the TOP-LEVEL flake's `nixConfig`.** Nix only
offers the top-level flake's `nixConfig` for acceptance; a transitive input's
is ignored. That is why sops was building despite sops-nix declaring the
cache itself -- the substituter was simply never configured, and the trusted
settings listed only the three caches from this repo's own flake.

One thing to check before expecting hits. Nix names every build by a hash of
*all* its inputs, including which nixpkgs was used, and a cache is a lookup
keyed by that hash:

```
upstream CI builds against ITS pinned nixpkgs  -> hash ABC -> in the cache
you build against the same nixpkgs             -> hash ABC -> HIT
you build against YOUR nixpkgs (via follows)   -> hash XYZ -> MISS, built locally
```

So `inputs.nixpkgs.follows = "nixpkgs"` on an input defeats that input's
cache. It is often worth it -- one nixpkgs in the closure, consistent library
versions -- but it is a trade.

**Correction, measured 2026-12-01: adding the substituter is NOT enough, and
`follows` was never the problem here.** `sops-nix` has no `follows` in this
repo, the cache is configured and reachable
(`cache.thalheim.io/nix-cache-info` -> 200, key present in
`/etc/nix/nix.custom.conf`), and `sops-install-secrets` still builds. Asking
upstream's own flake, with upstream's own nixpkgs, at three different revs:

```
$ nix build --dry-run github:mic92/sops-nix/d5abe5e53200#sops-install-secrets
this derivation will be built:          # locked HEAD, 7 days old
$ ... /7c637afdccdf#sops-install-secrets
this derivation will be built:
$ ... /89a234ce2daf#sops-install-secrets
these 2 derivations will be built:
```

The narinfo for the locally built output is 404 on `cache.thalheim.io` and on
`cache.nixos.org`. **A flake advertising a cache does not mean the cache is
populated for the attribute you need.** The original reasoning inferred the
fix from the `nixConfig` declaration instead of querying the cache.

**The cache that does serve it is `nix-community.cachix.org`.** Probing every
plausible host for the exact output the home-manager module builds
(`10qi0pw9...-sops-install-secrets-0.0.1`):

| cache | |
| --- | --- |
| `cache.thalheim.io` | 404 |
| `cache.nixos.org` | 404 |
| `cache.flakehub.com` | 401 (auth) |
| `install.determinate.systems` | 404 |
| **`nix-community.cachix.org`** | **200**, signed `nix-community.cachix.org-1:` |

Public cache; key confirmed from
`https://nix-community.cachix.org/api/v1/cache/nix-community`:

```
nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs=
```

It is now in the `install-nix` recipe. Note it holds the derivation **the
home-manager module produces**, not the one upstream's own flake attribute
produces -- those are different drvs that happen to share an output path
(`hashDerivationModulo` collapses fixed-output inputs like the Go vendor
hash):

```
upstream  packages.x86_64-linux.sops-install-secrets  jvwkjiyxqjcc...drv -> bk1a2rgc... (404 everywhere)
yours     via homeManagerModules.sops                 fx2did26p6r7...drv -> 10qi0pw9... (200 at nix-community)
```

Which is why probing *your* output path is the only reliable test. Probing
upstream's attribute would have said "not cached" and been misleading.

`cache.thalheim.io` has since been **dropped from the recipe**: it served
nothing this image needs, and leaving it in only invited the same wrong
inference again. The dotfiles flake `nixConfig` still lists it and still
lacks `nix-community.cachix.org`, so the two lists are out of step -- which
matters only on a machine not running this image, where the flake's copy is
all there is.

Note also that a recipe change reaches **new installs only**.
`install-nix` writes `/etc/nix/nix.custom.conf` at install time, so an
existing machine needs that file edited and `nix-daemon` restarted.

### stow and home-manager both claim the same 17 files

`install-dotfiles` runs `stow.sh`, which creates symlinks that
`pywal.nix`'s `walLinks` also declares — all 17 pointing at the same
`~/.cache/wal/*` targets. home-manager then refuses:
`Existing file ... would be clobbered`. **Every fresh install hits this**, in
that recipe order, on any machine. One source of truth per file is the fix:
stop stowing the paths home-manager already declares.

---

### The flake root must be the git repo, not the stow target

`install-home-manager` runs `nix run home-manager -- switch` with no
`--flake`, so home-manager uses `~/.config/home-manager`. stow fills that
directory with **relative** symlinks pointing back out of it:

```
overlays -> ../../Documents/.dotfiles/config/home-manager/overlays
```

Nix copies a path flake's tree into the store, symlinks and all, and the
relative target then resolves against the store path instead:

```
store copy:   /nix/store/<hash>-source/overlays
../../ from   /nix/store/<hash>-source/   =>  /nix/
resolves to:  /nix/Documents/.dotfiles/config/home-manager/overlays
error: path '/nix/Documents/.dotfiles/config/home-manager/overlays/default.nix' does not exist
```

It works anyway **as long as `flake.nix` itself is also a symlink** — nix
follows it and treats the real repo as the flake root, where every path is a
real file. It breaks the moment a real `flake.nix` appears in the stow
target, because then that directory *is* the root. Evaluating both roots
side by side:

```
~/.config/home-manager                   -> error: path '/nix/Documents/...' does not exist
~/Documents/.dotfiles/config/home-manager -> gets right past it
```

**How it happens in practice:** editing a file under a stowed *directory*
symlink (`programs/pywal.nix`) writes through to the repo, which is correct.
Copying a file over a stowed *file* symlink (`flake.nix`, `user.nix`)
replaces the link. A patch that touches both lands half in the repo and half
in `~/.config`, and the flake root silently moves.

Keep edits in `~/Documents/.dotfiles`. The durable fix is for
`install-home-manager` to pass `--flake "$DOTDIR/config/home-manager#mshnwq"`
using the `~/.config/dotdir` pointer the other recipes already read, so the
root is explicit and independent of the stow layout. **Not done yet.**

### A flake cannot see an untracked file

Adding `programs/virt.nix` to the dotfiles and importing it failed with

```
error: undefined variable 'virt'
       at /nix/store/<hash>-source/user.nix:...
```

The store path in that error is the tell. Nix copies a *git* path flake into
the store by asking git what the tree contains, so an untracked file is simply
not in the copy. `user.nix` was the edited one -- it is tracked, so its import
of a file that does not exist in the store evaluated against nothing.

The file existed, the path was right, the syntax was right, and `ls` agreed.
Nothing about the message points at git, and the natural next move -- re-read
the file, check the import name, check the attribute set -- investigates the
copy Nix never made.

`git add -N` is enough: it records the path in the index without staging
contents, which is all the flake needs to include it.

```console
$ git add -N config/home-manager/programs/virt.nix
$ home-manager switch        # now evaluates
```

Two rules that follow:

- a new module file is not usable until git knows about it, even unstaged
- an error naming `/nix/store/<hash>-source/...` is about the store copy, not
  the working tree, so compare the two before debugging the file

This is the same class of problem as the stow/flake-root trap above: the tree
Nix evaluates is not the tree you are editing.

### `flake.lock` is gitignored, so every clone re-resolves

`.gitignore` has `**/*.lock`, which matches
`config/home-manager/flake.lock`. Nothing pins the inputs, so a fresh clone
resolves `nixpkgs-unstable` to whatever is tip that day and `sops-nix` to
whatever is on master. Three separate symptoms traced back to this:

- `sops-install-secrets` rebuilt on each fresh install, because a newly
  resolved rev is the case least likely to be in any cache
- 291 derivations to build on a first `install-home-manager`, most of which
  would have been cache hits against a pinned nixpkgs
- "it worked yesterday" carrying no information

A tracked file is not affected by `.gitignore`, so `git add -f` once is
enough — but add `!config/home-manager/flake.lock` under the pattern so the
intent is visible and `**/*.lock` keeps covering everything else.

**Watch out when capturing a patch from a machine running these dotfiles.**
`programs/default.nix` sets `diff.external = difft`, so `git diff` emits
human-readable difftastic output that `git apply` cannot consume. Use
`git diff HEAD --no-ext-diff --binary`. And a gitignored or untracked file
(`flake.lock`) appears in no diff at all — copy it separately or
`git add -N` first.

### Theming moved into the pywal module

What `setup/theme.sh` did is now `setupRice`, an activation script in
`programs/pywal.nix`, so it runs as part of `install-home-manager` and the
`install-rice` recipe is gone. Each step is guarded by the artefact it
produces rather than by one "have I run" flag, so an interrupted first run
resumes instead of being skipped:

| step | guard |
| --- | --- |
| `~/.config/dots/.rice` = `default` | file absent |
| `~/.config/dots/rices/.wall` | file absent |
| clone `mshnwq/themes`, flatten into `rices/` | `rices/.themes-installed` absent |
| `wal -nsti "$wall"` | `~/.cache/wal/colors` absent |

The clone goes to a scratch path first so a half-finished clone cannot be
mistaken for a finished install, and retries 3x. Nothing aborts the
activation: a failed step warns and leaves its guard unsatisfied, so it
retries on the next switch.

`pywalfox install` is deliberately **not** carried over —
`programs/firefox/shyfox.nix` already installs that native-messaging
manifest declaratively and `thunderbird.nix` sets `nativeMessagingHosts`.

Measured on the minimal profile with yazi at v26.9.1 and no sops secrets,
the whole generation needs only home-manager's own glue built — 8
derivations, no yazi, no rustc, no `sops-install-secrets`.

### The wallpaper cannot be set at activation time

`wal -sti` generates colours *and* sets the wallpaper. Activation runs in a
TTY, where pywal refuses:

```
wallpaper: Wallpaper setting not supported for 'tty' session type
```

Colours are generated, the wallpaper is not — and because the guard is
`~/.cache/wal/colors`, which now exists, `wal` never runs again and the
wallpaper is skipped **permanently**. Colour generation is an activation
concern; setting a wallpaper is a session concern, and one guard cannot
cover both. `setupRice` therefore passes `-n`.

The first attempt at the session half was a hyprland `exec-once`. It does
not work, and the reason is worth recording: this config is
`configType = "lua"`, and Hyprland wraps command strings for Lua
evaluation, so nested shell quoting breaks:

```
error: 3 [string "return hl.dispatch(exec sh -c 'w="$HOME/.conf..."]:1: ')' expected near 'sh'
```

That is presumably why every other entry in `configs/autostart.lua` calls a
script from `~/.local/bin/executer/` instead of inlining shell. A script in
that list does work in isolation, but whether the list runs at login could
not be confirmed — `waybar.sh --bluetooth stop` calls `_start`, waybar is
installed, and waybar was not running.

Confirmed 2026-12-05: the list does run at login now. waybar is up, launched
with exactly the `--config`/`--style` pair `_start` passes, and the
`"bluetooth"` module is commented out in `config.jsonc`, which is precisely
what `--bluetooth stop` does. The inference was sound — `_start` is a
kill-then-relaunch, so a running waybar is evidence the line executed. What
changed between the two observations is not recorded here, so treat the
earlier "not running" as a snapshot, not a standing fault.

The fix is a systemd user service in `pywal.nix` instead:

```
Unit     After=graphical-session.target, PartOf=graphical-session.target
Service  Type=oneshot, RemainAfterExit=true, ExecStart=${pkgs.awww}/bin/awww via a wrapper
Install  WantedBy=graphical-session.target
```

It works because `hypr.nix` runs
`dbus-update-activation-environment --systemd --all`, so `WAYLAND_DISPLAY`
and `HYPRLAND_INSTANCE_SIGNATURE` reach the systemd user environment.
Three reasons it is better than the autostart route: a failure lands in the
journal instead of vanishing, `${pkgs.awww}/bin/awww` is a store path so
PATH is irrelevant, and the logic sits next to `setupRice` rather than split
across a Nix file and a stowed Lua file. It retries for 15s because
`awww-daemon` is started by hyprland, not systemd.

`RemainAfterExit=true` means `systemctl --user start` is a no-op once it has
run; use `restart` to re-apply after changing the wallpaper.

**Verified as far as a running session allows:** the unit installs, carries
the `graphical-session.target` wants symlink, and ran successfully
(`wallpaper set: .../glacier.png` in the journal). It fired from
`home-manager switch`, not from a fresh login — that last link is
unconfirmed. Check `journalctl --user -u pywal-wallpaper -b` after a login.

### A minimal/full profile for the module set

`user.nix` splits its imports into `minimalModules` and `fullModules`,
selected by `HM_PROFILE` through `inputs'.hmProfile` in `flake.nix` — the
same mechanism as `ENABLE_SOPS`, so it needs `--impure`, which
`install-home-manager` already passes. Anything other than
`minimal`/`full` is a `throw` rather than a silent fallback.

minimal is `default hypr pywal mime vim git zsh tmux yazi` plus the
unconditional sops and which-key modules. Two of those are not obvious:

- **`pywal` is not optional** — `zsh/config.nix` and `tmux/plugins.nix` both
  read the pywal cache.
- **the `{ nvim; syncthing; which-key }` settings block cannot move to
  minimal** — `programs/obsidian/default.nix` is what *declares* those three
  options, so setting them without importing obsidian is an eval error. It
  stays with `obsidian` in the full list. Note this is a different namespace
  from `programs.which-key`, which `modules/which-key.nix` declares and which
  is imported in both profiles.

**The nixGL block had to move out of `programs/mpv/default.nix`.** That file
configured `targets.genericLinux.nixGL`; mpv is full-only, so on minimal
`config.lib.nixGL.wrap` would quietly become the identity function and
Hyprland would launch unwrapped. It lives in `user.nix` now, where the
let-binding is renamed `nixGLWrapper` because `default` collides with the
module of that name in the imports list.

Dropping sops from minimal is possible in `user.nix` alone, without touching
hypr/tmux/yazi: sops-nix's home-manager module is
`config = lib.mkIf (cfg.secrets != {})` and its `package` is only an option
default, so forcing the secret set empty disables the module and — Nix being
lazy — `sops-install-secrets` is never built. It needs
`yazi.sops.enable = false` and `tmux.tmuxp.enable = false` alongside, because
`tmux/default.nix` dereferences `config.sops.secrets.tmuxp.path` with no `?`
guard. Since `nix-community.cachix.org` serves the package, this is now
optional rather than necessary.

### Checking firmware is not the same as checking the feature works

The pre-deploy checklist asked whether firmware matched the hardware, and it
did: `iwlwifi-mvm-firmware` carries exactly the
`iwlwifi-QuZ-a0-hr-b0-77.ucode` this laptop's AX201 loads. The machine still
booted with no wifi, because the *driver* was never the missing piece — the
userspace plugin that manages the device and the regulatory database it needs
to transmit were.

The general shape, which bit twice in this image: **a runtime plugin loaded
by name is invisible to the dependency solver.** `qt6-qtwayland` was the
first case (nothing links it, so omitting it silently forces Xwayland);
`NetworkManager-wifi` is the second. Neither shows up as a missing
dependency, an unresolved symbol, or a build failure. Both only appear when
someone uses the feature.

So for each capability the machine actually needs, check the thing that
*implements* it, not the thing that sounds related:

| capability | firmware | the part that was missing |
| --- | --- | --- |
| wifi | `iwlwifi-mvm-firmware` ✓ | `NetworkManager-wifi`, `wireless-regdb` |
| wayland for Qt apps | n/a | `qt6-qtwayland` |

### Nix GUI apps need the home-manager environment, and greetd does not give it

Every rofi keybind silently did nothing -- clipboard, screenshot, buku --
while kitty, firefox and yazi binds worked. The command was not at fault:
running the identical `OpenApps --clipboard` with Hyprland's own 51-variable
environment opened rofi normally.

What finally showed it was instrumenting the script so the failure was
captured in the *bind's* context rather than a test shell's:

```
rofi stdin  : 232 bytes, 3 lines      <- input fine
rofi stdout : 0 bytes
rofi stderr : Rofi-WARNING: Failed to set locale.
```

**rofi is a Nix binary, and Nix's glibc reads locales from
`LOCALE_ARCHIVE_2_27`, not `/usr/lib/locale`.** That variable is set only in
`hm-session-vars.sh`. Reproduced exactly:

```
rofi with LOCALE_ARCHIVE + LOCALE_ARCHIVE_2_27 unset -> exit 1, "Failed to set locale."
rofi with them set                                   -> opens normally
```

Why only rofi: most programs warn and continue on a missing locale; rofi
treats it as fatal. And why it worked from a terminal: the shell sources
`hm-session-vars.sh`, so an interactive `oa --clipboard` had the variable
all along.

**The root cause is broader than the locale.** greetd execs the session
entry's `Exec=` directly -- no login shell -- so *none* of home-manager's ~38
session variables reach the compositor or anything it spawns. Measured in the
live session: `EDITOR=/usr/bin/nano` rather than `vim`, no `BROWSER`, no
locale archive.

Fixed by `system_files/usr/libexec/mshnwq-os/hyprland-session.sh`, which
sources that file and then execs `start-hyprland`; the desktop entry points
at it. Two details worth keeping:

- `set +u` around the source is required. `hm-session-vars.sh` is generated by
  home-manager and dereferences variables that may be unset -- it aborted on
  `XDG_RUNTIME_DIR: unbound variable` under `set -u`.
- The wrapper also adds the Nix profile to `PATH` and fails with a readable
  message when `start-hyprland` is absent, which closes the long-standing
  defect of advertising this session to users who have never run `ujust setup`.

**Debugging note.** Hyprland logs nothing useful here: it records no bind or
exec events, and `debug.enable_stdout_logs = true` makes it *worse* -- that
redirects logs away from the file to stdout, which under greetd goes nowhere
(the log dropped from 5068 lines to 201). `hyprctl keyword` is unavailable
with a Lua config, and `hyprctl reload` does not re-run Lua. Instrument the
script instead.

### Why a package is being built: seven distinct causes

By the end of this work every one of these had been hit at least once, and
they are *not* the same problem. Diagnosing one as another wastes hours.

| cause | example | tell |
| --- | --- | --- |
| the config patches the source | `yazi` via `overrideAttrs` | your drv differs from upstream's, always |
| the pinned tag was never cached | `yazi` v26.1.4 (v26.9.1 is) | narinfo 404 for that tag, 200 for another |
| the cache exists but lacks the attribute | `sops-install-secrets` on `cache.thalheim.io` | 404 at several revs, cache itself reachable |
| the module builds it against *your* nixpkgs | `sops-install-secrets` via the HM module | upstream's attribute and yours are different drvs |
| a **fork** instead of upstream | `devenv` | upstream's path is cached, yours 404 everywhere |
| `inputs.nixpkgs.follows` repins it | `neovim` follows `nixpkgs-old` | the input's own cache no longer matches |
| **the derivation is yours** | `dclint` in `programs/neovim/builds.nix` | not in nixpkgs at all; no cache can ever have it |

Probe `*your*` output path, not upstream's attribute. The fourth row is
exactly why that matters.

### `devenv`: a fork cost ~14 GB and a Rust bootstrap

Adding the `devenv` module took `/nix` from 9.3 GB to 25 GB and the
generation from 7.3 to 10.4 GiB. The input is a fork, with upstream
commented out directly above it:

```nix
devenv = {
  # url = "github:cachix/devenv/v2.1.2";
  url = "github:ruslanSorokin/devenv/backport/v2.1.2/feat/add-status-line-visibility-option";
};
```

`devenv.cachix.org` caches **upstream** builds, so the fork matches nothing:

```
your devenv output 9pbv4ww9...   devenv.cachix.org 404, cache.nixos.org 404, nix-community 404
upstream v2.1.2    f4jdacwy...   "this path will be fetched (29.6 MiB download)"
```

A 29.6 MiB download versus a from-source build. And because devenv is Rust
and the fork pins its own nixpkgs (`ec3063523dcd`) whose `rustc` is not
cached either, Nix **bootstrapped the compiler**:

```
rustc-bootstrap-1.94.0 / rustc-bootstrap-wrapper-1.94.0
rustc-1.95.0-x86_64-unknown-linux-gnu   (the bootstrap tarball it used)
```

Cost: devenv's own closure is 1,015.7 MiB, and 13 GB of the 25 GB store was
dead build garbage afterwards.

Options, in order: drop the fork if the
`add-status-line-visibility-option` feature is not worth ~1 GB of closure
plus a compiler bootstrap on every pin bump; or keep it and add
`devenv.inputs.nixpkgs.follows = "nixpkgs"`, since this repo's own nixpkgs
*does* have a cached `rustc` (`5 paths will be fetched, 360.2 MiB`) — that
should replace the bootstrap with a download, though it was not tested end
to end and carries the usual `follows` trade.

### `dclint`: a locally-defined derivation can never be cached

Adding the neovim module builds `dclint`. This is not a cache miss — it is
**your own package**: `programs/neovim/builds.nix:35` is a
`pkgs.buildNpmPackage` of `docker-compose-linter`, pulled in by
`programs/neovim/default.nix:9` and `:74`. Nothing but this machine ever
builds it, so no cache can hold it (404 on `cache.nixos.org`), and nixpkgs
has no `dclint` or `docker-compose-linter` of its own. 78 MB output; it
rebuilds whenever its inputs move.

Contrast `dockerfmt` in the same file: nixpkgs *does* ship it
(`dockerfmt-1.0.0`), the module already uses the nixpkgs one, and it comes
from the cache (200). **The local `dockerfmt` derivation at
`builds.nix:7` is therefore dead code** and can be deleted.

## Before deploying to real hardware

- [ ] `lspci -nn` on the target machine — the firmware set here matches *this*
      laptop only
- [x] **Wifi — failed on the first real boot, now fixed.** The driver loaded,
      the AX201 was detected and `QuZ-a0-hr-b0-77.ucode` loaded, and there
      was still no wifi: `NetworkManager-wifi` (the
      `libnm-device-plugin-wifi.so` device plugin) and `wireless-regdb`
      (`/usr/lib/firmware/regulatory.db`) were both absent. Without the
      first, NetworkManager cannot manage a wifi device at all; without the
      second, cfg80211 has no regulatory domain. Neither is pulled in here —
      in Fedora `NetworkManager-wifi` is a *Recommends of
      gnome-control-center* and `wireless-regdb` a Recommends of `iwd`, so
      Bazzite got both via its desktop stack and this image got neither.
      279 KiB for the pair; added in `10-packages.sh`.
- [x] `ujust` lists all 7 recipes; `install-nix` completes (verified
      2026-11-30 on a clean image, 82 store paths, daemon active)
- [x] `install-dotfiles` completes unaided — clone + stow
- [x] `install-home-manager` on a *clean* image — succeeded first try
      (verified 2026-12-01 on image `4091f3e`). Needed
      `nix-community.cachix.org` for `sops-install-secrets` and yazi on
      v26.9.1; with those, `ujust setup` ran all three steps unaided.
- [ ] `install-custom-flatpaks`, `set-static-ip` — never run
- [x] `install-cpu-governor` — obsolete, not fixed. auto-cpufreq is no longer
      part of this image: the recipe is a signpost that prints where thermal
      policy lives now, and `cpu-power.service` caps the CPU's burst power in
      two sysfs writes with no daemon, venv or Python. The build toolchain it
      needed stays archived. See "Replacing auto-cpufreq" above
- [x] greetd starts and renders tuigreet — logged in through it repeatedly
      on `4091f3e`; the Hyprland session starts from its session list
- [ ] Decide on codecs
- [x] Terminals have a monospace font — **the original claim was wrong.**
      fedora-bootc ships `adwaita-mono-fonts` and `fc-match monospace`
      resolves to `AdwaitaMono-Regular.ttf`. `jetbrains-mono-fonts` (2.3 MiB)
      was added anyway, because every terminal, bar and launcher config in
      the dotfiles names `JetBrainsMono` and nothing supplies it before
      `install-home-manager` runs.
- [ ] Confirm file dialogs work in Flatpak apps — the premise here is stale:
      `xdg-desktop-portal-gtk` was restored in `10-packages.sh:89`, so the
      backend is in the image and all that is left to check is that a dialog
      opens
- [x] Confirm audio and Bluetooth are controllable — Bluetooth was **not**.
      `bluez` shipped, the firmware shipped, the controller was unblocked, and
      `bluetooth.service` was never enabled, so it had never once run. Verified
      on hardware 2026-12-05 with `bluetoothctl scan on`. The image still does
      not enable it, by choice -- `30-services.sh` carries the finding with the
      enable line commented out, so turn it on per machine with `sudo systemctl
      enable --now bluetooth`. Control is `rofi-bluetooth` from Nix (`$mainMod+F8`); audio is
      `pactl` plus waybar's pulseaudio module
- [ ] Note: archiving virtualization removes it from the *image* — you cannot
      run VMs inside the booted system. Building and booting this image from a
      host with libvirt is unaffected; `build-vm.sh --run` works unchanged.

**Decided 2026-12-03: NVIDIA is dropped.** The target has no proprietary
driver and no cheap path to one (see `MIGRATION.md`). The Intel iGPU drives
the panel, so this costs CUDA, offload and `nvidia-container-toolkit`, not
usability. `hasNvidia` in the dotfiles is now an explicit `ENABLE_NVIDIA`
flag defaulting to false, instead of sniffing `/etc/bazzite/image_name` —
which survives a rebase and would otherwise have claimed a driver that is
not there.

Open items from the dotfiles side (details in the sections above):

- [x] Confirm `pywal-wallpaper.service` fires at **login** — **done**.
      Verified on the 2026-12-04 boot of the updated image: the user manager
      started it at 05:21:58 and it finished two seconds later with
      `wallpaper set: .../rices/futhark/walls/smoke.jpg`.
- [ ] Commit `config/home-manager/flake.lock` and negate it in `.gitignore`
- [ ] Have `install-home-manager` pass
      `--flake "$DOTDIR/config/home-manager#mshnwq"` so the flake root does
      not depend on which entries in `~/.config/home-manager` are symlinks
- [ ] stow and home-manager still both claim the same 17 pywal files
- [ ] `devenv` is a fork and costs ~14 GB plus a Rust compiler bootstrap;
      upstream `cachix/devenv/v2.1.2` is a 29.6 MiB download
- [ ] delete the dead local `dockerfmt` derivation at
      `programs/neovim/builds.nix:7` — nixpkgs ships it and the module
      already uses the nixpkgs one
- [x] Drop the five unreferenced Nerd Fonts from `pywal.nix` — **done**,
      1.3 GB measured. See "Disk usage on a running system" in `IMAGES.md`.
- [ ] **`HM_PROFILE=full` does not produce a full generation.** Evaluating
      the repo root directly shows the two profiles are distinct
      (`2fhlf4px…` vs `261v4an6…`, and the same with the eval cache on, so
      the cache is not the cause), but a `home-manager switch` carrying
      `HM_PROFILE=full` built a 7.3 GiB generation with no firefox,
      obsidian or rustc — the minimal set — from a third derivation
      (`936pyrb0…`) matching neither. The difference tracks the flake root:
      home-manager defaults to `~/.config/home-manager`, the stow symlink
      farm, and `nix eval` there fails outright because nix clamps the
      `../../` in those symlinks rather than following them out of the
      flake tree. Not root-caused. Passing
      `--flake "$DOTDIR/config/home-manager#mshnwq"` is the obvious next
      thing to try, and is already listed below.

      **No longer reproducing as of 2026-12-04.** The live generation
      (id 1270) carries `firefox`, `obsidian`, `rustc` and `mpv` — the full
      set. That is not a root cause, only an observation that the symptom is
      gone, so the `--flake` change below is still worth making: it removes
      the flake-root ambiguity that made this hard to pin down in the first
      place.
- [x] `setup/hm.sh` no longer hardcodes its environment — **done**. All four
      are overridable now: `NIXPKGS_ALLOW_UNFREE`, `ENABLE_SOPS`,
      `HM_PROFILE` and `ENABLE_NVIDIA`, each `${VAR:-default}`.

---

## Verified on hardware, 2026-12-04

Booted the image carrying the nouveau blacklist, the `/opt` symlink and the
two systemd drop-ins. All four hold:

| check | before | after |
|---|---|---|
| `lsmod \| grep -c nouveau` | 1, oopsed at probe | `0` |
| `/proc/sys/kernel/tainted` | `128` (`TAINT_DIE`) | `0` |
| `ls -ld /opt` | real read-only dir | `/opt -> var/opt` |
| `systemctl --failed` | `auto-cpufreq`, `systemd-remount-fs` | empty |
| suspend | hard freeze, power button | works |
| NumLock at greeter | off | on |
| shutdown | busy mount on console | clean |

Two confirmations worth keeping:

- **Drop-ins in `/usr/lib` do reach units defined in `/etc`.**
  `systemctl show greetd.service -p DropInPaths` resolves to
  `/usr/lib/systemd/system/greetd.service.d/10-numlock.conf`, which was the
  one uncertain assumption in shipping them image-side.
- **The shutdown was clean.** Indirect but sound: journald logs
  `corrupted or uncleanly shut down` on the following boot when it is not
  closed properly, and this boot reports zero such lines.

`/etc/fstab`'s commented `/` line carried into the new deployment through
ostree's 3-way merge, as predicted — the edit was made on the previous
deployment and survived the upgrade without being re-applied.

---

## Result — measured

**1.403 GB**, against `minimal-tty`'s 3.590 GB and the published `-nvidia`'s
5.945 GB. That is **−76.4%**, 4.542 GB smaller.

The first build came in at 1.930 GB; eight further rounds of removals took the
image layer from 839.0 MB to 312.0 MB and the package count from 690 to 245.
Full breakdown and the step-by-step account live in `IMAGES.md`.

Note the spike shares **zero** layers with its own base. `oci: false` was the
first suspect and was wrong — switching to `oci: true` produced a correctly
OCI image that still shares nothing, because base layers are recompressed
when transferred across the registry boundary (fedora-bootc is on quay.io,
the published images on ghcr.io). Costs ~22 MB. See `IMAGES.md`.
