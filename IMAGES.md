# Image variants

Four images, all measured from registry manifests on 2026-11-29 (compressed
blob sizes — what you actually download). Build rationale lives in
`README.md`; the fedora-bootc investigation in `SPIKE.md`.

---

## At a glance

| | total | layers | base | your layer | greeter |
| --- | --- | --- | --- | --- | --- |
| `-nvidia` | **5.945 GB** | 129 | bazzite-nvidia 5.705 GB | ~240 MB | SDDM |
| `-minimal` | **3.602 GB** | 260 | base-main 3.107 GB | 495.7 MB | SDDM |
| `-minimal-tty` | **3.590 GB** | 260 | base-main 3.107 GB | 483.5 MB | greetd + tuigreet |
| `-spike-bootc` | **1.403 GB** | 66 | fedora-bootc 1.069 GB | 312.0 MB | greetd + tuigreet |

Branches: `main`, `minimal-image`, `minimal-tty`, `spike-fedora-bootc`.
Each publishes to its own GHCR package, so none overwrites another.

`-spike-bootc` is **−76.4%** against the published `-nvidia` (4.542 GB
smaller) and **−60.9%** against `minimal-tty`. All rounds are built and
published; the image layer went from 839.0 MB to 312.0 MB, **−62.8%**.

---

## What each one gives you

### `-nvidia` — bazzite base, currently published

Everything Bazzite ships: gaming stack, KDE fallback session, full codecs via
RPMFusion, every firmware blob, ublue tooling. Last built 2026-09-06, so it is
three months stale.

### `-minimal` — ublue `base-main`

Drops the gaming stack and KDE session. Keeps the `ujust` framework, RPMFusion
codecs, full firmware, podman/distrobox tooling. `15-desktop-base.sh` adds back
what a bare base lacks: mesa DRI + Vulkan, Xwayland, xdg-desktop-portal(+gtk),
pipewire-pulseaudio, wireplumber, polkit, fonts.

### `-minimal-tty` — same base, terminal greeter

SDDM and its Qt greeter replaced by greetd + tuigreet on vt1. tuigreet reads
`/usr/share/wayland-sessions`, so `Hyprland (NixGL)` is offered exactly as
before; it does not list users, so the Nix-build-user hiding config is gone.

Saves only **12.19 MB**. `kvantum` requires `qt6qml(org.kde.desktop)` and both
`kvantum` and `keepassxc` link `libQt6Svg`, so the Qt tree stays for the apps
regardless. The point of this variant is a terminal login, not size.

### `-spike-bootc` — upstream `fedora-bootc`

Drops the ublue base entirely. **Built clean, never booted.** See `SPIKE.md`.

Present in fedora-bootc for free: `podman` 6.2.1, `toolbox` 0.3, `bootc`
1.17.1, `kernel-modules-core`, `NetworkManager`, `systemd`, `dnf5`, `curl`,
`setcap`, ~309 MB of firmware.

Absent, and re-added here: `just` + `flatpak` (flatpak is required by the
`install-custom-flatpaks` recipe), and **`iwlwifi-mvm-firmware`** — this
machine's wireless is an Intel CNVi `[8086:02f0]` on `iwlwifi`, and without it
the laptop boots with no wifi.

Absent and **not** restored: `ffmpeg-free`, RPMFusion codecs, `mesa-freeworld`
(upstream Fedora cannot legally ship these), `distrobox`, plymouth.

`ujust` is reimplemented: `system_files/usr/bin/ujust` wraps plain `just`, and
`build_files/25-ujust.sh` aggregates `/usr/share/ublue-os/just/*.just` and
validates them with `just --summary` at build time, so a broken justfile fails
CI rather than your machine. All 7 recipes keep their names and arguments.

---

## Where ublue's extra ~2 GB goes

Neither base ships a desktop — that was never the difference. ublue's own
label says it: *"A base Universal Blue base image with batteries included"*.

**Firmware is the biggest single item.** Fedora 45 splits firmware into 17
packages totalling **620.5 MB**. fedora-bootc ships 16 of them (~309 MB);
ublue ships effectively everything. base-main's largest layer is 799.2 MB —
25.7% of that image — which lines up with firmware (inferred from size, not
proven).

Absent from fedora-bootc: `qcom-firmware` (175.8 MB),
`mrvlprestera-firmware` (74.7 MB, Marvell switch ASICs),
`iwlwifi-mvm-firmware` (65.7 MB), `iwlwifi-dvm-firmware`, `qed-firmware`.

The rest is RPMFusion codecs, mesa-freeworld, and container tooling.

---

## Layers: what actually matters

Layer **count** is close to irrelevant. The familiar "minimise layers" advice
is about sequential `RUN` commands accumulating, where a file deleted later
still costs bytes earlier. None of these images are built that way — the ublue
bases are *rechunked*, partitioning the same content finely.

Granularity differs a lot:

| | median layer | largest layer |
| --- | --- | --- |
| base-main (259) | 3.36 MB | 799.2 MB (25.7%) |
| bazzite image (129) | 22.84 MB | 393.0 MB (6.6%) |
| fedora-bootc (65) | — | 140.8 MB |

Finer chunks help upgrades in principle, since bootc skips any layer whose
digest is unchanged. Three honest limits: it was never measured here;
base-main's single 799 MB layer means a worst-case refetch *worse* than
bazzite's; and per-layer overhead is real though small.

**What decides your download cost is which layers change, not how many exist.**

### The upgrade tradeoff

Layers are fetched whole — these are gzip blobs, not `zstd:chunked`, so a
layer whose digest changed is refetched in full.

| | your layer | % of image | refetched when you rebuild |
| --- | --- | --- | --- |
| `-minimal-tty` | 483.5 MB | 13.5% | 483.5 MB |
| `-spike-bootc` | 839.0 MB | **43%** | 839.0 MB |

So the spike image is **46% smaller but its routine upgrade is 73% bigger**.
Fresh installs win; the upgrade you perform most often — rebuilding your own
image — costs more.

### Why your layer nearly doubled

Same package list (minus Vulkan, plus `just`/`flatpak`/wifi firmware), yet
483.5 → 839.0 MB. base-main had already installed much of the dependency tree,
so those bytes lived in *shared base layers*. fedora-bootc pre-installs almost
nothing, so it all lands in your layer. Base shrank 2.04 GB, your layer grew
0.36 GB, net −1.66 GB.

### Layer sharing: the spike shares nothing with its base

`minimal`/`minimal-tty` share all 259 of base-main's layers by digest. The
spike shares **zero** of fedora-bootc's 65.

The first theory was format: `build.yml` had `oci: false`, so buildah
converted fedora-bootc's OCI layers to docker schema2. **That theory was
wrong.** Switching to `oci: true` produced a correctly OCI image whose layers
still share nothing:

```
exact size matches: 0/65      digest matches: 0/65
upstream 638,284 -> ours 660,693
upstream 1,210,211 -> ours 1,254,521
```

Every base layer comes out slightly *larger*, which is recompression, not
conversion. The likely cause is the registry boundary:
`ghcr.io/ublue-os/base-main` and the published images live on the **same**
registry, so blobs are cross-repo mounted verbatim; `fedora-bootc` lives on
**quay.io**, so every blob must be re-uploaded to GHCR and buildah re-gzips at
its own settings. Inferred from the evidence, not proven.

Cost: the base portion occupies ~22 MB more than upstream's, and anyone who
already has `fedora-bootc` cached reuses none of it.

