# adblock-pi

A minimal, headless alternative to [Pi-hole][pihole] for [Raspberry Pi 3][pi].
It uses [Blocky][blocky] to filter ads and [Quad9][quad9] for malware-blocking
DNS over TLS. Blocky serves DNS on the DHCP-assigned address, avoiding the fixed
listener configuration used by some [systemd-resolved][resolved] and
[hblock][hblock] setups.

[Pi 4 and Zero 2 W][pi] may also work, but are untested. Ethernet is required;
the Zero 2 W needs a compatible USB Ethernet adapter. Pi 4 EEPROM updates are
not included, and Pi 5 is not supported.

## Use

Flash the `.img.xz` image with [balenaEtcher][etcher], connect Ethernet, and
power on the Pi. Find its DHCP address on your router, reserve it, and configure
your network to use it for DNS. The hostname is `adblock`.

Only DNS and ping from private IPv4 networks are accepted. There is no SSH or
web interface.

## Build

Build on [Linux][linux] with root access, network access, several gigabytes of
free disk space, loop devices, and permission to mount filesystems and create a
network namespace. The host needs `curl`, `xz`, `nft`, and standard GNU and
util-linux tools, including `flock`, `losetup`, `unshare` and `fstrim`.

On [Debian 13][debian], install the host tools with:

```sh
sudo apt-get update
sudo apt-get install -y bash coreutils curl findutils grep gzip mount nftables sed tar util-linux xz-utils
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

The script downloads [Raspberry Pi OS Lite][raspios] and Blocky, verifies
their checksums, and produces a timestamped `.img.xz` and checksum. Existing
images are not overwritten. Builds use `/var/tmp/adblock-pi`; a second build
exits if one is already running.

To inspect a finished image without modifying it:

```sh
sudo bash tests/test-image.sh /path/to/image.img.xz
```

To inventory the installed packages and Blocky's embedded Go modules, install
[Syft][syft] and generate an SPDX SBOM from the finished image:

```sh
sudo bash generate-sbom.sh /path/to/image.img.xz /path/to/syft
```

The SBOM is written beside the image as `.img.xz.spdx.json`. Pull request image
builds also upload the SBOM and image checksum as the `image-sbom` Actions
artifact. The inventory describes the image at build time; unattended upgrades
can change installed packages afterward.

Pull request builds from this repository and release builds also publish signed
build-provenance and SBOM attestations. Pull request artifacts are kept for seven
days. Fork pull requests still build, but do not receive write permissions for
attestations. Verify an attested image with [GitHub CLI][gh]:

```sh
gh attestation verify /path/to/image.img.xz --repo Rotonen/adblock-pi
gh attestation verify /path/to/image.img.xz --repo Rotonen/adblock-pi \
  --predicate-type https://spdx.dev/Document/v2.3
```

To restrict verification to a particular PR, add
`--source-ref refs/pull/PR_NUMBER/merge`; for a release build, use
`--source-ref refs/heads/main`.

To collect the image's exact APT source packages, Blocky and its Go modules,
Go's source, project source and installed package notices, use a clean checkout
of the same commit that built the image. Install [Go][go], `git`, and `jq` on
the Linux host, then run:

```sh
sudo bash generate-sources.sh /path/to/image.img.xz /path/to/go
```

This writes `.img.xz.sources.tar.xz` beside the image and fails if a required
source version cannot be retrieved or a recorded Go module checksum differs.
It needs network access and substantial temporary disk space. The archive is
an input to the compliance review below, not a guarantee of compliance. Pull
request builds upload it as the `image-sources` Actions artifact for seven days.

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

## Operation

The root filesystem expands on first boot. Wired Ethernet uses IPv4 DHCP;
Wi-Fi and Bluetooth are disabled.

Blocky applies [StevenBlack's hosts][stevenblack] and [HaGeZi Pro][hagezi] to
all clients. Together they provide broad ad and tracker coverage, including
device trackers, with a balance between filtering and breakage. They are not
equivalent to hblock's default list.

Other requests go to Quad9 over DNS over TLS. Blocky answers while lists download
and caches them on disk; filtering may be unavailable on first boot until the
lists load. [NTP pool][ntp] lookups use plaintext DNS so time can recover when
the clock is wrong.

[Unattended upgrades][unattended] cover all configured [APT][apt] repositories
and remove unused dependencies. Package lists are scheduled to refresh between
01:00 and 01:15 UTC, upgrades at 02:00, and a reboot at 03:00 if required.
Existing configuration files are kept during package upgrades.

Blocky is pinned to the version in `versions.txt`; APT does not upgrade it. To
change its version or configuration, update the source and rebuild, or edit
the SD card offline. There is no remote administration interface.

The build has been verified offline; real-hardware behavior remains untested.

## Development

Run the [rumdl][rumdl], [ShellCheck][shellcheck], [yamllint][yamllint] and
[EditorConfig Checker][ec] checks with [uv][uv], and validate Renovate with npm:

```sh
uv run --locked rumdl check .
uv run --locked shellcheck -x build.sh create-release-draft.sh generate-sbom.sh generate-sources.sh \
  tests/test-image.sh tests/test-release-draft.sh
