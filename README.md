# adblock-pi

A minimal, headless [Pi-hole][pihole] alternative for [Raspberry Pi 3][pi].
[Blocky][blocky] filters DNS requests; [Quad9][quad9] provides malware-blocking
DNS over TLS.

Tested on Raspberry Pi 3. Raspberry Pi 4 is expected to work but is untested;
Raspberry Pi 5 is known not to work.

## How to use

Download the `.img.xz` image from the [latest release][releases] and flash it
with [balenaEtcher][etcher]. Connect Ethernet and power on the Pi. Find its
address in your router's DHCP leases, reserve it, then configure your network
to use it for DNS. The hostname is `adblock`.

## Releases

Releases build a fresh image each Sunday at 05:00 UTC or can be started
manually from `main`. Each immutable release includes the image, SBOM, source
and notice archives, license inventory, checksums and attestations. The version
format is `YYYY.MM.DD.N`, using the UTC date and a sequence starting at zero.
Published image SBOMs are submitted to GitHub's dependency graph for alerts in
supported ecosystems.

## Operation

> [!NOTE]
> Most users only need to configure their router to use this Pi for DNS. The
> appliance runs headless and handles routine OS upgrades and reboots
> automatically.

The root filesystem expands on first boot. Ethernet uses IPv4 DHCP; Wi-Fi and
Bluetooth are disabled. Only DNS and ping from private IPv4 networks are
accepted. There is no SSH or web interface.