Fix, if it is ever worth it: mirror `fedora-bootc` into `ghcr.io` and build
`FROM` that copy, so the blobs are mounted rather than re-uploaded.

`oci: true` was kept regardless — matching the base's format avoids a
pointless conversion — but it does **not** deliver layer sharing.

---

## Reducing your own layer

Measured by leave-one-out on `fedora-bootc:45` — each figure is the **marginal**
saving with everything else still installed, so they are not additive. The full
set was 1,863 MB installed across 690 packages, compressing to the 839.0 MB
layer in the registry (ratio 2.22x).

| remove | installed | ~compressed | packages |
| --- | --- | --- | --- |
| Qt/KDE apps | **560 MB** | ~252 MB | 178 |
| virtualization | **410 MB** | ~185 MB | 197 |
| firmware | 111 MB | — | 3 — **do not: this is wifi** |
| wm-utils | 92 MB | ~41 MB | 81 |
| fonts | 52 MB | ~23 MB | 5 |
| cpu-governor build deps | 38 MB | ~17 MB | 10 |
| `just` + `flatpak` | 21 MB | ~9 MB | 9 |
| desktop-base | 10 MB | ~5 MB | 17 |
| qt6-runtime | 3 MB | — | 1 |

`qt6-runtime` scores 3 MB alone because the KDE apps pulled that tree anyway —
remove the apps and it becomes worth removing too. Groups interact; measure
combinations, not sums.

### Done: Qt/KDE removed

`qt5ct`, `kvantum`, `kvantum-data`, `kvantum-qt5`, `kde-partitionmanager`,
`keepassxc`, `gwenview` and the three `qt6-*` runtime packages are gone. They
are installed as Flatpaks or from Nix instead, keeping them out of `/usr` and
out of every image upgrade — the flatpak list already carried KDE apps
(kdenlive, KTailctl), so this follows the established pattern.

```
before : 1,863 MB installed, 690 packages  -> layer 839 MB
after  : 1,249 MB installed, 500 packages  -> layer ~562 MB
saved  :   614 MB installed, 190 packages, ~277 MB compressed
```

Verified: **zero** Qt/KDE packages remain in the resolved transaction.
Projected image **1.631 GB**, down from 1.930 GB.

`lxpolkit` stays — it is GTK, not Qt, and it is the authentication agent the
session uses. `filezilla` stays — wxWidgets/GTK, not Qt.

### Done: GTK apps archived, filezilla and the GTK portal removed

`pavucontrol` and `blueman` are commented out with a TODO (audio and Bluetooth
still work — pipewire and bluez are untouched; what is gone is the GTK GUI).
`filezilla` removed. `xdg-desktop-portal-gtk` was removed here and later
restored in `10-packages.sh:89`: a Flatpak FileChooser needs a portal backend,
and 143 KiB is cheaper than a broken file dialog. The sentence above it, in
`10-packages.sh:31`, still says it was removed — that TODO is the stale one.

**Correction, 2026-12-05 — "Bluetooth still works" was false.** Not for the
reason the sentence guards against. `bluez` was installed and untouched, the
hardware was fine, and the GTK GUI was genuinely the only thing archived — but
`bluetooth.service` was never enabled, so the controller sat idle on every boot
this image has ever had. That is why no journal entry about Bluetooth existed
to find: a disabled unit is silent, and silence reads like absent hardware.
`30-services.sh` documents it with the enable line commented out: the image
deliberately does not turn the radio on, because that is a battery and
attack-surface cost on a laptop that does not always need it. Enable it per
machine with `sudo systemctl enable --now bluetooth`, or `start` it for a
single boot. Verified on hardware:

| check | result |
|---|---|
| controller | `hci0`, Intel CNVi behind `btusb` |
| `rfkill` | neither soft- nor hard-blocked |
| `bluetoothctl show` | `Powered: yes`, A2DP sink/source + HFP UUIDs |
| `bluetoothctl scan on` | finds devices |
| audio codecs | SBC, AAC, LDAC, LC3, mSBC — `pipewire-libs` ships the bluez5 SPA plugin |

The control UI is `rofi-bluetooth` from Nix, bound to `$mainMod+F8`, so nothing
GTK returns to the image for it. The waybar `bluetooth` module is commented out
in `config.jsonc` by `waybar.sh --bluetooth stop` at autostart; now that the
service runs, `waybar.sh --bluetooth start` gives it an indicator. The auto-cpufreq build
toolchain (`python3-devel`, `python3-pip`, `python3-tools`, `openssl-devel`)
is commented out with a TODO; `thermald` stays, being a runtime daemon.

```
original (spike as built)  1,863 MB  690 pkgs  -> layer 839 MB  image 1.908 GB
after Qt/KDE removal       1,249 MB  500 pkgs  -> layer 562 MB  image 1.631 GB
after this change          1,103 MB  456 pkgs  -> layer 497 MB  image 1.566 GB
```

Cumulative: **759 MB installed, 234 packages, ~342 MB compressed.**

**`ujust install-cpu-governor` will fail while the toolchain is archived** —
the recipe compiles auto-cpufreq from source. Uncomment, or move the installs
into the recipe (the proper fix).

**File dialogs now depend on Nix.** `xdg-desktop-portal-hyprland` implements
ScreenCast, Screenshot and GlobalShortcuts but **not FileChooser**, so a
portal backend has to come from Nix/home-manager. If file pickers break in
Flatpak apps, that is why.

### GTK cannot actually be removed

Dropping the GTK portal did not free the GTK stack. A scan of every remaining
package shows `gtk2`/`gtk3` (~36 MB) are pulled by **`lxpolkit`** (the polkit
auth agent) and **`xorg-x11-server-Xwayland`**. Both are load-bearing, so GTK
stays regardless of which GTK *applications* are installed.

### Next largest: virtualization

With the GTK apps gone, virtualization is the biggest remaining item and its
marginal cost went **up**, because `virt-viewer` now holds `gtk-vnc2` alone:

```
now                        1,103 MB  456 pkgs  ->  image ~1.566 GB
without virtualization       687 MB  249 pkgs  ->  image ~1.378 GB
                           saves 417 MB / 207 packages
```

### Done: nodocs and locale stripping

Two changes that remove no packages at all. Measured by installing the real
package set and sizing the tree:

```
/usr/share/locale     219.5 MB   <- 855 language directories
/usr/share/doc         43.9 MB
/usr/share/man         15.9 MB
/usr/share/info         3.6 MB
/usr/share/licenses     7.7 MB   <- kept deliberately
```

1. **`tsflags=nodocs`** in `dnf_install` drops %doc, man and info: **63.4 MB
   installed, ~29 MB compressed**. `%license` files are *not* affected --
   modern RPM keeps them under nodocs, which matters for a publicly published
   image.
2. **`45-slim.sh`** strips `/usr/share/locale` to English only: **~219 MB
   installed, ~99 MB compressed**. Verified on the bare base: 855 directories
   to 22, freeing 109 MB before any of our packages add catalogues.
   Applications fall back to English. Add another language by extending the
   first `case` branch in that script.

Together **~128 MB compressed for no functional loss** beyond man pages and
translations -- comparable to deleting the entire virtualization stack, while
keeping local VMs.

### Done: virtualization archived

Commented out with a TODO, same pattern as the GTK applications. **417 MB
installed / ~188 MB compressed / 207 packages** — the largest single item that
remained.

It is all-or-nothing. `qemu-kvm` is the mass, and on its own it measures
**0 MB**, because whichever other virt package stays drags qemu back in:

