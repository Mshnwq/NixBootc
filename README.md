<div align="center">

# NixBootc

**An immutable Linux desktop built like a container: Fedora bootc underneath, Hyprland from Nix on top.**

[![Build container image](https://github.com/Mshnwq/NixBootc/actions/workflows/build.yml/badge.svg)](https://github.com/Mshnwq/NixBootc/actions/workflows/build.yml)
[![Wiki](https://img.shields.io/badge/docs-wiki-blue)](https://github.com/Mshnwq/NixBootc/wiki)
[![License](https://img.shields.io/badge/license-Apache%202.0-green)](./LICENSE)

</div>

The OS is not installed and then patched by hand. It is **built** in CI, **signed**, **pushed** to a registry, and **pulled** like any other container image. Every update is a whole new system that you boot into atomically; a bad update is undone with a reboot.

| | |
| --- | --- |
| **Base** | [`quay.io/fedora/fedora-bootc:45`](https://quay.io/repository/fedora/fedora-bootc), upstream Fedora with nothing in between |
| **Image** | `ghcr.io/mshnwq/nixbootc`, **860 MB** to download, cosign-signed |
| **Boot** | **8.2 s** from power on to the login screen on the laptop it runs on, 3.4 s of it firmware ([how](https://github.com/Mshnwq/NixBootc/wiki/Boot-time)) |
| **CI** | a push becomes a published, signed image in **under 4 minutes** ([how](https://github.com/Mshnwq/NixBootc/wiki/CI-v2.0)) |
| **Desktop** | Hyprland, from Nix and home-manager, not from the image |
| **Login** | greetd + a patched tuigreet in kmscon, themed from the wallpaper's palette |

---

## Contents

- [The idea](#the-idea)
- [What's in the image](#whats-in-the-image)
- [Boot](#boot)
- [Installation](#installation)
- [Post-install setup](#post-install-setup)
- [Day-two operations](#day-two-operations)
- [Security and network](#security-and-network)
- [How the image is built](#how-the-image-is-built)
- [How CI works](#how-ci-works)
- [Building locally](#building-locally)
- [Repository layout](#repository-layout)
- [Wiki](#wiki)
- [Credits](#credits)

---

## The idea

Most desktop setups mix everything into one mutable filesystem and hope it stays coherent. This one splits the system into three layers, each with its own update cadence and blast radius:

| Layer | Manages | Mutable? | Updated by |
| --- | --- | --- | --- |
| **bootc image** (this repo) | kernel, drivers, greeter, boot path, system tunables | no: atomic, versioned, signed | `bootc upgrade` + reboot |
| **Nix / home-manager** | Hyprland, CLI tooling, dotfiles, user packages | per user, declarative | `home-manager switch` |
| **Flatpak** | GUI apps Nix doesn't have | sandboxed, per app | the dotfiles' `programs/flatpak.nix`, on `home-manager switch` |

The rule of thumb: **if it needs root or a reboot, it lives in the image. Everything else lives in Nix or Flatpak.**

That's why Hyprland is *not* installed with `dnf` here. The image ships only the session entry (`Hyprland (NixGL)` → `start-hyprland`) and the audio and portal plumbing Nix packages expect. The compositor itself comes from [the dotfiles](https://github.com/Mshnwq/dotfiles) through home-manager, so it can be upgraded or rolled back without touching the OS.

---

## What's in the image

Layered by `build_files/10-packages.sh` and `15-desktop-base.sh`, with `tsflags=nodocs` and `install_weak_deps=False`. The base is stripped too (`44-strip-base.sh`, `45-slim.sh`), and every removal is guarded so a cascade fails the build instead of the boot.

**Graphics and session.** `mesa-dri-drivers`, `xorg-x11-server-Xwayland`, `polkit` with `lxpolkit` as the agent the session uses, and a `Hyprland (NixGL)` entry in `/usr/share/wayland-sessions`. NVIDIA is not supported: `nouveau` is blacklisted (`10-blacklist-nouveau.conf`), because on this laptop's MX250 it oopses on probe and hard-freezes suspend.

**Greeter.** `greetd` + patched `tuigreet` 0.11.2 inside `kmscon`: a terminal login, no display server. When `/var/lib/greetd-pywal` holds a valid palette and wallpaper (the dotfiles' `programs/greetd.nix` writes them on every wallpaper change), the wrapper draws the wallpaper and matrix rain behind the login. On bad input, a kmscon or tuigreet failure, `/etc/greetd/no-kmscon` or the kernel argument `greetd.plain`, it fails open to a plain, unprivileged `tuigreet`. Only kmscon runs as root; tuigreet runs as `greetd` either way. The greeter's session has no root user manager (`user-early-light`), which took a second off every boot.

**Audio.** `pipewire`, `pipewire-pulseaudio`, `pipewire-alsa`, `alsa-plugins-pulseaudio`, `wireplumber`, and `pulseaudio-utils` for the `pactl` the volume keys use.

**Portals.** `xdg-desktop-portal` with the GTK backend, so a Flatpak's file chooser has something to talk to without pulling in a Qt runtime.

**Hardware.** `bluez` (installed, not enabled), `upower`, `thermald`, and `wpa_supplicant` as NetworkManager's Wi-Fi backend instead of `iwd`. `cpu-power.service` applies a cool policy at boot and after every resume (12 W sustained, EPP `balance_power`); `ujust boost` lifts it, `ujust cooler` goes colder, `ujust cpu-status` shows the limits and throttle counters.

**Networking.** `tailscale`, with `tailscaled` enabled and the tunnel MTU clamped to 1200 ([why](#the-tailnet-mtu-clamp)); `nmap-ncat`.

**Tooling the base omits.** `just` (the `ujust` recipes), `flatpak` (the dotfiles' Flatpak module calls `/usr/bin/flatpak`), `git-core` (the install recipes clone before Nix exists), `chrony`, `stow`, `zsh`, `wl-clipboard`, and rootless `podman`, verified working for distrobox from Nix.

**Fonts.** Three: `jetbrains-mono-fonts` (every terminal, bar and launcher in the dotfiles uses it, and on first boot there's no Nix profile yet), `google-noto-color-emoji-fonts`, `liberation-sans-fonts`.

### Waydroid

Android apps in an LXC container: `waydroid` and `waydroid-selinux`. It's in the image because `waydroid container start` has to be root, and Determinate Nix on a bootc host can't install system units. Fedora 45 builds in the Rust binder driver, so nothing is needed kernel-side.

```bash
ujust setup-waydroid init          # download the Android images (VANILLA or GAPPS)
ujust setup-waydroid configure     # optional: GAPPS, ARM translation, widevine
ujust setup-waydroid integration   # optional: one window per app
ujust setup-waydroid reset         # start over
```

The container service is **disabled, not masked**: opening Waydroid starts it through D-Bus activation, so a machine that never opens an Android app never runs a privileged container at boot. A polkit rule lets `wheel` stop and restart that one unit without a prompt. One known upstream bug: the Rust binder driver fails transfers over about 1 MB ([waydroid#2422](https://github.com/waydroid/waydroid/issues/2422)); suspect it first if large downloads inside Android die.

### The Wi-Fi trap, on other hardware

`fedora-bootc` ships about half of Fedora's firmware, and `iwlwifi-mvm-firmware` isn't in it, so this laptop's Intel CNVi `[8086:02f0]` first booted with **no Wi-Fi at all**. The image adds it, plus two packages that don't arrive on their own: `NetworkManager-wifi` (without it NetworkManager ignores Wi-Fi devices) and `wireless-regdb` (without it the card may not transmit). `iwlwifi-mld-firmware` stays installed with its payload removed, because `iwlwifi-mvm-firmware` requires it by name. **Run `lspci -nn` before deploying this image to a different machine.**

### What it leaves out

No gaming stack, no KDE or Qt applications, no RPMFusion codecs, no GTK audio or Bluetooth GUIs, no in-image virtualization, no man pages, no translations other than English, no boot splash, no fingerprint login ([why](https://github.com/Mshnwq/NixBootc/wiki/Fingerprint)). Most of it is recoverable: the archived blocks are commented out in place in `build_files/`, each with its measured cost and a way back.

---

## Boot

A cold boot takes **8.2 s** on the laptop, down from 22.1 s:

```
Startup finished in 3.419s (firmware) + 944ms (loader) + 705ms (kernel) + 961ms (initrd) + 2.175s (userspace) = 8.207s
```

The whole story, every change, dead end and trade-off, is on the wiki's [Boot time](https://github.com/Mshnwq/NixBootc/wiki/Boot-time) page. The parts that shape the image:

- **No splash.** Plymouth cost ~1.2 s wherever it met i915's panel modeset. Its units are masked and it's out of the initramfs (the package stays, because removing it shifts system UIDs).
- **The wallpaper instead.** GRUB draws the login screen's wallpaper with no menu in front of it, and the kernel leaves it on screen until i915 takes over. Tap **Esc** at power on for the menu.
- **i915 loads in 0.17 s, not 1.1 s.** `50-initramfs.sh` stores it uncompressed and renames its ftrace record list (`build_files/elf-mcount.py`), which the kernel walked against every symbol at load. The edit breaks the module's signature, so it's removed: **Secure Boot (or `module.sig_enforce=1`) would refuse i915.**
- **A 31 MiB initramfs** (from 114): no network stack, no TPM or tang disk unlock, no server drivers, microcode for this CPU only. LUKS with a passphrase, FIDO2 key or smart card still works. A guard fails the build if anything the root needs goes missing.
- **Nothing on the boot path that doesn't need to be:** services the login screen doesn't need start on demand or as `Type=exec`, measured-boot and other always-skipped units are masked, and systemd's mount rate limit is raised (kernel argument).

Three one-time steps live outside the image, in `/boot` and the firmware, so they're recipes:

```bash
ujust grub-wallpaper     # no GRUB menu, the wallpaper from GRUB until i915 (and after each wal run)
ujust grub-no-tpm        # GRUB stops having the firmware hash everything into the TPM: ~1 s
ujust boot-skip-shim     # a firmware entry straight to GRUB (Secure Boot off only): ~0.3 s
```

Each has an `off` or a counterpart (`ujust grub-wallpaper off`, `ujust grub-no-tpm off`, `ujust boot-via-shim`).

---

## Installation

### Rebasing an existing Fedora Atomic system

From any bootc-based Fedora Atomic system:

```bash
sudo bootc switch ghcr.io/mshnwq/nixbootc:latest
sudo systemctl reboot
```

On an older `rpm-ostree` system that predates bootc:

```bash
sudo rpm-ostree rebase ostree-unverified-registry:ghcr.io/mshnwq/nixbootc:latest
sudo systemctl reboot
# then, once booted into the image:
sudo bootc switch ghcr.io/mshnwq/nixbootc:latest
```

### Pinning and rolling back

Every build is tagged `latest`, with a `YYYYMMDD` datestamp and the 7-character commit SHA, so you can pin a day or a commit:

```bash
sudo bootc switch ghcr.io/mshnwq/nixbootc:20261220
```

The previous deployment is always kept. If a build breaks your machine, this is the whole recovery:

```bash
sudo bootc rollback && sudo systemctl reboot
```

If it won't boot at all, tap Esc at power on and pick the previous entry in GRUB's menu.

---

## Post-install setup

The image ships [`just`](https://just.systems/) recipes; run `ujust` with no arguments to list them. On a fresh install, one command runs the whole chain in order, and can be re-run after a failure:

```bash
ujust setup          # install-dotfiles → install-nix → install-home-manager
```

Or step by step:

```bash
ujust install-dotfiles          # clone github.com/Mshnwq/dotfiles → ~/Documents/.dotfiles, then stow
ujust install-nix               # Determinate Nix in ostree mode (survives upgrades)
ujust install-home-manager      # home-manager switch: brings in Hyprland itself, and themes it
```

Then join the tailnet once per machine (`tailscaled` is already running), and reboot into **Hyprland (NixGL)** at the greeter:

```bash
sudo tailscale up
```

Optional:

```bash
ujust set-static-ip 192.168.1.50/24 192.168.1.1   # optional 3rd argument: DNS
ujust setup-waydroid init                         # Android apps
```

### What `install-nix` configures

Determinate Nix in **ostree mode**, state under `/var/lib/nix`, `trusted-users = root @wheel`, XDG base directories, and binary caches for `devenv`, `hyprland`, `yazi` and `nix-community`, so Hyprland arrives prebuilt.

- **The daemon's units come from the image.** The installer links `nix-daemon.{service,socket}` into `/nix`, which isn't mounted when systemd first reads units, and makes up for it with a full `daemon-reload` at every boot. The image ships both units in `/usr/lib/systemd/system` instead, and `install-nix` finishes with `ujust nix-units-from-image`, which removes the installer's links. A machine that installed Nix earlier needs that recipe run once.
- **The cache list doesn't re-apply itself.** The installer writes it once, into `/etc/nix/nix.custom.conf`. Adding a cache to the recipe later changes nothing on an installed machine: edit that file, restart `nix-daemon`, and keep it in step with the recipe and the dotfiles' `flake.nix` `nixConfig`.

### Flatpak

The declared Flatpak set lives in the dotfiles' home-manager module `programs/flatpak.nix`, not in the image: every `home-manager switch` adds `flathub`, drops the `fedora` remotes, installs what's listed and removes what a previous switch installed and the list no longer names. `flatpak` itself stays in the image, because the module calls `/usr/bin/flatpak` and system installs need the runtime that made them.

---

## Day-two operations

```bash
bootc status                 # current image, digest, staged deployment
bootc upgrade --check        # anything new, without staging it?
sudo bootc upgrade           # stage the newest image for the next boot
sudo bootc rollback          # boot the previous deployment instead
ujust                        # every recipe
```

**Updates are manual, on purpose.** `fedora-bootc` enables `bootc-fetch-apply-updates.timer`, which downloads an image and reboots into it on its own schedule. On a laptop that's a reboot arriving mid-task, so the image disables it. Upgrade when it suits you; to get the timer back on one machine, `sudo systemctl enable --now bootc-fetch-apply-updates.timer`.

Builds run on every push to `main` (except README-only ones) and on pull requests. The base image moves independently of this repo, so an occasional manual **Run workflow** pulls in upstream Fedora updates.

### When the greeter is plain

Plain `tuigreet` is the fallback, and login works the same. The reason is in the journal (`sudo journalctl -b -t greetd-wrapper`); a themed boot logs nothing.

| Message | Fix |
| --- | --- |
| `no readable /var/lib/greetd-pywal/colors` | no theme written yet: change the wallpaper, or run a home-manager switch |
| `cannot copy …`, or SELinux denials for `xdm_t` | labels missing: `sudo semodule -B && sudo restorecon -Rv /var/cache/tuigreet /run/greetd-pywal` |
| `kmscon failed earlier this boot` | kmscon crashed; a reboot tries the themed greeter again |

A black screen at the greeter: press Esc at power on, `e` on the entry, and add `greetd.plain` to the kernel line. `sudo touch /etc/greetd/no-kmscon` makes plain permanent.

---

## Security and network

**Passwordless sudo.** `/etc/sudoers.d/wheel-nopasswd` gives `wheel` root without a prompt: a deliberate single-user-laptop trade-off. Any process running as your user can become root silently. `sudo rm /etc/sudoers.d/wheel-nopasswd` opts out until the next update; delete it from `system_files/` in a fork to opt out for good.

**What listens.** There is no host firewall: `fedora-bootc` doesn't ship one, and every nftables chain is `policy accept`. Exposure is whatever binds to a real interface, audited:

| port | service | state |
| --- | --- | --- |
| `:22` | sshd | **test VMs only** (`ConditionVirtualization=vm`) |
| `:41641` | tailscaled | open, required |
| `:5353` | avahi-daemon | disabled, service and socket |
| `:5355` | LLMNR | off |
| `192.168.240.1:53`, `:67` | dnsmasq | bound to `waydroid0` only |

A static nftables ruleset that leaves tailscale's and waydroid's chains alone is the open item here.

### The tailnet MTU clamp

`tailscaled.service.d/10-mtu.conf` sets `TS_DEBUG_MTU=1200`, down from 1280. Not because of this machine's network (`tracepath` says 1500), but the far end: in the k3s cluster, the Tailscale operator's proxy pods sit on 1280-MTU interfaces *and* run Tailscale themselves, so a full-size tunnel packet fits through neither and is dropped silently. At 1200, a 612 KB image that used to time out arrives in 2–4 s. The real fix is a `ProxyClass` on the operator side; this is the client-side workaround.

### Image signing

Every image pushed from `main` is signed with [cosign](https://github.com/sigstore/cosign); the public key is [`cosign.pub`](./cosign.pub):

```bash
cosign verify --key cosign.pub ghcr.io/mshnwq/nixbootc:latest
```

---

## How the image is built

The base is an `ARG`, and everything else is one orchestrated `RUN`:

```text
 quay.io/fedora/fedora-bootc:45        ← SOURCE_REGISTRY/SOURCE_IMAGE:SOURCE_TAG
            │
            │   greeter stages, built separately and cached:
            │     build-tuigreet.sh    tuigreet 0.11.2 + wallpaper patch
            │     build-selinux.sh     greetd → kmscon → tuigreet SELinux add-on
            ▼
 build_files/build.sh                  ← runs every numbered stage; each runs standalone
            │
            ├─ 05-ostree-layout.sh     /usr/local and /opt → /var, the ostree way
            ├─ 10-packages.sh          the package set, one SELinux policy rebuild
            ├─ 15-desktop-base.sh      GL, Xwayland, portal, audio, polkit
            ├─ 20-system-files.sh      system_files/ into the image
            ├─ 25-ujust.sh             ujust on plain `just`
            ├─ 30-services.sh          enable / disable / mask, with guards
            ├─ 40-nix.sh               stage the Determinate Nix installer
            ├─ 44-strip-base.sh        remove what the base ships and this doesn't need, then GUARD
            ├─ 45-slim.sh              translations, docs, firmware this hardware can't load
            ├─ 46-grub-modules.sh      the GRUB modules the wallpaper needs, version-matched
            ├─ 47-hwdb.sh              hardware database in /usr, not rebuilt after updates
            ├─ 48-reproducible.sh      pin what changed every build, so layers stay identical
            └─ 50-initramfs.sh         the 31 MiB initramfs and the fast i915, then GUARD
            │
            ▼
 ostree container commit  →  bootc container lint  →  rechunk  →  push  →  sign
```

The guards are the point. `dnf remove` also removes reverse dependencies, so a one-line removal can cascade: the strip guard has already turned one such cascade (119 packages, including `gtk3`, `Xwayland` and `mesa-dri-drivers`) into a failed build instead of an unbootable desktop. The initramfs guard does the same for the boot: the root's drivers must be there, and everything trimmed on purpose must stay out.

---

## How CI works

One job on GitHub Actions, from push to signed image in **under 4 minutes** with warm caches (about 8.5 before):

```mermaid
flowchart LR
  A["Checkout<br/><small>image store in RAM</small>"] --> B["Preflight<br/><small>same script as locally</small>"]
  B --> C["Build<br/><small>greeter + RPMs from cache</small>"]
  C --> D["Check<br/><small>no CI leftovers in the image</small>"]
  D --> E["Rechunk + lint<br/><small>rpm-ostree</small>"]
  E --> F["Push once<br/><small>only changed layers</small>"]
  F --> G["Sign the digest<br/><small>cosign</small>"]
  C1[("greeter<br/>artifacts")] -.-> C
  C2[("RPMs +<br/>metadata")] -.-> C
  C3[("registry<br/>blob memory")] -.-> F
  classDef cache fill:#e3eefc,stroke:#1f6feb,color:#000
  class C1,C2,C3 cache
```

- **Pull requests build and check, but publish nothing.** Push and sign run only on `main`.
- **Rechunking** re-derives the layers from the final filesystem, so files the strip stages delete stop costing download, and consecutive images share most layers: an update can be as small as 3 layers, ~25 MiB.
- **Caches** keep the compiled greeter (by input hash and ISO week), the RPMs and repo metadata, and which layers the registry already has.

How it got there is on the wiki: [CI v2.0](https://github.com/Mshnwq/NixBootc/wiki/CI-v2.0) covers the profiling, every change and dead end, and the evidence that the image is unchanged; [CI v2.1](https://github.com/Mshnwq/NixBootc/wiki/CI-v2.1) covers the follow-up fixes, sign-once, the background pull and fewer changed layers per build.

---

## Building locally

### Verifying before you push

Cheapest first; each tier catches a different class of failure.

| Tier | Command | Cost | Catches |
| --- | --- | --- | --- |
| 1 | `preflight` | instant, offline | bad shell, broken sudoers or justfile, layout drift, invalid workflow YAML |
| 1b | `preflight --packages` | ~50 KB | a package missing from the target Fedora release |
| 2 | `test-packages` | ~100 MB | dependency conflicts, unsatisfiable requires |
| 3 | `build-os` | GBs on the first run | everything else: `system_files`, units, `bootc container lint` |
| 4 | `build-vm` | ~15 GB disk | does it actually **boot**: greeter, session, hardware |
| — | `try-os` | 1 + 4 | check, build and boot it, in one command |

```bash
preflight                    # always
test-packages                # when packages change
build-os                     # before a push you care about
try-os                       # check it, build it, boot it in a VM
try-os --fast                # check and build, no VM
try-os --reuse               # boot the last image again
```

CI runs the *same* `tools/preflight.sh`, so local and CI can't drift.

### Building the image

`build-os` (in the devenv shell) wraps the command CI runs. Every knob is an environment variable, passed as a `--build-arg` only when set, so the `Containerfile`'s defaults stay the single source of truth:

| Variable | Default |
| --- | --- |
| `OS_SOURCE_IMAGE` | `fedora-bootc` (from the `Containerfile`) |
| `OS_SOURCE_TAG` | `45` (from the `Containerfile`) |
| `OS_IMAGE_TAG` | `mshnwq-os:local` |

```bash
build-os                              # fedora-bootc:45 → localhost/mshnwq-os:local
OS_SOURCE_TAG=44 build-os             # another Fedora release
podman build -t nixbootc .            # or plain podman, no devenv needed
```

### Booting it in a VM

`build-vm` turns the image into a bootable qcow2 (or `--type iso` for an Anaconda installer) with [bootc-image-builder](https://github.com/osbuild/bootc-image-builder); `--run` boots it with `virt-install`, and `tools/run-vm.sh` boots it on plain qemu without libvirt. It builds with `sudo podman` on purpose, because bootc-image-builder runs as root and needs the image in root's store. The committed `disk_config/disk.toml` carries no credentials; point `OS_DISK_CONFIG` at a local config that creates a user.

### The scripts

| Command | File | For |
| --- | --- | --- |
| `preflight` | `tools/preflight.sh` | offline checks; CI's first step |
| `test-packages` | `tools/test-packages.sh` | resolve the package set in a container |
| `build-os` / `lint-os` | devenv scripts | the image build CI runs / shellcheck |
| `build-vm` | `tools/build-vm.sh` | image → qcow2, raw or ISO |
| — | `tools/run-vm.sh` | boot the qcow2 on qemu |
| `try-os` | `tools/try-it.sh` | preflight → build → boot |
| — | `tools/rechunk-measure.sh` | what rechunking reclaims, measured |

### Development shell

A [devenv](https://devenv.sh/) shell (`devenv shell`, or `direnv allow`) provides the scripts above, S3 tooling for build artifacts (`cp .env.example .env` first), and two git hooks: `lint-os` on commit, and an image build before push that's **opt-in** (`OS_BUILD_HOOK=1 git push`), because a silent multi-minute push looks like a hang. The shell is only needed to work *on* the repo; building needs nothing but `podman`.

---

## Repository layout

```text
.
├── Containerfile              # base ARGs → greeter stages → build.sh → commit → lint
├── build_files/               # what makes this image different from the base
│   ├── build.sh               #   runs the numbered stages in order
│   ├── 05…50-*.sh             #   the stages (see How the image is built)
│   ├── build-tuigreet.sh      #   greeter stage: tuigreet + tuigreet-wallpaper.patch
│   ├── build-selinux.sh       #   greeter stage: SELinux add-on (selinux/)
│   ├── semodule-defer.sh      #   one SELinux policy rebuild instead of five
│   └── elf-mcount.py          #   i915 without its ftrace record list
├── system_files/              # copied into the image as is
│   ├── etc/                   #   greetd, sudoers, drop-ins, Wi-Fi backend
│   └── usr/                   #   session, ujust, cpu-power, udev, kargs.d, dracut, GRUB helpers
├── tools/                     # preflight, test-packages, build-vm, run-vm, try-it, rechunk-measure
├── disk_config/               # bootc-image-builder: qcow2 and installer ISO configs
├── .github/                   # build.yml, Renovate and Dependabot for Actions
├── devenv.nix / devenv.yaml   # dev shell, scripts, git hooks
└── cosign.pub                 # public half of the signing key
```

---

## Wiki

The long-form write-ups live in the [wiki](https://github.com/Mshnwq/NixBootc/wiki):

| Page | What it covers |
| --- | --- |
| [Boot time](https://github.com/Mshnwq/NixBootc/wiki/Boot-time) | 22.1 s → 8.2 s: the analysis, every change by boot phase, the i915 story, GRUB, dead ends, trade-offs |
| [CI v2.0](https://github.com/Mshnwq/NixBootc/wiki/CI-v2.0) | the image build from 8.5 minutes to under 4: profiling, caches, evidence the image is unchanged |
| [CI v2.1](https://github.com/Mshnwq/NixBootc/wiki/CI-v2.1) | the follow-up: four defects fixed, sign-once, background pull, fewer changed layers |
| [Extra](https://github.com/Mshnwq/NixBootc/wiki/Extra) | side work, such as the [fingerprint](https://github.com/Mshnwq/NixBootc/wiki/Fingerprint) attempt |

---

## Credits

- [Fedora bootc](https://docs.fedoraproject.org/en-US/bootc/) and [bootc](https://bootc-dev.github.io/bootc/): the base image and the idea of an OS as a container
- [Universal Blue](https://universal-blue.org/): the image template this started from, and `ujust`
- [Determinate Systems](https://determinate.systems/): a Nix installer with proper ostree support
- [greetd](https://sr.ht/~kennylevinsen/greetd/), [tuigreet](https://github.com/apognu/tuigreet), [kmscon](https://github.com/Aetf/kmscon): the login screen

Licensed under [Apache 2.0](./LICENSE).
