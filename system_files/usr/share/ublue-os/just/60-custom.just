# vim: set ft=make :

# Run the whole first-install chain in order, with progress.
# Resumable: each step records a marker once it succeeds, so re-running after
# a failure skips what already completed. `ujust setup --force` redoes all.
setup *ARGS:
    @/usr/libexec/mshnwq-os/first-setup.sh {{ARGS}}


# NOTE: there is no `ujust install-custom-flatpaks`, and no
# /etc/ublue-os/custom-flatpaks-*.list. The declared Flatpak set lives in the
# dotfiles now, as the home-manager module programs/flatpak.nix: same job --
# add flathub, drop the fedora remotes, reconcile against a list -- but on
# every `home-manager switch` instead of on a step you had to remember after
# an image update, and declared in the same place as every other package.
#
# `flatpak` is still in the image (10-packages.sh) because that module calls
# /usr/bin/flatpak.


set-static-ip IP_ADDRESS="" GATEWAY="" DNS="8.8.8.8,1.1.1.1":
    #!/usr/bin/env bash
    set -eu
    CONNECTION=$(nmcli -t -f NAME con show --active | head -n1)
    echo "Setting static IP on connection: $CONNECTION"
    sudo nmcli con mod "$CONNECTION" ipv4.method manual \
        ipv4.addresses "{{IP_ADDRESS}}" \
        ipv4.gateway "{{GATEWAY}}" \
        ipv4.dns "{{DNS}}"
    sudo nmcli con up "$CONNECTION"
    echo "Static IP configured successfully!"


# NOTE: there is no `ujust cool`, deliberately. cool is what
# cpu-power.service applies at boot and after every resume, and the way back
# from boost by hand is the waybar temperature module's right click (rofi, via
# OpenApps --cpu in the dotfiles) -- or `cpu-power cool` directly. A recipe
# that only ever undid another recipe was not worth keeping.
#
# Colder still: 10 W sustained and 60% max frequency, about 70 C under load,
# at roughly a third off sustained build throughput. For a hot room, a lap, or
# a long compile you do not need to finish quickly.
cooler:
    @sudo /usr/libexec/mshnwq-os/cpu-power cooler

# Lift the cap and let the CPU take its full 44 W turbo burst. Hotter, and it
# will thermal-throttle under sustained load -- that is the trade. Pass
# minutes to have it revert itself:  ujust boost 20
# Any boost also ends at the next suspend or reboot, because the service
# re-applies the cool policy there.
boost MINUTES="":
    @sudo /usr/libexec/mshnwq-os/cpu-power boost {{MINUTES}}

# Power limits, EPP, per-zone temperatures and the throttle counters.
cpu-status:
    @/usr/libexec/mshnwq-os/cpu-power status

# Substituters are set here, system-wide in /etc/nix/nix.custom.conf, so they
# apply to every user and to any `nix build` -- not only to flakes whose
# nixConfig the user has accepted. Nix only offers the TOP-LEVEL flake's
# nixConfig for acceptance, so a cache declared by a transitive input (as
# sops-nix does for cache.thalheim.io) is otherwise never configured.
#
# NOTE: this list is duplicated in the dotfiles' home-manager flake nixConfig.
# Keep them in step, or a cache added in one place will silently miss in the
# other.
install-nix: && nix-units-from-image
    #!/usr/bin/env bash
    /nix/determinate-nix-installer.sh install ostree \
      --no-confirm --persistence=/var/lib/nix \
      --extra-conf "trusted-users = root @wheel" \
      --extra-conf "extra-substituters = https://devenv.cachix.org https://hyprland.cachix.org https://yazi.cachix.org https://nix-community.cachix.org https://mshnwq.cachix.org" \
      --extra-conf "extra-trusted-public-keys = devenv.cachix.org-1:w1cLUi8dv3hnoSPGAuibQv+f9TZLr6cv/Hm9XgU50cw= hyprland.cachix.org-1:a7pgxzMz7+chwVL3/pzj6jIBMioiJM7ypFP8PwtkuGc= yazi.cachix.org-1:Dcdz63NZKfvUCbDGngQDAZq6kOroIrFoyO064uvLh8k= nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs= mshnwq.cachix.org-1:+7Aj6+Qohs0uH/I+Y+5YSZXqYLdEqHceWuRuvNPTNHM=" \
      --extra-conf "use-xdg-base-directories = true"
    # https://github.com/NixOS/nix/issues/1079
    # nix-community.cachix.org is what actually serves sops-install-secrets:
    # cache.thalheim.io is advertised by sops-nix but does not hold it (404 at
    # three revs, verified 2026-12-01), while nix-community has the exact
    # output the home-manager module builds. Public cache, key from
    # https://nix-community.cachix.org/api/v1/cache/nix-community

