#!/usr/bin/env python3
"""Collects every license IODump ships under into Licenses.json.

Runs as the "Collect Licenses" build phase on the IODump app target.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from pathlib import Path

LICENSE_FILE = re.compile(r"^(LICEN[CS]E|COPYING|NOTICE)([-_.].*)?$", re.IGNORECASE)
SKIPPED_DIRS = {
    ".git", ".build", ".swiftpm", "Tests", "Test", "Example", "Examples",
    "docs", "Documentation", "Documents", "Scripts", "build",
}
LICENSE_KINDS = [
    ("GPL", re.compile(r"GNU (Affero |Lesser |Library )?General Public License|www\.gnu\.org/licenses/(a|l)?gpl", re.IGNORECASE)),
    ("Apache-2.0", re.compile(r"Apache License,? Version 2\.0", re.IGNORECASE)),
    ("MPL-2.0", re.compile(r"Mozilla Public License,? (Version |v\.? ?)2\.0", re.IGNORECASE)),
    ("MIT", re.compile(r"MIT License|Permission is hereby granted, free of charge", re.IGNORECASE)),
    ("BSD", re.compile(r"Redistribution and use in source and binary forms", re.IGNORECASE)),
    ("ISC", re.compile(r"ISC License|Permission to use, copy, modify, and/or distribute", re.IGNORECASE)),
    ("Unlicense", re.compile(r"This is free and unencumbered software", re.IGNORECASE)),
    ("Zlib", re.compile(r"This software is provided 'as-is', without any express or implied warranty", re.IGNORECASE)),
]


def fail(message: str) -> None:
    print(f"error: collect-licenses: {message}", file=sys.stderr)
    sys.exit(1)


def read_text(path: Path) -> str:
    return path.read_text(encoding="utf-8", errors="replace").strip("\n") + "\n"


def detect_license_kind(text: str) -> str:
    for kind, pattern in LICENSE_KINDS:
        if pattern.search(text):
            return kind
    return "Other"


def read_xcconfig_version(project_root: Path) -> str | None:
    version_file = project_root / "Configuration" / "Version.xcconfig"
    if not version_file.is_file():
        return None
    for line in version_file.read_text(encoding="utf-8").splitlines():
        match = re.match(r"^\s*MARKETING_VERSION\s*=\s*([^\s]+)", line)
        if match:
            return match.group(1)
    return None


def find_source_packages(build_dir: Path | None) -> Path | None:
    if build_dir is None:
        return None
    cursor = build_dir.resolve()
    for _ in range(6):
        candidate = cursor / "SourcePackages"
        if candidate.is_dir():
            return candidate
        if cursor.parent == cursor:
            break
        cursor = cursor.parent
    return None


def collect_vendored_notices(packages_dir: Path) -> list[dict]:
    entries: list[dict] = []
    if not packages_dir.is_dir():
        return entries
    for root, dirs, files in os.walk(packages_dir):
        dirs[:] = sorted(d for d in dirs if d not in SKIPPED_DIRS)
        for filename in sorted(files):
            if not LICENSE_FILE.match(filename):
                continue
            path = Path(root) / filename
            text = read_text(path)
            kind = detect_license_kind(text)
            if kind == "GPL":
                fail(f"forbidden GPL/LGPL notice in {path}")
            entries.append({
                "name": path.parent.name,
                "license": kind,
                "url": "",
                "text": text,
            })
    return entries


def collect_resolved_pins(project_root: Path, build_dir: Path | None) -> list[dict]:
    resolved_candidates = [
        project_root / "IODump.xcodeproj" / "project.xcworkspace" / "xcshareddata" / "swiftpm" / "Package.resolved",
        project_root / "Package.resolved",
    ]
    resolved_path = next((p for p in resolved_candidates if p.is_file()), None)
    if resolved_path is None:
        return []

    data = json.loads(resolved_path.read_text(encoding="utf-8"))
    pins = data.get("pins") or data.get("object", {}).get("pins") or []
    if not pins:
        return []

    source_packages = find_source_packages(build_dir)
    if source_packages is None:
        fail("Package.resolved has pins, but SourcePackages could not be located from --build-dir")

    entries: list[dict] = []
    for pin in pins:
        identity = pin.get("identity") or pin.get("package") or ""
        location = pin.get("location") or pin.get("repositoryURL") or ""
        state = pin.get("state") or {}
        version = state.get("version") or state.get("revision", "")[:12]

        checkout = source_packages / "checkouts" / identity
        if not checkout.is_dir():
            fail(f"missing checkout for pinned package '{identity}' under {source_packages}")

        license_files = [
            p for p in sorted(checkout.iterdir())
            if p.is_file() and LICENSE_FILE.match(p.name)
        ]
        if not license_files:
            fail(f"pinned package '{identity}' has no LICENSE/COPYING/NOTICE file")

        text = read_text(license_files[0])
        kind = detect_license_kind(text)
        if kind == "GPL":
            fail(f"forbidden GPL/LGPL license in pinned package '{identity}'")

        entry: dict[str, object] = {
            "name": identity,
            "license": kind,
            "url": location,
            "text": text,
        }
        if version:
            entry["version"] = version
        entries.append(entry)

    return entries


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", required=True, type=Path)
    parser.add_argument("--build-dir", required=False, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()

    project_root = args.project.resolve()
    own_license_path = project_root / "LICENSE"
    if not own_license_path.is_file():
        fail(f"missing repository LICENSE at {own_license_path}")

    manifest_path = project_root / "manifest.json"
    app_name = "IODump"
    homepage = "https://github.com/owngoal-dev/IODump"
    if manifest_path.is_file():
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        app_name = manifest.get("name") or app_name
        homepage = manifest.get("homepage") or homepage

    own_text = read_text(own_license_path)
    own_kind = detect_license_kind(own_text)
    if own_kind == "GPL":
        fail("repository LICENSE cannot be GPL/LGPL")

    own_entry: dict[str, object] = {
        "name": app_name,
        "license": own_kind,
        "url": homepage,
        "text": own_text,
    }
    version = read_xcconfig_version(project_root)
    if version:
        own_entry["version"] = version

    entries = [own_entry]
    entries.extend(collect_vendored_notices(project_root / "Packages"))
    entries.extend(collect_resolved_pins(project_root, args.build_dir))

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(entries, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
