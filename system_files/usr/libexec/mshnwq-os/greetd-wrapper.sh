#!/bin/sh
# Launch the pywal-themed tuigreet inside kmscon, with a plain tuigreet
# fallback for bad input, kmscon failure, or manual recovery. Only this script
# and kmscon run as root; tuigreet runs as greetd on both paths.
#
# /etc/greetd/config.toml runs this as greetd's default_session on vt1:
#   wrapper -> kmscon (DRM, truecolor) -> tuigreet 0.11.2 + wallpaper patch
# The pywal hook in the dotfiles writes:
#   /var/lib/greetd-pywal/colors   16 lines of #rrggbb (wal colours 0..15)
#   /var/lib/greetd-pywal/wall.ppm 480x270 binary PPM, dimmed wallpaper
#
# Fallback rules:
#   - Missing/invalid palette, wallpaper, kmscon or tools: plain tuigreet.
#   - The wallpaper is copied (bounded) into root-owned /run/greetd-pywal and
#     validated there, so the user-owned source cannot be swapped after the
#     check. tuigreet only ever opens that copy, which greetd can read but not
#     write.
#   - kmscon runs as a child. It is not trusted to report whether the user
#     actually logged in: the --tuigreet-child wrapper records tuigreet's own
#     exit status in /run/greetd-pywal/tuigreet.status. We fall back only if
#     that file is absent (kmscon failed before tuigreet ran) or non-zero, and
#     never after greetd has sent SIGTERM (session handoff/termination).
#   - That fallback goes through a greetd restart, not straight to tuigreet: a
#     crashed kmscon leaves the VT in graphics mode, and only greetd resets it.
#     The wrapper leaves /run/greetd-pywal/kmscon-failed and exits 1, systemd
#     restarts greetd (Restart=always), and the flag selects the plain path
#     until reboot, or until the file is deleted.
#   - /etc/greetd/no-kmscon or the "greetd.plain" kernel cmdline token forces
#     the plain path for recovery from a black-screen hang.
#
# Why the wrapper runs as root: kmscon opens /dev/ttyN (0600 root:root) and
# needs DRM master on /dev/dri; running kmscon as user greetd fails on both.
# tuigreet needs neither. It asks for the password and parses the wallpaper, so
# drop() starts it as greetd. The one exception is a plain tuigreet that could
# not reach greetd otherwise, see plain(). SELinux runs the chain in xdm_t;
# build_files/selinux/greetd_kmscon.te permits kmscon exec, /dev/ptmx, the
# cache/run files, and the chowns.
#
# --oneshot makes kmscon exit as soon as tuigreet does, releasing DRM master
# before greetd starts the compositor. --no-reset-env keeps GREETD_SOCK in
# tuigreet's environment. --no-switchvt because greetd already activates this
# VT.
set -u

COLORS=/var/lib/greetd-pywal/colors
WALL=/var/lib/greetd-pywal/wall.ppm
MAX_PPM=1048576
SESSIONS=/usr/share/wayland-sessions
TUIGREET=/usr/bin/tuigreet
KMSCON=/usr/bin/kmscon
SELF=/usr/libexec/mshnwq-os/greetd-wrapper.sh
SETPRIV=/usr/bin/setpriv
ENV=/usr/bin/env
GREETD_HOME=/var/lib/greetd
CACHE=/var/cache/tuigreet
RUN_DIR=/run/greetd-pywal
WALL_COPY=$RUN_DIR/wall.ppm
STATUS_FILE=$RUN_DIR/tuigreet.status
FAILED_FLAG=$RUN_DIR/kmscon-failed
KBD_MODE=/usr/bin/kbd_mode
LOGGER=/usr/bin/logger
NO_KMSCON=/etc/greetd/no-kmscon
CMDLINE=/proc/cmdline

# Become greetd and run the given command; never returns.
# Changing uid from root clears permitted/effective/inheritable/ambient
# capabilities in the kernel. Do not also pass setpriv's capset/prctl flags:
# xdm_t lacks CAP_SETPCAP, so those would fail under Enforcing SELinux.
drop() {
  exec "$SETPRIV" \
    --reuid=greetd --regid=greetd --init-groups -- \
    "$ENV" HOME="$GREETD_HOME" USER=greetd LOGNAME=greetd \
    "$@"
}

# Inner mode started by kmscon, as root. tuigreet itself runs as greetd, in a
# subshell so that this shell stays to record its exit status: the outer wrapper
# can then distinguish "never ran" (no status file) from "ran and exited N".
# greetd cannot write STATUS_FILE, its directory belongs to root.
if [ "${1:-}" = "--tuigreet-child" ]; then
  shift
  (drop "$TUIGREET" "$@")
  rc=$?
  umask 077
  printf '%s\n' "$rc" > "$STATUS_FILE" 2>/dev/null || :
  exit "$rc"