```
remove              saves   ~compressed   pkgs
ALL-virt           417 MB        188 MB    207
keep-clients-only  149 MB         67 MB     79
guestfs             84 MB         38 MB     22
clients             24 MB         11 MB     22
daemon              21 MB          9 MB     35
qemu                 0 MB          0 MB      0
```

`nmap-ncat` was kept — it had only ever been grouped with this block and costs
almost nothing alone.

**Moving this to Nix is viable for qemu and the client tools.** `/dev/kvm` is
world-accessible via a udev rule systemd ships in the base
(`KERNEL=="kvm", GROUP="kvm", MODE="0666"`), so a user-level qemu from Nix gets
KVM acceleration with no group membership and nothing installed here. OVMF
firmware would come from Nix too; the base ships none.

**What cannot move:** `libvirtd` as a *system* daemon. Determinate Nix on a
bootc host cannot install systemd system units — home-manager manages user
units only — so `qemu:///system` is unavailable and you would be limited to
`qemu:///session`, losing bridged networking and system storage pools.

**Impact while archived:** this removes virtualization from the *image* —
you cannot run VMs from inside the booted system. It has no effect on building
or booting this image from a host that has libvirt; `tools/build-vm.sh`,
`--run` included, uses the host's `virt-install` and works unchanged.

### Done: one font

Five font packages reduced to one: **`liberation-sans-fonts`, 1.7 MB**. It
covers Latin, Greek, Cyrillic and Hebrew — a better single font than
`abattis-cantarell-fonts` (0.5 MB but a narrow UI face), and far smaller than
`google-noto-sans-fonts` (45.2 MB), which was the largest font by a wide
margin. Saves **50 MB installed / ~23 MB compressed / 4 packages**.

Archived with TODOs: `google-noto-sans-fonts`, `dejavu-sans-fonts`,
`fontawesome-6-{brands,free}-fonts`, `powerline-fonts`. Restore Noto for CJK,
Arabic or other wide scripts. The icon fonts are configured on the Nix side
anyway (waybar, starship), so the Nix closure should supply them.

**~~No monospace font ships any more.~~ Wrong, and expensive.** The base ships
`adwaita-mono-fonts`, and `fc-match monospace` resolves to it on a fresh
profile:

```console
$ env -i HOME=$(mktemp -d) PATH=/usr/bin /usr/bin/fc-match monospace
AdwaitaMono-Regular.ttf: "Adwaita Mono" "Regular"
```

This claim is what put `jetbrains-mono-fonts` in the image to fix a gap that
did not exist, and it was removed again in `44-strip-base.sh`. The terminals
and bar ask for `JetBrainsMono Nerd Font`, which Nix supplies; nothing asks for
plain "JetBrains Mono". Left struck through rather than deleted because the
mistake it caused is recorded further down, and a claim that cost something is
worth being able to find.

### Trajectory

```
stage                      installed   pkgs     layer     image   source
spike as first built        1,863 MB    690  839.0 MB  1.930 GB   measured
after Qt/KDE                1,249 MB    500       —          —    resolved
after GTK apps archived     1,103 MB    456  512.0 MB  1.603 GB   measured
after nodocs + locale          ~820 MB  456  465.3 MB  1.556 GB   measured
after virt archived + font     587 MB    245  312.0 MB  1.403 GB   measured
```

**All rows measured in the registry.** The final two rounds were projected at
a ~287 MB layer and landed at 312.0 MB — 8% over, and much closer than the
text-strip estimate, exactly as expected: those removals are binaries and
shared libraries, where the average compression ratio holds.

The image is 1.403 GB against a base of 1.069 GB, so the base portion
occupies ~1.091 GB — the ~22 MB of recompression overhead described above.

Rows up to and including `nodocs + locale strip` are **measured in the
registry**. The last two are projections awaiting a build.

### Compression ratios are not uniform — a correction

The `nodocs + locale strip` round was projected at ~128 MB compressed and
delivered **46.7 MB** (512.0 → 465.3 MB layer). The projection was wrong
because it applied the layer's *average* compression ratio (2.22x, derived
from a layer dominated by binaries) to locale catalogues and documentation,
which are text and compress far better. Removing 283 MB of highly
compressible text frees much less than removing 283 MB of libraries.

Treat installed-size estimates for text-heavy content as upper bounds. The
package-removal projections are more trustworthy, since those are mostly
binaries and shared libraries.

### What is left

| remove | ~compressed | note |
| --- | --- | --- |
| virtualization | 188 MB | the last big one; costs local VMs |
| firmware | 50 MB | **no** -- this is wifi |
| `google-noto-sans-fonts` | 20 MB | narrower glyph coverage |
| `stow`/`zsh`/`chrony`/`nmap-ncat` | 16 MB | 65 packages for four utilities |
| `flatpak` | 7 MB | required by install-custom-flatpaks |
| `lxpolkit` | 6 MB | **no** -- auth agent |
| Xwayland / pipewire / portal / mesa | <= 2 MB each | noise |

`mesa-dri-drivers` is **0 MB marginal** -- `virt-viewer`'s GTK stack pulls it
already. Drop virtualization and mesa stops being free.

### Not worth removing

`audio` (0 MB), `greeter` (4 MB) and `desktop-base` (10 MB marginal, and
load-bearing) are all noise.

`pavucontrol` reads as 398 MiB standalone and `blueman` as 144 MiB, but
together with the rest of wm-utils they are only 92 MB marginal — their GTK
stack is already paid for.

### Deferred

- **auto-cpufreq build dependencies.** `python3-devel`, `python3-pip`,
  `python3-tools` and `openssl-devel` (~38 MB installed, ~17 MB compressed)
  exist only so `ujust install-cpu-governor` can build auto-cpufreq from
  source at runtime. Moving the installs into the recipe would cost nothing
  functionally. **Archived for later at the owner's request.**
- **Virtualization (~410 MB, 197 packages).** The largest remaining item.
  Candidates: a `ujust install-virt` recipe, a separate workstation variant,
  or `toolbox` (already in fedora-bootc). Not yet decided.

---

## Caveat on the headline number

`bazzite-nvidia:stable` has itself been rechunked and shrunk since September —
now **4.914 GB across 256 layers**, down from 5.71 GB / 128, sharing no layers
with the published image. A bazzite build made today would be ~5.15 GB, so
part of the measured gap is three months of staleness rather than this work.

---

## How the spike image was reached

Every step, in order, with what each one cost or revealed. All sizes are
compressed registry figures unless noted.

### 1. Starting point — `5.945 GB`

`minimal-image` had three months of uncommitted work. Two bandwidth traps
surfaced before anything was pushed: `build-os` hardcoded
`bazzite`/`-nvidia`/`stable` and passed them unconditionally, so on a variant
branch it silently built the *wrong* base; and `build-vm.sh` passed
`--pull=newer` for the builder image, risking a ~964 MB re-download every run.

### 2. CI could not publish a variant — `3.602 GB`

Four blockers: the workflow only triggered on `main`; login/push/sign were
gated on the default branch, so a branch build discarded its image; the matrix
passed `SOURCE_SUFFIX=-nvidia`, which resolves to a `base-main-nvidia` that
does not exist; and the image name would have **overwritten** the existing
5.24 GB `bazzite-hyprland-nix` package. Fixed by publishing variants to their
own package. First green run: **run #112, 7m 20s**.

### 3. The base moved F44 → F45

