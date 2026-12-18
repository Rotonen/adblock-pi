#!/usr/bin/env python3
"""Collect license evidence and compare it with a reviewed release policy."""

import argparse
import hashlib
import json
import re
import sys
import tarfile
import zipfile
from collections import Counter
from pathlib import Path


def digest(data):
    return hashlib.sha256(data).hexdigest()


def notice_name(name):
    return bool(re.match(
        r"^(?:third[-_. ]?party[-_. ]?)?(?:licen[cs]es?|copying|notices?|copyrights?|patents)(?:[._ -].*)?$",
        name, re.I,
    ))


def module_path(module):
    return "".join("!" + c.lower() if c.isupper() else c for c in module)


def source_notice(line):
    return bool(re.search(
        r"SPDX-License-Identifier|copyright\s*(?:\([cC]\)|©|[0-9])|"
        r"licensed under|redistribution and use|licen[cs]e\s*:",
        line, re.I,
    ))


def save_notice(root, relative, data):
    if relative.is_absolute() or ".." in relative.parts:
        raise ValueError(f"unsafe notice path: {relative}")
    path = root / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


def inventory(root, notice_dir=None):
    evidence = {}
    versions = {}
    packages = root / "debian/installed-packages.tsv"
    for line in packages.read_text().splitlines():
        name, version, source, source_version = line.split("\t")
        key = "deb:" + name
        if key in evidence:
            raise ValueError(f"duplicate package {name}")
        copyright_path = root / "notices/usr/share/doc" / name.split(":")[0] / "copyright"
        if not copyright_path.is_file():
            raise ValueError(f"missing copyright file for {name}")
        evidence[key] = {"copyright": digest(copyright_path.read_bytes())}
        versions[key] = {"version": version, "source": source, "source_version": source_version}

    common = root / "notices/usr/share/common-licenses"
    common_licenses = {}
    for path in sorted(common.iterdir()):
        if not path.is_file():
            raise ValueError(f"missing common license: {path.name}")
        common_licenses[path.name] = digest(path.read_bytes())
    if not common_licenses:
        raise ValueError("no Debian common licenses")
    evidence["notices:debian-common-licenses"] = common_licenses

    modules = root / "go/modules.tsv"
    for line in modules.read_text().splitlines():
        fields = line.split("\t")
        if len(fields) not in (2, 3):
            raise ValueError(f"invalid Go module record: {line}")
        module, version = fields[:2]
        key = "go:" + module
        if key in evidence:
            raise ValueError(f"duplicate module {module}")
        archive = root / "go/modules" / module_path(module) / "@v" / (version + ".zip")
        prefix = module + "@" + version + "/"
        notices = {}
        headers = set()
        root_license = False
        with zipfile.ZipFile(archive) as source:
            for entry in source.infolist():
                if not entry.filename.startswith(prefix):
                    raise ValueError(f"unexpected path in {module}: {entry.filename}")
                name = entry.filename[len(prefix):]
                parts = name.split("/")
                license_dir = any(part.lower() in ("licenses", "licences") for part in parts[:-1])
                if not entry.is_dir() and (notice_name(parts[-1]) or license_dir):
                    if entry.file_size > 1024 * 1024:
                        raise ValueError(f"oversized notice in {module}: {name}")
                    if name in notices:
                        raise ValueError(f"duplicate notice in {module}: {name}")
                    data = source.read(entry)
                    notices[name] = digest(data)
                    if notice_dir is not None:
                        save_notice(notice_dir, Path("go-modules") / (module + "@" + version) / name, data)
                    if "/" not in name and re.match(r"^(licen[cs]e|copying)([._-].*)?$", name, re.I):
                        root_license = True
                elif not entry.is_dir() and name.endswith((".go", ".c", ".h", ".s", ".S")):
                    with source.open(entry) as code:
                        for line in code.read(8192).decode("utf-8", errors="replace").splitlines():
                            if source_notice(line):
                                headers.add(line.strip())
        if not root_license:
            raise ValueError(f"missing root license file for {module}")
        evidence[key] = {
            "notices": [{"path": name, "sha256": sha} for name, sha in sorted(notices.items())],
            "source_headers": digest("\n".join(sorted(headers)).encode()),
        }
        versions[key] = {"version": version}

    build_info = (root / "go/blocky-build-info.txt").read_text().splitlines()[0]
    go_version = build_info.split()[-1]
    if not re.fullmatch(r"go[0-9]+\.[0-9]+(?:\.[0-9]+)?", go_version):
        raise ValueError("invalid Go toolchain version")
    notices = {}
    headers = set()
    with tarfile.open(root / "go" / (go_version + ".src.tar.gz"), "r:gz") as source:
        for entry in source:
            if not entry.isfile() or not entry.name.startswith("go/"):
                continue
            name = entry.name[3:]
            parts = name.split("/")
            license_dir = any(part.lower() in ("licenses", "licences") for part in parts[:-1])
            if notice_name(parts[-1]) or license_dir:
                if entry.size > 1024 * 1024:
                    raise ValueError(f"oversized Go toolchain notice: {entry.name}")
                if name in notices:
                    raise ValueError(f"duplicate Go toolchain notice: {name}")
                data = source.extractfile(entry).read()
                notices[name] = digest(data)
                if notice_dir is not None:
                    save_notice(notice_dir, Path("go-toolchain") / name, data)
            elif name.startswith("src/") and name.endswith((".go", ".c", ".h", ".s", ".S")):
                with source.extractfile(entry) as code:
                    for line in code.read(8192).decode("utf-8", errors="replace").splitlines():
                        if source_notice(line):
                            headers.add(line.strip())
    if "LICENSE" not in notices:
        raise ValueError("missing Go toolchain license")
    evidence["go:stdlib"] = {
        "notices": [{"path": name, "sha256": sha} for name, sha in sorted(notices.items())],
        "source_headers": digest("\n".join(sorted(headers)).encode()),
    }
    versions["go:stdlib"] = {"version": go_version}
    if not evidence or not any(key.startswith("deb:") for key in evidence):
        raise ValueError("no installed packages")
    if not any(key.startswith("go:") and key != "go:stdlib" for key in evidence):
        raise ValueError("no Go modules")
    return {"schema": 1, "evidence": dict(sorted(evidence.items())), "versions": dict(sorted(versions.items()))}


