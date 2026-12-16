#!/usr/bin/env python3
"""Collect license evidence and compare it with a reviewed release policy."""

import argparse
import hashlib
import json
import re
import sys
import tarfile
import zipfile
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


def check(policy, current):
    if policy.get("schema") != 1 or current.get("schema") != 1:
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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)
    collect = subparsers.add_parser("inventory")
    collect.add_argument("sources", type=Path)
    collect.add_argument("--notices", type=Path)
    verify = subparsers.add_parser("check")
    verify.add_argument("policy", type=Path)
    verify.add_argument("inventory", type=Path)
    args = parser.parse_args()
    try:
        if args.command == "inventory":
            json.dump(inventory(args.sources, args.notices), sys.stdout, indent=2, sort_keys=True)
            print()
        else:
            check(json.loads(args.policy.read_text()), json.loads(args.inventory.read_text()))
            print("License evidence matches the reviewed policy.")
    except (OSError, ValueError, KeyError, zipfile.BadZipFile, tarfile.TarError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
