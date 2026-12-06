# Usage

Practical command reference for building, verifying and testing this image.
Architecture and rationale live in `README.md`; session history in `MEMORY.md`.

---

## Setup

```bash
cp .env.example .env      # S3 credentials; only needed for the devenv shell
devenv shell              # installs the git hooks on first entry
```

Building the image itself needs nothing but `podman` — the devenv shell is only
for working *on* this repo.

---

## The four verification tiers

Run them in order; stop paying as soon as one fails.

| Tier | Command | Cost | Catches |
| --- | --- | --- | --- |
| 1 | `preflight` | instant, offline | bad shell, broken sudoers/just/flatpak lists, layout drift, invalid workflow YAML |
| 1b | `preflight --packages` | ~50 KB | a package with no binary of that name in the target Fedora release |
| 2 | `test-packages` | ~100 MB | dependency conflicts, unsatisfiable requires |
| 3 | `build-os` | ~5 GB first run | everything else: `system_files`, systemd units, `bootc container lint` |
| 4 | `build-vm` | ~15 GB disk | whether it actually **boots** |

```bash
preflight                              # always
OS_FEDORA_RELEASE=44 preflight --packages
OS_FEDORA_RELEASE=44 test-packages
build-os
build-vm
```

**Tier 1b is advisory, not authoritative.** It resolves binary package *names*
only, so a legitimate virtual provide looks missing (`python3-tools` is really
provided by `python3-idle`). When it warns, confirm with `test-packages`, which
resolves the real dnf transaction.

`preflight` also runs automatically on every commit, and CI runs the *same*
`tools/preflight.sh`, so local and CI cannot drift.

---

## Building the image

```bash
build-os                               # uses the Containerfile's own defaults
OS_SOURCE_SUFFIX="" build-os           # AMD/Intel base
OS_SOURCE_SUFFIX=-nvidia build-os      # what CI builds on main
OS_IMAGE_TAG=mshnwq-os:test build-os
build-os --no-cache                    # extra args pass through to podman
```

| Variable | Default |
| --- | --- |
| `OS_SOURCE_IMAGE` | Containerfile default: `fedora-bootc` |
| `OS_SOURCE_SUFFIX` | Containerfile default |
| `OS_SOURCE_TAG` | Containerfile default |
| `OS_IMAGE_TAG` | `mshnwq-os:local` |

Unset variables are **not** passed as `--build-arg`, so the Containerfile's own
`ARG` defaults win. That is what lets a variant branch build its own base.

Raw podman equivalent:

```bash
podman build -t mshnwq-os .
podman build --build-arg SOURCE_SUFFIX=-nvidia -t mshnwq-os:nvidia .
```

---

## Booting it in a VM

```bash
build-vm                 # qcow2 — boots directly (what you usually want)
build-vm --run           # ...and launch it via virt-install
build-vm --type iso      # Anaconda installer ISO
```

Prefer **qcow2** over ISO for "does it work": a qcow2 is a finished disk that
boots straight into the OS, while an ISO makes you sit through Anaconda first.
Use the ISO only to test *installation* or to write real hardware media.

Artefacts land in `output/` (gitignored).

If libvirt is not running:

```bash
sudo systemctl start virtqemud.socket virtnetworkd.socket
sudo virsh net-start default
```

View a running VM (no sudo if you are in the `libvirt` group):

```bash
virt-viewer --connect qemu:///system mshnwq-os-test
```

Tear it down:

```bash
virsh --connect qemu:///system destroy mshnwq-os-test
virsh --connect qemu:///system undefine --nvram mshnwq-os-test
rm -rf output
```

**The VM has no user account** unless `disk.toml` creates one — you will reach
the greeter (tuigreet) and be unable to log
in. Add, in a local-only copy:

```toml
[[customizations.user]]
name = "mshnwq"
password = "<throwaway>"
groups = ["wheel"]
```

Keep test credentials out of the committed `disk.toml`.

---

## Git hooks

| Hook | Stage | Runs when |
| --- | --- | --- |
| `preflight` | `pre-commit` | `Containerfile`, `build_files/`, `system_files/`, `tools/`, workflows changed |
| `build-os` | `pre-push` | opted in **and** image-relevant files changed |

The image build is **opt-in per push**, because it pulls a multi-GB base and
hooks run under [prek](https://github.com/j178/prek), which buffers output — an
always-on build makes `git push` look like it has hung.

```bash
git push                        # default: no build, fast
OS_BUILD_HOOK=1 git push        # build first, push only if it succeeds
OS_SKIP_BUILD_HOOK=1 git push   # force-skip even when opted in
SKIP=build-os git push          # skip via prek's own mechanism
git push --no-verify            # skip every hook
```

---

## Day-two operations

```bash
bootc status                 # current image, digest, staged deployment
sudo bootc upgrade --check   # metadata only; free space is irrelevant to it
sudo bootc upgrade           # stage for next boot
sudo bootc rollback          # boot the previous deployment
ujust                        # list post-install recipes
```

A `bootc upgrade` that dies mid-transfer **keeps its progress** — just run it
again and it resumes from the layers already fetched.

---

## Housekeeping

Rootless and root podman are separate stores; clean both if needed.

```bash
podman system prune -a                 # rootless
sudo podman system prune -a            # root (where build-vm works)
buildah rm --all                       # killed builds leak working containers
                                       # holding GBs that prune will NOT collect
rm -rf /var/tmp/container_images_storage*   # orphaned pull staging
```

Never use `podman system reset` casually — it destroys **volumes** too.