`base-main:latest` became `45.20261129` between sessions. `preflight
--packages` flagged `fontawesome-6-*` as missing on F45 — a **false positive**:
F45 renamed them to `fontawesome-7-*` but ships compatibility `Provides:` for
the old names. mdapi resolves binary names only, never `Provides`.

### 4. Verified it actually runs

Booted the published F45 artefact in a VM: SDDM rendered, `Hyprland (NixGL)`
was offered. Getting Hyprland to *launch* took four distinct failures — DRM
ownership (the greeter held `/dev/dri/card1`), launching over SSH with no
seat, running `Hyprland` instead of `start-hyprland`, and finally the real
cause: `start-hyprland` refuses to run without nixGL, which was missing
because `home-manager switch` could not evaluate — nixGL's `checkPhase` calls
`pcregrep` and nixpkgs removed `pcre` on 2026-10-25.

### 5. `minimal-tty` — `3.590 GB` (−12 MB)

SDDM → greetd + tuigreet. Almost no saving: `kvantum` requires
`qt6qml(org.kde.desktop)` and both it and `keepassxc` link `libQt6Svg`, so the
Qt tree stayed for the applications regardless. The point was a terminal
login, not size.

### 6. `fedora-bootc` instead of ublue — `1.930 GB` (−1.66 GB)

The only change that was ever going to be large: the base is 86.5% of the
image. Two builds failed first — fedora-bootc ships **no plymouth**, and the
guard written for it used `systemctl cat`, which **exits 0 for units that do
not exist**. Only `systemctl list-unit-files` distinguishes them.

`ujust` was reimplemented over plain `just`, `flatpak` re-added, and
`iwlwifi-mvm-firmware` restored — without it this laptop's Intel CNVi
`[8086:02f0]` boots with no wifi, and a bootc host has no network left to fix
itself from.

### 7. `oci: true` — a wrong diagnosis, corrected

The spike shared **zero** layers with its own base. The format conversion
looked responsible; switching to OCI produced a correctly OCI image that still
shared nothing. Base layers come out slightly *larger* than upstream's, which
is recompression, not conversion — most likely because fedora-bootc lives on
quay.io while the published images are on ghcr.io, so blobs cannot be
cross-repo mounted. `oci: true` was kept anyway; it avoids a pointless
conversion but is not the fix.

### 8. Qt/KDE removed — `1.631 GB` projected

The largest removable group: **560 MB installed, 178 packages**. Measured by
leave-one-out, not guessed. The `qt6-*` runtime went with it — on its own it
had scored 3 MB, because the applications pulled that tree anyway.

### 9. GTK apps archived, portal and filezilla removed — `1.603 GB` measured

`pavucontrol` and `blueman` commented out with TODOs; `filezilla` and
`xdg-desktop-portal-gtk` removed. Dropping the portal did **not** free the GTK
stack: a scan of every remaining package showed `gtk2`/`gtk3` are pulled by
`lxpolkit` and `xorg-x11-server-Xwayland`, both load-bearing.

### 10. nodocs + locale strip — `1.556 GB` measured

No packages removed at all. 855 locale directories reduced to 22 English
variants. Projected at ~128 MB compressed, delivered **46.7 MB** — see the
compression-ratio correction above.

### 11-12. Virtualization archived, five fonts → one — `1.403 GB` measured

**417 MB installed, 207 packages** for virtualization, all-or-nothing:
`qemu-kvm` is the mass and scores 0 MB alone, because whichever other virt
package remains drags it back. Plus five font packages reduced to
`liberation-sans-fonts` (1.7 MB), another 50 MB installed.

Together these took the layer from 465.3 MB to **312.0 MB** and the image to
**1.403 GB** — the final published figure.

---

### Stripping the base — `44-strip-base.sh`

Everything above was reached by *adding less*. Until this stage existed the
build had no removal step at all, so nothing had ever been subtracted from
fedora-bootc itself. Measured on the booted image: **2.27 GiB installed across
801 packages** — four times what the trajectory table's "installed" column
tracks, because that column counts what this layer adds, not the whole system.

Four groups, **540.3 MiB**, none of which has a single reverse dependency:

| group | installed | why it is dead weight here |
|---|---|---|
| `qemu-user-static` + 17 arch subpackages | 174.9 MiB | binfmt_misc emulators for mips, sparc, xtensa, m68k, hppa, alpha, or1k … This image builds x86_64 only and the virt stack is archived. |
| `python3-boto3` + `botocore` + `s3transfer` | 124.6 MiB | The AWS SDK. `botocore` alone is 121.3 MiB — second-largest package in the image after `llvm-libs`. |
| `nvidia-gpu-firmware` | 101.0 MiB | GSP blobs for nouveau, which this image blacklists outright. |
| firmware for absent silicon (11 pkgs) | 139.8 MiB | atheros 49.1, mt7xxx 31.6, amd-gpu 29.3, brcmfmac 9.5, realtek 7.7, tiwilink 4.6, cirrus-audio 3.2, nxpwireless 2.1, intel-npu 1.2, amd-ucode 0.8, qcom-wwan 0.7 |

The hardware this machine actually has, and the firmware that therefore stays:

```
00:02.0  Intel CometLake-U GT2 [UHD Graphics]   intel-gpu-firmware
00:14.3  Intel 400 Series CNVi WiFi (iwlmvm)    iwlwifi-mvm-firmware
00:1f.3  Intel HD Audio + Realtek ALC269        no blob -- snd_hda_codec_realtek_lib
         Bluetooth intel/ibt-19-0-4.sfi         iwlbluetooth-firmware
02:00.0  NVIDIA GP108M [MX250]                  blacklisted
```

`realtek-firmware` is for Realtek *network and Bluetooth* chips and has
nothing to do with the Realtek audio codec, which loads no firmware at all.

A fifth group, **21.7 MiB**, added after the rechunk: `toolbox` (no requirer,
no containers, podman stays because bootc needs it), `nvme-cli` (no NVMe disk
— `/dev/nvme-fabrics` is the fabrics control node, root is SATA `/dev/sdb6`),
and `jetbrains-mono-fonts`.

A fourth package, `glycin-loaders`, was in this group and failed the guard at
build time. It is worth recording why, because the reverse-dependency check
that cleared every other removal says the opposite of the truth here:

```console
$ rpm -q --whatrequires glycin-loaders
no package requires glycin-loaders
$ rpm -q --requires gdk-pixbuf2 | grep -i glycin
glycin-libs(x86-64) >= 2.1.0
libglycin-2.so.0()(64bit)
```

glycin is not a GTK4-only image loader. `gdk-pixbuf2` links it, so the entire
GTK stack sits on `glycin-libs` — and `glycin-loaders` is the only consumer of
`glycin-libs`, so removing the loaders orphans the lib, and removing the lib
takes `gdk-pixbuf2` → `gtk2` + `gtk3` → `lxpolkit`, `librsvg2`, `flatpak`,
`xdg-desktop-portal`, `xdg-desktop-portal-gtk` and `Xwayland` with it.
Measured on the booted image:

| `dnf5 remove glycin-loaders` | packages | freed |
|---|---|---|
| `--no-autoremove` | 18 | 98 MiB |
| default (orphans swept) | 119 | 419 MiB |

The second row reaches `mesa-dri-drivers`, `llvm-libs` and `pango`: 419 MiB
of apparent win that would have shipped an image with no GL drivers, no
Xwayland and no polkit agent. The guard caught it, which is the whole reason
the guard lists packages rather than counting them.

