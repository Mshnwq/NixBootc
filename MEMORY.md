# Session record — 2026-09-06/07

Working notes from a long session on this repo. Written so a future session (or
future you) can pick up without re-deriving anything. Nothing here is committed
unless the "Repo state" section says so.

---

## Repo state at end of session

- Branch: **`minimal-image`** (created this session, nothing committed on it)
- `main` is pushed and in sync (`2a4890f`)
- Uncommitted in the working tree:
  - `M .github/workflows/build.yml` — lint job → `tools/preflight.sh`
  - `M Containerfile` — ctx layout; on this branch also defaults to `base-main`
  - `M README.md` — full rewrite (~420 lines)
  - `M devenv.nix` — scripts + git hooks
  - `M disk_config/iso-{kde,gnome}.toml` — kickstart fixed
  - `?? build_files/15-desktop-base.sh` — minimal-branch only
  - `?? tools/` — preflight, test-packages, build-vm

**The README has been lost twice** by getting reverted before a commit. Backup
lives at the scratchpad path; recovered once from a dangling git blob via
`git fsck --unreachable`. Commit it early.

---

## What was done

### 1. `build.sh` restructure (committed on main as `ae1599e`)
Split one 300-line script into staged scripts plus a static file tree:

```
build_files/build.sh        orchestrator, runs NN-*.sh in order
build_files/10-packages.sh  all dnf5 installs
build_files/15-desktop-base.sh   (minimal-image branch only)
build_files/20-system-files.sh   cp -a /ctx/system_files/. /  + visudo -c
build_files/30-services.sh       systemctl enable/disable/mask
build_files/40-nix.sh            stage Determinate Nix installer
system_files/               12 real config files, formerly heredocs
```

Verified equivalent to the original: **44 → 44 packages identical**, systemctl
set identical, every heredoc body byte-identical except the intentional
`install-cpu-governer` → `install-cpu-governor` rename. The
`/etc/dracut.conf.d/optimizations.conf` "difference" was a commented-out TODO,
preserved as a comment.

### 2. COPR removal — this had broken CI
`solopasha/hyprland` now builds for **fedora-rawhide only**; it dropped every
stable chroot, so the `.repo` URL 404s and the build died on F44. It existed
solely for `cliphist`, which **Fedora 44 now ships itself**. COPR removed
entirely; `cliphist` is a normal package. Build needs F44+ as a result.

### 3. Tooling added (`tools/`)
Four verification tiers — see `USAGE.md`.

### 4. `minimal-image` branch
Base swapped `bazzite-nvidia` → **`ghcr.io/ublue-os/base-main:latest`**
(smallest ublue base that still ships the `ujust` framework;
kinoite-main 4.39 GB and silverblue-main 3.60 GB are larger; plain
`fedora-bootc` would break every `ujust` recipe). `15-desktop-base.sh` adds back
what a bare base lacks: mesa DRI/Vulkan, Xwayland, xdg-desktop-portal(+gtk),
pipewire-pulseaudio, wireplumber, polkit, base fonts.

**Result: measured 3.91 GB qcow2 vs 5.95 GB current — ~34% smaller.**
Booted in a VM: **SDDM greeter renders, session dropdown shows
"Hyprland (NixGL)"**. So the guessed desktop package list is correct.

---

## Findings not yet acted on

1. **Images are signed but never verified.** CI cosign-signs every push, but
   `/etc/containers/policy.json` has `docker[""] = insecureAcceptAnything` and
   no entry for `ghcr.io/mshnwq`; `registries.d` enables sigstore attachments
   only for `ghcr.io/ublue-os`. Your pubkey is not installed on the system. The
   `signature: containerPolicy` line in `bootc status` and the
   `ostree-image-signed:` prefix describe the reference *type*, not proof of
   verification. To close: install `cosign.pub` to
   `/usr/etc/pki/containers/`, add a matching `sigstoreSigned` policy stanza,
   use `bootc switch --enforce-container-sigpolicy`.
2. **OCI labels 404.** `build.yml` interpolates `IMAGE_NAME` (which has the
   matrix suffix appended) into *GitHub* URLs, so the `-nvidia` image advertises
   `github.com/Mshnwq/bazzite-hyprland-nix-nvidia`, which does not exist. Use
   `${{ github.repository }}` for repo-facing labels.
