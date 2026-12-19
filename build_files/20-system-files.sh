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

# The greeter session runs without a root user manager; see
# /usr/share/mshnwq-os/greetd-greeter-env.conf. greetd sets
# XDG_SESSION_CLASS=greeter before opening the session, so pam_env overrides
# it right before pam_systemd reads it. Built from the RPM's
# /usr/lib/pam.d/greetd-greeter, which /etc/pam.d takes precedence over. The
# build fails unless pam_systemd appears exactly once, so a greetd update that
# rewrites the file is noticed, not shadowed by a stale copy.
greeter_pam=/usr/lib/pam.d/greetd-greeter
if [[ "$(grep -cE '^session[[:space:]]+optional[[:space:]]+pam_systemd\.so$' "$greeter_pam")" != 1 ]]; then
  echo "20-system-files.sh: pam_systemd is not in ${greeter_pam} exactly once" >&2
  exit 1
fi
awk '/^session[[:space:]]+optional[[:space:]]+pam_systemd\.so$/ {
  print "session         optional pam_env.so readenv=0 conffile=/usr/share/mshnwq-os/greetd-greeter-env.conf"
} 1' "$greeter_pam" > /etc/pam.d/greetd-greeter
[[ "$(diff "$greeter_pam" /etc/pam.d/greetd-greeter | grep -c '^[<>]')" == 1 ]]