Blocky applies [StevenBlack's hosts][stevenblack] and [HaGeZi Pro][hagezi].
Queries go to Quad9 over DNS over TLS. Filtering may be unavailable on first
boot while blocklists download. [NTP pool][ntp] lookups use plaintext DNS to
recover an incorrect clock.

[Unattended upgrades][unattended] install updates from configured [APT][apt]
repositories. Package lists refresh between 01:00 and 01:15 UTC; upgrades run
at 02:00, with a reboot at 03:00 if needed. Existing configuration files are
kept during upgrades. Blocky is pinned to the image: change its version in the
source and rebuild, or edit its configuration on the SD card offline.

## Build

> [!WARNING]
> Building requires a Linux host and root access. If you do not want to develop
> or modify the image, skip this section, download the [latest release][releases]
> and follow [How to use](#how-to-use).

### Build paths

Local builds, pull-request checks, main pushes and releases use the same image
builder. Only the release workflow publishes a downloadable GitHub release.

| Path | Trigger | Work |
| --- | --- | --- |
| Local | `build.sh` | Build an image; tests and evidence are separate commands below. |
| Pull request | PR update | Image and release tests; SBOM, source/notices, license and dependency checks. |
| Main | Push to `main` | Build and test; attest artifacts; submit the main dependency snapshot. |
| Manual recovery | Dispatch `image-build.yml` on `main` | Rebuild and refresh snapshot; no release. |
| Release | Sunday 05:00 UTC / manual on `main` | Test, build, publish image/evidence, submit release SBOM. |

```mermaid
flowchart TD
  local["Local build.sh"] --> local_image["Timestamped image and checksum"]
  pr["Pull request"] --> image_build
  main["Push to main"] --> image_build
  recovery["Manual recovery on main"] --> image_build
  release["Weekly or manual release"] --> release_tests["Release tests"]
  release_tests --> image_build
  image_build["Shared image-build workflow"] --> image["Build and test image"]
  image --> evidence["Collect sources and notices<br/>Generate SPDX SBOM<br/>Check license policy"]
  evidence --> attest["Attest image and SBOM"]
  evidence --> trigger{"Trigger"}
  trigger -->|"Same-repository PR"| pr_snapshot["Submit PR dependency snapshot"]
  pr_snapshot --> review["Compare snapshots<br/>Review security and licenses"]
  trigger -->|"Push or manual dispatch on main"| main_snapshot["Submit main dependency snapshot"]
```

Same-repository PRs submit a head snapshot and wait for GitHub's base/head
comparison before dependency review. Missing snapshots fail CI; the base image
is not rebuilt to repair them.

```mermaid
flowchart TD
  weekly["Sunday 05:00 UTC"] --> tests["Release tests"]
  manual["Manual dispatch on main"] --> tests
  tests --> build["Call shared image-build workflow"]
  build --> policy["Recheck reviewed license evidence"]
  policy --> publish["Publish immutable image and evidence"]
  publish --> dependencies["Submit published release SBOM"]
```

After a same-repository PR merges, `merged-image-dependencies.yml` submits the
already-built SBOM for the merge commit; it does not rebuild the image.

Build on [Linux][linux] with root access, network access, several gigabytes of
free disk space, loop devices, and permission to mount filesystems and create a
network namespace. The host also needs `curl`, `xz`, `nft`, and standard GNU and
util-linux tools.

On [Debian 13][debian], install the host tools with:

```sh
sudo apt-get update
sudo apt-get install -y bash coreutils curl findutils grep gzip mount nftables python3 sed tar util-linux xz-utils
```

On a non-ARM64 host, install [QEMU][qemu] user-mode emulation and register
`qemu-aarch64` with binfmt_misc. For Debian 13:

```sh
sudo apt-get install -y qemu-user-binfmt
cat /proc/sys/fs/binfmt_misc/qemu-aarch64
```

The registration must be enabled and include `F` in its flags, so the
interpreter remains available inside the image's chroot. Registration names
and setup vary by distribution.

Run the build with an existing output directory:

```sh
sudo bash build.sh /path/to/existing-output-directory
```

The build downloads [Raspberry Pi OS Lite][raspios] and Blocky, verifies their
checksums, and produces a timestamped `.img.xz` and checksum. Existing images
are not overwritten; concurrent builds are prevented.

To inspect a finished image without modifying it:

```sh
sudo bash tests/test-image.sh /path/to/image.img.xz
```

To inventory the installed packages and Blocky's embedded Go modules, install
[Syft][syft] and generate an SPDX SBOM:

```sh
sudo bash generate-sbom.sh /path/to/image.img.xz /path/to/syft
```

The SBOM is written beside the image as `.img.xz.spdx.json`. It describes the
image at build time; unattended upgrades can change installed packages later.
CI builds also produce signed build-provenance and SBOM attestations. Verify
the image with [GitHub CLI][gh]:

```sh
gh attestation verify /path/to/image.img.xz --repo Rotonen/adblock-pi
gh attestation verify /path/to/image.img.xz --repo Rotonen/adblock-pi \
  --predicate-type https://spdx.dev/Document/v2.3
```

To collect corresponding source and notices, use a clean checkout of the same
commit that built the image. Install [Go][go], `git`, and `jq`, then run:

```sh
sudo bash generate-sources.sh /path/to/image.img.xz /path/to/go
```

This writes source and notice archives and a license inventory beside the
image. It needs network access and substantial temporary disk space. These
artifacts support, but do not establish, license compliance; see
[Licenses and source](#licenses-and-source).

### macOS

A [Podman][podman] machine provides a Linux VM. Create one with
`podman machine init` if needed, start it with `podman machine start`, and enter
it with `podman machine ssh`. Check the Linux prerequisites above inside the
VM; the project and output directories must be shared into it.

For example, inside the VM, replace the path with your shared project directory:

```sh
cd "/Users/YOUR_USER/path/to/adblock-pi"
sudo bash build.sh .
```

## Development

Run the [rumdl][rumdl], [ShellCheck][shellcheck], [yamllint][yamllint] and
[EditorConfig Checker][ec] checks with [uv][uv], and validate Renovate with npm:

```sh
uv run --locked rumdl check .
uv run --locked shellcheck -x build.sh publish-release.sh generate-sbom.sh generate-sources.sh \
  tests/test-image.sh tests/test-publish-release.sh
uv run --locked yamllint .yamllint .pre-commit-config.yaml .github rootfs
uv run --locked ec .
npm ci
npm run renovate:validate
```

On Linux, also run the release checks:

```sh
python3 tests/test-license-policy.py
bash tests/test-publish-release.sh
```

After initializing Git, install the [pre-commit][pre-commit] hook with
`uv run --locked pre-commit install`.

## Licenses and source

The image redistributes software from Debian and other upstream projects.
Their licenses determine whether and under what conditions we can ship it,
including any requirements to provide source or notices. Reviewing those
terms helps us avoid releasing components we cannot redistribute and gives
image users the materials they need to understand and meet those terms.

Each release includes an SBOM, corresponding source where available, and
notices. The source archive contains source packages for the installed Debian
packages, Blocky, its Go modules, the Go toolchain, and this project.

The component set in the current release has been reviewed for redistribution
in this Raspberry Pi image; no unmet license condition is currently known.
Many Go module license fields are `NOASSERTION` in the SBOM, so we review
those entries against the included source and notices. The image also includes
precompiled Raspberry Pi boot and GPU firmware. Its
[upstream license][rpi-firmware-license] permits binary redistribution only
for use with Raspberry Pi devices; the release notice archive includes its
copyright and license terms.

Before publication, CI compares the collected notices, package versions, and
the SPDX component and license snapshot with the reviewed policy. A new
component, version, or license declaration blocks publication until reviewed
and approved. The reviewed status applies to this release's pinned component
set; it does not automatically clear future changes.

## License

This repository's original content is available for private, non-commercial
use at your own risk; see [LICENSE](LICENSE). Issues are welcome; contributions
are not accepted.

[pihole]: https://pi-hole.net/
[pi]: https://www.raspberrypi.com/documentation/computers/raspberry-pi.html
[blocky]: https://0xerr0r.github.io/blocky/
[quad9]: https://quad9.net/
[etcher]: https://etcher.balena.io/
[releases]: https://github.com/Rotonen/adblock-pi/releases/latest
[linux]: https://www.kernel.org/
[debian]: https://www.debian.org/
[qemu]: https://www.qemu.org/
[podman]: https://podman.io/
[raspios]: https://www.raspberrypi.com/software/operating-systems/
[ntp]: https://www.ntppool.org/
[apt]: https://wiki.debian.org/Apt
[unattended]: https://wiki.debian.org/UnattendedUpgrades
[stevenblack]: https://github.com/StevenBlack/hosts
[hagezi]: https://github.com/hagezi/dns-blocklists
[uv]: https://docs.astral.sh/uv/
[rumdl]: https://github.com/rvben/rumdl
[shellcheck]: https://www.shellcheck.net/
[yamllint]: https://yamllint.readthedocs.io/
[ec]: https://github.com/editorconfig-checker/editorconfig-checker
[pre-commit]: https://pre-commit.com/
[syft]: https://github.com/anchore/syft
[go]: https://go.dev/
[gh]: https://cli.github.com/
[rpi-firmware-license]: https://github.com/raspberrypi/firmware/blob/master/boot/LICENCE.broadcom