# The installer links nix-daemon.{service,socket} from /etc into /nix. /nix is
# not mounted when systemd first reads its units, so the installer adds
# ensure-symlinked-units-resolve.service, which runs a full daemon-reload once
# /nix is up: 0.3-0.8 s on every boot, with later mounts waiting on it. The
# image ships both units in /usr/lib (ExecStart through the profile, no store
# path), so they load at boot; this drops the installer's links in favour of
# those. install-nix runs it after installing; run it once by hand on a machine
# that installed Nix before the image shipped the units. Safe to run twice.
#
# ensure-symlinked-units-resolve.service is disabled, not deleted: the
# installer's receipt (/nix/receipt.json) lists it for uninstall.
nix-units-from-image:
    #!/usr/bin/env bash
    set -eu
    if [ ! -e /usr/lib/systemd/system/nix-daemon.socket ]; then
      echo "this image does not ship nix-daemon.socket yet; update it first" >&2
      exit 1
    fi
    for u in nix-daemon.service nix-daemon.socket sockets.target.wants/nix-daemon.socket; do
      f=/etc/systemd/system/$u
      # only the installer's links into /nix, never a real file someone wrote
      if [ -L "$f" ] && [[ "$(readlink "$f")" == /nix/* ]]; then
        sudo rm -v "$f"
      fi
    done
    sudo systemctl disable ensure-symlinked-units-resolve.service 2>/dev/null || true
    sudo systemctl daemon-reload
    sudo systemctl restart nix-daemon.socket
    systemctl --no-pager --lines=0 status nix-daemon.socket


install-dotfiles:
    #!/usr/bin/env bash
    set -eu
    # ~/.config does not exist on a fresh account until something creates it;
    # on a slim image no desktop session has, so create it first.
    mkdir -p "$HOME/.config"
    echo "~/Documents/.dotfiles" > "$HOME/.config/dotdir"
    DOTDIR=$(<"$HOME/.config/dotdir")
    DOTDIR="${DOTDIR/#\~/$HOME}"
    for i in {1..3}; do
      git clone https://github.com/Mshnwq/dotfiles.git $DOTDIR && break
      rm -rf $DOTDIR
      sleep 3
    done
    $DOTDIR/setup/stow.sh


# Build the home-manager generation by handing off to the dotfiles'
# setup/hm.sh, so there is one place that knows how to invoke home-manager.
#
# profile: minimal | full   sops: true | false
# Both are prompted for when omitted and stdin is a terminal; otherwise the
# defaults below apply, which keeps `ujust setup` and scripted runs working.
#
# The defaults differ from hm.sh's on purpose. hm.sh is for a machine that is
# already yours -- full module set, real sops keys. A fresh install is
# neither, so it gets minimal and no secrets.
install-home-manager profile="" sops="":
    #!/usr/bin/env bash
    set -eu
    . /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh

    profile="{{profile}}"
    sops="{{sops}}"
    interactive=0
    [ -t 0 ] && [ -t 1 ] && interactive=1

    if [ -z "$profile" ]; then
      if [ "$interactive" = 1 ]; then
        read -r -p "  home-manager profile [minimal/full] (default minimal): " profile || true
      fi
      profile="${profile:-minimal}"
    fi
    case "$profile" in
      minimal|full) ;;
      *) echo "profile must be 'minimal' or 'full', got '$profile'" >&2; exit 2 ;;
    esac

    if [ -z "$sops" ]; then
      if [ "$interactive" = 1 ]; then
        echo "  sops decrypts secrets with ~/.config/sops/age/keys.txt."
        echo "  Without that key the activation fails, so say false on a machine that is not yours."
        read -r -p "  enable sops [true/false] (default false): " sops || true
      fi
      sops="${sops:-false}"
    fi
    case "$sops" in
      true|false) ;;
      *) echo "sops must be 'true' or 'false', got '$sops'" >&2; exit 2 ;;
    esac

    # Carried into hm.sh, which only fills in what is unset.
    export NIXPKGS_ALLOW_UNFREE=1
    export HM_PROFILE="$profile"
    export ENABLE_SOPS="$sops"

    # Auto-accepts the "do you want to allow configuration setting
    # 'allowed-users' / 'extra-substituters' ... (y/N)?" prompts that the
    # dotfiles flake's own nixConfig triggers. Without this the binary caches
    # are dropped and everything builds from source.
    #   - `--accept-flake-config` cannot be used: after `--` the
    #     home-manager wrapper rejects it as an unknown option, and before
    #     `--` it only applies to `nix run` itself, not to the `nix build`
    #     that home-manager spawns.
    #   - `yes |` does not work either: nix only prompts when stdin is a
    #     TTY, so piping removes the TTY and it skips the prompt and ignores
    #     the settings (`warning: ignoring untrusted flake configuration
    #     setting ...`) - silently the same as answering N.
    # NIX_CONFIG is read by every child nix process regardless of TTY.
    export NIX_CONFIG="accept-flake-config = true"

    DOTDIR=$(<"$HOME/.config/dotdir")
    DOTDIR="${DOTDIR/#\~/$HOME}"
    HM_SH="$DOTDIR/setup/hm.sh"
    if [ ! -x "$HM_SH" ]; then
      echo "$HM_SH is missing or not executable -- run install-dotfiles first" >&2
      exit 1
    fi

    echo ":: profile=$HM_PROFILE sops=$ENABLE_SOPS unfree=$NIXPKGS_ALLOW_UNFREE"
    exec "$HM_SH" --option sandbox false


# Waydroid one-time setup. ACTION is one of:
#
#   init         download the Android images and populate /var/lib/waydroid
#   configure    GAPPS, ARM translation, widevine -- via waydroid_script
#   integration  one window per Android app instead of one big one
#   reset        throw away everything init and configure did
#
# Prompted for when omitted and stdin is a terminal. SYSTEM applies to `init`
# only: VANILLA (the default) or GAPPS.
#
# This recipe does NOT enable waydroid-container.service, on purpose. The unit
# is D-Bus activated (see 30-services.sh), so opening Waydroid starts it and
# a machine that never opens Waydroid never runs it.
setup-waydroid ACTION="" SYSTEM="":
    #!/usr/bin/env bash
    set -euo pipefail

    action="{{ACTION}}"
    system="{{SYSTEM}}"
    interactive=0
    [ -t 0 ] && [ -t 1 ] && interactive=1

    if [ -z "$action" ] && [ "$interactive" = 1 ]; then
      echo "  Waydroid setup:"
      echo "    init         download the Android images -- do this first"
      echo "    configure    GAPPS / ARM translation / widevine"
      echo "    integration  one window per Android app"
      echo "    reset        remove everything and start over"
      read -r -p "  action: " action || true
    fi

    case "$action" in
      init|configure|integration|reset) ;;
      *)
        echo "usage: ujust setup-waydroid <init|configure|integration|reset> [VANILLA|GAPPS]" >&2
        exit 2
        ;;
    esac

    if [ "$action" = init ]; then
      if [ -z "$system" ] && [ "$interactive" = 1 ]; then
        echo "  VANILLA is plain AOSP. GAPPS builds in the Google apps, and Play then"
        echo "  needs the device registered before it will sign in."
        read -r -p "  system [VANILLA/GAPPS] (default VANILLA): " system || true
      fi
      system="${system:-VANILLA}"
      case "$system" in
        VANILLA|GAPPS) ;;
        *) echo "system must be VANILLA or GAPPS, got '$system'" >&2; exit 2 ;;
      esac

      # The OTA URLs are NOT optional. A bare `waydroid init` on Fedora 45
      # fails with "You must provide 'System OTA' and 'Vendor OTA' URLs".
      #
      # -s is passed only for GAPPS: VANILLA is already waydroid's default, so
      # omitting it avoids depending on that literal being an accepted value.
      echo ":: downloading the Android images -- this takes a while"
      if [ "$system" = GAPPS ]; then
        sudo waydroid init -c https://ota.waydro.id/system -v https://ota.waydro.id/vendor -s GAPPS
      else
        sudo waydroid init -c https://ota.waydro.id/system -v https://ota.waydro.id/vendor
      fi

      # waydroid init writes /var/lib/waydroid as root with no SELinux policy
      # applied, and SELinux here is Enforcing: without this the container
      # cannot read its own images. Bazzite does the same.
      sudo restorecon -R /var/lib/waydroid

      echo
      echo ":: done. Just open Waydroid -- D-Bus starts the container on demand."
      echo "   Run it once before 'ujust setup-waydroid configure'."

    elif [ "$action" = configure ]; then
      for tool in git python3; do
        command -v "$tool" >/dev/null || {
          echo "$tool is not in this image, and configure needs it" >&2
          exit 1
        }
      done
      [ -d /var/lib/waydroid ] || {
        echo "Waydroid is not initialised -- run \`ujust setup-waydroid init\` first" >&2
        exit 1
      }

      # waydroid_script installs the proprietary bits waydroid cannot ship:
      # GAPPS, libhoudini/libndk ARM translation, widevine DRM. It is
      # third-party code, fetched now and run as root -- that is inherent to
      # what it does (it writes into the Android system image), and it is the
      # same thing Bazzite's recipe does. Pinned to the ublue-os fork, which
      # is the maintained one.
      #
      # NOTE this deliberately differs from Bazzite, whose recipe runs
      # `sudo pip install -r requirements.txt` after activating the venv.
      # sudo resets PATH via secure_path, so that installs into the SYSTEM
      # python, not the venv -- and this image has no python3-pip at all, so
      # it would simply fail. Instead pip runs from the venv as the user, and
      # only main.py runs as root, through the venv's interpreter so it can
      # still import what pip just installed.
      work=$(mktemp -d)

      # Cleanup goes through sudo, and that is not belt-and-braces: main.py
      # below runs as ROOT inside this user-owned directory and leaves
      # root-owned files behind it -- __pycache__/*.pyc at least. A plain
      # `rm -rf` as the user then fails with "Permission denied" on every one
      # of them, and under `set -e` that turns a SUCCESSFUL install into a
      # failed recipe. Observed on 2026-12-09: gapps and libhoudini both
      # reported "installation finished", and the recipe still exited 1.
      #
      # `return 0` so a cleanup that cannot run never rewrites the exit status
      # of the install itself, which is the thing worth reporting.
      cleanup() { [ -n "${work:-}" ] && sudo rm -rf "$work"; return 0; }
      trap cleanup EXIT

      git clone --depth 1 https://github.com/ublue-os/waydroid_script.git "$work/src"
      python3 -m venv "$work/venv"
      "$work/venv/bin/pip" install --quiet -r "$work/src/requirements.txt"
      # -B keeps the root interpreter from writing the bytecode at all, so the
      # cleanup above has less to mop up.
      sudo "$work/venv/bin/python" -B "$work/src/main.py"

    elif [ "$action" = integration ]; then
      # Needs a running session: `waydroid prop` talks to the session service,
      # not to a config file, so this silently does nothing if Android is down.
      if ! waydroid status 2>/dev/null | grep -qi "session.*RUNNING"; then
        echo "Waydroid's session is not running -- open Waydroid first, then re-run this" >&2
        exit 1
      fi
      waydroid prop set persist.waydroid.multi_windows true
      echo ":: multi_windows on -- each Android app gets its own window"

    elif [ "$action" = reset ]; then
      if [ "$interactive" = 1 ]; then
        echo "  This deletes /var/lib/waydroid (the downloaded Android images, about"
        echo "  2 GB) and your Waydroid user data. Apps and their data go with it."
        read -r -p "  type 'yes' to confirm: " confirm || true
        [ "$confirm" = yes ] || { echo "  cancelled"; exit 0; }
      fi
      # Plain systemctl, no sudo: the polkit rule at
      # /usr/share/polkit-1/rules.d/50-waydroid-container.rules allows wheel
      # to stop this one unit. `|| true` because it is fine for it to be down.
      systemctl stop waydroid-container.service || true
      sudo rm -rf /var/lib/waydroid
      rm -rf "$HOME/.local/share/waydroid"
      # nullglob so a no-match expands to nothing instead of a literal that
      # rm would then complain about under `set -e`.
      shopt -s nullglob
      rm -rf "$HOME"/.local/share/applications/waydroid.*
      shopt -u nullglob
      echo ":: reset. 'ujust setup-waydroid init' starts over."
    fi


# GRUB: no menu (tap Esc for it), and the login screen's wallpaper
# (/var/lib/greetd-pywal/grub.jpg, written by the dotfiles) on screen from
# GRUB until the kernel takes over. No theme. After the first
# `ujust grub-wallpaper`, every wal run copies the wallpaper again on its own.
#   ujust grub-wallpaper          install it, or copy the wallpaper now
#   ujust grub-wallpaper off      back to the plain menu and grub.cfg's 3 s timeout
#   ujust grub-wallpaper status
# A bootc upgrade never touches /boot, so this is not undone by a rollback:
# use `off`. Details: /usr/libexec/mshnwq-os/grub-wallpaper.
grub-wallpaper ACTION="apply":
    #!/usr/bin/env bash
    set -euo pipefail
    case "{{ACTION}}" in
      # status needs root too: /boot/grub2 is readable only by root.
      apply|off|status) sudo /usr/libexec/mshnwq-os/grub-wallpaper "{{ACTION}}" ;;
      *) echo "usage: ujust grub-wallpaper [apply|off|status]" >&2; exit 2 ;;
    esac


# Firmware boot entry straight to GRUB, skipping shim. With Secure Boot off,
# shim only loads grubx64.efi and hands over; the direct entry saves that step
# in the loader phase. bootupd updates grubx64.efi in place, so the entry stays
# valid; the shim entries stay behind it as the firmware's fallback. Refuses
# with Secure Boot on (GRUB needs shim then). Undo: ujust boot-via-shim
boot-skip-shim:
    #!/usr/bin/env bash
    set -euo pipefail
    sb=/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c
    if [[ -r $sb && "$(od -An -t u1 -j 4 -N 1 "$sb" | tr -d ' ')" == 1 ]]; then
        echo "Secure Boot is on: GRUB has to be started by shim. Nothing changed." >&2
        exit 1
    fi
    sudo test -f /boot/efi/EFI/fedora/grubx64.efi
    if efibootmgr | grep -qi 'EFI\\fedora\\grubx64.efi'; then
        echo "A direct GRUB entry exists already:"
    else
        esp="$(findmnt -no SOURCE /boot/efi)"
        disk="/dev/$(lsblk -no PKNAME "$esp")"
        part="$(cat "/sys/class/block/$(basename "$esp")/partition")"
        sudo efibootmgr --quiet --create --disk "$disk" --part "$part" \
            --label "Fedora (GRUB)" --loader '\EFI\fedora\grubx64.efi'
    fi
    # First in BootOrder: --create does not always put it there (on the Acer
    # it went third).
    n="$(efibootmgr | grep -i 'EFI\\fedora\\grubx64.efi' | sed -n '1s/^Boot\([0-9A-Fa-f]\{4\}\).*/\1/p')"
    order="$(efibootmgr | sed -n 's/^BootOrder: //p')"
    rest="$(tr ',' '\n' <<<"$order" | grep -vix "$n" | paste -sd, -)"
    sudo efibootmgr --quiet --bootorder "$n${rest:+,$rest}"
    efibootmgr
    echo
    echo "If the next boot still reports BootCurrent other than $n (efibootmgr), the"
    echo "firmware keeps its own list: move \"Fedora (GRUB)\" to the top in the BIOS"
    echo "boot priority menu (on the Acer it showed as an empty entry)."


# Remove the direct GRUB entry of `ujust boot-skip-shim`; the shim entry
# boots again.
boot-via-shim:
    #!/usr/bin/env bash
    set -euo pipefail
    for n in $(efibootmgr | grep -i 'EFI\\fedora\\grubx64.efi' | sed -n 's/^Boot\([0-9A-Fa-f]\{4\}\).*/\1/p'); do
        sudo efibootmgr --quiet --bootnum "$n" --delete-bootnum
    done
    efibootmgr


# GRUB without TPM measurements: `rmmod tpm` first in the ESP's grub.cfg
# (/usr/libexec/mshnwq-os/grub-no-tpm, which gives the trade-off). Kept after
# bootupd updates. `ujust grub-no-tpm off` undoes it, `status` shows it.
grub-no-tpm mode="on":
    #!/usr/bin/env bash
    set -euo pipefail
    case "{{ mode }}" in
        status) sudo /usr/libexec/mshnwq-os/grub-no-tpm status ;;
        on|off) sudo /usr/libexec/mshnwq-os/grub-no-tpm "{{ mode }}" ;;
        *) echo "usage: ujust grub-no-tpm [on|off|status]" >&2; exit 2 ;;
    esac
