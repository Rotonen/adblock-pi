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

Download the `.img.xz` image from the [latest release][releases] and flash it
with [balenaEtcher][etcher]. Connect Ethernet and power on the Pi. Find its DHCP
address on your router, reserve it, and configure your network to use it for
DNS. The hostname is `adblock`.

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
gh attestation verify /path/to/image.img.xz.sources.tar.xz --repo Rotonen/adblock-pi
gh attestation verify /path/to/image.img.xz.notices.tar.xz --repo Rotonen/adblock-pi
gh attestation verify /path/to/image.img.xz.licenses.json --repo Rotonen/adblock-pi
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

This writes `.img.xz.sources.tar.xz`, `.img.xz.notices.tar.xz` and a
`.img.xz.licenses.json` inventory beside the image. It fails if a required
source version or license file cannot be retrieved, or a recorded Go module
checksum differs. It needs network access and substantial temporary disk
space. These files are inputs to the compliance review below, not a guarantee
of compliance. Pull request builds upload them as the `image-sources` Actions
artifact for seven days.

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

Use a pull request for each self-contained change. Sign commits and keep them
atomic, without WIP or snapshot commits; rebase the branch as needed. Pull
requests are squash-merged without a required approval; GitHub signs the
resulting commit.

The image workflow's `build-and-test-image` job creates and tests the image.
The required `verify-image-and-attestations` check verifies its artifacts and
attestations. For same-repository PRs, image dependencies are submitted before
the required dependency reviews; the branch must be up to date for the image
to match its head commit. On merge, the same SBOM is submitted for the merge
commit as the baseline for later PRs, without rebuilding. The dependency graph
therefore tracks the latest merged build until the next release. Forked PRs
cannot submit image dependencies with their restricted token. The required
`release-tests` check runs the publication and
license-policy tests on every pull request. The release workflow reuses these
checks for releases, but does not run on pull requests.

Renovate runs hourly and can also be started manually. It needs a
GitHub App installed on this repository with [Renovate's permissions][renovate-app],
the `RENOVATE_APP_CLIENT_ID` Actions variable, and the `RENOVATE_APP_PRIVATE_KEY`
Actions secret. Its configuration is checked on pull requests; GitHub auto-merges
Renovate PRs after required checks pass.
PRs must be up to date with `main` before merging. Without access to a merge
queue, merging one PR leaves others needing a rebase and fresh checks. Hourly
runs help Renovate keep those PRs moving; scheduled starts are best effort.
Routine updates have a 14-day release-age hold; vulnerability fixes from GitHub
alerts or experimental OSV alerts bypass it. Package managers can resolve newer
transitive packages during lockfile updates.
Pi OS tracking sees only the latest image, so it must remain latest long enough
to pass the hold.

## Releases

The release workflow starts a build each Sunday at 05:00 UTC and can also be
started manually from `main`. Scheduled starts are best effort. It builds and
tests a fresh image and verifies its attestations. After the reviewed license
policy passes, it creates a draft with the image, SBOM, source and notice
archives, license inventory and their checksums. It verifies every asset, then
publishes the immutable release and submits the SBOM to GitHub's dependency
graph. The version is `YYYY.MM.DD.N`, using the UTC date when the draft is
created and a sequence starting at zero. Existing tags and releases reserve
their sequence numbers.

If the license policy is unapproved or its evidence changes, publication stops.
If an asset is missing or at least 2 GiB, the workflow fails before creating a
draft. If uploading or verification fails, an `incomplete` draft remains; do
not publish it. Correct the problem and run the workflow again. If dependency
submission fails after publication, rerun the `release-dependencies` workflow
manually with the published tag.

## Third-party compliance

The image includes software and firmware under their own licenses. The SBOM is
an inventory, not proof of compliance. Before approving or updating the release
license policy:

1. Review the SBOM's detected and unknown licenses against the installed
   packages, firmware, Blocky and its embedded Go modules.
2. Check redistribution terms and retain all required copyright notices,
   license texts and `NOTICE` files. The source archive includes installed
   package documentation and Go module archives; check them for gaps.
3. Confirm that the archive contains the exact required corresponding source,
   patches and build and installation information. Resolve missing material
   before publishing; upstream links may stop serving older versions.

The source archive includes installed package notices under `notices/` and Go
module source archives under `go/modules/`. The smaller notice archive contains
Debian, Go module and Go toolchain notices directly. Blocky's dependencies include
`github.com/ThinkChaos/parcour`, which is AGPL-3.0-licensed. The current SBOM
does not identify most embedded Go modules' licenses. Review the combined
binary's obligations and downstream rights; do not rely on the SBOM alone.
Raspberry Pi firmware also has its own redistribution and hardware-use terms.

The release build inventories installed Debian copyright and common license
files and license and notice files in every embedded Go module and the Go
toolchain, plus recognizable source headers. Pull request image builds enforce
the same policy. To prepare a policy for review, download the `image-sources`
artifact from a build and use its `.img.xz.licenses.json` file:

```sh
jq '{schema, approved: false, evidence, versions}' image.img.xz.licenses.json > license-policy.json
```

Review the corresponding source archive and obligations above, then set
`approved` to `true` in a reviewed pull request. Builds publish automatically
only if component names, collected notice hashes and recognizable source headers
match the approved policy; version changes alone do not block release. New
components, missing notices or changed evidence require another policy review.
The header scan covers only recognizable declarations near the start of Go, C
and assembly files; it cannot detect every license obligation and does not
replace legal review.

The repository license applies only to original content and does not restrict
rights granted by third-party licenses. Firmware and binary-only components need
particular review.

Published releases submit their image SBOM to GitHub's dependency graph for
Dependabot alerts in supported ecosystems. Alerts do not cover every component.
The release workflow explicitly calls the release-dependencies workflow:
releases published using `GITHUB_TOKEN` do not trigger the `release` event.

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
[renovate-app]: https://docs.renovatebot.com/modules/platform/github/#running-as-a-github-app
[syft]: https://github.com/anchore/syft
[go]: https://go.dev/
[gh]: https://cli.github.com/