3. **Cosign signs by tag, not digest** — mutable and racy. Sign
   `$IMAGE_FULL@${{ steps.push.outputs.digest }}` once. The `TAGS:` env var is
   dead code.
4. **Nightly rebuild is commented out** (`build.yml:7`). Base is `bazzite:stable`
   which moves independently; without a cron the image only picks up upstream
   fixes when you push. Highest-value one-line change.
5. **Renovate and Dependabot both watch GitHub Actions** → duplicate PRs. Drop
   `dependabot.yml`.
6. **`concurrency` group** references `inputs.brand_name`/`stream_name`, which
   do not exist — template leftovers. Matrix legs also share a group.
7. **Containerfile default on main** is `-nvidia-open`, which the matrix never
   builds. A bare `podman build .` makes a variant you never publish.
8. **`%wheel NOPASSWD: ALL`** is baked into a public signed image. Fine for a
   personal laptop; consider gating behind a build arg.
9. **`artifacthub-repo.yml.disabled`** while the workflow emits full
   `io.artifacthub.*` labels. Enable or drop them.

---

## Environment facts worth remembering

- **Network is a phone hotspot** (`Redmi 15 5G`); ethernet `enp3s0` unplugged.
  Sustained throughput ~630–740 KiB/s. Multi-GB pulls take hours and cost mobile
  data. This is the single biggest constraint on this project.
- A `bootc upgrade` failure mid-transfer is almost always this, **not** a
  config fault. I chased an IPv6 path-MTU theory and it was wrong — IPv6 to
  Cloudflare sustains 2 MB/s fine; GitHub's CDN just filters large ICMP.
- **`bootc` progress is retained across failures.** A failed upgrade kept its
  layers: 41 → 83 present, 4.3 GB → 2.3 GB remaining. Just re-run; it resumes.
- Rootless podman (`~/.local/share/containers`) and root podman
  (`/var/lib/containers`) are **separate stores**. BIB needs root. This is why
  `build-vm.sh` builds with `sudo` on purpose.
- Killed builds leak buildah working containers holding GBs; `podman system
  prune` will not collect them. Use `buildah rm --all` first.
- System was upgraded F43 → F44 this session and rebooted successfully.

---

## Corrections made during the session (so they are not repeated)

- The COPR was **not** dead weight as first claimed — it was load-bearing for
  `cliphist`. Verified before removing.
- The IPv6 MTU blackhole diagnosis was **wrong**; the real cause was hotspot
  throughput plus a transient stall.
- `preflight --packages` reported `python3-tools` missing on F44 — a **false
  positive**. It is a virtual provide from `python3-idle`; the endpoint resolves
  binary names only. That check is advisory now; `test-packages` is
  authoritative for package questions.
- Merging the two `RUN`s to save a layer would save nothing: measured, the
  build adds exactly **1 layer** (129 vs the base's 128).

---

## Image size analysis (measured, compressed registry sizes)

| Image | Layers | Size |
| --- | --- | --- |
| `bazzite-nvidia:stable` | 128 | 5.71 GB |
| `bazzite-nvidia-open:stable` | 128 | 5.66 GB |
| `bazzite:stable` | 128 | 5.11 GB |
| `aurora-nvidia-open:stable` | 256 | 4.15 GB |
| `base-main:latest` | 259 | 3.10 GB |
| `kinoite-nvidia:stable` | 66 | 3.10 GB |
| **your published image** | **129** | **5.95 GB** |

Your own contribution is **1 layer, ~240 MB — 4% of the image**. Trimming
packages caps out around 100 MB (~1.7%). The only lever with real headroom is
the base. Note layer count does not track size, and for bootc *more* layers
means better delta updates — collapsing them would make upgrades worse.

---

## Open questions for next time

- Commit or discard `minimal-image`? It boots, but Hyprland itself was never
  launched — that needs `ujust install-nix` → `install-dotfiles` →
  `install-home-manager` inside the VM.
- The VM has **no user account** (BIB only creates one if `disk.toml` asks), so
  the greeter is reachable but not loggable-in. Add `[[customizations.user]]`
  to a local-only `disk-vm.toml` (keep test credentials out of the repo).
- Does the minimal base lose anything you actually use? Bazzite's gaming stack
  and KDE fallback session are both gone.
