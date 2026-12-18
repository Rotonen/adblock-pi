# adblock-pi

A minimal, headless [Pi-hole][pihole] alternative for [Raspberry Pi 3][pi].
[Blocky][blocky] filters DNS requests; [Quad9][quad9] provides malware-blocking
DNS over TLS.

The Raspberry Pi 3 has been tested on hardware. Pi 4 and Zero 2 W may work but
are untested; the Zero 2 W needs a compatible USB Ethernet adapter. Pi 4 EEPROM
updates are not included, and Pi 5 is not supported.

## Use

Download the `.img.xz` image from the [latest release][releases] and flash it
with [balenaEtcher][etcher]. Connect Ethernet and power on the Pi. Find its
address in your router's DHCP leases, reserve it, then configure your network
to use it for DNS. The hostname is `adblock`.

## Operation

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

> [!NOTE]
> Only follow this section if you want to build or modify the image. Otherwise,
> download the [latest release][releases] and follow [Use](#use).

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
[License and source review](#license-and-source-review).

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

## Releases

Releases build a fresh image each Sunday at 05:00 UTC or can be started
manually from `main`. Each immutable release includes the image, SBOM, source
and notice archives, license inventory, checksums and attestations. The version
format is `YYYY.MM.DD.N`, using the UTC date and a sequence starting at zero.
Published image SBOMs are submitted to GitHub's dependency graph for alerts in
supported ecosystems.

## License and source review

The image redistributes third-party software and firmware. The SPDX SBOM is an
inventory, not a license determination: it does not identify most embedded Go
modules' licenses, and Raspberry Pi firmware has separate terms. A passing
build or an approved policy does not by itself establish that redistribution
requirements are met.

Each release includes the SBOM, source and notice archives, and a license
inventory. The release gate compares collected evidence with the reviewed
`license-policy.json`: installed Debian copyright files, Debian common-license
texts, notices found in Go module and toolchain archives, and recognizable
source headers. Missing or changed evidence blocks publication; version
changes alone do not. This is a change detector, not a legal review, and it
cannot detect every obligation.

Before approving a policy change, review the SBOM and source archives, check
the applicable license and redistribution terms, and verify any required
notices, corresponding source, patches, and build or installation information.
One known example is Blocky's `github.com/ThinkChaos/parcour` dependency,
licensed under AGPL-3.0. The evidence scan only recognizes selected notice
filenames and source-header patterns; inspect the actual files.

To prepare a proposed policy, download the `image-sources` artifact from a
build and create an unapproved baseline:

```sh
jq '{schema, approved: false, evidence, versions}' image.img.xz.licenses.json > license-policy.json
```

Review the evidence and source before setting `approved` to `true` in a
reviewed change. The repository license applies to original content only; it
does not replace third-party license terms.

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
