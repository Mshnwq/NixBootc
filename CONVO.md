# Session record — 2026-11-29

Everything done in this session, in order, with the measurements behind each
conclusion. Companion to `MEMORY.md` (the 2026-09-06/07 session) and
`REPORT.md` (the size analysis as a standalone document).

---

## Starting point

Branch `minimal-image`, **zero commits**, working tree byte-identical to the
end of the September session: 6 modified files, 3 untracked (`MEMORY.md`,
`USAGE.md`, `build_files/15-desktop-base.sh`, `tools/`).

`preflight` passed clean. The September build artefacts were still present —
`localhost/mshnwq-os-minimal:vm` in root podman storage, built `2026-09-07
14:29`, which *post-dated* the last source edit (`13:03`). So "does the minimal
image build" was already answered before anything was run.

---

## Two bandwidth traps found before pushing

1. **`build-os` overrode the Containerfile's base.** `devenv.nix` hardcoded
   `OS_SOURCE_IMAGE:=bazzite`, `OS_SOURCE_SUFFIX:=-nvidia`, `OS_SOURCE_TAG:=stable`
   and passed all three as `--build-arg` unconditionally. On `minimal-image`
   that silently built the *wrong* image from a 5.7 GB base. `USAGE.md`
   documented the opposite ("unset variables are not passed") — true of
   `tools/build-vm.sh`, which guards each one, but not of `build-os`. Fixed to
   match the documented behaviour.
2. **`tools/build-vm.sh` passed `--pull=newer` for the builder image.** The
   cached BIB was 5 months old, so every run risked re-downloading ~964 MB.
   Now defaults to `--pull=missing` via a new `OS_BIB_PULL` knob.

Also added to `build-vm.sh`: `--no-build` (reuse an image already in root
storage) and `OS_DISK_CONFIG` (point BIB at a different config).

---

## Four commits, then pushed

```
040fc47  Add a minimal base-main variant, built to its own package
299b1c1  Point the ISO kickstarts at this image
5182cb1  Document architecture, usage and session findings
13209c8  Add four-tier local verification tooling
```

The README's 477 lines are now committed — it had been lost twice in September
by being reverted before a commit.

The kickstart commit fixed a real template leftover: both installer kickstarts
ran `bootc switch` to `ghcr.io/ublue-os/image-template:latest`, so anything
installed from those ISOs tracked the upstream template, never this image.

---

## The workflow could not do what was asked

Four blockers, all fixed in `040fc47`:

| Blocker | Consequence |
| --- | --- |
| `on.push.branches: [main]` | pushing `minimal-image` triggered nothing |
| login/push/sign gated on default branch | a branch build would discard its image |
| matrix passed `SOURCE_SUFFIX=-nvidia` | resolved to `base-main-nvidia`, which does not exist |
| name would be `bazzite-hyprland-nix` | that package already exists at 5.24 GB — would have been overwritten |

Resolution: variant branches publish to their own package (`<repo>-minimal`),
the matrix drops to a single empty suffix, and the publish gate accepts the
variant branch as well as `main`.

**CI run #112 succeeded in 7m 20s**, publishing `bazzite-hyprland-nix-minimal`.

---

## The base moved: F44 → F45

`base-main:latest` is now **`45.20261129`**, kernel `7.3.4-300.fc45`. Everything
verified locally in September was F44, so CI built against a Fedora nobody had
tested.

`preflight --packages` against F45 raised three warnings. All three were false
positives:

- `python3-tools` — virtual provide from `python3-idle` (already known)
- `fontawesome-6-free-fonts`, `fontawesome-6-brands-fonts` — F45 renamed these
  to `fontawesome-7-*`, **but the new packages carry an explicit compatibility
  `Provides:` for the old names**, so the existing install line resolves fine

mdapi resolves binary names only, never `Provides` — exactly why tier 1b is
advisory. Tier 3 (the real CI build) confirmed it.

---

## Size comparison, measured from registry manifests

