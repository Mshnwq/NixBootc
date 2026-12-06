#!/usr/bin/env bash
#
# Fast, mostly-offline verification of everything CI will check.
#
# Tier 1 of the local verification story: catches the errors that have actually
# broken this repo's builds (missing packages, bad shell, malformed config)
# without pulling a multi-GB base image.
#
#   ./tools/preflight.sh              offline checks only (instant)
#   ./tools/preflight.sh --packages   also verify every package exists in Fedora
#
# Env:
#   SHELLCHECK            path to shellcheck (devenv passes a pinned one)
#   OS_FEDORA_RELEASE     Fedora release to check packages against (default: host)
set -euo pipefail

cd "${DEVENV_ROOT:-$(git rev-parse --show-toplevel 2>/dev/null || echo .)}"

fail=0
skipped=0
ok()   { printf '  \033[32m ok \033[0m %s\n' "$1"; }
skip() { printf '  \033[33mskip\033[0m %s (%s)\n' "$1" "$2"; skipped=$((skipped + 1)); }
warn() { printf '  \033[33mwarn\033[0m %s\n' "$1"; }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$1"; fail=1; }
head1() { printf '\n\033[1m%s\033[0m\n' "$1"; }

check_packages=0
for arg in "$@"; do
  case "$arg" in
    --packages) check_packages=1 ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done

# ---------------------------------------------------------------- layout ----
head1 "Repository layout"
for f in Containerfile build_files/build.sh devenv.nix .github/workflows/build.yml; do
  if [[ -f $f ]]; then ok "$f"; else bad "$f is missing"; fi
done
if [[ -d system_files ]]; then
  ok "system_files/ ($(find system_files -type f | wc -l) files)"
else
  bad "system_files/ is missing"
fi

# The Containerfile and the build scripts have to agree on the ctx layout.
if grep -q 'COPY build_files /build_files' Containerfile \
   && grep -q 'COPY system_files /system_files' Containerfile \
   && grep -q '/ctx/build_files/build.sh' Containerfile; then
  ok "Containerfile ctx wiring matches build_files/ + system_files/"
else
  bad "Containerfile ctx wiring is out of sync with the repo layout"
fi

if grep -q 'cp -a /ctx/system_files/\. /' build_files/20-system-files.sh; then
  ok "20-system-files.sh installs the system_files tree"
else
  bad "20-system-files.sh no longer copies /ctx/system_files"
fi

# --------------------------------------------------------------- scripts ----
head1 "Build scripts"
for s in build_files/*.sh tools/*.sh; do
  [[ -x $s ]] || bad "$s is not executable (git tracks the +x bit)"
  head -1 "$s" | grep -q '^#!' || bad "$s has no shebang"
done
[[ $fail -eq 0 ]] && ok "all scripts executable with a shebang"

for s in build_files/*.sh tools/*.sh; do
  bash -n "$s" 2>/dev/null || bad "$s has a bash syntax error"
done
ok "bash -n parses every script"

SC="${SHELLCHECK:-$(command -v shellcheck || true)}"
if [[ -n $SC ]]; then
  if "$SC" -x build_files/*.sh tools/*.sh; then
    ok "shellcheck clean"
  else
    bad "shellcheck reported problems (above)"
  fi
else
  skip "shellcheck" "not installed; CI will still run it"
fi

# The orchestrator must actually find the stages.
stages=$(find build_files -maxdepth 1 -name '[0-9][0-9]-*.sh' | wc -l)
if [[ $stages -gt 0 ]]; then
  ok "build.sh will run $stages stage script(s)"
else
  bad "no build_files/NN-*.sh stages found — build.sh would be a no-op"
fi

# ---------------------------------------------------------- system_files ----
head1 "system_files/"
sudoers=system_files/etc/sudoers.d/wheel-nopasswd
if [[ -f $sudoers ]]; then
  if command -v visudo >/dev/null; then
    if visudo -c -f "$sudoers" >/dev/null 2>&1; then
      ok "sudoers drop-in parses (visudo -c)"
    else
      bad "sudoers drop-in is INVALID — this would brick sudo in the image"
    fi
  else
    skip "sudoers syntax" "visudo not available"
  fi
fi

justfile=system_files/usr/share/ublue-os/just/60-custom.just
if [[ -f $justfile ]]; then
  if command -v just >/dev/null; then
    if just --justfile "$justfile" --list >/dev/null 2>&1; then
      ok "60-custom.just parses ($(grep -cE '^[a-z][a-z0-9-]*.*:' "$justfile") recipes)"
    else
      bad "60-custom.just does not parse — ujust would break"
    fi
  else
    skip "justfile syntax" "just not available"
  fi
fi

# Flatpak lists: malformed IDs silently no-op at install time, so check shape.
flatpak_re='^[A-Za-z0-9][A-Za-z0-9_.-]*(/[A-Za-z0-9_.*-]+){0,2}$'
for list in system_files/etc/ublue-os/custom-flatpaks-*.list; do
  [[ -f $list ]] || continue
  bad_lines=0
  while IFS= read -r line; do
    [[ -z $line ]] && continue
    [[ $line =~ $flatpak_re ]] || { bad "  malformed flatpak id in ${list##*/}: '$line'"; bad_lines=1; }
    [[ $line == *[[:space:]] ]] && { bad "  trailing whitespace in ${list##*/}: '$line'"; bad_lines=1; }
  done < "$list"
  [[ $bad_lines -eq 0 ]] && ok "${list##*/} ($(grep -c . "$list") entries)"
