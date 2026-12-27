# https://devenv.sh/basics/
{
  pkgs,
  lib,
  inputs,
  ...
}:
let
  # The local equivalent of the CI build. Uses the *system* podman on PATH
  # (not a nixpkgs one) so it shares the host's rootless storage and config.
  #
  # Every knob is an env var so the hook, CI and a manual run stay the same
  # command:
  #   build-os                                # the Containerfile's own base
  #   OS_SOURCE_SUFFIX=-nvidia build-os       # what CI builds on main
  #   build-os --no-cache                     # extra args pass through
  #
  # OS_SOURCE_* are only forwarded when actually set, so a variant branch
  # (minimal-image -> base-main) builds its own base. Hardcoding defaults here
  # silently overrode the Containerfile and built the wrong image.
  osBuild = pkgs.writeShellScript "build-os" ''
    set -euo pipefail
    cd "''${DEVENV_ROOT:-$PWD}"

    : "''${OS_IMAGE_TAG:=mshnwq-os:local}"

    if ! command -v podman >/dev/null; then
      echo "build-os: podman not found on PATH" >&2
      exit 127
    fi

    build_args=()
    [[ -n ''${OS_SOURCE_IMAGE-}  ]] && build_args+=(--build-arg "SOURCE_IMAGE=$OS_SOURCE_IMAGE")
    [[ -n ''${OS_SOURCE_SUFFIX-} ]] && build_args+=(--build-arg "SOURCE_SUFFIX=$OS_SOURCE_SUFFIX")
    [[ -n ''${OS_SOURCE_TAG-}    ]] && build_args+=(--build-arg "SOURCE_TAG=$OS_SOURCE_TAG")

    echo "==> building $OS_IMAGE_TAG from ''${OS_SOURCE_IMAGE-<Containerfile default>}''${OS_SOURCE_SUFFIX-}''${OS_SOURCE_TAG:+:$OS_SOURCE_TAG}"
    exec podman build "''${build_args[@]+"''${build_args[@]}"}" \
      -t "$OS_IMAGE_TAG" \
      "$@" .
  '';

  # Hook wrapper. The build is OPT-IN: a full podman build pulls a multi-GB
  # base and takes minutes, and prek captures hook output, so leaving it on by
  # default makes `git push` look like it has hung. Opt in per push with
  # OS_BUILD_HOOK=1, or flip the default here if you want it always on.
  osBuildHook = pkgs.writeShellScript "build-os-hook" ''
    set -euo pipefail
    if [ "''${OS_BUILD_HOOK:-0}" != "1" ]; then
      echo "build-os hook skipped (set OS_BUILD_HOOK=1 to build the image on push)"
      exit 0
    fi
    if [ "''${OS_SKIP_BUILD_HOOK:-0}" = "1" ]; then
      echo "OS_SKIP_BUILD_HOOK=1 -> skipping local image build"
      exit 0
    fi
    exec ${osBuild}
  '';

  osLint = pkgs.writeShellScript "lint-os" ''
    set -euo pipefail
    cd "''${DEVENV_ROOT:-$PWD}"
    exec ${pkgs.shellcheck}/bin/shellcheck -x build_files/*.sh tools/*.sh
  '';

  # Tier 1: everything CI checks, minus the image build. Offline and instant.
  # SHELLCHECK is pinned here so the hook works even outside the devenv shell.
  osPreflight = pkgs.writeShellScript "preflight" ''
    set -euo pipefail
    cd "''${DEVENV_ROOT:-$PWD}"
    export SHELLCHECK="${pkgs.shellcheck}/bin/shellcheck"
    exec ./tools/preflight.sh "$@"
  '';

  # Tier 2: resolve the dnf transaction in a plain Fedora container (~100 MB)
  # instead of pulling the ~5.7 GB bazzite base.
  osTestPackages = pkgs.writeShellScript "test-packages" ''
    set -euo pipefail
    cd "''${DEVENV_ROOT:-$PWD}"
    exec ./tools/test-packages.sh "$@"
  '';

  # Tier 4: bootc-image-builder -> a bootable qcow2 or an installer ISO.
  osBuildVm = pkgs.writeShellScript "build-vm" ''
    set -euo pipefail
    cd "''${DEVENV_ROOT:-$PWD}"
    exec ./tools/build-vm.sh "$@"
  '';
  # The chain: cheap checks, then a real build, then boot it in a VM.
  osTryIt = pkgs.writeShellScript "try-os" ''
    set -euo pipefail
    cd "''${DEVENV_ROOT:-$PWD}"
    exec ./tools/try-it.sh "$@"
  '';
in
{
  # https://devenv.sh/reference/options/#dotenvenable
  dotenv.enable = true;
  dotenv.disableHint = true;
  enterShell = ''
    source .init-s3-wrapped
    echo "Mshnwq OS env"
  '';
  scripts.s3 = {
    exec = ''
      stu --endpoint-url $S3_URL "$@"
    '';
  };
  scripts.build-os.exec = ''exec ${osBuild} "$@"'';
  scripts.lint-os.exec = "exec ${osLint}";
  scripts.preflight.exec = ''exec ${osPreflight} "$@"'';
  scripts.test-packages.exec = ''exec ${osTestPackages} "$@"'';
  scripts.build-vm.exec = ''exec ${osBuildVm} "$@"'';
  # Boot the qcow2 from build-vm; fetches its own qemu, no libvirt needed.
  scripts.run-vm.exec = ''exec "$DEVENV_ROOT/tools/run-vm.sh" "$@"'';
  scripts.try-os.exec = ''exec ${osTryIt} "$@"'';

  # BOTH HOOKS ARE OPT-IN. `enable = false` is deliberate, not drift: commits
  # and pushes stay fast, and the checks are run on purpose instead of on
  # every commit.
  #
  # Run them yourself -- same scripts, same arguments CI uses:
  #   preflight                       # instant, offline; what CI's lint job runs
  #   build-os                        # the real podman build
  #   try-os                          # preflight, then build and boot a VM
  #
  # Turn either back on by flipping its `enable` to true below, then reloading
  # the devenv shell so prek rewrites .git/hooks.
  #
  # TRAP, hit while turning these off. devenv GENERATES .pre-commit-config.yaml
  # from this attrset, and with every hook disabled it stops generating the file
  # at all -- while prek's shims stay in .git/hooks. git then refuses to commit:
  #
  #   error: config file not found: .../.pre-commit-config.yaml
  #
  # Disabling the hooks here is therefore only half the job; the shims have to
  # go too, or every commit fails:
  #
  #   prek uninstall                        # removes the pre-commit shim
  #   prek uninstall --hook-type pre-push   # and the pre-push one
  #
  # Re-entering the devenv shell reinstalls them once a hook is enabled again.
  #
  # WORTH KNOWING BEFORE YOU LEAVE THEM OFF. The build-os hook has already
  # earned its keep once: a one-line package removal in 44-strip-base.sh
  # cascaded into 119 packages, taking gtk3, Xwayland and mesa-dri-drivers with
  # it, and the hook's build is what failed instead of the desktop. With the
  # hooks off, that class of mistake reaches CI -- which catches it too, but
  # after a push rather than before one.
  #
  # Once enabled, the overrides are, narrowest first:
  #   OS_BUILD_HOOK=1 git push        # opt in: build the image before pushing
  #   SKIP=build-os git push          # skip via prek's own mechanism
  #   git push --no-verify            # skip every hook
  git-hooks.hooks = {
    preflight = {
      enable = false;
      name = "preflight (layout, shell, config)";
      entry = "${osPreflight}";
      # Offline and instant, so it covers everything that lands in the image.
      files = "^(Containerfile|build_files/|system_files/|tools/|\\.github/workflows/)";
      pass_filenames = false;
      stages = [ "pre-commit" ];
    };
    build-os = {
      enable = false;
      name = "podman build (bootc image)";
      entry = "${osBuildHook}";
      pass_filenames = false;
      # Only rebuild when something that lands in the image changed -- a
      # README-only push shouldn't cost a multi-minute build.
      files = "^(Containerfile|build_files/|system_files/)";
      stages = [ "pre-push" ];
      # Stream podman's output; without this prek buffers it and a long build
      # is indistinguishable from a hang.
      verbose = true;
    };
  };

  cachix.pull = [ "mshnwq" ]; # the tools from devenv-init, built by its CI

  # Writes .mcp.json and .claude/settings.json (read-only links, both ignored by git);
  # your own settings go in .claude/settings.local.json. No tokens here.
  claude.code = {
    enable = true;
    mcpServers.nixos = {
      # Passes requests to one server for the Claudes of all repos. Options: -h
      type = "stdio";
      command =
        lib.getExe
          inputs.devenv-init.packages.${pkgs.stdenv.hostPlatform.system}.dev-mcp-nixos;
    };
    # devenv options and packages; hosted by devenv, because the local `devenv mcp` takes 3 GB
    mcpServers.devenv = {
      type = "http";
      url = "https://mcp.devenv.sh";
    };
    # devenv's default: `prek run` after every edit of Claude's. The hooks above are opt-in.
    hooks.git-hooks-run.enable = lib.mkForce false;
  };

  packages = with pkgs; [
    inputs.devenv-init.packages.${system}.default
    minio-client
    rainfrog
    shellcheck
    stu
  ];
}