| | `-nvidia` (published) | `-minimal` (new) | delta |
| --- | --- | --- | --- |
| Compressed total | **5.945 GB** | **3.602 GB** | −2.343 GB (−39.4%) |
| Layers | 129 | 260 | +131 |
| Base image | bazzite-nvidia 5.705 GB | base-main **3.107 GB** | −2.598 GB |
| Our own layer | ~240 MB | **495.7 MB** | +256 MB |
| Fresh qcow2 | — | 4.07 GB (F45), 3.86 GB (F44) | — |

Verified by digest: **exactly one layer is ours** (495.7 MB compressed,
1.31 GB uncompressed), all 259 base layers pass through untouched, none
dropped.

**Caveat that halves the headline:** `bazzite-nvidia:stable` has itself been
rechunked and shrunk since September — now **4.914 GB across 256 layers**, down
from 5.71 GB / 128, sharing *no* layers with the published image. A bazzite
build made today would be ~5.15 GB, so the fair like-for-like saving is nearer
**1.55 GB (~30%)**. The 39.4% figure partly measures a three-month-stale
comparator.

### On layer count

The jump 129 → 260 is neither a win nor a cost; layer *count* is close to
irrelevant. The "minimise layers" advice concerns sequential `RUN` commands
accumulating, where a file deleted later still costs bytes earlier. Neither
image is built that way — both are rechunked, partitioning the same content.

Granularity differs: base-main's median layer is **3.36 MB** against the
bazzite image's **22.84 MB**. Finer chunks help upgrades in principle, with
three honest limits: it was never measured; base-main's largest single layer is
**799.2 MB (25.7% of the image)** versus bazzite's 393 MB (6.6%), so by
worst-case refetch base-main is the *worse* shape; and per-layer overhead is
real though small.

What decides download cost is **which** layers change. For the upgrade
performed most often — rebuilding your own image — minimal is *worse*: 495.7 MB
versus ~240 MB, because your layer doubled.

---

## VM testing

Built a qcow2 from the published F45 artefact (BIB, `--no-build`, 4 min) with a
gitignored `disk_config/disk-vm.toml` creating a `mshnwq` account — the
September disk had no account, which is why it was a dead end.

Boot confirmed end to end:

```
Welcome to Fedora Linux 45.20261129.0 (Forty Five)!
systemd 262.1-1.fc45 running in system mode
```

SDDM rendered, session dropdown offered **Hyprland (NixGL)**, user selectable.

---

## Getting Hyprland to actually run

Four distinct failures, none of them the image's fault.

**1 & 2 — DRM ownership.** Two crash reports, identical cause:

```
[libseat] Could not take device: Device or resource busy
libseat: Couldn't open device at /dev/dri/card1
drm: Found no gpus to use, cannot continue
CRIT: Cannot open backend: no allocator available
```

SDDM's `weston` greeter held `/dev/dri/card1`. Three independent blockers were
in play: the greeter owned the GPU; the launch came from SSH (no seat, so DRM
master is unobtainable regardless); and `Hyprland` was run directly rather than
`start-hyprland`. Wrapping in `nix run … nixGL -- Hyprland` changed nothing —
the failure happens before any GL call.

**3 — `home-manager switch` failed to evaluate.**

```
… while evaluating attribute 'checkPhase' of derivation 'nixGLIntel'
    33|  for i in $(${pcre}/bin/pcregrep -o0 …)
  2159|  pcre = throw "'pcre' has been removed…";  # Added 2026-10-25
```

nixGL's `checkPhase` shells out to `pcregrep`; nixpkgs deleted `pcre` on
2026-10-25; the flake has `nixgl.inputs.nixpkgs.follows = "nixpkgs"` →
unstable. Verified the fix is already available in the existing inputs:

| input | `pcre` |
| --- | --- |
| `nixpkgs-stable` (nixos-26.05) | pcre-8.45 |
| `nixpkgs-old` (nixos-25.11) | pcre-8.45 |
| `nixpkgs-unstable` | removed |

One-line fix: `nixgl.inputs.nixpkgs.follows = "nixpkgs-stable"`. **Still
unapplied** — worked around instead.

