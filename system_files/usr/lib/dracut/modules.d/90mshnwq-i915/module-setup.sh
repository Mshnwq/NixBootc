#!/bin/bash
# i915 in the initramfs. With the splash gone (60-splash.conf omits plymouth and
# drm) nothing else brings it in. udev loads it from coldplug as usual; its load
# is now ~0.2 s (unpacked, no ftrace records, see 50-initramfs.sh), done before
# the initrd is, and nothing waits for the panel's modeset. Without i915 here it
# would load in the real root, later.

# Only when named in add_dracutmodules (dracut.conf.d/63-i915.conf).
check() {
    return 255
}

depends() {
    return 0
}

# instmods copies its firmware too.
installkernel() {
    instmods i915
}