fi

# greetd puts the target VT in XDG_VTNR; fall back to vt1 like config.toml.
vt=${XDG_VTNR:-1}
case "$vt" in
  ''|*[!0-9]*) vt=1 ;;
esac

# To the journal: greetd connects the greeter's stderr to the VT, where the next
# screen draws over it. Read with `journalctl -b -t greetd-wrapper`.
log() {
  "$LOGGER" -t greetd-wrapper -- "$1" >/dev/null 2>&1 || :
}

# Leaves FAILED_FLAG alone: it has to outlive this process.
cleanup() {
  rm -f -- "$WALL_COPY" "$STATUS_FILE" 2>/dev/null || :
}

# Give greetd what tuigreet needs to run as that user. greetd 0.10.3 chowns its
# listener socket to default_session.user, which is root here because of kmscon.
# The cache may hold root-owned --remember files from an older image.
hand_over() {
  if [ ! -x "$SETPRIV" ]; then
    log "no $SETPRIV"
    return 1
  fi
  if [ -n "${GREETD_SOCK:-}" ] && ! chown greetd:greetd "$GREETD_SOCK" 2>/dev/null; then
    log "cannot chown $GREETD_SOCK to greetd"
    return 1
  fi
  if [ -d "$CACHE" ]; then
    chown -R greetd:greetd "$CACHE" 2>/dev/null || \
      log "cannot chown $CACHE to greetd"
  fi
  return 0
}

# Plain fallback. If the socket cannot be handed over, stay root: a root greeter
# that can log in beats an unprivileged one that cannot reach greetd.
plain() {
  log "plain tuigreet: $1"
  cleanup
  # A crashed kmscon leaves the VT keyboard off (K_OFF); greetd does not reset
  # that. Best effort, and a no-op when the keyboard is already in Unicode mode.
  "$KBD_MODE" -f -u -C "/dev/tty$vt" >/dev/null 2>&1 || :
  # Do not leak the themed path's kmscon environment into plain tuigreet.
  unset COLORTERM TUIGREET_WALLPAPER TUIGREET_STATUS_SHOW_BACKGROUND
  set -- "$TUIGREET" --time --remember --remember-user-session --sessions "$SESSIONS"
  if hand_over; then
    drop "$@"
  fi
  log "running plain tuigreet as root"
  exec "$@"
}

[ -x "$TUIGREET" ] || exit 0

# Manual escape hatches for a kmscon black-screen hang.
[ -e "$NO_KMSCON" ] && plain "$NO_KMSCON exists"
# kmscon already failed this boot; see the fallback rules above.
[ -e "$FAILED_FLAG" ] && plain "kmscon failed earlier this boot"
# read returns non-zero when a file has no trailing newline but still sets the
# variable, so do not use its status to decide whether parsing is safe.
cmdline=
{ read -r cmdline < "$CMDLINE"; } 2>/dev/null || :
case " $cmdline " in
  *" greetd.plain "*) plain "greetd.plain on the kernel command line" ;;
esac

[ -x "$KMSCON" ] || plain "no $KMSCON"

# Colours: exactly 16 lines, each "#" + 6 hex digits. pywal writes both cases
# (e.g. #6C1B29), so accept both. Assign only after validation.
[ -f "$COLORS" ] && [ -r "$COLORS" ] || plain "no readable $COLORS"
exec 3< "$COLORS" || plain "cannot open $COLORS"
i=0
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    '#'[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]) ;;
    *) plain "invalid line $((i + 1)) in $COLORS" ;;
  esac
  case "$i" in
    0) c0=$line ;;
    2) c2=$line ;;
    4) c4=$line ;;
    5) c5=$line ;;
    6) c6=$line ;;
    7) c7=$line ;;
    15) c15=$line ;;
    # validated above but unused by the approved palette
    1|3|8|9|10|11|12|13|14) ;;
    *) plain "more than 16 lines in $COLORS" ;;
  esac
  i=$((i + 1))
done <&3
exec 3<&-
[ "$i" -eq 16 ] || plain "$i lines in $COLORS, need 16"

# Wallpaper: copy with a hard read cap into the root-owned /run directory,
# then validate the copy. tuigreet opens this copy later, so swapping the
# user-owned source or a symlink cannot bypass MAX_PPM.
[ -f "$WALL" ] && [ -r "$WALL" ] || plain "no readable $WALL"
[ -d "$RUN_DIR" ] || plain "no $RUN_DIR (systemd-tmpfiles did not create it)"
rm -f -- "$WALL_COPY" "$STATUS_FILE" 2>/dev/null || :
(
  umask 077
  head -c "$((MAX_PPM + 1))" -- "$WALL" > "$WALL_COPY"
) || plain "cannot copy $WALL"
size=$(wc -c < "$WALL_COPY") || plain "cannot read $WALL_COPY"
case "$size" in
  ''|*[!0-9]*) plain "cannot size $WALL_COPY" ;;