**4 — the real reason the greeter session failed.** Selecting the session gave
a 1-second session, exit 2, no crash report and no `hyprland.log`. The binary
says why:

```
ERR from start-hyprland: Nix environment check failed:
Hyprland was installed using Nix, but you're not on NixOS.
This requires nixGL to be installed as well.
```

`start-hyprland` exits 1 before launching anything if nixGL is absent — and
nixGL was absent because the home-manager switch above could not evaluate.
Everything converged on the same root cause.

Resolved with `nix profile install github:guibou/nixGL --impure`, which uses
nixGL's own locked nixpkgs and sidesteps `pcre`. **Hyprland then ran** — the
first time it has ever been launched on any build of this image.

---

## Image finding worth acting on

`system_files/usr/share/wayland-sessions/hyprland-nixgl.desktop` ships
`Exec=start-hyprland`, with no absolute path. That binary lives only in a
**per-user Nix profile**. So the image advertises `Hyprland (NixGL)` to every
user — including ones who have never run `ujust install-nix` — and silently
bounces them back to the greeter. This affects real installs, not just VMs.

---

## Corrections made during the session

- **"~84 minutes for the 3.6 GB pull" was wrong** — it took ~20. The estimate
  came from a ~700 KiB/s hotspot figure measured in September; the machine is
  no longer on that connection. Stale throughput should not be quoted as fact.
- **"Your CI build is going to fail on fontawesome" was wrong.** The F45
  packages carry compatibility `Provides:` for the old names. Nearly "fixed" a
  non-bug.
- **The SDDM-session PATH hypothesis was wrong.** A login shell resolves
  `start-hyprland` correctly; the real cause was the nixGL precondition check.
- **Layer count was initially called a "bonus".** Too glib — see above.
- **"Removing SDDM saves 76.4 MB" was overstated.** `kvantum` requires
  `qt6qml(org.kde.desktop)`, and both `kvantum` and `keepassxc` link
  `libQt6Svg`, so most of the Qt tree stays regardless. Genuinely
  SDDM-only: `sddm`, `qt6-qtmultimedia`, `qt6-qt5compat` — about **8.7 MB**.
  `qt6-qtwayland` must stay explicit: nothing *links* it (it is a runtime
  platform plugin) and the build uses `install_weak_deps=False`, so dropping it
  would push every Qt app onto Xwayland.

---

## Housekeeping done

- F44 images removed (`base-main:latest`, `mshnwq-os-minimal:vm`, 2 dangling,
  `fedora:44`) — they shared one ~7.53 GB blob, so all had to go together
- Test VM destroyed, undefined, 24 GB disk deleted (it had grown from 3.78 GiB
  as the Nix closure was installed), throwaway SSH key removed
- **37 GB free**

F44 is now gone locally. Recovering it means `ghcr.io/ublue-os/base-main:44`
plus a rebuild, since `:latest` is F45.

---

## What happened after this point

The session continued well past the above. Summarised here; the full account,
with every measurement, is in `IMAGES.md`.

- **`minimal-tty` built and published** — SDDM replaced by greetd + tuigreet.
  3.590 GB, only 12 MB smaller than `minimal`: `kvantum` requires
  `qt6qml(org.kde.desktop)` and it and `keepassxc` link `libQt6Svg`, so the Qt
  tree stayed regardless. A terminal login was the point, not size.
- **`spike-fedora-bootc` built and published** — the ublue base dropped for
  upstream `fedora-bootc`. First build 1.930 GB.
- **Eight further rounds of removals**, each measured by leave-one-out rather
  than estimated: Qt/KDE (560 MB installed, 178 packages), GTK applications
  archived, `filezilla` and `xdg-desktop-portal-gtk` removed, `nodocs`,
  locale catalogues stripped to English, virtualization archived (417 MB, 207
  packages), five fonts reduced to one.

**Final: 1.403 GB** against the published `-nvidia`'s 5.945 GB — **−76.4%**,
4.542 GB smaller. Image layer 839.0 → 312.0 MB. Packages 690 → 245.

### Two more corrections worth keeping

