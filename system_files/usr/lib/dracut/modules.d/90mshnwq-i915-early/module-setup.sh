#!/bin/bash
# i915 in the initramfs, loaded by i915-early.service instead of udev, so the
# switch to the real root does not wait for its ~1.2 s module load. See
# /usr/lib/systemd/system/i915-early.service.

# Only when named in add_dracutmodules (dracut.conf.d/63-i915-early.conf).
check() {
    return 255
}

depends() {
    echo systemd
}

# Without plymouth nothing else brings i915 in (60-splash.conf omits drm).
# instmods copies its firmware too.
installkernel() {
    instmods i915
}

install() {
    inst_simple "$moddir/mshnwq-i915-initrd.conf" /etc/modprobe.d/mshnwq-i915-initrd.conf
    inst_simple "$systemdsystemunitdir/i915-early.service"
    mkdir -p "$initdir$systemdsystemunitdir/sysinit.target.wants"
    ln_r "$systemdsystemunitdir/i915-early.service" \
        "$systemdsystemunitdir/sysinit.target.wants/i915-early.service"
}