esac
[ "$size" -gt 0 ] && [ "$size" -le "$MAX_PPM" ] || plain "$WALL is empty or over $MAX_PPM bytes"
magic=$(head -c 2 -- "$WALL_COPY") || plain "cannot read $WALL_COPY"
[ "$magic" = "P6" ] || plain "$WALL is not a P6 PPM"
{ chgrp greetd "$WALL_COPY" && chmod 0640 "$WALL_COPY"; } 2>/dev/null ||
  plain "cannot let greetd read $WALL_COPY"

# c2 at half brightness, matching the approved preview.sh.
hex=${c2#?}
rr=${hex%????}
rest=${hex#??}
gg=${rest%??}
bb=${hex#????}
# shellcheck disable=SC3052  # /bin/sh is bash on Fedora; 16# is supported
dim=$(printf '#%02x%02x%02x' \
  $((16#$rr / 2)) $((16#$gg / 2)) $((16#$bb / 2))) || plain "cannot compute the dim colour"

theme="border=${c5};text=${c7};prompt=${c6};time=${c4};action=${c4};button=${c5};container=${c0};input=${c7}"

# The themed tuigreet never runs as root; plain() may, as a last resort.
hand_over || plain "cannot run the themed greeter as greetd"

export COLORTERM=truecolor
export TUIGREET_WALLPAPER="$WALL_COPY"
export TUIGREET_STATUS_SHOW_BACKGROUND=false

# Preserve the tty stdin across the background launch: POSIX shells may give
# async commands /dev/null as stdin, and kmscon is launched as a child so we
# can tell a real failure from a successful login below.
exec 9<&0
terminated=0
kmscon_pid=
trap 'terminated=1; if [ -n "$kmscon_pid" ]; then kill -TERM "$kmscon_pid" 2>/dev/null || :; fi' TERM INT HUP

# numpad:mac makes the keypad emit digits without XKB NumLock being locked.
# kmscon does not read the kernel VT's NumLock LED/default state and has no
# option to start with locked modifiers; this matches Hyprland's
# numlock_by_default for the greeter. The setleds drop-in still covers the
# plain-VT fail-open path.
rm -f -- "$STATUS_FILE" 2>/dev/null || :
"$KMSCON" \
  --vt="tty$vt" --no-switchvt --oneshot --no-reset-env \
  --xkb-options "numpad:mac" \
  -l -- "$SELF" --tuigreet-child \
  --time --asterisks --remember --remember-user-session \
  --sessions "$SESSIONS" \
  --theme "$theme" \
  --background matrix --matrix-speed 0.30,1.10 \
  --matrix-colors "${c15},${c2},$dim" \
  <&9 9<&- &
kmscon_pid=$!
exec 9<&-
if [ "$terminated" -eq 1 ]; then
  kill -TERM "$kmscon_pid" 2>/dev/null || :
fi

wait "$kmscon_pid" 2>/dev/null || :
if [ "$terminated" -eq 1 ]; then
  # greetd asked the greeter to leave (session handoff or shutdown). Forwarded
  # SIGTERM above; keep a short watchdog so a wedged kmscon cannot survive as
  # an orphan holding DRM, then leave without falling back.
  if kill -0 "$kmscon_pid" 2>/dev/null; then
    (
      sleep 2
      kill -KILL "$kmscon_pid" 2>/dev/null || :
    ) &
    killer=$!
    wait "$kmscon_pid" 2>/dev/null || :
    kill "$killer" 2>/dev/null || :
    wait "$killer" 2>/dev/null || :
  fi
  cleanup
  exit 0
fi

# Only fall back if tuigreet never ran (status absent/unreadable) or ran and
# exited non-zero. kmscon's own exit code is deliberately ignored.
status=
if [ -f "$STATUS_FILE" ]; then
  status=$(cat "$STATUS_FILE" 2>/dev/null) || status=
fi
case "$status" in
  0)
    cleanup
    exit 0
    ;;
esac

# printf, not ":": a failed redirection on a special builtin would exit sh here.
log "kmscon or tuigreet failed (tuigreet status '$status'), restarting greetd into plain mode"
if printf 'failed\n' 2>/dev/null > "$FAILED_FLAG"; then
  cleanup
  exit 1
fi
# The flag could not be written, so restarting would only loop.
plain "cannot write $FAILED_FLAG"
