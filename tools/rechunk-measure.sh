#!/usr/bin/env bash
# Measure whether rebuilding the image as a chunked OCI reclaims the space that
# package removals do not.
#
# THE PROBLEM THIS MEASURES
#
# Containerfile is one RUN on top of fedora-bootc's 65 base layers (~1020 MiB).
# 44-strip-base.sh removes 540 MiB of packages, and the deployed system really
# is 540 MiB smaller -- 801 packages and 2.27 GiB became 768 and 1.74 GiB on
# hardware. But the PUBLISHED image did not shrink at all:
#
#   before removals   1357.0 MiB    top layer 316.8 MiB
#   after  removals   1357.2 MiB    top layer 317.0 MiB
#
# Deleting a file that lives in an earlier layer does not reclaim its bytes. It
# writes a whiteout in the top layer, so the image grew by 0.2 MiB of
# tombstones while the base-layer bytes stayed exactly where they were.
#
# `rpm-ostree compose build-chunked-oci` re-derives the layer set from an input
# image. If it builds from the MERGED filesystem, the deleted content is simply
# absent from the result and the image should land near 1080 MiB. If it carries
# the original layers through, it will land near 1357 MiB and this avenue is
# closed -- the only remaining lever would be a smaller base image.
#
# The upstream docs do NOT state which it does. That is the whole reason this
# script exists: measure it rather than reason about it. (hhd-dev/rechunk did
# claim to flatten, and was the obvious tool, but it was archived 2026-10-13
# and is EOL. Its suggested successor, coreos/chunkah, explicitly says content
# is never modified and that it has no special handling for bootable images.)
#
# THIS SCRIPT PUBLISHES NOTHING. It writes to a scratch directory and prints
# numbers. Nothing is pushed, no tag anyone else uses is touched.
set -euo pipefail

IMG="${1:-ghcr.io/mshnwq/nixbootc:latest}"
WORK="${RECHUNK_WORK:-/var/tmp/rechunk-measure}"
OUT="$WORK/out"
TMPTAG="localhost/mshnwq-os-rechunk-measure:latest"

command -v rpm-ostree >/dev/null || { echo "rpm-ostree not found" >&2; exit 127; }
command -v skopeo     >/dev/null || { echo "skopeo not found" >&2; exit 127; }

mib() { awk -v b="$1" 'BEGIN{printf "%.1f", b/1048576}'; }

# --- 1. the published image, measured at the registry --------------------
echo "==> [1/4] measuring $IMG at the registry"
read -r IN_LAYERS IN_BYTES <<<"$(
  skopeo inspect --raw --override-os linux --override-arch amd64 "docker://$IMG" \
  | python3 -I -c '
import json,sys
m=json.load(sys.stdin)
if "manifests" in m: print("0 0"); raise SystemExit
ls=m["layers"]; print(len(ls), sum(l["size"] for l in ls))'
)"
[ "$IN_BYTES" != "0" ] || { echo "could not read manifest (multi-arch index?)" >&2; exit 1; }
echo "    input : ${IN_LAYERS} layers, $(mib "$IN_BYTES") MiB"

# --- 2. into ROOT containers-storage -------------------------------------
# build-chunked-oci --from reads from containers-storage, and ostree work
# needs root for xattrs. Root podman has its own store, which is also why
# build-vm.sh uses sudo podman throughout.
echo "==> [2/4] ensuring the image is in root containers-storage"
want=$(skopeo inspect "docker://$IMG" 2>/dev/null \
  | python3 -I -c 'import json,sys; print((json.load(sys.stdin).get("Labels") or {}).get("org.opencontainers.image.revision",""))')
have=$(sudo podman image inspect "$IMG" \
  --format '{{index .Labels "org.opencontainers.image.revision"}}' 2>/dev/null || true)
if [ -n "$want" ] && [ "$want" = "$have" ]; then
  echo "    already present at revision ${have:0:8}, skipping pull"
else
  echo "    local=${have:0:8} published=${want:0:8} -- pulling (may be slow)"
  sudo podman pull "$IMG"
fi
LOCAL_REV=$(sudo podman image inspect "$IMG" \
  --format '{{index .Labels "org.opencontainers.image.revision"}}')
echo "    local image revision: ${LOCAL_REV:0:8}"

# --- 3. rebuild as a chunked OCI -----------------------------------------
# --bootc is currently required. --format-version=2 makes parent directories
# explicit in each layer; the docs say version 1 "breaks reproducible builds".
echo "==> [3/4] rpm-ostree compose build-chunked-oci"
rm -rf "$OUT"; mkdir -p "$WORK"
# Output goes to containers-storage, which is what the upstream docs show.
# Writing straight to `oci:$OUT` does not work: rpm-ostree opens the OUTPUT
# image first (it reuses layers when re-chunking an already-chunked image),
# and an output directory it has to create cannot satisfy that lookup --
#   empty dir     -> open index.json: no such file or directory
#   empty layout  -> more than one image in oci, choose an image
# so neither an absent nor a zero-manifest layout is accepted.
sudo rpm-ostree compose build-chunked-oci \
  --bootc \
  --format-version=2 \
  --from="$IMG" \
  --output "containers-storage:$TMPTAG"

# containers-storage holds layers uncompressed, so its sizes are not
# comparable to a registry manifest. Export to an OCI layout to get
# compressed blobs. NOTE: this compresses with skopeo's default rather than
# buildah's, so treat small differences as noise -- only a swing near the
# 540 MiB that was removed is meaningful.
echo "    exporting to an OCI layout for a like-for-like measurement"
sudo skopeo copy "containers-storage:$TMPTAG" "oci:$OUT:latest" >/dev/null

# --- 4. measure the result ------------------------------------------------
echo "==> [4/4] measuring the rebuilt image"
read -r OUT_LAYERS OUT_BYTES <<<"$(
  sudo python3 -I -c '
import json,sys,os
out=sys.argv[1]
idx=json.load(open(os.path.join(out,"index.json")))
d=idx["manifests"][0]["digest"].split(":")[1]
m=json.load(open(os.path.join(out,"blobs","sha256",d)))
ls=m["layers"]; print(len(ls), sum(l["size"] for l in ls))' "$OUT"
)"

echo
echo "================= RESULT ================="
printf "  published : %5s layers  %9s MiB\n" "$IN_LAYERS"  "$(mib "$IN_BYTES")"
printf "  rechunked : %5s layers  %9s MiB\n" "$OUT_LAYERS" "$(mib "$OUT_BYTES")"
delta=$(( IN_BYTES - OUT_BYTES ))
printf "  delta     : %9s MiB\n" "$(mib "$delta")"
echo
if [ "$delta" -gt 157286400 ]; then        # > 150 MiB
  echo "  VERDICT: the rebuild reclaims the removed content."
  echo "  Wiring this into CI is worth doing."
elif [ "$delta" -gt 0 ]; then
  echo "  VERDICT: smaller, but by less than the 540 MiB that was removed."
  echo "  Some of the gain may just be recompression -- compare against the"
  echo "  base image floor (~1020 MiB) before concluding."
else
  echo "  VERDICT: no reclaim. Deleted content survives the rebuild, so the"
  echo "  540 MiB is unreachable this way. The remaining lever is a smaller"
  echo "  base image, not a rechunk."
fi
echo "=========================================="
echo
echo "scratch left at $OUT -- clean up with:"
echo "  sudo rm -rf $WORK && sudo podman rmi $TMPTAG"
