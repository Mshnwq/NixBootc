# HISTORY. This image was built on ublue's bazzite until the fedora-bootc
# experiment won and became main; that lineage is archived on the `bazzite`
# branch. Three steps got here, and the sizes are why:
#
#   bazzite-nvidia      5.71 GB   the original base
#   base-main           3.10 GB   ublue's smallest base with ujust ("minimal-image")
#   + greetd/tuigreet             a terminal greeter instead of SDDM, ~5 MB net --
#                                 the point was a terminal login, not size
#   fedora-bootc        1.07 GB   upstream Fedora, no ublue layer at all
#
# This file now builds the last of those. Dropping the ublue base -- 1.069 GB against base-main's 3.107 GB. ublue's extra ~2 GB is
# mostly firmware for hardware we do not own (620 MB across 17 packages in F45:
# qcom 175.8, nvidia 105.9, Marvell switch ASICs 74.7 ...) plus RPMFusion
# codecs and container tooling. The registry is an ARG now because this base
# does not live under ghcr.io/ublue-os.
#
# WHAT THIS GIVES UP: the ujust framework (re-added in 25-ujust.sh) and
# whatever else ublue layered on. See SPIKE.md.
ARG SOURCE_REGISTRY=quay.io/fedora
ARG SOURCE_IMAGE=fedora-bootc
ARG SOURCE_SUFFIX=
ARG SOURCE_TAG=45

# Allow build scripts and the static config tree to be referenced without
# being copied into the final image
FROM scratch AS ctx
COPY build_files /build_files
COPY system_files /system_files

# Base Image
FROM ${SOURCE_REGISTRY}/${SOURCE_IMAGE}${SOURCE_SUFFIX}:${SOURCE_TAG}

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/var/cache \
    --mount=type=cache,dst=/var/log \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build_files/build.sh && \
    ostree container commit
    
# Verify final image and contents are correct.
RUN bootc container lint
