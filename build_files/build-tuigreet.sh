#!/usr/bin/env bash
# Build patched tuigreet 0.11.2 for the image.
#
# Fedora 45 ships apognu/tuigreet 0.9.1, which has no background animations.
# The maintained fork (github.com/tuigreet/tuigreet) ships doom + matrix in
# 0.11.2, and build_files/tuigreet-wallpaper.patch adds the binary-PPM
# wallpaper behind the rain plus the time/battery text-only styling.
#
# This runs in a throwaway stage of the Containerfile, so cargo/rust/gcc stay
# out of the final image. The patched binary and license are copied from /out.
set -euo pipefail

version=0.11.2
url="https://github.com/tuigreet/tuigreet/archive/refs/tags/${version}.tar.gz"
# Pinned so a re-tagged tarball cannot silently change what the image ships.
sha256=e8b422ae7b32c3e82b2610664fea549b3148a7e661f4ae3b89b9a36eea1be8a9

dnf_install() {
  dnf5 install -y \
    --setopt=install_weak_deps=False \
    --setopt=tsflags=nodocs \
    "$@"
}

dnf_install cargo gcc patch rust curl tar gzip

# The cache mount in the Containerfile's tuigreet-build stage.
export CARGO_HOME=/tmp/cargo

rm -rf /tmp/tuigreet-build
mkdir -p /tmp/tuigreet-build /out

curl -fsSL "$url" -o /tmp/tuigreet.tar.gz
echo "${sha256}  /tmp/tuigreet.tar.gz" | sha256sum -c -
tar -xzf /tmp/tuigreet.tar.gz -C /tmp/tuigreet-build --strip-components=1

patch -d /tmp/tuigreet-build -p1 < /ctx/build_files/tuigreet-wallpaper.patch

# --locked: the patch touches no dependencies, so Cargo.lock must stay as-is.
# LTO off + 16 codegen units: ~3.5 min on 2 cores instead of a long single
# LTO link, with no functional difference for a small binary like this.
(
  cd /tmp/tuigreet-build
  CARGO_PROFILE_RELEASE_LTO=false \
  CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16 \
    cargo build --release --locked --bin tuigreet
)

install -Dm0755 /tmp/tuigreet-build/target/release/tuigreet /out/tuigreet
install -Dm0644 /tmp/tuigreet-build/LICENSE /out/LICENSE