That last one was added on a mistaken premise. The checklist claimed no
monospace font shipped; `adwaita-mono-fonts` is in the base and `fc-match
monospace` resolves to it. Nothing wants plain "JetBrains Mono" either — the
dotfiles ask for `JetBrainsMono Nerd Font` / `JetBrainsMono NF`, which Nix
supplies.

A sixth group, **7.8 MiB**, from the full 765-package audit in `BINARIES.md`:
`sos` (Red Hat's support-case collector) and `chunkah` (a container-layer
optimiser that belongs in CI, where the rechunk runs). Both verified by
dry-run to remove exactly themselves.

That audit is also the reason there is no seventh group. It found 139 leaf
packages worth 349 MiB and concluded that only ~41 MiB is genuinely removable,
because leaf status describes the rpm graph and not the running system —
`sudo`, `dbus-broker`, `systemd-pam`, `shim-x64` and `btrfs-progs` are all
leaves. The remaining candidates each trade a capability for about a megabyte.

**Three tools moved to Nix instead of being deleted:** `cliphist` (2.4 MiB),
`ydotool` (0.08) and `brightnessctl` (0.03). None needs root. `brightnessctl`
is the instructive one — it is not setuid and the backlight sysfs file is
`root:root 0644`, so it looks like it must need privileges; it actually asks
logind over D-Bus, and nixpkgs builds it against systemd for the same reason.
`ydotool` needed `/dev/uinput` opened to the `input` group, which replaced an
unsupervised `sudo --background ydotoold` with a home-manager user unit.

### Firmware pruning — 30.7 MiB, and why it is file-level

`45-slim.sh` deletes the payload of `iwlwifi-mld-firmware` while leaving the
package installed. Both halves of that sentence matter.

iwlwifi has two back-ends. This machine's card (Intel `8086:02F0`, a 400-series
CNVi part) loads `iwlwifi-QuZ-a0-hr-b0-77.ucode` under op_mode **iwlmvm**:

```console
$ dmesg | grep 'loaded firmware'
iwlwifi 0000:00:14.3: loaded firmware version 77.3cda2a2c.0 QuZ-a0-hr-b0-77.ucode op_mode iwlmvm
```

`iwlwifi-mld-firmware` serves the newer **iwlmld** back-end — BE200-class cards
— and all 100 of its firmware files are `iwlwifi-bz-*`. None can ever load on
this hardware.

**The package cannot be removed, only emptied.** `iwlwifi-mvm-firmware`
*Requires* `iwlwifi-mld-firmware` by name, so `dnf remove` on it would take the
firmware this machine does need along with it. The package therefore stays
installed to satisfy the dependency, and its files are deleted.

The deletion is driven by `rpm -ql`, not a glob, because both packages ship into
`/usr/lib/firmware/intel/iwlwifi/` with `/usr/lib/firmware/iwlwifi-*` compat
symlinks alongside — so `iwlwifi-bz-*` would be a guess about which names belong
to which package. Verified before writing it: `comm -12` on the two file lists
is empty, so no file is shared.

Two guards follow the deletion: the package must still be installed, and at
least one `iwlwifi-QuZ-a0-hr-b0-*` file must still exist. `iwlwifi` walks API
versions downward, so the whole family is kept rather than only the revision the
kernel logs today.

**This makes the image hardware-specific.** Put a BE200 in this laptop and WiFi
will not come up until the image is rebuilt without that block. It is the same
trade group 4 made for absent silicon, called out separately because WiFi is the
one component whose absence is hard to debug from a machine with no network.

**The same cut, applied to `iwlwifi-mvm-firmware` — a further 59.6 MiB.** That
package is the one this card *does* use, 62.7 MiB covering every iwlmvm-era
Intel card, of which the QuZ family is 14 paths and 3.0 MiB. The guards are
tighter for that reason: the exact revision `dmesg` logs (`-77`) must survive,
and so must at least 7 of the family's paths.

All seven revisions are kept rather than just `-77`, because `iwlwifi` asks for
the highest API revision its driver supports and walks downward until a file
answers — a kernel update can request `-78` and fall back. Keeping one file to
save 2.5 MiB against a kernel bump breaking WiFi is a bad trade.

Checked before writing it: every non-`.ucode` file in the package is a `.pnvm`
for another family (`bz`, `gl`, `ma`, `so`, `ty`), so no shared blob exists that
the QuZ path needs. Had there been one, a basename match would have deleted it
silently and WiFi would have failed on a later cold boot rather than at build
time.

Together the two blocks take `/usr/lib/firmware` from **183 MiB to 88 MiB** and
the published image to ~910 MB.

Why firmware is where the remaining size is: it ships as `.xz`, so deleting it
saves close to 1:1 in the compressed image, where deleting binaries saves about
a third. These 90 MiB of firmware are worth six times the 31 remaining package
candidates in `BINARIES.md` combined.

### What cannot move to Nix, with the reason

Checked individually, because each looks removable and is not:

| package | why it stays |
|---|---|
| `gtk2` 13.0 MiB | `lxpolkit` links `libgtk-x11-2.0.so.0`, and lxpolkit is the session's polkit agent. Removing it kills every auth dialog. |
| `google-noto-color-emoji-fonts` 4.8 MiB | The **only** colour emoji font present. Nix ships 898 Noto files and no colour emoji, so `fc-match emoji` resolves into `/usr/share/fonts`. |
| `cracklib-dicts` 9.4 MiB | `libpwquality` is installed; these are its dictionaries. |
| `gstreamer1-plugins-base` 7.5 MiB | No requirer, but GStreamer plugins are found by `dlopen`, so a reverse-dependency check cannot prove it unused. |
| `git-core` 27.7 MiB | Nix provides git, but `install-nix` and `install-dotfiles` both `git clone` **before Nix exists**. |
| `zsh` 8.3 MiB | The login shell in `/etc/passwd`. A Nix store path there breaks login when it changes. |

Fonts are the only category that meaningfully moved: ~1,990 of the 2,153
fonts `fc-list` reports already come from the Nix profile, including the Nerd
Fonts every terminal and rofi theme actually asks for. Note `fc-list` prints
resolved symlink targets, so grepping its output for `/nix/store` finds
nothing and looks like the opposite.

**The cost, stated plainly:** `atheros`, `realtek` and `mt7xxx` are the three
most common chipsets in USB WiFi/Bluetooth dongles. After this change a dongle
fails silently. To restore one, delete it from the list in
`44-strip-base.sh` — adding it back via `dnf_install` in an earlier stage does
not work, because this stage runs after every install stage.

**`iwlwifi-mld-firmware` is deliberately NOT removed**, although this machine
is an `iwlmvm` device and `mld` is the wrong generation for it:

```
rpm -q --whatrequires iwlwifi-mld-firmware
  -> iwlwifi-mvm-firmware-20261124-1.fc45.noarch

rpm -qR iwlwifi-mvm-firmware | grep mld
  -> iwlwifi-mld-firmware = 20261124-1.fc45
```

`mvm` **Requires** `mld`, so removing the 30.7 MiB of unused `mld` takes the
62.7 MiB of `mvm` with it and kills WiFi — the exact failure that already cost
one bad boot and a rollback. Checking reverse dependencies before removing is
not optional.

The stage ends with a guard asserting that 23 load-bearing packages are still
installed. `dnf5 remove` also collects newly-orphaned dependencies, so a
removal can cascade further than its list suggests; the guard turns that into
a failed build rather than an unbootable image.

