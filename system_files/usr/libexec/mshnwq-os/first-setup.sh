#!/usr/bin/env bash
# Drive the first-install recipe chain, with progress, and resumably.
#
# The recipes have a real dependency order:
#   install-dotfiles  writes ~/.config/dotdir and stows ~/.config/home-manager
#   install-home-manager  needs that flake, and needs nix
#
# Each step records a marker under $XDG_STATE_HOME/mshnwq-os/ once it
# succeeds, so re-running after a failure resumes rather than repeating work.
# Steps that can be detected from the system itself are also skipped even
# without a marker, so this is safe to run on a machine set up by hand.
#
# Deliberately NOT `set -e`: a failing step should report and stop cleanly,
# not kill the script mid-message.
set -uo pipefail

STATE="${XDG_STATE_HOME:-$HOME/.local/state}/mshnwq-os"
mkdir -p "$STATE"

FORCE=0
[ "${1:-}" = "--force" ] && FORCE=1

# Natural detection: has this already happened, marker or not?
detect() {
  case "$1" in
    install-nix) command -v nix >/dev/null 2>&1 || [ -e /nix/receipt.json ] ;;
    install-dotfiles)
      [ -s "$HOME/.config/dotdir" ] || return 1
      d=$(cat "$HOME/.config/dotdir"); d="${d/#\~/$HOME}"
      [ -d "$d/.git" ]
      ;;
    install-home-manager) [ -e "$HOME/.local/state/nix/profile/etc/profile.d/hm-session-vars.sh" ] ;;
    *) return 1 ;;
  esac
}

# --- markers the recipes and the home-manager config both read -----------
#
# These point at where the dotfiles clone and the theme build directory live.
# They are created up front rather than by the recipes that normally write
# them, for two reasons:
#
#   - pywal.nix reads ~/.config/builddir at EVALUATION time, so it has to
#     exist before install-home-manager runs. install-cpu-governor would
#     normally write it, but that recipe is archived and runs last anyway.
#   - pywal.nix's setupRice reads ~/.config/dotdir's rice tree at
#     ACTIVATION time, so seeding the pointer early keeps the chain from
#     depending on the order the steps happen to run in.
#
# Existing values are left alone -- these are user-editable pointers.
mkdir -p "$HOME/.config"

seed_marker() {
  path="$HOME/.config/$1"
  value="$2"
  if [ -e "$path" ] && [ ! -f "$path" ]; then
    printf '  WARNING: %s exists but is not a regular file.\n' "$path"
    printf '           pywal reads it with builtins.readFile and will fail.\n'
    printf '           Remove it and re-run.\n\n'
    return 1
  fi
  [ -f "$path" ] && return 0
  printf '%s\n' "$value" >"$path"
  printf '  seeded ~/.config/%-9s -> %s\n' "$1" "$value"
}

# The literal "~" is deliberate and must NOT be expanded here: both readers
# substitute it themselves -- install-cpu-governor with
# ${BUILDDIR/#\~/$HOME}, and pywal.nix with
# builtins.replaceStrings [ "~" ] [ home ]. Writing an absolute path would
# leave those substitutions with nothing to match.
# shellcheck disable=SC2088
seed_marker builddir "~/Documents/.build" || exit 1
# shellcheck disable=SC2088
seed_marker dotdir "~/Documents/.dotfiles" || exit 1

# install-dotfiles runs first and unprompted: it is quick, needs only git and
# stow from the image, and leaves the clone in place so the config can be
# inspected or edited before anything long-running starts.
#
# install-nix and install-home-manager are gated behind a prompt -- together
# they download gigabytes and can take a long time, which is not something to
# start without asking.
#
# There is no theming step in this chain, and no install-rice recipe any more.
# What setup/theme.sh did now lives in the pywal home-manager module as the
# `setupRice` activation script: it runs as part of install-home-manager
# below, and every step in it is guarded by the artefact it produces, so it
# is first-run only and a re-switch is a no-op.
STEPS=(install-dotfiles install-nix install-home-manager)
DESC=("dotfiles clone + stow" "Nix package manager" "home-manager generation")
# Ask before each step that is actually going to run. Skipped steps are not
# worth a prompt. Non-interactive runs proceed without asking, so scripted
# use is unaffected.

total=${#STEPS[@]}
ran=0
skipped=0

printf '\n  Mshnwq OS first-time setup -- %d steps\n\n' "$total"

for i in "${!STEPS[@]}"; do
  step="${STEPS[$i]}"
  n=$((i + 1))
  marker="$STATE/done-$step"

  if [ "$FORCE" -eq 0 ] && { [ -e "$marker" ] || detect "$step"; }; then
    printf '  [%d/%d] %-22s already done, skipping\n' "$n" "$total" "$step"
    touch "$marker"
    skipped=$((skipped + 1))
    continue
  fi

  printf '  [%d/%d] %-22s %s\n' "$n" "$total" "$step" "${DESC[$i]}"

  # Ask before each step that will actually run.
  if [ -t 0 ] && [ -t 1 ]; then
    printf '        Run this step? [Y/n/q]: '
    read -r _reply
    case "$_reply" in
      n | N | no)
        printf '        skipped by request\n\n'
        skipped=$((skipped + 1))
        continue
        ;;
      q | Q | quit)
        printf '\n  Stopped. Run "ujust setup" again to resume.\n\n'
        exit 0
        ;;
    esac
  fi

  printf '        running...\n'

  if ujust "$step"; then
    touch "$marker"
    ran=$((ran + 1))
    printf '        OK\n\n'
  else
    rc=$?
    printf '\n  FAILED at step %d/%d: %s (exit %d)\n' "$n" "$total" "$step" "$rc"
    printf '  Fix the cause, then run "ujust setup" again -- completed steps are skipped.\n\n'
    exit "$rc"
  fi
done

printf '\n  Setup complete: %d run, %d already done.\n' "$ran" "$skipped"
printf '  Log out and pick the Hyprland session at the greeter.\n\n'
