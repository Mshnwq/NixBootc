# Image size report — minimal (`base-main`) vs the published image

> **Superseded by `IMAGES.md`.** This document compares the `-minimal` variant
> against the published `-nvidia` image and was written before the
> `minimal-tty` and `fedora-bootc` work. Its figures for those two images
> remain correct and are kept as the record of that comparison, but for the
> current four-image picture — including `-spike-bootc` at **1.403 GB** — and
> the step-by-step account of how it was reached, read `IMAGES.md`.

Measured 2026-11-29 from registry manifests (compressed blob sizes, which is
what you actually download). Architecture lives in `README.md`, commands in
`USAGE.md`, session history in `MEMORY.md`.

---

## Verdict

The minimal variant is **3.602 GB** against the published image's **5.945 GB**
— **2.343 GB smaller, −39.4%**. On a ~700 KiB/s hotspot that is a full pull
dropping from **~138 min to ~84 min**.

The caveat that matters: that is a *fresh pull* number. For a routine upgrade
where only your own layer changed, the minimal image is **worse** — see
"Which number applies to you" below.

---

## Measured

| | `-nvidia` (published) | `-minimal` (new) | delta |
| --- | --- | --- | --- |
| Compressed total | **5.945 GB** | **3.602 GB** | −2.343 GB (−39.4%) |
| Layers | 129 | 260 | +131 |
| Base image | bazzite-nvidia 5.705 GB | base-main **3.107 GB** | −2.598 GB |
| Our own layer | ~240 MB | **495.7 MB** | +256 MB |
| Fresh qcow2 | — | 3.86 GB | — |
| Fedora | 44 | **45** | — |

Exact bytes: minimal `3,602,351,953`; `-nvidia` `5,945,320,503`.
The unsuffixed `bazzite-hyprland-nix` package, for reference, is 5.241 GB.

The arithmetic is clean: the base saves **2.598 GB**, our layer costs
**256 MB** more, netting **2.343 GB**.

Our layer grew because `base-main` ships none of qemu/libvirt/guestfs/SDDM/Qt
that bazzite gave away free. It compresses well, though — 1.31 GB uncompressed
to 495.7 MB, a 2.64x ratio against base-main's 2.0x — so the result came in
under the ~3.8 GB that was estimated beforehand.

### Layer composition, verified by digest

```
shared with base-main : 259 layers  3.107 GB
added by our build    :   1 layer   495.7 MB
base layers dropped   :   0
```

Exactly one layer is ours and the base is passed through untouched. This also
confirms the earlier finding that merging the two `RUN`s to "save a layer"
would save nothing.

---

## Is a higher layer count worse?

**Layer count is close to irrelevant here, in both directions.** Calling 260
layers a benefit was too glib; so is treating it as a cost.

The familiar "minimise your layers" advice is about a different failure mode:
sequential `RUN` commands that accumulate, where a file deleted in a later
layer still costs download bytes in the earlier one, because a whiteout hides
it rather than reclaiming it. **Neither image is built that way.** Both are
*rechunked*: the content is partitioned into layers by how likely files are to
change together. Layer count is a partition of the same bytes, not accumulated
cruft.

The two images just partition at different granularity:

| | base-main (259) | `-nvidia` image (129) |
| --- | --- | --- |
| Median layer | **3.36 MB** | 22.84 MB |
| Mean layer | 11.99 MB | 46.09 MB |
| Largest layer | 799.2 MB (**25.7%** of image) | 393.0 MB (6.6%) |
| Layers under 10 MB | 215 | 18 |

Finer chunks help an upgrade in principle, because bootc skips any layer whose
digest is unchanged, so a small base change refetches a few MB instead of
tens of MB. Three honest limits on that claim:

1. **It is not measured.** No upgrade delta was measured on either image. This
   is reasoning from the chunk layout, not an observation.