---

### Rechunking — what the removals could not reclaim

Stripping 540 MiB shrank the **deployed system** (801 packages / 2.27 GiB
became 768 / 1.74 GiB on hardware) and left the **published image** exactly
as big. One `RUN` sits on 65 base layers, and deleting a file that lives in a
base layer writes a whiteout rather than reclaiming bytes — the image grew
0.2 MiB.

`rpm-ostree compose build-chunked-oci` rebuilds from the merged filesystem,
so removed content is simply absent:

```
published :  66 layers   1357.2 MiB
rechunked :  65 layers    972.5 MiB
delta     :              384.7 MiB   -28%
```

More than the removals alone predict, because it also reports
`Duplicates: 2672` — files repeated across the base layers get deduplicated,
so part of this was available before any package was removed.

Verified rather than assumed, by `tools/rechunk-measure.sh` and a VM boot:

- `37242 objects in 769 packages`, matching the 768 installed on hardware —
  it enumerated the merged tree, not the layer stack
- removed packages absent from the result, kept packages present
- `bootc container lint`: 13 passed, 1 warning — **byte-identical** to the
  same lint on the original image, so that warning is pre-existing
- boots to tuigreet in a VM, stays up, still offers `Hyprland (NixGL)`
- guest GPU: `[drm] features: +virgl`, `virtio_gpu` primary, `renderD128`
  present

Run in CI inside `fedora-bootc:45`, since `ubuntu-24.04` has no rpm-ostree.
That was checked locally to produce a digest byte-identical to a host-native
run, so containerising it changes nothing about the output.

**First upgrade after this lands downloads the whole image.** Every layer
digest changes, so there is no delta against what is already deployed. One
time only.

**`hhd-dev/rechunk` is not the tool.** It was archived 2026-10-13 and is EOL.
Its suggested successor, `coreos/chunkah`, says content "is never modified"
and has "no special handling for bootable container images" — it optimises
layer reuse, not reclamation. `rpm-ostree compose build-chunked-oci`, which
chunkah's own README calls its predecessor, is what does this.

---

## Result

```
published -nvidia   5.945 GB   129 layers
     ->  spike      1.403 GB    66 layers     -76.4%  (4.542 GB smaller)

image layer  839.0 MB -> 312.0 MB   -62.8%
packages          690 -> 245        -64.5%
```

---

## What this cost

Not free, and worth stating plainly. Relative to `-nvidia`, this image has no
gaming stack, no KDE session, no RPMFusion codecs, no `mesa-freeworld`, no
plymouth, no distrobox, no Qt applications, no GTK audio/Bluetooth GUIs, no
virtualization, no monospace or icon fonts, no man pages, and no non-English
translations. File dialogs depend on a portal backend arriving from Nix.
`ujust install-cpu-governor` will fail until its build toolchain is restored
or moved into the recipe.

Most of that is recoverable — the archived blocks are commented out in place
with TODOs explaining the cost and the restore path.

## Status

| | builds | boots | Hyprland runs |
| --- | --- | --- | --- |
| `-nvidia` | yes (Sept) | yes | yes |
| `-minimal` | yes | yes | **yes** (2026-11-29, F45 VM) |
| `-minimal-tty` | yes | not tested | not tested |
| `-spike-bootc` | yes | **yes** (2026-11-30) | **yes** (2026-11-30) |

`-spike-bootc` was booted on 2026-11-30. Confirmed working: boots on F45, no
plymouth, login, **greetd active**, `ujust` listing all 7 recipes, 44 font
faces from one package, 23 locale directories, and **`ujust install-nix`
completing** (82 store entries, daemon active).

Booting found two problems that resolving dnf transactions never could: the
`libvirt` group vanishing with the virt stack (breaks image assembly), and
`/usr/local` being read-only on fedora-bootc (broke `install-nix` entirely).
Both are fixed; see `SPIKE.md`.

`install-dotfiles` also completes unaided. `install-home-manager` and
Hyprland now run, but only after changes to the *dotfiles* — see `SPIKE.md`.
Nothing further was needed from the image.

Three problems stood between a booting image and a desktop, none of them the
image's: the test VM had no 3D acceleration (no virgl, so no GBM device);
nixGL wrapping was silently disabled because its configuration lives inside
the `mpv` module; and `pcre` reaches nixGL by two routes, so changing
`inputs.nixpkgs.follows` fixed only one of them.

A full desktop was reached on 2026-11-30: Hyprland runs, with notifications,
theming and the Nix userspace in place. Every problem between booting and the
desktop was in the *dotfiles*, not the image — see `SPIKE.md`, *Downstream
findings*.

Two image changes came out of that work: new users default to **zsh**, and a
**first-login prompt** offers `ujust install-nix` instead of running it
unattended (Nix cannot be baked in; the installer bind-mounts `/var/lib/nix`
over `/nix`, Nix needs `/nix` writable, and no systemd runs during a build).

### Recipe dependencies

```mermaid
flowchart TD
    subgraph MUST["REQUIRED - this chain reaches a desktop"]
        direction LR
        D["install-dotfiles<br/><i>git clone + stow</i><br/>writes ~/.config/home-manager"]
        N["install-nix<br/><i>Determinate installer</i><br/>provides nix + daemon"]
        H["install-home-manager<br/><i>builds the generation</i><br/>Hyprland, dunst, waybar"]
        D --> H
        N --> H
    end

    subgraph OPT["OPTIONAL - any time, any order"]
        direction LR
        F["install-custom-flatpaks<br/><i>reads the .list files</i>"]
        S["set-static-ip IP GW DNS<br/><i>nmcli</i>"]
    end

    subgraph BROKEN["BROKEN while archived"]
        C["install-cpu-governor<br/><i>builds auto-cpufreq from source</i><br/>needs python3-devel + openssl-devel"]
    end

    style MUST fill:#1b3a1b,stroke:#4caf50,color:#fff
    style OPT fill:#1b2a3a,stroke:#42a5f5,color:#fff
    style BROKEN fill:#3a1b1b,stroke:#ef5350,color:#fff
```

`install-dotfiles` and `install-nix` are independent of each other -- both
only need what the image already ships (`git`, `stow`, `curl`). Only
`install-home-manager` requires both: the flake it builds lives at
`~/.config/home-manager`, which stow creates, and it needs `nix` to build it.

`install-custom-flatpaks` and `set-static-ip` depend on nothing but the image.
`install-cpu-governor` fails until its build toolchain is un-archived in
`10-packages.sh` or moved into the recipe.

### First-run setup

`ujust setup` drives the chain:

```
seed ~/.config/{dotdir,builddir}
  [1/3] install-dotfiles        runs immediately, no prompt
        -- "Next: Nix and home-manager. Continue? [Y/n]"
  [2/3] install-nix
  [3/3] install-home-manager
```

Dotfiles go first and unprompted: quick, needs only `git` and `stow` from the
image, and leaves the clone in place to inspect before anything long starts.
Nix and home-manager sit behind a prompt, because together they pull several
GB. The prompt is skipped when stdin is not a terminal, so scripted runs are
unaffected.

**Resumable**, which matters because these steps fail often on a fresh
machine -- network, cache misses, OOM during a from-source build. Each step
records a marker under `$XDG_STATE_HOME/mshnwq-os/`, and steps detectable
from the system itself (nix on PATH, a dotdir pointing at a real clone,
`hm-session-vars.sh`) are skipped even without one, so it is safe on a
machine set up by hand. A failure prints the step and its exit code and
propagates it. `ujust setup --force` redoes everything.