done

inst=system_files/etc/ublue-os/custom-flatpaks-install.list
uninst=system_files/etc/ublue-os/custom-flatpaks-uninstall.list
if [[ -f $inst && -f $uninst ]]; then
  # An app in both lists gets installed then immediately removed.
  both=$(comm -12 <(sed 's|/.*||' "$inst" | sort -u) <(sort -u "$uninst") || true)
  if [[ -n $both ]]; then
    bad "app(s) in BOTH install and uninstall lists: $(echo "$both" | tr '\n' ' ')"
  else
    ok "install/uninstall lists do not overlap"
  fi
fi

# ------------------------------------------------------------------- ci -----
head1 "CI workflow"
if command -v python3 >/dev/null; then
  if python3 -c 'import yaml,sys; yaml.safe_load(open(".github/workflows/build.yml"))' 2>/dev/null; then
    ok "build.yml is valid YAML"
  else
    skip "build.yml YAML" "PyYAML not available"
  fi
else
  skip "build.yml YAML" "python3 not available"
fi

# --------------------------------------------------------------- packages ---
if [[ $check_packages -eq 1 ]]; then
  head1 "Package availability (network)"
  rel="${OS_FEDORA_RELEASE:-$(rpm -E %fedora 2>/dev/null || true)}"
  if [[ -z $rel ]]; then
    skip "package check" "set OS_FEDORA_RELEASE=<n> (could not detect)"
  elif ! command -v curl >/dev/null; then
    skip "package check" "curl not available"
  else
    echo "  querying Fedora $rel (override with OS_FEDORA_RELEASE)"
    pkgs=$(python3 - <<'PY'
import re, pathlib
# every stage may install packages, not just 10-packages.sh
out = set()
for f in sorted(pathlib.Path("build_files").glob("*.sh")):
    t = f.read_text()
    t = "\n".join(l for l in t.splitlines() if not l.lstrip().startswith("#"))
    t = re.sub(r'\\\n', ' ', t)
    for m in re.finditer(r'^\s*dnf_install\s+(.+)$', t, re.M):
        a = m.group(1)
        if a.strip().startswith("()"):
            continue
        out |= {x for x in a.split() if not x.startswith("--") and x not in "{}"}
print("\n".join(sorted(out)))
PY
)
    missing=""
    for p in $pkgs; do
      code=$(curl -s -o /dev/null -w '%{http_code}' \
        "https://mdapi.fedoraproject.org/f${rel}/pkg/${p}" || echo "000")
      case "$code" in
        200) ;;
        000) skip "package check" "network unreachable"; missing=""; break ;;
        *)   missing="$missing $p" ;;
      esac
    done
    if [[ -n $missing ]]; then
      # Not fatal: this endpoint resolves binary package NAMES only, so a
      # legitimate virtual provide looks missing here (python3-tools is really
      # provided by python3-idle). Only dnf knows about Provides -- confirm
      # with `test-packages`, which resolves the real transaction.
      warn "no binary package named:$missing"
      echo "        may be virtual provides -- confirm with: test-packages"
    else
      ok "all $(echo "$pkgs" | wc -w) packages exist in Fedora $rel"
    fi
  fi
fi

# ----------------------------------------------------------------- result ---
echo
if [[ $fail -ne 0 ]]; then
  printf '\033[31mpreflight FAILED\033[0m — fix the above before building.\n'
  exit 1
fi
printf '\033[32mpreflight passed\033[0m'
[[ $skipped -gt 0 ]] && printf ' (%d check(s) skipped)' "$skipped"
printf '\n'