- **A projection missed by 2.7x.** The `nodocs` + locale round was estimated
  at ~128 MB compressed and delivered 46.7 MB. The estimate applied the
  layer's average compression ratio — derived from a layer dominated by
  binaries — to locale catalogues and documentation, which are text and
  compress far better. Installed-size estimates for text-heavy content are
  upper bounds.
- **`oci: false` was the wrong diagnosis** for the spike sharing zero layers
  with its base. Switching to `oci: true` produced a correctly OCI image that
  still shares nothing; the cause is recompression across the registry
  boundary, not format conversion.

## Booting it (2026-11-30)

The spike image was finally booted. It works, and booting found four defects
that resolving dnf transactions never could:

| found | breaks |
| --- | --- |
| `libvirt` group vanished with the virt stack | image *assembly* (`useradd` exit 6) |
| `/usr/local` read-only on fedora-bootc | `install-nix` entirely |
| `git` absent from fedora-bootc | two recipes that `git clone` |
| recipes assume `~/.config` exists | two recipes, **on every variant** |

All four are fixed. The `/usr/local` one mattered most: ublue ships
`/usr/local -> ../var/usrlocal`, upstream fedora-bootc leaves a real directory
under read-only `/usr`, and the Determinate installer writes
`determinate-nixd` there. Its failure mode hid the cause — it half-installs,
bind-mounts `/var/lib/nix` over `/nix`, and that mount shadows the installer
script, so the retry reports only "No such file or directory".

Verified on a clean image: boots, greetd active, `ujust` lists all 7 recipes,
`install-nix` completes (82 store paths, daemon active), `install-dotfiles`
completes unaided.

Three further problems stood between that and a desktop, **none of them the
image**: the VM had no 3D acceleration; nixGL wrapping was silently disabled
because its config lives inside the `mpv` module (`lib.nixGL.wrap` is the
identity function when `nixGL.packages` is unset); and `pcre` reaches nixGL by
two routes, so `inputs.nixpkgs.follows` fixed only one. Resolved by moving to
upstream `guibou/nixGL`. Full detail in `SPIKE.md`.

## Reaching a working desktop (2026-11-30)

The image needed no further changes. Everything between "boots" and "desktop"
was configuration, and all of it is recorded in `SPIKE.md` under *Downstream
findings*. In brief:

- **nixGL silently un-wrapped.** Its only config lived inside the mpv module;
  disabling mpv made `lib.nixGL.wrap` a no-op, and Hyprland failed on
  `gbm failed to create a device`. Moved to `user.nix`.
- **The VM had no 3D acceleration** — my error. Recreated with
  `--video virtio,accel3d=yes --graphics spice,gl.enable=yes`, after which the
  guest reports `+virgl`.
- **`pcre` reaches nixGL twice**, and `follows` fixes only one path; the
  overlay route still used unstable. Resolved with upstream `guibou/nixGL`.
- **Cache eviction, not misconfiguration.** hyprland v0.56.0 had aged out of
  cachix; v0.57.2 fetches 160 paths and builds nothing. yazi can never be
  cached — the config patches it with `overrideAttrs`.
- **dunst** was installed as a package but never enabled as a service, so
  D-Bus could not activate `org.freedesktop.Notifications`.
- **stow and home-manager both claim 17 files**, so activation refused to
  clobber them.

Two image changes came out of it: **zsh is now the default shell** for new
users, and a **first-login prompt** offers to run `ujust install-nix` rather
than running it unattended.

## Where things stood (2026-11-30)

- `minimal-image`, `minimal-tty` and `spike-fedora-bootc` all pushed, CI
  green, images published
- **Nothing from `minimal-tty` onward has ever been booted.** Every removal
  was verified by resolving the dnf transaction, which proves packages
  resolve — not that the system works. `SPIKE.md` carries the checklist.
  *(Superseded on 2026-12-01: the spike has since been booted repeatedly and
  `ujust setup` completed unaided on a clean image.)*
- Archiving virtualization removed it from the *image* — no VMs inside the
  booted system. Building and booting the image from a host with libvirt is
  unaffected; `build-vm.sh --run` works unchanged.
