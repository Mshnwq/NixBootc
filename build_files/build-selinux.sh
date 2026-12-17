#!/usr/bin/env bash
# Compile the greeter SELinux module for 20-system-files.sh to install.
#
# checkpolicy/policycoreutils live only in this throwaway stage. The .pp is
# copied into the final image at /usr/share/selinux/targeted/greetd_kmscon.pp
# and loaded into the image's policy store by 20-system-files.sh, the same way
# waydroid-selinux's RPM postinstall loads its module.
set -euo pipefail

dnf_install() {
  dnf5 install -y \
    --setopt=install_weak_deps=False \
    --setopt=tsflags=nodocs \
    "$@"
}

dnf_install checkpolicy policycoreutils

mkdir -p /out
checkmodule -M -m \
  -o /out/greetd_kmscon.mod \
  /ctx/build_files/selinux/greetd_kmscon.te
semodule_package \
  -o /out/greetd_kmscon.pp \
  -m /out/greetd_kmscon.mod \
  -f /ctx/build_files/selinux/greetd_kmscon.fc
rm -f /out/greetd_kmscon.mod
