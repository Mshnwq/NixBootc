# NixBootc

A personal, cloud-native Linux desktop: an immutable [bootc](https://bootc-dev.github.io/bootc/) image
built on [Bazzite](https://bazzite.gg/), running **Hyprland from Nix** on top of a Fedora Atomic base.

[![Build container image](https://github.com/Mshnwq/NixBootc/actions/workflows/build.yml/badge.svg)](https://github.com/Mshnwq/NixBootc/actions/workflows/build.yml)

The OS is not installed — it is *built*, *signed*, *pushed to a registry*, and *pulled* like any other
container. Rolling back a bad update is a reboot, not a recovery session.

> **bootc for the OS, Nix for everything above it.** `main` builds from
> `quay.io/fedora/fedora-bootc:45` and publishes at **973 MB** — against 5.945 GB for the
> Bazzite-based image it grew out of.
>
> Sections below describing a Qt/KDE stack, SDDM, `blueman`/`pavucontrol` or an in-image
> virtualization stack are **the old image's** and are flagged where they appear. What is true
> now: greetd + patched tuigreet in kmscon, no Qt/KDE, GTK apps archived, virtualization and fonts in Nix, and
> `ujust setup` driving `install-dotfiles → install-nix → install-home-manager`.
>
> How it got there. Every row below was built and measured in the registry, not projected:
>
> | round | installed | pkgs | image |
> | --- | --- | --- | --- |
> | the Bazzite-based image it grew out of | — | 690 | 5.945 GB |
> | `fedora-bootc` instead of the ublue base | 1,863 MB | 690 | 1.930 GB |
> | Qt/KDE removed, GTK apps archived | 1,103 MB | 456 | 1.603 GB |
> | `nodocs` + locale strip | ~820 MB | 456 | 1.556 GB |
> | virtualization archived, five fonts → one | 587 MB | 245 | 1.403 GB |
>
> The rest of the way to the figure above came from stripping the base itself
> (`44-strip-base.sh`), file-level firmware pruning (`45-slim.sh`) and rechunking.
>
> **One caveat on the headline, stated plainly:** `bazzite-nvidia:stable` has itself been
> rechunked since that 5.945 GB was measured — it is now 4.914 GB, and a Bazzite build made
> today would be ~5.15 GB. Part of the gap is months of upstream progress, not this work.

---

## Branches and provenance

One branch, `main`, publishing one image:

| | |
| --- | --- |
| base | `quay.io/fedora/fedora-bootc:45` |
| image | `ghcr.io/mshnwq/nixbootc` |
| tags | `latest`, a `YYYYMMDD` datestamp, and the 7-character commit SHA |

The image name is not written down anywhere — CI derives it from the repository
name and lowercases it, so `NixBootc` becomes `nixbootc`. Rename the repo and the
package follows. That is deliberate: the predecessor spent months publishing as
`bazzite-hyprland-nix` after the Bazzite base was gone.

**This repository starts fresh.** It grew out of
[Mshnwq/Bazzite-Hyprland-Nix](https://github.com/Mshnwq/Bazzite-Hyprland-Nix),
whose history is not carried over — the tree here is that project's `main` at the
point the base finished moving to `fedora-bootc`. Three steps got there, and the
sizes are the argument:

| | |
| --- | --- |
| `bazzite-nvidia` | 5.71 GB — the original base |
| `base-main` | 3.10 GB — ublue's smallest base with `ujust` |
| `fedora-bootc` | **1.07 GB** — upstream Fedora, no ublue layer |

---

## Table of contents

- [Branches and provenance](#branches-and-provenance)
- [The idea](#the-idea)
- [What's in the image](#whats-in-the-image)
- [Installation](#installation)
- [Post-install setup](#post-install-setup)
- [Day-two operations](#day-two-operations)
- [Building locally](#building-locally)
- [The scripts](#the-scripts)
- [Image signing](#image-signing)
- [Repository layout](#repository-layout)
- [Development shell](#development-shell)
- [Credits](#credits)

---

## The idea

Most desktop setups mix everything into one mutable filesystem and hope it stays coherent.
This one splits responsibilities across three layers, each with its own update cadence and blast radius:

| Layer | Manages | Mutable? | Updated by |
| --- | --- | --- | --- |
| **bootc image** (this repo) | Kernel, drivers, greeter, system tunables | No — atomic, versioned, signed | `bootc upgrade` + reboot |
| **Nix / home-manager** | Hyprland, CLI tooling, dotfiles, user packages | Per-user, declarative | `home-manager switch` |
| **Flatpak** | GUI apps Nix does not have | Sandboxed, per-app | the dotfiles' `programs/flatpak.nix`, on `home-manager switch` |

The rule of thumb: **if it needs root or a reboot, it lives in the image. Everything else lives in Nix or Flatpak.**

That is why Hyprland is *not* installed via `dnf` here. The image only ships the session entry
(`Hyprland (NixGL)` → `start-hyprland`) and the audio/portal plumbing Nix packages expect; the compositor
itself comes from [my dotfiles](https://github.com/Mshnwq/dotfiles) via home-manager, so it can be upgraded
or rolled back without touching the base OS.

### Build pipeline

The base is an `ARG`: `main` builds on `quay.io/fedora/fedora-bootc:45`, and the
archived `bazzite` branch builds on `ghcr.io/ublue-os/bazzite[-nvidia]:stable`.
Everything below is the same either way.

```text
 quay.io/fedora/fedora-bootc:45        ← SOURCE_REGISTRY/SOURCE_IMAGE:SOURCE_TAG
            │
            │   FROM scratch AS ctx    ← the repo itself, bind-mounted at /ctx
            ▼
 build_files/build.sh                  ← orchestrator; every stage runs standalone
            │
            ├─ 05-ostree-layout.sh     /usr/local and /opt → /var/… symlinks
            ├─ 10-packages.sh          dnf install the package set
            ├─ 15-desktop-base.sh      portals, fonts, greeter
            ├─ 20-system-files.sh      copy system_files/ into the image
            ├─ 25-ujust.sh             generate the justfile ujust reads
            ├─ 30-services.sh          systemctl enable / disable / mask
            ├─ 40-nix.sh               stage the Determinate Nix installer
            ├─ 44-strip-base.sh        remove 562 MiB the base ships, then GUARD
            ├─ 45-slim.sh              strip translations, docs, caches
            ├─ 47-hwdb.sh              hardware database into /usr, out of /etc
            └─ 50-initramfs.sh         rebuild the initramfs with the splash, then GUARD
            │
            ▼
 ostree container commit
            │
            ▼
 bootc container lint                  ← a structurally invalid image fails here
            │
            ▼
 localhost/mshnwq-os:local             ← local builds stop here
```

`44-strip-base.sh` ends in an assertion that 35 named packages are still
installed. `dnf remove` also removes reverse dependencies and newly orphaned
ones, so a one-line removal can cascade — that guard has already turned one
such cascade (119 packages, including `gtk3`, `Xwayland` and `mesa-dri-drivers`)
into a failed build instead of an unbootable desktop.

### How CI works

Two jobs, and a push only becomes a published image if the branch is on the
allow-list.

```text
 TRIGGERS
   push → main                                      (**/README.md ignored)
   pull_request → main
   workflow_dispatch
        │
        ├──────────────────────────────┬──────────────────────────────────┐
        ▼                              ▼                                  │
 ┌─────────────────────┐   ┌──────────────────────────────────────┐        │
 │ job: lint           │   │ job: build_push                      │        │
 │  Checkout           │   │  matrix: source_suffix = [""]        │        │
 │  Preflight          │   │                                      │        │
 │   └ tools/preflight │   │  needs: lint — gated on the job      │        │
 │     .sh — the SAME  │   │                left                  │        │
 │     script you run  │   │  Prepare environment                 │        │
 │     locally         │   │  Checkout                            │        │
 └──────────┬──────────┘   │  Maximize build space                │        │
            │              │  Get current date                    │        │
            └─ must pass ─▶│  Image Metadata  → tags, labels      │        │
                           │  Build Image     → buildah-build     │        │
                           │        │                             │        │
                           │        ▼                             │        │
                           │  Rechunk image            ┐          │        │
                           │  Login to GHCR            │ gated on │        │
                           │  Push To GHCR             │ branch + │        │
                           │  Install Cosign           │ not a PR │        │
                           │  Sign container image     ┘          │        │
                           └──────────────────────────────────────┘        │
                                       │                                   │
                                       ▼                                   │
                    ghcr.io/mshnwq/<repo>:latest  (public, cosign-signed) ◄─┘
```

**The gated steps.** Rechunk, login, push and sign all carry the same
condition: not a `pull_request`, and the branch is the default branch. A PR
therefore builds and lints but publishes nothing. The variant branches that
each pushed to their own package are gone, so the per-branch name suffixes went
with them — `main` publishes under the plain repository name.

**What the rechunk step does.** `redhat-actions/buildah-build` produces one
fat layer per `RUN`, which means a file deleted by `44-strip-base.sh` still
occupies bytes in the layer below it — OCI records a deletion as a *whiteout*,
not as reclaimed space. The step therefore re-derives the layers from the
merged filesystem:

```text
 podman save  →  sudo podman load        (rootless build → root storage, where
                                          rpm-ostree can see it)
        ▼
 rpm-ostree compose build-chunked-oci --bootc --format-version=2
        ▼
 bootc container lint                     re-linted after the rewrite
        ▼
 sudo podman save  →  podman load         back to rootless storage
        ▼
 re-tag every tag the push step expects
```

That is what turns the removals into a smaller download: **1357.2 MiB → 963.8
MiB, −29%**, with no silent fallback — if the rechunk fails, the job fails.

> **Changed, 2026-12-06:** `build_push` used to declare no `needs: lint`, so the
> jobs ran concurrently and a red lint job did not stop an image from being
> pushed. It now gates on `lint`. The rationale for leaving it open was that
> `preflight` also ran on every commit through a git hook — and then the hooks
> were made opt-in, which removed that safety net and left nothing checking
> before a push. `preflight` is offline and takes seconds, so the gate is nearly
> free.

---

## What's in the image

### The published image

| Image | Base | Target hardware |
| --- | --- | --- |
| `ghcr.io/mshnwq/nixbootc` | `fedora-bootc:45` | AMD / Intel graphics |

Tags: `latest`, a `YYYYMMDD` datestamp, and the 7-character commit SHA.

One image is published now, not two. NVIDIA was dropped deliberately: the proprietary driver's
`modprobe.d` file was the only thing keeping `nouveau` off this machine's MX250, and without it
`nouveau` binds a GP108M that answers every MMIO read with zero and oopses on suspend. The
image blacklists `nouveau` instead. The CI matrix therefore builds a single variant, and the
`-nvidia` package above is left where the Bazzite line ended.

What dropping NVIDIA actually broke is worth recording, because the symptom pointed nowhere near
the cause. The proprietary driver shipped `/usr/lib/modprobe.d/nvidia.conf`, whose first two lines
were `blacklist nouveau` / `blacklist nova-core` — present precisely for Optimus laptops where the
NVIDIA card does not drive the panel. With that gone, `nouveau` probed the MX250, every MMIO read
returned zero, the framebuffer came up as `0 MiB GDDR5`, and probe faulted on an unmapped BAR
(`gp102_acr_wpr_patch` → `ioread32`), tainting the kernel on **every** boot.

The user-visible symptom was **suspend hard-freezing the machine**: a driver stayed bound to the
dGPU, but with probe dead halfway it had no working power-management path, so the suspend walk
faulted with interrupts already off — no console, nothing flushed to the journal, which is why no
boot held a single suspend record despite the sleep key being pressed. The evidence was destroyed
by the power-button reset it forced.

`system_files/usr/lib/modprobe.d/10-blacklist-nouveau.conf` restores the two lines. Unbound is the
correct state: the PCI core then suspends the device generically, with no MMIO at all.

The build needs a Fedora 44 (or newer) base — `cliphist` is pulled from Fedora proper,
which only ships it from F44 on. No third-party COPRs are enabled.

### Added on top of the base

Layered by `build_files/10-packages.sh` and `15-desktop-base.sh`, with `tsflags=nodocs` and
`install_weak_deps=False`. The desktop itself is **not** here: Hyprland, terminals, editors, icon
fonts and every Qt application come from Nix and home-manager.

**Graphics and session** — `mesa-dri-drivers`, `xorg-x11-server-Xwayland`, `polkit` with
`lxpolkit` as the authentication agent the session actually uses, and a `Hyprland (NixGL)` entry
in `/usr/share/wayland-sessions`.

**Greeter** — `greetd` + patched `tuigreet` 0.11.2 inside `kmscon`: a terminal login instead of
a Qt one. The wrapper draws the pywal wallpaper and matrix rain when
`/var/lib/greetd-pywal` holds a valid palette and PPM (the dotfiles' `programs/greetd.nix` writes
both on every wallpaper change), and fails open to an unprivileged plain
`tuigreet` on bad input, kmscon/tuigreet failure, `/etc/greetd/no-kmscon`, or the kernel argument
`greetd.plain`. Only kmscon runs as root (it needs the VT and the display); `tuigreet` runs as
`greetd` either way. NumLock works on the kmscon keypad (`numpad:mac`) and on the plain-VT fallback.
`tuigreet` reads the same session directory, so the Hyprland entry stays selectable. If it looks
wrong, see [When the greeter is plain](#when-the-greeter-is-plain).

**No boot splash.** plymouth cost boot time in the initrd and before `sysinit.target`: once it took
over i915, the panel's full modeset (~1.1 s) landed in its way wherever it ran. So it is off:
`build_files/30-services.sh` masks its units and `60-splash.conf` leaves it out of the initramfs. The
package stays installed (taking it out of the dnf transaction can shift system UIDs). i915 stays in the
initramfs (`dracut.conf.d/63-i915.conf`) and udev loads it there; nothing waits for its modeset.
Instead of the splash, GRUB shows the greeter's wallpaper (`/var/lib/greetd-pywal/grub.jpg`, a JPEG the
dotfiles' wal hook writes, copied to `/boot` as it is) with no menu in front of it, and the kernel leaves it
on screen until i915 takes the display over. `background_image` needs GRUB modules that Fedora's signed
`grubx64.efi` does not carry: `build_files/46-grub-modules.sh` takes five of them out of the package of the
exact GRUB this image installs, and `grub-wallpaper` copies them to `/boot/grub2/x86_64-efi` while that is
still the GRUB on the ESP. It needs `ujust grub-wallpaper` once. There is no GRUB theme: Esc shows GRUB's
own menu over the wallpaper.
`50-initramfs.sh` still regenerates the initramfs and fails the build if anything the base's initramfs
had is missing, apart from a listed few.

**i915 is unsigned.** `50-initramfs.sh` stores the i915 module unpacked and renames its ftrace record
list (`build_files/elf-mcount.py`): ftrace checked every record against every symbol at load, ~0.9 s
of CPU in the initrd. The edit breaks the signature, so the build removes it; the
kernel loads the module and logs "module verification failed ... tainting kernel" once per boot.
**Turning on Secure Boot (or `module.sig_enforce=1`) would make the kernel refuse i915: no GPU driver.**

**No fingerprint login.** The laptop's ELAN `04f3:0c03` is a swipe sensor, and libfprint's `elan` driver
failed most scans on it ("Calibration failed!"), so `fprintd` was taken out again. See the note in
`10-packages.sh`.

**Audio** — `pipewire` (the daemon itself — nothing else requires it, and without it
`pipewire-pulse.socket` fails at login), `pipewire-pulseaudio`, `pipewire-alsa`,
`alsa-plugins-pulseaudio`, `wireplumber`, and `pulseaudio-utils` for the `pactl` the dotfiles'
volume keys are built on.

**Portals** — `xdg-desktop-portal` plus the **GTK** backend. A Flatpak's FileChooser has nothing
to talk to without a backend, and the Qt backend would drag in a Qt runtime this image
deliberately dropped.

**Hardware** — `bluez` (installed, deliberately *not* enabled — see `30-services.sh`), `upower`
for the bar's battery module, `thermald`, and `wpa_supplicant` as NetworkManager's Wi-Fi backend
in place of `iwd`.

**Networking** — `tailscale`, with `tailscaled` enabled and `sudo tailscale up` once per machine, plus
a drop-in clamping the tunnel MTU to 1200 ([why](#the-tailnet-mtu-clamp)); `nmap-ncat`.

**Tooling the base omits** — `just` (the `ujust` recipes), `flatpak` (no recipe drives it any more,
but the dotfiles' `programs/flatpak.nix` activation calls `/usr/bin/flatpak` directly), `git-core`
(the `install-*` recipes `git clone` *before* Nix exists), `chrony`, `stow`, `zsh`,
`wl-clipboard`.

**Fonts** — three, not a set: `jetbrains-mono-fonts` (every terminal, bar and launcher config in
the dotfiles names JetBrainsMono, and on first boot there is no Nix profile to supply it),
`google-noto-color-emoji-fonts`, and `liberation-sans-fonts`.

#### The Wi-Fi trap, if you deploy this to other hardware

`fedora-bootc` ships ~309 MB of firmware against Fedora's full 620 MB, and
`iwlwifi-mvm-firmware` is among the omissions — so this laptop's Intel CNVi `[8086:02f0]` booted
with **no Wi-Fi at all**, on a system with no network left to fix it from. Two further packages
were needed, and neither arrives transitively: `NetworkManager-wifi` ships the plugin without
which NetworkManager ignores a Wi-Fi device entirely, and `wireless-regdb` ships the regulatory
database without which the card may not transmit on any channel. In Fedora both are *Recommends*
of packages this image does not install — Bazzite got them through its desktop stack.

`iwlwifi-mld-firmware` is the same trap pointing the other way: it serves a driver back-end this
card never uses, but `iwlwifi-mvm-firmware` **requires it by name**, so removing the package
takes working Wi-Fi with it. It stays installed with its payload deleted instead.

**Run `lspci -nn` before deploying this image to a different machine.**

#### What the slimming costs

Relative to the Bazzite-based image: no gaming stack, no KDE session, no RPMFusion codecs, no
distrobox, no Qt applications in the image, no GTK audio/Bluetooth GUIs, no in-image
virtualization, no man pages, and no non-English translations.

Most of it is recoverable — the archived blocks are commented out in place in `build_files/`,
each with its measured cost and a restore path. One consequence worth stating plainly: file
dialogs depend on a portal backend arriving from Nix.

**`distrobox` is in that list but is not really a loss**, and it is worth separating from the
rest. It is POSIX shell scripts — no daemon, no system unit, no setuid, nothing needing root —
so it comes from Nix as a home-manager package, unlike Waydroid or libvirtd above. Everything
that *does* need root is still here and verified working (2026-12-10):

| requirement | in the image |
| --- | --- |
| `podman` | 6.2.1, with `crun`, `conmon`, `passt`/netavark, `fuse-overlayfs` |
| `newuidmap` / `newgidmap` | `cap_setuid=ep` / `cap_setgid=ep` — Fedora uses **file capabilities**, not setuid, so `ls -l` showing no `s` bit is correct |
| `/etc/subuid`, `/etc/subgid` | populated for the primary user |
| cgroups | v2 (`cgroup2fs`) |

`podman info` reports `Rootless: true`, and `podman unshare cat /proc/self/uid_map` returns two
mapped ranges — which is the actual proof that rootless namespaces work, rather than merely
looking configured.

The one rule when adding it from Nix: **do not also install `pkgs.podman`.** The image's podman
matches `/etc/containers` and the SELinux policy, and two versions sharing one 4 GB graphroot
only invites migration trouble. Select it by **name**, not by path —
`container_manager="podman"` in `distrobox.conf`. A path is rejected: `distrobox-create`
validates against `autodetect|podman|podman-launcher|lilipod|docker` and anything else falls
through to `printf "Invalid input %s"` (verified in 1.8.2.5, `distrobox-create:541`), and
`DBX_CONTAINER_MANAGER` feeds the same variable, so it has the same constraint. The bare name is
safe here because `type -a podman` finds only `/usr/bin/podman`.

### Waydroid

Android apps, in an LXC container on this kernel. `waydroid` and `waydroid-selinux` 1.6.3, which pull
in 24 packages and 13 MiB installed (5 MiB to download) — lxc, lxcfs, dnsmasq for the container bridge,
the libgbinder/python3-gbinder binder bindings, and the python3-dbus/gobject/cairo the session service
needs.

**Why it is in the image at all**, when the rule here is that everything which can live in Nix does:
`waydroid container start` has to be root. It brings up a privileged LXC container, mounts binderfs,
loop-mounts the Android system and vendor images, and builds the `waydroid0` bridge with dnsmasq and
NAT. There is no per-user mode — no equivalent of `qemu:///session` — so it is a system service by
construction. That is [the same wall libvirtd hit](#added-on-top-of-the-base): Determinate Nix on a
bootc host cannot install systemd *system* units, and home-manager manages user units only. The
Nix-only route would also mean no `waydroid-selinux` policy, and SELinux here is Enforcing.

Nothing is needed kernel-side. Fedora 45 builds in the Rust binder driver
(`CONFIG_ANDROID_BINDER_IPC_RUST=y`, devices `binder,hwbinder,vndbinder`) and `nodev binder` shows up in
`/proc/filesystems` on 7.3.8-300.fc45. No DKMS, no kernel argument, no module to load.

Set it up once:

```bash
ujust setup-waydroid init          # download the Android images (VANILLA or GAPPS)
ujust setup-waydroid configure     # optional: GAPPS, ARM translation, widevine
ujust setup-waydroid integration   # optional: one window per app
ujust setup-waydroid reset         # start over
```

**The container service is disabled, and starts on demand.** The RPM's unit is
`WantedBy=multi-user.target`, so the preset would run a privileged container, a dnsmasq and a NAT bridge
on every boot of a machine that may never open an Android app. `30-services.sh` disables it — but
*disables*, never masks, and the distinction is the whole trick: the RPM ships
`/usr/share/dbus-1/system-services/id.waydro.Container.service` naming
`SystemdService=waydroid-container.service`, so opening Waydroid reaches `ContainerManager.Start` on the
system bus and D-Bus activation starts the unit. Masking it would break that and leave Waydroid unable
to start at all.

Stopping is the part D-Bus does not give you — `waydroid session stop` ends the Android session but
leaves the root container process up. So
`system_files/usr/share/polkit-1/rules.d/50-waydroid-container.rules` lets `wheel` run plain
`systemctl stop|restart|start waydroid-container.service` with no prompt, scoped to that one unit and
those three verbs. On *this* image that grants nothing new, since `wheel` already has passwordless
sudo; it exists so a GUI launcher need not shell out to `sudo`.

**One known bug, before you rely on it:** the Rust binder driver has an ENOSPC defect
([waydroid#2422](https://github.com/waydroid/waydroid/issues/2422), still open) where transfers over
roughly 1 MB fail and take the container down. Reported against Arch kernels so far and not confirmed
here, but it is the first thing to suspect if large downloads inside Android die.

Four Bazzite pieces are deliberately **not** ported: the cage-based `waydroid-launcher` and
`waydroid-choose-gpu` (Steam Deck/gamescope), the NVIDIA stack swap, and the waydroid-helper AppImage.
Two more are held back until something actually fails — deleting `lxc.apparmor.profile = unconfined`
from the container config (Fedora has no AppArmor) and patching `waydroid-net.sh` away from
nft/ip6tables-legacy.

### The tailnet MTU clamp

`system_files/usr/lib/systemd/system/tailscaled.service.d/10-mtu.conf` sets
`Environment="TS_DEBUG_MTU=1200"`, taking the tunnel down from tailscale's 1280 default. It is worth
knowing why, because the obvious diagnosis is the wrong one.

**It is not this machine's network.** `tracepath` reports `pmtu 1500` and DF pings pass at 1472 bytes.
An earlier round of this blamed the home router and the ISP, and that was a dead end.

**It is the far end.** In the k3s cluster, pod traffic rides the nodes' own Tailscale (flannel backend
`extension`), so the Tailscale operator's proxy pods — `ts-envoy-ingress-internal-*`,
`ts-internal-dns-*` — get `eth0` MTU 1280. Those pods then run Tailscale themselves, so their
`tailscale0` is *also* 1280. A full-size tunnel packet from here is ~1340 bytes and fits through
neither, so it is dropped in silence. Tailscale does implement PMTU discovery, but it is gated behind
`TS_DEBUG_ENABLE_PMTUD` and off by default in 1.102.5 — nothing discovers the smaller path, and nothing
clamps to it.

Measured on 2026-12-09:

```console
$ tailscale ping --size 1300 internal-gateway    # a proxy pod
ping "100.107.255.43" timed out
$ tailscale ping --size 1300 caishen-server      # a host, for contrast
pong from caishen-server in 45ms
```

Over HTTPS the loss surfaced as large images truncating at Envoy's ~15s route timeout. At MTU 1200 a
612 KB image arrives in 2.3–3.9s.

This is the **client-side** workaround and fixes this machine only. The real fix is a `ProxyClass`
setting `TS_DEBUG_MTU` on the operator's proxy container, which would fix every device at once; that
lives in the Infrastructure repo, not here.

`TS_DEBUG_MTU` is the only persistent route to it — there is no `tailscaled --mtu` and no
`tailscale set` equivalent — and it is verified rather than assumed: with the drop-in in place,
restarting `tailscaled` brings `tailscale0` back at 1200 with a **new interface index**, which proves
the device was recreated at that MTU rather than inheriting a manual `ip link set`. The `TS_DEBUG_`
prefix does mean unsupported, so if slow or truncated tailnet transfers ever return, check
`ip link show tailscale0` before anything else.

### System tuning applied at build time

| Change | Why |
| --- | --- |
| `NetworkManager-wait-online` disabled | Removes a multi-second stall from every boot |
| `systemd-udev-settle` masked | Legacy sync point that serializes device probing |
| `DefaultTimeout{Start,Stop}Sec=10s` | Failing units stop holding boot/shutdown hostage |
| Journal capped at 100M / 50M runtime | Smaller journal, faster startup |
| `RuntimeDirectorySize=4G` | Stops rootless Podman from filling `/run/user/$UID` |
| `LLMNR=no` | Closes port 5355 |
| Wi-Fi backend → `wpa_supplicant` | Replaces `iwd`; more reliable on this hardware |
| `tailscaled` enabled | Mesh VPN daemon; needs `sudo tailscale up` once per machine |
| `tailscale0` MTU → 1200 | Works around 1280-MTU Tailscale proxy pods in the k3s cluster — [why](#the-tailnet-mtu-clamp) |
| `bootc-fetch-apply-updates` disabled | No unannounced update-and-reboot; see [above](#updates-are-manual-on-purpose) |
| `waydroid-container` disabled | Started on demand by D-Bus, not at boot — [why](#waydroid) |
| `sshd` restricted to VMs | `ConditionVirtualization=vm` — on for test VMs, skipped on the laptop |
| `avahi-daemon` + socket disabled | Closes 5353; `.local` discovery is not used here |
| `%wheel NOPASSWD: ALL` | Passwordless sudo — see [the note below](#a-note-on-passwordless-sudo) |
| Determinate Nix installer staged in `/nix` | Creating `/nix` at build time avoids a kernel rebuild + extra reboot after install |

#### A note on passwordless sudo

The image ships `/etc/sudoers.d/wheel-nopasswd`, which grants every member of `wheel` full root
**without a password prompt**. This is a deliberate single-user-laptop tradeoff. If you rebase onto this
image, know that any process running as your user can become root silently. To opt out after installing:

```bash
sudo rm /etc/sudoers.d/wheel-nopasswd   # reverts on the next image update
```

To opt out permanently, fork this repo and delete `system_files/etc/sudoers.d/wheel-nopasswd`.

#### What listens on the network, and what does not guard it

**There is no host firewall, and that was not a decision.** `firewalld` came with the Bazzite
base; `fedora-bootc` is minimal and does not ship it, and nothing here added it back. It appears
nowhere in this repo's history. `nftables` and `iptables-nft` are installed as tooling, but
`nftables.service` is disabled, so no ruleset loads at boot and every base chain is
`policy accept`. The only rules in the kernel belong to daemons that install their own —
tailscale's `ts-input`/`ts-forward`/`ts-postrouting`, and waydroid's `inet lxc` table for DHCP,
DNS and NAT on `waydroid0`. Neither filters LAN or Wi-Fi traffic.

So exposure is whatever binds to a real interface. Audited 2026-12-10:

| port | service | state |
| --- | --- | --- |
| `:22` | sshd | **VM only** now — `ConditionVirtualization=vm`, see the tuning table |
| `:41641` | tailscaled | open, and required |
| `:5353` | avahi-daemon | **disabled** now, service and socket |
| `192.168.240.1:53`, `:67` | dnsmasq | bound to `waydroid0` only, never LAN-facing |

The two that changed were the ones worth changing. sshd was enabled by the base with
`PasswordAuthentication yes` against an account that has a password — and with
`%wheel NOPASSWD: ALL` above, one guessed password was root. It is still wanted inside a test
VM, which is the only way into a machine with no desktop yet, so it is conditioned rather than
disabled. avahi advertised the machine on every network it joined in exchange for `.local`
resolution nothing here uses.

**Still open as a choice, not an oversight:** no firewall. On a laptop whose only listening
ports are now tailscale's, the marginal value is small — but joining a hostile network with
`policy accept` and no filtering is a thin position. Either add `firewalld` back (~2 MB,
`firewall-cmd`, zone model) or write a static nftables ruleset and enable `nftables.service`,
which is lighter and more in keeping with this image but must not break tailscale's or
waydroid's chains.

---

## Installation

### Rebasing an existing Fedora Atomic system

From any bootc-based system (Bazzite, Bluefin, Aurora, Silverblue, Kinoite):

```bash
sudo bootc switch ghcr.io/mshnwq/nixbootc:latest
sudo systemctl reboot
```

On an older `rpm-ostree` system that predates `bootc`:

```bash
sudo rpm-ostree rebase ostree-unverified-registry:ghcr.io/mshnwq/nixbootc:latest
sudo systemctl reboot
# then, once booted into the image:
sudo bootc switch ghcr.io/mshnwq/nixbootc:latest
```

### Pinning to a known-good build

Tags are immutable per build, so you can pin a specific day or commit instead of tracking `latest`:

```bash
sudo bootc switch ghcr.io/mshnwq/nixbootc:20260906
```

### Rolling back

```bash
sudo bootc rollback && sudo systemctl reboot
```

The previous deployment is always kept. If a build breaks your machine, this is the entire recovery
procedure.

---

## Post-install setup

The image ships custom [`just`](https://just.systems/) recipes in
`/usr/share/ublue-os/just/60-custom.just`. Run `ujust` with no arguments to list everything available.
Run these in order on a fresh install:

```bash
ujust install-dotfiles          # 1. clone github.com/Mshnwq/dotfiles → ~/Documents/.dotfiles, then stow
ujust install-nix               # 2. install Determinate Nix in ostree mode (persists across upgrades)
ujust install-home-manager      # 3. nix run home-manager -- switch (brings in Hyprland itself, and themes it)
```

`tailscaled` is already enabled and running. Join the tailnet once per machine:

```bash
sudo tailscale up
```

The node identity lands in `/var/lib/tailscale`, which survives image upgrades — so this is a
first-install step, not a per-upgrade one. KTailctl is the GUI for it, and is not in the image —
install it from Nix, or `flatpak install flathub org.fkoehler.KTailctl`.


Reboot and pick **Hyprland (NixGL)** at the greeter — tuigreet, with NumLock already on.

### Optional recipes

```bash
ujust set-static-ip 192.168.1.50/24 192.168.1.1        # optional 3rd arg: DNS (default 8.8.8.8,1.1.1.1)
ujust setup-waydroid init                              # Android apps — see below
```

### What `install-nix` configures

Determinate Nix is installed in **ostree mode** with state under `/var/lib/nix`, so it survives image
upgrades. It is preconfigured with `trusted-users = root @wheel`, XDG base directories, and binary caches
for `devenv`, `hyprland`, `yazi` and `nix-community` — so Hyprland is fetched prebuilt rather than
compiled locally, and `sops-install-secrets` comes from `nix-community` rather than being rebuilt.

#### The daemon's units come from the image

The installer links `nix-daemon.service` and `nix-daemon.socket` from `/etc/systemd/system` into `/nix`,
which is not mounted yet when systemd first reads its units. To make up for that it adds
`ensure-symlinked-units-resolve.service`, which runs a full `daemon-reload` once `/nix` is up: 0.3–0.8 s on
every boot, with later mounts waiting on it. The image ships both units in `/usr/lib/systemd/system`
instead (`ExecStart` through the default profile, so no store path), and `install-nix` finishes with
`ujust nix-units-from-image`, which removes the installer's links and disables that service. A machine
that installed Nix before the image shipped the units needs that recipe run once by hand.

#### Adding a cache later — the list does not re-apply itself

The installer writes those settings **once**, into `/etc/nix/nix.custom.conf`.
`/etc/nix/nix.conf` is Determinate's own file, says "do not modify", and
`!include`s the custom one — so the custom file is the right place, but nothing
syncs it afterwards. Adding a substituter to the `install-nix` recipe therefore
has **no effect on a machine that is already installed**, and the symptom is a
cache that silently never hits: builds that should have been downloads.

It happened: `yazi` and `nix-community` were added to the recipe after this
machine was installed, and its `nix.custom.conf` still listed only `devenv` and
`hyprland` months later.

To bring an installed machine back in step, edit the two lines in place and
restart the daemon — do not re-run `install-nix`, which runs the installer
again:

```bash
sudoedit /etc/nix/nix.custom.conf     # extra-substituters, extra-trusted-public-keys
sudo systemctl restart nix-daemon
nix config show | grep -E '^(substituters|trusted-public-keys)'
```

Copy the values from the `install-nix` recipe rather than retyping them: a
mistyped public key is indistinguishable from a cache that has nothing for you.
The same list also lives in the dotfiles' home-manager `flake.nix` `nixConfig`,
because Nix only offers the **top-level** flake's `nixConfig` for acceptance —
a cache declared by a transitive input is never configured. Three places,
`/etc/nix/nix.custom.conf`, the recipe, and that `nixConfig`, all have to agree.

### Flatpak policy

**It moved to the dotfiles.** `ujust install-custom-flatpaks` and the two lists it reconciled against
(`/etc/ublue-os/custom-flatpaks-{install,uninstall}.list`) are gone from this image. The declarative
set now lives in the dotfiles' home-manager module `programs/flatpak.nix`, whose `flatpak.apps` option
does the same job on every `home-manager switch`: add the `flathub` remote, drop the `fedora` and
`fedora-testing` remotes, install what is listed, and uninstall what a previous switch installed and
the list no longer names. Apps installed by hand are left alone.

That is a straight improvement on the recipe, for two reasons:

- **One declaration, not two.** The install list and the home-manager package set were both "the apps
  I want", maintained separately, and the list was the one that went stale.
- **It syncs with everything else.** The recipe was a thing you had to remember to re-run after an
  image update. The module runs whenever the rest of the user config does.

The uninstall list is simply not needed: it existed to undo Bazzite/Kinoite's preinstalled KDE apps
(KCalc, Okular, Elisa, …), and `fedora-bootc` ships no Flatpaks at all.

`flatpak` itself stays layered into the image, and has to. The module's activation step resolves it
with `PATH="$PATH:/usr/bin" command -v flatpak` — so the binary must come from the image, not from
Nix — and these are `--system` installs under `/var/lib/flatpak`, which only the runtime that made
them can run. Dropping it would leave every installed Flatpak present but dead.

---

## Day-two operations

```bash
bootc status                 # current image, digest, and staged deployment
bootc upgrade --check        # is there a newer image, without staging it?
sudo bootc upgrade           # pull the newest image (staged for next boot)
sudo bootc rollback          # boot the previous deployment instead
rpm-ostree status            # show any locally layered packages
ujust                        # list every available recipe
```

### Updates are manual, on purpose

**There is no automatic update, and no automatic reboot.** `fedora-bootc`'s preset enables
`bootc-fetch-apply-updates.timer`, which fetches a new image and reboots into it on its own schedule —
`OnBootSec=1h`, then every 8h with up to 2h of random jitter. On a laptop that is a reboot arriving
mid-task, at a time nothing told you about. `30-services.sh` disables it at build time, so no
deployment ever has it armed.

Updating is therefore a thing you do:

```bash
bootc upgrade --check                      # anything new?
sudo bootc upgrade && systemctl reboot     # when it actually suits you
```

If you want the timer back, it is one command — and it is per-machine, so the image still ships it off:

```bash
sudo systemctl enable --now bootc-fetch-apply-updates.timer
```

Builds run on every push to `main` (except README-only ones) and on pull requests. Because the base image (`fedora-bootc`) moves
independently of this repo, an occasional manual **Run workflow** from the Actions tab is what pulls in
upstream Fedora updates.

### When the greeter is plain

Plain `tuigreet` is the fallback, and login works the same. The reason is in the journal; a themed
boot logs nothing:

```bash
sudo journalctl -b -t greetd-wrapper
```

| Message | Fix |
| --- | --- |
| `no readable /var/lib/greetd-pywal/colors` | No theme written yet. Normal on the first boot: change the wallpaper, or run a home-manager switch |
| `cannot copy …`, or SELinux denials for `xdm_t` | The labels are missing, see below |
| `kmscon failed earlier this boot` | `kmscon` crashed. A reboot tries the themed greeter again |

**SELinux labels after an upgrade.** Installing Nix adds its own rules to
`/etc/selinux/targeted/contexts/files/file_contexts`. From then on `/etc` keeps that local copy, and
labels added by a newer image never reach it; the rest of the policy still updates. If an upgrade
brings new labels, rebuild the file once:

```bash
sudo semodule -B
sudo restorecon -Rv /var/cache/tuigreet /run/greetd-pywal
```

**A black screen at the greeter:** press `e` on the boot entry and add `greetd.plain` to the kernel
line, or boot the previous deployment. `sudo touch /etc/greetd/no-kmscon` makes plain permanent.

---

## Building locally

### Verifying before you push

Three tiers, cheapest first. Each catches a different class of failure, so run
them in order and stop paying as soon as one fails.

| Tier | Command | Cost | Catches |
| --- | --- | --- | --- |
| 1 | `preflight` | instant, offline | bad shell, broken sudoers or justfile, layout drift, invalid workflow YAML |
| 1b | `preflight --packages` | ~50 KB | a package that doesn't exist in the target Fedora release |
| 2 | `test-packages` | ~100 MB | dependency conflicts and unsatisfiable requires |
| 3 | `build-os` | ~5.7 GB first run | everything else: `system_files`, systemd units, `bootc container lint` |
| 4 | `build-vm` | ~15 GB disk | does it actually **boot**: greeter, session, hardware |
| — | `try-os` | tiers 1 + 4 | the chain: check, build, and boot it, in one command |

```bash
preflight                    # always run this
preflight --packages         # before a Fedora release bump
test-packages                # when you add or change packages
build-os                     # before a push you actually care about

try-os                       # check it, build it, boot it in a VM
try-os --fast                # check it and build it, no VM
try-os --reuse               # boot the last image again, no rebuild
```

`try-os` is the "try it before I push" path. It runs `preflight`, then hands
off to `build-vm --run`, which builds the image and boots it. It deliberately
does **not** run `build-os` first: `build-vm` has to build as root (see below),
so a rootless `build-os` beforehand would build the same image twice and pay
for the base layer in both stores. Use `--fast` when the question is only
whether the image builds, and `--reuse` to re-boot what you already built.

It also refuses to start a VM build with under 15 GiB free, rather than
discovering that two thirds of the way in.

Tier 1 runs automatically on every commit via the `preflight` git hook, and CI
runs the *same* `tools/preflight.sh`, so local and CI cannot drift.

**Why the tiers exist.** The two failures that have actually broken this repo
were a COPR that stopped publishing for stable Fedora, and `cliphist` not
existing on F43 — both caught by tier 1b for ~50 KB, versus ~5.7 GB to discover
them from a real build. Tier 3 is the only one that proves the image builds, but
it's the one you want to run least often.

Tier 3's first run pulls the full base; **after that, rebuilds are cheap** —
podman reuses the base and only your single `RUN` layer is rebuilt. Don't
`podman system reset` unless you mean to pay that cost again. If you only want
to validate the build scripts, `OS_SOURCE_SUFFIX="" build-os` uses the smaller
non-NVIDIA base (5.11 GB vs 5.71 GB).

### Booting it in a VM

Tier 4: turn the image into something bootable, via
[bootc-image-builder](https://github.com/osbuild/bootc-image-builder).

```bash
build-vm                 # qcow2 — boots straight in a VM (what you usually want)
build-vm --run           # ...and launch it via virt-install
build-vm --type iso      # Anaconda installer ISO
```

**Prefer qcow2 over ISO for "does it work".** A qcow2 boots directly with no
install flow and no kickstart; an ISO makes you sit through Anaconda first. Use
the ISO only when you specifically want to test *installation*, or to write real
hardware media.

Artefacts land in `output/` (gitignored). The script prints the exact
`virt-install` line to boot them, and the `virsh` lines to clean up after.

Without libvirt, `tools/run-vm.sh` boots the same qcow2 on plain qemu from nixpkgs, with a GL
device for Hyprland and the VM's serial console in your terminal. Its header shows how to start from
the published image instead of building one. Add `-snapshot` to leave the disk untouched.

Two things this script handles that trip people up:

- **BIB must run as root, and root podman has a different image store than your
  rootless `build-os`.** So `build-vm` deliberately builds with `sudo podman
  build`, keeping the image and BIB in one store. The cost is that the VM image
  is a separate copy from anything `build-os` made — budget ~15 GB free.
- **It defaults to the non-NVIDIA base.** A VM has no NVIDIA GPU, so the driver
  only adds ~600 MB and boot risk. The build scripts are variant-independent, so
  this still validates them. Set `OS_SOURCE_SUFFIX=-nvidia` to test that variant
  specifically.

### Building the image

Requires `podman` (already on any Universal Blue system).

Inside the devenv shell, `build-os` wraps the same command CI runs. Every knob is
an env var, so the hook, CI and a manual run stay one command:

```bash
build-os                              # fedora-bootc:45 → localhost/mshnwq-os:local
OS_SOURCE_TAG=44 build-os             # a different Fedora release
OS_IMAGE_TAG=mshnwq-os:test build-os  # name the result
build-os --no-cache                   # extra args pass through to podman
```

| Variable | Default |
| --- | --- |
| `OS_SOURCE_IMAGE` | *(unset — Containerfile decides: `fedora-bootc`)* |
| `OS_SOURCE_SUFFIX` | *(unset — Containerfile decides: empty)* |
| `OS_SOURCE_TAG` | *(unset — Containerfile decides: `45`)* |
| `OS_IMAGE_TAG` | `mshnwq-os:local` |

Unset is not the same as empty here: `build-os` passes `--build-arg` only for
variables that are actually set, so leaving one alone keeps the `Containerfile`'s
default rather than overriding it with a blank.

`lint-os` runs shellcheck over `build_files/` — the same check CI runs.

Or drive podman directly:

```bash
# Default: quay.io/fedora/fedora-bootc:45
podman build -t nixbootc .

# A different Fedora release
podman build --build-arg SOURCE_TAG=44 -t nixbootc:f44 .

# A different base entirely -- the registry is an ARG too
podman build \
  --build-arg SOURCE_REGISTRY=ghcr.io/ublue-os \
  --build-arg SOURCE_IMAGE=base-main \
  --build-arg SOURCE_TAG=latest \
  -t nixbootc:base-main .
```

### Build arguments

| Arg | Default | Notes |
| --- | --- | --- |
| `SOURCE_REGISTRY` | `quay.io/fedora` | An `ARG` because this base does not live under `ghcr.io/ublue-os` |
| `SOURCE_IMAGE` | `fedora-bootc` | |
| `SOURCE_SUFFIX` | *(empty)* | `fedora-bootc` publishes no `-nvidia*` variants; a suffix here fails at the pull |
| `SOURCE_TAG` | `45` | Fedora release |

These are the `Containerfile`'s own defaults, which is the only place they are
defined — `build-os` passes a `--build-arg` only when the matching `OS_*` env var
is set, precisely so a branch that changes its base is not silently rebuilt
against a wrapper script's idea of it.

The build ends with `bootc container lint`, so a structurally invalid image fails locally exactly the way
it would in CI.

### Testing in a VM

`disk_config/` holds [bootc-image-builder](https://github.com/osbuild/bootc-image-builder) configs for
producing a `qcow2` or an Anaconda ISO:

- `disk.toml` — 25 GiB root partition
- `iso-full.toml` / `iso-minimal.toml` — Anaconda installer module sets, with a kickstart `%post` that
  rebases the freshly installed system onto this image

```bash
sudo podman run --rm -it --privileged \
  --security-opt label=type:unconfined_t \
  -v ./disk_config/disk.toml:/config.toml:ro \
  -v ./output:/output \
  -v /var/lib/containers/storage:/var/lib/containers/storage \
  quay.io/centos-bootc/bootc-image-builder:latest \
  --type qcow2 --config /config.toml \
  ghcr.io/mshnwq/nixbootc:latest
```

---

## The scripts

Everything in `tools/` is a plain shell script that runs standalone. The
devenv shell exposes each one under a shorter name, and CI calls the *same*
files, so there is no second implementation to drift.

| Command | File | What it is for |
| --- | --- | --- |
| `preflight` | `tools/preflight.sh` | Offline checks: shellcheck over `build_files/` and `tools/`, layout drift, sudoers and justfile sanity, workflow YAML. `--packages` also resolves every package name against the target Fedora release. Runs on every commit via a git hook, and as CI's `lint` job. |
| `test-packages` | `tools/test-packages.sh` | Resolves the full package set in a container to catch conflicts and unsatisfiable requires without a real build. |
| `build-os` | *devenv script* | Wraps the `podman build` CI runs. Env vars (`OS_SOURCE_IMAGE`, `OS_SOURCE_SUFFIX`, `OS_SOURCE_TAG`, `OS_IMAGE_TAG`) are the only knobs, so the hook, CI and a manual run stay one command. |
| `lint-os` | *devenv script* | shellcheck over `build_files/` on its own. |
| `build-vm` | `tools/build-vm.sh` | bootc-image-builder: image → bootable `qcow2` (default), `raw`, or an Anaconda `iso`. `--run` also boots it via `virt-install`; `--no-build` reuses what is in root storage. |
| — | `tools/run-vm.sh` | Boots the qcow2 from `build-vm` on plain qemu, no libvirt. Extra arguments go to qemu. |
| `try-os` | `tools/try-it.sh` | The chain: `preflight`, then build and boot a VM. `--fast` stops after the build, `--reuse` skips it. |
| — | `tools/rechunk-measure.sh` | Measures what rechunking actually reclaims, published vs rechunked, so a size claim in this README is a number and not a guess. |

Two things about `build-vm` that trip people up, worth repeating because they
are not obvious from the output:

- **It builds with `sudo podman` on purpose.** bootc-image-builder runs as
  root, and root podman has a different image store than your rootless
  `build-os`. Keeping the build and BIB in one store is why; the cost is that
  the VM image is a separate copy, so budget ~15 GiB.
- **It defaults to the non-NVIDIA base**, because a VM has no NVIDIA GPU and
  the driver only adds size and boot risk. The build scripts are
  variant-independent, so this still exercises them. Set
  `OS_SOURCE_SUFFIX=-nvidia` to test that variant specifically.

And one about the VM you boot: the committed `disk_config/disk.toml` carries
**no credentials**, deliberately, so a graphical greeter has no account to log
into. Point `OS_DISK_CONFIG` at a local config that creates a user when you
need to get past it, and keep that file out of the repo.

---

## Image signing

Every image pushed from `main` is signed with [cosign](https://github.com/sigstore/cosign) using a key
held in the `SIGNING_SECRET` repository secret. The matching public key is committed as
[`cosign.pub`](./cosign.pub).

Verify before trusting a pull:

```bash
cosign verify --key cosign.pub ghcr.io/mshnwq/nixbootc:latest
```

`cosign.key` is the private half. It is listed in `.gitignore` and must never be committed — rotate it
immediately if it ever leaves this machine.

---

## Repository layout

```text
.
├── Containerfile                 # 3 build args → build.sh → ostree commit → bootc lint
├── tools/
│   ├── build-vm.sh               # tier 4: bootable qcow2 / installer ISO
│   ├── preflight.sh              # tier 1: offline checks (also run by CI)
│   ├── rechunk-measure.sh        # what rechunking reclaims, measured
│   ├── test-packages.sh          # tier 2: dnf resolve in a Fedora container
│   ├── run-vm.sh                 # boot the built qcow2 on plain qemu, no libvirt
│   └── try-it.sh                 # check → build → boot it, one command
├── build_files/                  # what makes this image different from the base
│   ├── build.sh                  #   orchestrator: runs the 10 stages below in order
│   ├── build-tuigreet.sh         #   build-stage tuigreet 0.11.2 + wallpaper patch
│   ├── build-selinux.sh          #   build-stage greetd → kmscon SELinux add-on
│   ├── 05-ostree-layout.sh       #   /usr/local and /opt writable, the ostree way
│   ├── 10-packages.sh            #   every layered package, each with its measurement
│   ├── 15-desktop-base.sh        #   GL, Xwayland, portal, audio, polkit, one font
│   ├── 20-system-files.sh        #   installs system_files/, fixes sudoers mode
│   ├── 25-ujust.sh               #   reimplements ublue's ujust on plain `just`
│   ├── 30-services.sh            #   systemctl enable/disable/mask
│   ├── 40-nix.sh                 #   stages the Determinate Nix installer
│   ├── 44-strip-base.sh          #   removes base packages, with a boot guard
│   ├── 45-slim.sh                #   strips locales + firmware this card cannot load
│   ├── 47-hwdb.sh                #   hwdb.bin in /usr: no hwdb rebuild after updates
│   └── 50-initramfs.sh           #   initramfs with the boot splash, with a guard
├── system_files/                 # static config, copied verbatim into the image
│   ├── etc/                      #   greetd, sudoers, systemd drop-ins, Wi-Fi backend
│   └── usr/                      #   wayland session, ujust, cpu-power, udev, kargs
├── disk_config/
│   ├── disk.toml                 # bootc-image-builder: 25 GiB root
│   ├── iso-full.toml             # Anaconda ISO, full interactive install
│   └── iso-minimal.toml          # Anaconda ISO, Storage+Runtime only (no user!)
├── .github/
│   ├── workflows/build.yml       # shellcheck → matrix build → GHCR → cosign sign
│   ├── renovate.json5            # digest-pins GitHub Actions
│   └── dependabot.yml            # weekly GitHub Actions updates
├── devenv.nix / devenv.yaml      # dev shell, build-os/lint-os scripts, git hooks
├── .env.example                  # template for the gitignored .env
├── cosign.pub                    # public half of the image signing key
└── artifacthub-repo.yml.disabled # rename to enable ArtifactHub indexing
```

---

## Development shell

This repo carries a [devenv](https://devenv.sh/) shell with the S3 tooling used to move build artifacts
around (`stu`, `minio-client`, `rainfrog`, plus an `s3` wrapper bound to `$S3_URL`).

```bash
cp .env.example .env     # then fill in your S3 credentials
devenv shell             # or `direnv allow` — an .envrc is committed
```

`.env` is gitignored; `.env.example` documents the keys it needs
(`S3_URL`, `S3_REGION`, `S3_ACCESS_KEY`, `S3_SECRET_KEY`).

### Git hooks

The dev shell installs two hooks (via devenv's `git-hooks`, which uses
[prek](https://github.com/j178/prek)). They install on first `devenv shell`:

| Hook | Stage | Runs when | Cost |
| --- | --- | --- | --- |
| `lint-os` | `pre-commit` | `build_files/**.sh` changed | instant |
| `build-os` | `pre-push` | opted in **and** `Containerfile`, `build_files/` or `system_files/` changed | minutes |

`lint-os` is cheap, so it just runs. The image build is different — it pulls a
multi-GB base and takes minutes — so it is **opt-in per push**:

```bash
git push                        # default: no build, push is fast
OS_BUILD_HOOK=1 git push        # build first, push only if the build succeeds
```

That default is deliberate. Hooks run under [prek](https://github.com/j178/prek),
which buffers their output, so an always-on build makes `git push` sit there
printing nothing — indistinguishable from a hang. When it does run it's marked
`verbose`, so podman's output streams.

To make it always-on, flip the `OS_BUILD_HOOK` default in `devenv.nix`.

**Escape hatches**, narrowest first:

```bash
OS_SKIP_BUILD_HOOK=1 git push   # force-skip the build even when opted in
SKIP=build-os git push          # skip via prek's own mechanism
git push --no-verify            # skip every hook
```

The dev shell is only needed for working *on* this repo. Building the image needs nothing but `podman`.

---

## Credits

- [Universal Blue](https://universal-blue.org/) — the image-template this started from
- [Bazzite](https://bazzite.gg/) — the base image, and the hardware enablement that makes it work
- [Determinate Systems](https://determinate.systems/) — Nix installer with proper ostree support

Licensed under [Apache 2.0](./LICENSE).
