#!/usr/bin/env bash
#
# Tier 2: resolve the full dnf transaction in a plain Fedora container.
#
# Pulls ~100 MB (fedora base + repo metadata) instead of the ~5.7 GB bazzite
# base, and never downloads the packages themselves -- dnf resolves the
# transaction and then declines it. This catches what preflight cannot:
# dependency conflicts, obsoletes, and unsatisfiable requires.
#
# It does NOT prove the image builds: bazzite already ships many of these, and
# only a real build exercises system_files, systemd units and bootc lint.
#
#   ./tools/test-packages.sh
#   OS_FEDORA_RELEASE=44 ./tools/test-packages.sh
set -euo pipefail

cd "${DEVENV_ROOT:-$(git rev-parse --show-toplevel 2>/dev/null || echo .)}"

REL="${OS_FEDORA_RELEASE:-$(rpm -E %fedora 2>/dev/null || echo "")}"
IMG="${OS_FEDORA_IMAGE:-registry.fedoraproject.org/fedora:${REL}}"

if [[ -z $REL ]]; then
  echo "Could not detect a Fedora release; set OS_FEDORA_RELEASE=<n>." >&2
  exit 2
fi
if ! command -v podman >/dev/null; then
  echo "podman not found on PATH" >&2
  exit 127
fi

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
print(" ".join(sorted(out)))
PY
)

echo "==> resolving $(echo "$pkgs" | wc -w) packages against Fedora $REL ($IMG)"
echo "    (metadata only -- no packages are downloaded)"
echo

# --assumeno makes dnf build the full transaction, print it, then refuse.
# A resolution error exits non-zero; a clean "Operation aborted" is success.
# $pkgs must word-split into separate arguments -- that is the point.
# shellcheck disable=SC2086
if podman run --rm "$IMG" \
     dnf5 install --assumeno --setopt=install_weak_deps=False $pkgs 2>&1 \
   | tee /tmp/os-pkg-resolve.$$ \
   | tail -25; then
  :
fi
rc=${PIPESTATUS[0]}
out=$(cat "/tmp/os-pkg-resolve.$$"); rm -f "/tmp/os-pkg-resolve.$$"

echo
if grep -qiE 'no match for argument|nothing provides|cannot install|conflict' <<<"$out"; then
  echo "RESULT: FAILED -- unresolvable packages (see above)."
  exit 1
fi
if [[ $rc -eq 0 ]] || grep -qi 'operation aborted' <<<"$out"; then
  echo "RESULT: all packages resolve cleanly on Fedora $REL."
  exit 0
fi
echo "RESULT: dnf exited $rc without a recognised resolution error -- review above."
exit "$rc"