uv run --locked yamllint .yamllint .pre-commit-config.yaml .github rootfs
uv run --locked ec .
npm ci
npm run renovate:validate
```

After initializing Git, install the [pre-commit][pre-commit] hook with
`uv run --locked pre-commit install`.

Use a pull request for each self-contained change. Sign commits and keep them
atomic, without WIP or snapshot commits; rebase the branch as needed. Pull
requests are squash-merged without a required approval; GitHub signs the
resulting commit.

Renovate runs nightly at 02:00 UTC and can also be started manually. It needs a
GitHub App installed on this repository with [Renovate's permissions][renovate-app],
the `RENOVATE_APP_CLIENT_ID` Actions variable, and the `RENOVATE_APP_PRIVATE_KEY`
Actions secret. Its configuration is checked on pull requests; GitHub auto-merges
Renovate PRs after required checks pass.
Routine updates have a 14-day release-age hold; vulnerability fixes from GitHub
alerts or experimental OSV alerts bypass it. Package managers can resolve newer
transitive packages during lockfile updates.
Pi OS tracking sees only the latest image, so it must remain latest long enough
to pass the hold.

## Releases

The release workflow starts a build each Sunday at 05:00 UTC and can also be
started manually from `main`. Scheduled starts are best effort. It builds and
tests a fresh image, generates and verifies its attestations, and creates a
draft with the image, SBOM, source archive and their checksums. The version is
`YYYY.MM.DD.N`, using the UTC date when the draft is created and a sequence
starting at zero. Existing tags and releases reserve their sequence numbers.

Publishing is currently manual: complete the compliance review below before
publishing the draft. Published releases are immutable. If an asset is missing
or at least 2 GiB, the workflow fails before creating a draft. If uploading or
verification fails, an `incomplete` draft remains; do not publish it. Correct
the problem and run the workflow again.

## Third-party compliance

The image includes software and firmware under their own licenses. The SBOM is
an inventory, not proof of compliance. Before publishing each image:

1. Review the SBOM's detected and unknown licenses against the installed
   packages, firmware, Blocky and its embedded Go modules.
2. Check redistribution terms and retain all required copyright notices,
   license texts and `NOTICE` files. The source archive includes installed
   package documentation and Go module archives; check them for gaps.
3. Confirm that the archive contains the exact required corresponding source,
   patches and build and installation information. Resolve missing material
   before publishing; upstream links may stop serving older versions.

The source archive includes installed package notices under `notices/` and Go
module source archives under `go/modules/`. Blocky's dependencies include
`github.com/ThinkChaos/parcour`, which is AGPL-3.0-licensed. The current SBOM
does not identify most embedded Go modules' licenses. Review the combined
binary's obligations and downstream rights; do not rely on the SBOM alone.
Raspberry Pi firmware also has its own redistribution and hardware-use terms.

The repository license applies only to original content and does not replace
third-party terms. Firmware and binary-only components need particular review.

Published releases submit their image SBOM to GitHub's dependency graph for
Dependabot alerts in supported ecosystems. Alerts do not cover every component.
If publication is automated in future, it must explicitly call the
release-dependencies workflow: releases published using `GITHUB_TOKEN` do not
trigger the `release` event.

## License

This repository's original content is available for private, non-commercial
use at your own risk; see [LICENSE](LICENSE). Issues are welcome; contributions
are not accepted.

[pihole]: https://pi-hole.net/
[pi]: https://www.raspberrypi.com/documentation/computers/raspberry-pi.html
[blocky]: https://0xerr0r.github.io/blocky/
[quad9]: https://quad9.net/
[resolved]: https://www.freedesktop.org/software/systemd/man/latest/systemd-resolved.service.html
[hblock]: https://github.com/hectorm/hblock
[etcher]: https://etcher.balena.io/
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
[renovate-app]: https://docs.renovatebot.com/modules/platform/github/#running-as-a-github-app
[syft]: https://github.com/anchore/syft
[go]: https://go.dev/
[gh]: https://cli.github.com/
