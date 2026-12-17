#!/usr/bin/env bash
# Drop the static configuration tree into the image.
#
# Everything here is a real file under system_files/ rather than a heredoc, so
# it diffs cleanly and gets syntax highlighting. Be careful not to clobber
# something the base image owns:
# https://github.com/ublue-os/*/tree/main/system_files
set -xeuo pipefail

cp -a /ctx/system_files/. /

# git can only track the executable bit, so modes that matter are set here.
chmod 0440 /etc/sudoers.d/wheel-nopasswd
visudo -c -f /etc/sudoers.d/wheel-nopasswd
chmod 0755 /usr/libexec/mshnwq-os/greetd-wrapper.sh

# The patched tuigreet 0.11.2 binary comes from the tuigreet-build stage, not
# from a Fedora RPM. Fail the build if that COPY ever stops landing, or if a
# dependency ever drags the Fedora tuigreet RPM back in and overwrites it.
test -x /usr/bin/tuigreet
if rpm -q tuigreet >/dev/null 2>&1; then
  echo "20-system-files.sh: Fedora tuigreet RPM is installed and overwrote /usr/bin/tuigreet" >&2
  exit 1
fi

# Load the greeter SELinux add-on into the image's targeted policy store.
# This is offline (semodule -n), like waydroid-selinux's RPM postinstall; it
# also adds the tuigreet_cache_t file-context rule for /var/cache/tuigreet.
semodule -n -s targeted -X 400 -i /usr/share/selinux/targeted/greetd_kmscon.pp

# TODO: Optimize module loading in initramfs (/etc/dracut.conf.d/optimizations.conf)
#   hostonly=yes / hostonly_cmdline=yes / compress="zstd" / show_modules=no
