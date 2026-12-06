# Offer to install Nix on first interactive login.
#
# The Hyprland session comes from Nix, so a fresh install needs
# setting up before it can reach a desktop: dotfiles, Nix, then a
# home-manager generation. `ujust setup` drives that chain. Rather than
# running it automatically at boot -- a multi-GB network install nobody asked
# for -- this asks once, at the first interactive login, and does nothing
# otherwise.
#
# It offers `ujust setup`, not a single recipe: setup is resumable and skips
# whatever is already done, so it is the right entry point whether this is a
# first boot or a partially-completed machine.
#
# SAFETY: this file is sourced by every login shell, including the ones scp,
# rsync and `ssh <command>` use. Reading stdin in those would break them, so
# bail out unless the session is genuinely interactive and on a terminal.

# Non-interactive shell (scp/rsync/ssh <cmd>) -- do nothing.
case $- in
  *i*) ;;
  *) return 0 ;;
esac

# No controlling terminal -- do nothing.
[ -t 0 ] && [ -t 1 ] || return 0

# Root and system accounts are not who this is for.
[ "$(id -u)" -ge 1000 ] || return 0

# Already installed, or already running, or the installer is gone.
[ -e /nix/receipt.json ] && return 0
command -v nix >/dev/null 2>&1 && return 0
[ -x /nix/determinate-nix-installer.sh ] || return 0

# Opted out previously.
_nix_optout="${XDG_CONFIG_HOME:-$HOME/.config}/mshnwq-os/no-nix-prompt"
[ -e "$_nix_optout" ] && { unset _nix_optout; return 0; }

printf '\n  This system is not set up yet. The Hyprland session needs it.\n'
printf '  Run setup now? "ujust setup" clones the dotfiles, then asks before\n'
printf '  installing Nix and home-manager. Takes a while.\n'
printf '  [y] yes   [Enter] not now   [n] never ask again: '
read -r _nix_reply

case "$_nix_reply" in
  y | Y | yes)
    ujust setup
    ;;
  n | N | never)
    mkdir -p "$(dirname "$_nix_optout")" && touch "$_nix_optout"
    printf '  Will not ask again. Run "ujust setup" whenever you like.\n\n'
    ;;
  *)
    printf '  Skipped. Run "ujust setup" when ready.\n\n'
    ;;
esac

unset _nix_reply _nix_optout