The markers are seeded up front rather than by the recipes that write them.
`builddir` is the one that matters: `pywal.nix` reads it at *evaluation*
time, so it must exist before `install-home-manager` runs, and
`install-cpu-governor` -- which normally writes it -- is archived.

There is no theming step in the chain, and no `install-rice` recipe any more.
What `setup/theme.sh` did now lives in the pywal home-manager module as the
`setupRice` activation script, which runs as part of `install-home-manager`.
Every step in it is guarded by the artefact it produces, so it is first-run
only and a re-switch is a no-op.

`install-home-manager` does not invoke home-manager itself. It collects two
settings and hands off to the dotfiles' `setup/hm.sh`, so there is one place
that knows how to run home-manager:

```bash
ujust install-home-manager              # prompts, defaults minimal + sops off
ujust install-home-manager full true    # skip the prompts
```

| | `ujust install-home-manager` | `setup/hm.sh` directly |
| --- | --- | --- |
| `HM_PROFILE` | `minimal` | `full` |
| `ENABLE_SOPS` | `false` | `true` |

The defaults differ deliberately. `hm.sh` is for a machine that is already
yours -- full module set, real age keys. A fresh install is neither, and
`ENABLE_SOPS=true` without `~/.config/sops/age/keys.txt` fails activation.

Both are prompted for when omitted, and both validate: anything other than
`minimal`/`full` or `true`/`false` exits 2 rather than being passed through.
The prompt is skipped when stdin is not a terminal, so `ujust setup` and
scripted runs keep working on the defaults.

`hm.sh` only fills in what is unset (`${VAR:-default}`), so the recipe's
exports win, and `NIXPKGS_ALLOW_UNFREE` and `NIX_CONFIG` carry through. It
also falls back to `nix run home-manager --` when `home-manager` is not yet
on PATH, which is the case on a machine that has never switched. See `SPIKE.md` for what is in it and the two non-obvious
constraints (pywal is not optional; the nvim/syncthing/which-key settings
block cannot leave the `full` list).

**Verified end to end on image `4091f3e`** (2026-12-01): `ujust setup` ran
all three steps on a clean image, first try, with no manual edits -- which
needed two things that are now in place, `nix-community.cachix.org` as a
substituter and yazi pinned to a tag that is actually cached.

Still never run: `install-custom-flatpaks`, `set-static-ip`.
`install-cpu-governor` will fail until its archived build toolchain is
restored or moved into the recipe.

### Binary caches: two places, keep them in step

Substituters are declared twice, and the two serve different jobs:

| | `install-nix` recipe | dotfiles flake `nixConfig` |
| --- | --- | --- |
| lands in | `/etc/nix/nix.custom.conf`, system-wide | `~/.local/share/nix/trusted-settings.json`, per-user |
| prompts? | **no** | yes, on first use |
| scope | every user, every `nix` invocation | only builds of that flake |
| travels to other machines | no | **yes** |

The recipe's copy is what makes `ujust setup` work unattended: flake
`nixConfig` asks *"allow configuration setting 'extra-substituters'?"* and
**declines by default when nothing can answer**, silently falling back to
building from source. The flake's copy is what makes the dotfiles
self-contained on a machine that is not running this image.

`install-home-manager` answers that prompt with
`export NIX_CONFIG="accept-flake-config = true"`. Two more obvious routes
both fail, one of them silently:

- `nix run home-manager -- switch --accept-flake-config` -> *"unknown option
  '--accept-flake-config'"*. It is a `nix` flag; after `--` it reaches the
  home-manager wrapper, which rejects it. Moving it before `--` makes it
  apply only to `nix run` itself, not to the `nix build` home-manager
  spawns.
- `yes | nix run home-manager -- switch ...` -> no error, no caches. Nix
  only prompts when **stdin is a TTY**, so piping removes the TTY, the
  prompt never appears, and the settings are dropped with
  `warning: ignoring untrusted flake configuration setting` -- identical in
  effect to answering N.

`NIX_CONFIG` is read by every child `nix` process regardless of TTY, which
is why it is the one that works.

Keep both. Treat the flake as the source of truth -- that is where the inputs
live, so that is where a missing cache is noticed -- and mirror changes into
the recipe.

The failure mode is quiet. `cache.thalheim.io` is declared by **sops-nix
itself**, but Nix only offers the *top-level* flake's `nixConfig` for
acceptance, so a cache advertised by a transitive input is never configured.
The symptom was not an error but a ten-minute rebuild of
`sops-install-secrets`.

**Measured 2026-12-01: that cache does not hold `sops-install-secrets`.**
It is reachable and correctly keyed, but 404 at three revs. A flake
advertising a cache is not evidence the cache is populated for the attribute
you need.

The cache that *does* serve it is **`nix-community.cachix.org`** (200, signed,
public), now in `install-nix`; `cache.thalheim.io` has been dropped from the
recipe, since it served nothing this image needs. The catch is that
nix-community holds the output the home-manager *module* builds, not the one
upstream's own package attribute builds -- so the only reliable test is to
probe the narinfo of the path your own build produces. See `SPIKE.md` for the
full probe table.

The two lists are **currently out of step**: the dotfiles flake `nixConfig`
still lists `cache.thalheim.io` and does not list `nix-community.cachix.org`.
That only bites on a machine not running this image, where the flake's copy
is all there is.

Changing a substituter on a machine that already has Nix installed means
editing `/etc/nix/nix.custom.conf` and restarting `nix-daemon` -- the recipe
runs at *install* time only, so a recipe change never reaches an existing
machine.

### Boot time

Measured on a VM, first boot versus steady state:

```
first boot  : 2.222s kernel + 4.109s initrd + 12.057s userspace = 18.390s
second boot : 2.245s kernel + 4.086s initrd +  6.089s userspace = 12.422s
```

**Userspace halves.** Two services account for nearly all of the difference
and are gated on `ConditionNeedsUpdate=/etc`, which is only true on a freshly
deployed system:

| | first boot | after |
| --- | --- | --- |
| `atomic-update-ca-trust` | 5.153s | skipped |
| `systemd-hwdb-update` | 1.430s | skipped |

So 6s of that 18s is one-time deployment cost, not a boot problem. At steady
state nothing dominates: the slowest service is `ensure-symlinked-units-
resolve` at 849ms, created by the Determinate Nix installer rather than this
image. The initrd is 4.1s of the 12.4s, and `initrd-switch-root` alone is
3.2s.

Verified unused on this hardware (0 LVM volumes, 0 md arrays, no LUKS), so
safe to disable for tidiness and attack surface rather than speed:
`lvm2-monitor`, `lvm-devices-import.{service,path}`, `mdmonitor`,
`clevis-luks-askpass.path`, `sssd`, and `accounts-daemon` (432ms, provides
user lists to GDM-style greeters; tuigreet asks you to type a username).

`bootc-fetch-apply-updates` appears in `blame` at 2.1s but its timer is
`OnBootSec=1h` with `RandomizedDelaySec=2h`, so it is deliberately off the
boot path. **Not** worth optimising further: 12.4s with a third of it in the
initrd is unremarkable for bootc.

### Console readability

tuigreet draws on the active VT, and kernel output lands on top of it. The
audit subsystem makes this unusable -- every login, policy load and SELinux
check prints a message, so the greeter fills with `audit: type=1100 ...`
within minutes of normal use. Two layers fix it, covering different windows:

