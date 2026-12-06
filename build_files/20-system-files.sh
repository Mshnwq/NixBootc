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

# TODO: Optimize module loading in initramfs (/etc/dracut.conf.d/optimizations.conf)
#   hostonly=yes / hostonly_cmdline=yes / compress="zstd" / show_modules=no
