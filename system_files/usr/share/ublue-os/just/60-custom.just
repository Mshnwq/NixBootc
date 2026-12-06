# vim: set ft=make :

# Run the whole first-install chain in order, with progress.
# Resumable: each step records a marker once it succeeds, so re-running after
# a failure skips what already completed. `ujust setup --force` redoes all.
setup *ARGS:
    @/usr/libexec/mshnwq-os/first-setup.sh {{ARGS}}


install-custom-flatpaks:
    #!/usr/bin/env bash
    set -euo pipefail
    UBLUE_CUSTOM="/etc/ublue-os/custom-flatpaks"
    INSTALL_FILE="${UBLUE_CUSTOM}-install.list"
    UNINSTALL_FILE="${UBLUE_CUSTOM}-uninstall.list"
    flatpak remote-add --if-not-exists --system flathub https://flathub.org/repo/flathub.flatpakrepo
    for remote in fedora fedora-testing; do
        if flatpak remote-list | grep -q "$remote"; then
            flatpak remote-delete "$remote"
        fi
    done
    if [[ -f $INSTALL_FILE ]]; then
        xargs flatpak --system -y install --reinstall --or-update < "$INSTALL_FILE"
    fi
    if [[ -f $UNINSTALL_FILE ]]; then
        xargs flatpak --system -y uninstall --delete-data < "$UNINSTALL_FILE"
    fi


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

# Kept as a signpost: auto-cpufreq is no longer part of this image.
#
# It was a Python venv under /opt built by an upstream installer script, which
# does not survive an ostree image cleanly (see the /opt note in
# 05-ostree-layout.sh) and was left stale against a newer Python. What it did
# -- flip governor and toggle turbo by load -- is coarser than the two knobs
# `cpu-power` sets directly, and needs no daemon at all.
install-cpu-governor:
    #!/usr/bin/env bash
    set -eu
    cat <<'EOF'
    auto-cpufreq is not installed by this image any more.

    Thermal policy is handled by cpu-power.service, applied at boot and after
    resume. To control it:

      ujust cpu-status      show power limits, temperature, throttle counters
      ujust boost [MIN]     lift the burst cap (optionally for MIN minutes)
      ujust cool            put the cap back

    thermald is enabled and remains the thermal safety net.
    EOF


# Substituters are set here, system-wide in /etc/nix/nix.custom.conf, so they
# apply to every user and to any `nix build` -- not only to flakes whose
# nixConfig the user has accepted. Nix only offers the TOP-LEVEL flake's
# nixConfig for acceptance, so a cache declared by a transitive input (as
# sops-nix does for cache.thalheim.io) is otherwise never configured.
#
# NOTE: this list is duplicated in the dotfiles' home-manager flake nixConfig.
# Keep them in step, or a cache added in one place will silently miss in the
# other.
install-nix:
    #!/usr/bin/env bash
    /nix/determinate-nix-installer.sh install ostree \
      --no-confirm --persistence=/var/lib/nix \
      --extra-conf "trusted-users = root @wheel" \
      --extra-conf "extra-substituters = https://devenv.cachix.org https://hyprland.cachix.org https://yazi.cachix.org https://nix-community.cachix.org" \
      --extra-conf "extra-trusted-public-keys = devenv.cachix.org-1:w1cLUi8dv3hnoSPGAuibQv+f9TZLr6cv/Hm9XgU50cw= hyprland.cachix.org-1:a7pgxzMz7+chwVL3/pzj6jIBMioiJM7ypFP8PwtkuGc= yazi.cachix.org-1:Dcdz63NZKfvUCbDGngQDAZq6kOroIrFoyO064uvLh8k= nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs=" \
      --extra-conf "use-xdg-base-directories = true"
    # https://github.com/NixOS/nix/issues/1079
    # nix-community.cachix.org is what actually serves sops-install-secrets:
    # cache.thalheim.io is advertised by sops-nix but does not hold it (404 at
    # three revs, verified 2026-12-01), while nix-community has the exact
    # output the home-manager module builds. Public cache, key from
    # https://nix-community.cachix.org/api/v1/cache/nix-community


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