def sbom_inventory(sbom):
    if not isinstance(sbom, dict):
        raise ValueError("invalid SBOM")
    if sbom.get("spdxVersion") != "SPDX-2.3":
        raise ValueError("unsupported SBOM version")
    packages = sbom.get("packages")
    if not isinstance(packages, list):
        raise ValueError("missing SBOM packages")

    components = []
    for package in packages:
        if not isinstance(package, dict):
            raise ValueError("invalid SBOM package")
        if package.get("primaryPackagePurpose") == "FILE":
            continue
        refs = package.get("externalRefs", [])
        if not isinstance(refs, list) or not all(isinstance(ref, dict) for ref in refs):
            raise ValueError(f"invalid SBOM external references: {package.get('name', 'unnamed')}")
        purls = [
            ref.get("referenceLocator")
            for ref in refs
            if ref.get("referenceType") == "purl"
        ]
        if len(purls) != 1 or not isinstance(purls[0], str) or not purls[0].startswith("pkg:"):
            raise ValueError(f"SBOM component has no unique purl: {package.get('name', 'unnamed')}")
        license_declared = package.get("licenseDeclared") or "NOASSERTION"
        license_concluded = package.get("licenseConcluded") or "NOASSERTION"
        license_info = package.get("licenseInfoInFiles", [])
        if not isinstance(license_declared, str) or not isinstance(license_concluded, str):
            raise ValueError(f"invalid SBOM license: {package.get('name', 'unnamed')}")
        if not isinstance(license_info, list) or not all(isinstance(item, str) for item in license_info):
            raise ValueError(f"invalid SBOM license information: {package.get('name', 'unnamed')}")
        name = package.get("name")
        version = package.get("versionInfo")
        source = package.get("sourceInfo", "")
        if any(value is not None and not isinstance(value, str) for value in (name, version, source)):
            raise ValueError(f"invalid SBOM component metadata: {package.get('name', 'unnamed')}")
        components.append({
            "purl": purls[0],
            "name": name,
            "version": version,
            "license_declared": license_declared,
            "license_concluded": license_concluded,
            "license_info_in_files": sorted(set(license_info)),
            "source": source,
        })

    if not components:
        raise ValueError("no SBOM components")
    components.sort(key=lambda item: json.dumps(item, sort_keys=True, separators=(",", ":")))
    serialized = json.dumps(components, sort_keys=True, separators=(",", ":")).encode()
    licenses = Counter(item["license_declared"] for item in components)
    return {
        "component_count": len(components),
        "components_sha256": digest(serialized),
        "distinct_declared_licenses": len(licenses),
        "noassertion_declared_count": licenses.get("NOASSERTION", 0),
    }


def check(policy, current, sbom):
    if not isinstance(policy, dict) or not isinstance(current, dict):
        raise ValueError("invalid license policy or evidence")
    if policy.get("schema") != 2 or current.get("schema") != 1:
        raise ValueError("unsupported license evidence schema")
    if policy.get("approved") is not True:
        raise ValueError("license policy has not been approved")
    expected = policy.get("evidence")
    actual = current.get("evidence")
    if not isinstance(expected, dict) or not expected or not isinstance(actual, dict):
        raise ValueError("missing license evidence")
    if expected != actual:
        changed = sorted(key for key in expected.keys() | actual.keys() if expected.get(key) != actual.get(key))
        raise ValueError("license evidence changed: " + ", ".join(changed))
    expected_versions = policy.get("versions")
    actual_versions = current.get("versions")
    if not isinstance(expected_versions, dict) or not isinstance(actual_versions, dict):
        raise ValueError("missing component versions")
    if expected_versions != actual_versions:
        changed = sorted(expected_versions.keys() | actual_versions.keys())
        changed = [key for key in changed if expected_versions.get(key) != actual_versions.get(key)]
        raise ValueError("component versions changed: " + ", ".join(changed))
    if policy.get("sbom") != sbom_inventory(sbom):
        raise ValueError("SBOM component or license inventory changed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)
    collect = subparsers.add_parser("inventory")
    collect.add_argument("sources", type=Path)
    collect.add_argument("--notices", type=Path)
    summarize = subparsers.add_parser("sbom")
    summarize.add_argument("file", type=Path)
    verify = subparsers.add_parser("check")
    verify.add_argument("policy", type=Path)
    verify.add_argument("inventory", type=Path)
    verify.add_argument("sbom", type=Path)
    args = parser.parse_args()
    try:
        if args.command == "inventory":
            json.dump(inventory(args.sources, args.notices), sys.stdout, indent=2, sort_keys=True)
            print()
        elif args.command == "sbom":
            json.dump(sbom_inventory(json.loads(args.file.read_text())), sys.stdout, indent=2, sort_keys=True)
            print()
        else:
            check(
                json.loads(args.policy.read_text()),
                json.loads(args.inventory.read_text()),
                json.loads(args.sbom.read_text()),
            )
            print("Release component and license evidence matches the reviewed policy.")
    except (OSError, ValueError, KeyError, zipfile.BadZipFile, tarfile.TarError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