- `etc/sysctl.d/10-console-loglevel.conf` -- `kernel.printk = 3 4 1 3`, so
  only `KERN_ERR` and above reach the console once `sysctl.service` has run
- `usr/lib/bootc/kargs.d/10-console-quiet.toml` -- `quiet loglevel=3` for the
  window before that, via bootc kernel-argument drop-ins

Nothing is lost; the full log stays in the journal (`journalctl -k`).

Getting Hyprland running on `-minimal` needed `nix profile install
github:guibou/nixGL --impure` — `start-hyprland` refuses to launch without
nixGL present. The declarative fix (`nixgl.inputs.nixpkgs.follows =
"nixpkgs-stable"`, because nixpkgs removed `pcre` on 2026-10-25) is still
unapplied in the dotfiles flake.

Known image defect, affecting all variants: `hyprland-nixgl.desktop` ships
`Exec=start-hyprland` with no absolute path, and that binary lives only in a
per-user Nix profile — so the session is advertised to users who have never
run `ujust install-nix`, and silently fails for them.

### Disk usage on a running system

Measured 2026-12-03 on image `4091f3e`, after `ujust setup` plus one extra
`home-manager switch` — 17 GB used of a 40 GB root.

| | size | share |
| --- | --- | --- |
| **System** — ostree repo + deployment | **2.6 GB** | 15% |
| **User** — Nix store (`/nix`) | **14 GB** | 79% |
| **User** — `/var` minus the store | **1.0 GB** | 6% |
| └ of which `$HOME` | 959 MB | |

Roughly **1 : 6, system to userspace**. The system is not where the disk
goes, and no further image slimming would change that.

Two things make the naive numbers wrong:

- **`/nix` is mounted at `/var/lib/nix`**, so `du /var` reports 15 GB and
  double-counts the store. Measure `/var` with `--exclude=lib/nix`.
- **`/` is a 9 MB composefs overlay.** The real system bytes live in
  `/sysroot/ostree/repo`; the deployment is hardlinked into it and costs
  almost nothing on top. `df` on `/` tells you nothing useful.

2.6 GB against a 1.63 GB disk image is just uncompressed versus compressed —
the image has not grown.

#### Inside the store

```
8.5 GiB   current home-manager generation (1,590 paths)
4.2 GB    dead, reclaimable with `nix-collect-garbage -d`
17,194    live paths of 17,500 total
```

The dead set is only **306 paths but 4.2 GB** — `rustc` 1.1 GB, `llvm`
590 MB, two `gcc` at 284 MB, and four flake-input `source` trees totalling
~1.3 GB. Judge a GC by bytes, not path count.

Use `nix-store --gc --print-dead` for this. `nix store gc --dry-run` reports
the count only, which makes a quarter of the disk look like a rounding error.

#### Fonts are the largest single cost, and most of it is unused

Font packages in the live generation total **1.6 GB** — more than half the
closure, and more than half again the whole system image:

| package | size | referenced in any config? |
| --- | --- | --- |
| `nerd-fonts.noto` | **1.1 GB** | **no** |
| `nerd-fonts.jetbrains-mono` | 229 MB | yes — 21 references |
| `nerd-fonts.roboto-mono` | 88 MB | **no** |
| `noto-fonts` | 50 MB | yes — "Noto Sans", plus ancient scripts |
| `nerd-fonts.fira-code` | 47 MB | **no** |
| `nerd-fonts.fira-mono` | 21 MB | **no** |
| `nerd-fonts.inconsolata` | 14 MB | **no** (only its own line in `pywal.nix`) |
| `nerd-fonts.symbols-only` | 4.9 MB | the icon fallback — keep |

Five of the seven Nerd Fonts in `pywal.nix` are never named by any config:
dropping `noto`, `roboto-mono`, `fira-code`, `fira-mono` and `inconsolata`
removes **1.27 GB** with no other change. Every terminal, bar and launcher
config asks for `JetBrainsMono NF` / `JetBrainsMono Nerd Font`.

`nerd-fonts.noto` alone is 1.1 GB because the Noto patch covers an enormous
glyph set across every weight and style. It is the single largest path in the
entire user closure — larger than the operating system.

A second, larger step is available but needs config edits: a Nerd Font is
just an ordinary font with icons merged in, so **unpatched `jetbrains-mono` +
`nerd-fonts.symbols-only`** gives the same result through fontconfig
fallback at a fraction of the size. That means renaming the family in every
config from `JetBrainsMono NF` to `JetBrains Mono`, which is why it is the
second step and not the first.

**Done, and measured.** The five were commented out, followed by a switch and
`nix-collect-garbage -d`:

| | before | after | delta |
| --- | --- | --- | --- |
| disk used | 17 GB | **13 GB** | −4 GB |
| `/nix` | 14 GB | **9.3 GB** | −4.7 GB |
| generation closure | 8.5 GiB | **7.3 GiB** | −1.2 GiB |
| └ fonts within it | 1.6 GB | **299 MB** | **−1.3 GB** |
| paths in closure | 1,590 | 1,585 | −5, exactly the five |

The font saving landed at 1.3 GB against the 1.27 GB projected; the rest of
the 4 GB was the dead set plus old generations.

**A GC run from inside the session you just switched will under-collect.**
Three of the five outputs survived — `roboto-mono`, `fira-mono`,
`inconsolata`, 121 MB — because one long-lived process still mapped the
previous generation:

```
/proc/49509/maps -> /nix/store/gvxz...-home-manager-path
PID 49509 = /usr/libexec/xdg-desktop-portal
```

`nix-store --query --roots` on a path that "should" be dead will name the
process. Log out and collect again to finish the job. This is general, not a
font issue: anything long-lived that was started before a switch pins the
whole previous generation.

#### Locale and font additions

Two small packages were added after measuring on a running system:

| package | size | why |
| --- | --- | --- |
| `glibc-langpack-en` | 5.7 MiB | fedora-bootc ships `glibc-minimal-langpack` — only `C`, `C.utf8`, `POSIX`, and **no locale archive**. The dotfiles set `LANG`/`LC_ALL` to `en_US.UTF-8` and ssh forwards `LC_*`, so every shell printed `setlocale: cannot change locale`. |
| `jetbrains-mono-fonts` | 2.3 MiB | the dotfiles name `JetBrainsMono` in every terminal, bar and launcher config, and nothing supplies it before `install-home-manager` |

Two corrections worth keeping. The locale warnings were **not** caused by
`45-slim.sh` — that only strips message catalogs under `/usr/share/locale`
and explicitly keeps `en`, `en_*`, `C` and `POSIX`; what was missing were
locale *definitions*, which come from the langpack. And the image was never
without a monospace font: the base ships `adwaita-mono-fonts`, which
`fc-match monospace` resolves to. The earlier checklist claim was wrong.

#### `hm.sh` and sops in a test VM

`setup/hm.sh` exports `ENABLE_SOPS=true`, which selects
`~/.config/sops/age/keys.txt`. A machine without the private age key has only
`dummy.txt`, so activation fails:

```
sops-install-secrets: cannot read keyfile '.../age/keys.txt': no such file or directory
Failed to start sops-nix.service
```

Use `ujust install-home-manager full` in a VM — the recipe exports
`ENABLE_SOPS=false` — or make the script respect an override with
`export ENABLE_SOPS="${ENABLE_SOPS:-true}"`.

The binary that failed was fetched from `nix-community.cachix.org`, not
built, which is the cache fix above working as intended.