2. **One layer dominates base-main.** Its largest layer is 799.2 MB, 25.7% of
   the whole image. If whatever lives there changes, you refetch 799 MB no
   matter how finely the other 258 layers are split. By worst-case
   single-layer refetch, base-main is the *worse* shape — bazzite's largest is
   393 MB.
3. **Per-layer overhead is real but small.** 260 blob requests instead of 129
   costs round trips on a high-latency link, and more layers compress slightly
   worse because cross-layer redundancy is not exploited. That second cost is
   already inside the measured 3.602 GB.

What actually decides your download cost is **which** layers change and how
big those are — not how many layers exist.

---

## Which number applies to you

Layers are fetched whole: these are gzip blobs, not `zstd:chunked`, so a layer
whose digest changed is refetched in full even if most files inside it are
identical.

| Scenario | `-nvidia` | `-minimal` | better |
| --- | --- | --- | --- |
| Fresh pull / new install | 5.945 GB (~138 min) | **3.602 GB (~84 min)** | minimal, by 54 min |
| You rebuild your own image, base unchanged | ~240 MB (~5.6 min) | 495.7 MB (~11.5 min) | **`-nvidia`, by ~2x** |
| Base moved upstream | coarser chunks, 393 MB worst case | finer chunks, 799 MB worst case | depends what changed |

So the minimal image is a clear win for installing and for disk footprint, and
a mild **loss** for the upgrade you perform most often — pushing a change to
your own package list. Your layer is the one that changes every single build,
and it doubled.

`base-main:latest` is also rebuilt daily, where `bazzite:stable` moves on its
own slower cadence. Tracking a faster-moving base means more upgrade traffic
regardless of chunking.

---

## Caveats on the comparison

- **F45 vs F44.** The minimal image was built by CI against `base-main`
  `45.20261129` (kernel `7.3.4-300.fc45`). The published `-nvidia` image was
  built 2026-09-06 on F44 and has not been rebuilt since. Part of the gap is
  that staleness, not this change.
- **Upstream bazzite has itself been rechunked and shrunk.**
  `bazzite-nvidia:stable` is now **4.914 GB across 256 layers**, down from
  5.71 GB / 128 layers in September — it shares *no* layers with the published
  image. A bazzite build made today would be roughly **5.15 GB**, so the fair
  like-for-like saving is nearer **1.55 GB (~30%)** than 39.4%.
- **The local VM is F44.** `output/qcow2/disk.qcow2` was built from the cached
  F44 image, not the F45 artifact CI published. It proves the package set and
  the greeter; it does not prove the F44 → F45 move.

---

## What was verified

| Check | Result |
| --- | --- |
| `preflight` (tier 1) | passed |
| `preflight --packages` on F45 | 3 warnings, all false positives |
| CI run #112, F45 | **succeeded**, 7m 20s, pushed to `bazzite-hyprland-nix-minimal` |
| Local qcow2 build | succeeded, 237 s, 3.86 GB |
| Boots to a usable session | **not yet tested** |

The F45 package warnings were `python3-tools` (a virtual provide from
`python3-idle`, already known) plus `fontawesome-6-{free,brands}-fonts`, which
F45 renamed to `fontawesome-7-*`. Those two are *not* a problem: the F45
packages carry an explicit compatibility `Provides:` for the old names, so the
existing install line resolves. mdapi resolves binary names only and never
`Provides`, which is exactly why tier 1b is advisory — tier 3 (the real CI
build) confirmed it.

---

## Open

- Hyprland itself has still never been launched. The VM reaches SDDM and offers
  "Hyprland (NixGL)", but `ujust install-nix` → `install-dotfiles` →
  `install-home-manager` has not been run inside it.
- Does the minimal base lose anything in use? Bazzite's gaming stack and the
  KDE fallback session are both gone.
- `base-main:latest` moves daily and there is still no nightly rebuild
  (`build.yml` cron remains commented out), so the image only picks up base
  fixes when you push.