- `ujust install-cpu-governor` will fail until its build toolchain is
  restored or moved into the recipe
- The `pcre` one-liner in the dotfiles flake still unapplied
- `hyprland-nixgl.desktop` finding not yet addressed
- Findings 1–9 in `MEMORY.md` still open, including the commented-out nightly
  rebuild

---

# 2026-12-01 — booting it for real, and the dotfiles catching up

The image was finished; everything after this was the userspace around it.

## The minimal/full home-manager profile

`user.nix` now splits its imports, selected by `HM_PROFILE` through
`inputs'.hmProfile` — the same `builtins.getEnv` mechanism as `ENABLE_SOPS`.
`install-home-manager` takes it as a just parameter defaulting to `minimal`.

Two constraints only showed up when actually trying to cut modules: **pywal
is not optional** (zsh and tmux both read its cache), and the
`{ nvim; syncthing; which-key }` settings block **cannot** leave the full
list, because `programs/obsidian/default.nix` is what declares those three
options. The nixGL block also had to move out of `programs/mpv/default.nix`
into `user.nix`, or minimal would silently launch Hyprland unwrapped.

## Four caching problems, all different

1. `install-home-manager` **could not run at all** — `--accept-flake-config`
   is a nix flag the home-manager wrapper rejects. `yes |` is worse than a
   no-op: nix only prompts when stdin is a TTY, so piping *removes* the
   prompt and silently drops the caches. `NIX_CONFIG` is the one that works.
2. `sops-install-secrets` rebuilt every time. `cache.thalheim.io`, which
   sops-nix advertises and which I had recommended adding, **does not hold
   it** — 404 at three revs. `nix-community.cachix.org` does. Probing
   upstream's own package attribute is misleading; probe the path *your*
   build produces.
3. yazi rebuilt, pulling in the whole Rust toolchain. Two independent
   causes: the config patched the source via `overrideAttrs` (killing any
   cache hit), *and* the pinned tag is not in `yazi.cachix.org` anyway.
   v26.9.1 is; v26.8.15 and v26.5.6 are not.
4. Underneath all of it, **`flake.lock` is gitignored**, so every clone
   re-resolves `nixpkgs-unstable` and `sops-nix` and cache hits are luck.

With the first three fixed and the lock pinned, a clean-image `ujust setup`
needs only home-manager's own 8 glue derivations built.

## Two things only booting could have found

**The flake root moves if you edit the wrong copy.** `~/.config/home-manager`
is a stow symlink farm; nix copies a path flake into the store, and the
relative symlinks then resolve against the store path —
`/nix/Documents/.dotfiles/...`. It works only while `flake.nix` is *also* a
symlink, so nix follows it to the repo. Copying a real `flake.nix` into the
stow target breaks everything.

**The wallpaper cannot be set at activation time.** Activation runs in a TTY
and pywal refuses there, so colours generate and the wallpaper does not —
and the `~/.cache/wal/colors` guard then blocks any retry forever. Fixed by
`-n` at activation plus a systemd user service bound to
`graphical-session.target`. The first attempt, a hyprland `exec-once`, failed
because `configType = "lua"` wraps command strings for Lua evaluation and
nested shell quoting breaks.

## install-rice is gone

`setup/theme.sh` became `setupRice` in the pywal module: guarded per
artefact, so first-run only and a re-switch is a no-op. The recipe, the
completion-message line pointing at it, the dependency-chart node and the
README step were all removed.

## Where things stand (2026-12-01)

- Image `4091f3e` published; `ujust setup` verified end to end on a clean
  image, first try, no manual edits
- greetd/tuigreet confirmed working; Hyprland session starts and is themed
- **Open:** commit `flake.lock`; have `install-home-manager` pass `--flake`
  explicitly; confirm `pywal-wallpaper.service` fires at *login* and not
  only on a switch; the dotfiles flake `nixConfig` cache list is out of step
  with the recipe (still lists thalheim, missing nix-community)
- Still open from before: the stow/home-manager 17-file collision,
  `install-cpu-governor`'s archived toolchain
