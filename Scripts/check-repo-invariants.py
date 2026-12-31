#!/usr/bin/env python3
"""Enforce IODump repository architectural, packaging, release, and l10n invariants."""

from __future__ import annotations

import json
import plistlib
import re
import sys
from pathlib import Path

SWIFT_SOURCE_DIRS = (
    "IODump",
    "IODumpd",
    "IODumpCLI",
    "Shared",
    "Packages/IODumpKit/Sources",
)

SCENE_RESET_RE = re.compile(
    r"\b(?:clearSavedSceneState|SceneRestorationReset\s*\.\s*removeSavedState)\s*\("
)
UI_APP_MAIN_RE = re.compile(r"\bUIApplicationMain\s*\(")
DAEMON_FORBIDDEN_IMPORTS_RE = re.compile(
    r"^\s*(?:@\w+\s+)*import\s+(UIKit|SwiftUI|ArgumentParser)\b",
    re.MULTILINE,
)
APPICON_BY_NAME_RE = re.compile(r'UIImage\s*\(\s*named\s*:\s*"AppIcon"\s*\)')
MKDIR_P_RE = re.compile(r"\bmkdir\b[^\n;|&]*(?:^|\s)-[A-Za-z]*p\b")
NS_LOCALIZED_RE = re.compile(r"\bNSLocalizedString\s*\(")
STRING_LOCALIZED_RE = re.compile(
    r'String\s*\(\s*localized\s*:\s*"((?:[^"\\\n]|\\.)*)"\s*(?:,|\))'
)


def strip_swift(text: str, *, blank_strings: bool = False) -> str:
    out: list[str] = []
    i, n, block_depth = 0, len(text), 0
    while i < n:
        if block_depth:
            if text.startswith("/*", i):
                block_depth += 1
                out.append("  ")
                i += 2
            elif text.startswith("*/", i):
                block_depth -= 1
                out.append("  ")
                i += 2
            else:
                out.append("\n" if text[i] == "\n" else " ")
                i += 1
            continue
        if text.startswith("//", i):
            end = text.find("\n", i)
            end = n if end < 0 else end
            out.append(" " * (end - i))
            i = end
        elif text.startswith("/*", i):
            block_depth = 1
            out.append("  ")
            i += 2
        elif text[i] == '"':
            start = i
            i += 1
            while i < n and text[i] != '"':
                if text[i] == "\\" and i + 1 < n:
                    i += 2
                else:
                    i += 1
            if i < n:
                i += 1
            chunk = text[start:i]
            out.append("".join("\n" if c == "\n" else " " for c in chunk) if blank_strings else chunk)
        else:
            out.append(text[i])
            i += 1
    return "".join(out)


def strip_shell_comments(text: str) -> str:
    lines: list[str] = []
    for line in text.splitlines():
        in_single = in_double = escaped = False
        cut = len(line)
        for idx, ch in enumerate(line):
            if escaped:
                escaped = False
                continue
            if ch == "\\" and not in_single:
                escaped = True
                continue
            if ch == "'" and not in_double:
                in_single = not in_single
                continue
            if ch == '"' and not in_single:
                in_double = not in_double
                continue
            if ch == "#" and not in_single and not in_double and (idx == 0 or line[idx - 1].isspace()):
                cut = idx
                break
        lines.append(line[:cut])
    return "\n".join(lines)


def swift_files(root: Path, dirs: tuple[str, ...] = SWIFT_SOURCE_DIRS) -> list[Path]:
    found: list[Path] = []
    for rel in dirs:
        base = root / rel
        if base.is_dir():
            found.extend(sorted(base.rglob("*.swift")))
    return found


def rel_path(root: Path, path: Path) -> str:
    return str(path.relative_to(root))


def line_at(text: str, offset: int) -> int:
    return text.count("\n", 0, offset) + 1


def check_no_hardcoded_var_jb(root: Path) -> list[str]:
    violations: list[str] = []
    for path in swift_files(root):
        code = strip_swift(path.read_text(encoding="utf-8", errors="replace"), blank_strings=False)
        for match in re.finditer(r"/var/jb(?=/|[\s\"'\\]|$)", code):
            violations.append(
                f"{rel_path(root, path)}:{line_at(code, match.start())}: hardcoded '/var/jb' prefix in Swift source"
            )
    return violations


def check_no_appicon_lookup_or_nslocalized(root: Path) -> list[str]:
    violations: list[str] = []
    for path in swift_files(root, ("IODump",)):
        code = strip_swift(path.read_text(encoding="utf-8", errors="replace"), blank_strings=False)
        for match in APPICON_BY_NAME_RE.finditer(code):
            violations.append(
                f"{rel_path(root, path)}:{line_at(code, match.start())}: UIImage(named: \"AppIcon\") is forbidden; use AppIconMark"
            )
        for match in NS_LOCALIZED_RE.finditer(code):
            violations.append(
                f"{rel_path(root, path)}:{line_at(code, match.start())}: NSLocalizedString is forbidden; use String(localized:)"
            )
    return violations


def check_main_scene_restoration_reset(root: Path) -> list[str]:
    main_swift = root / "IODump" / "main.swift"
    if not main_swift.is_file():
        return ["IODump/main.swift is missing"]
    code = strip_swift(main_swift.read_text(encoding="utf-8", errors="replace"), blank_strings=True)
    app_main = UI_APP_MAIN_RE.search(code)
    reset_call = SCENE_RESET_RE.search(code)
    if app_main is None:
        return ["IODump/main.swift: missing UIApplicationMain(...) call"]
    if reset_call is None or reset_call.start() >= app_main.start():
        return ["IODump/main.swift: must reset saved scene state before UIApplicationMain"]
    return []


def check_target_boundaries(root: Path) -> list[str]:
    violations: list[str] = []
    for path in swift_files(root, ("IODumpd",)):
        code = strip_swift(path.read_text(encoding="utf-8", errors="replace"), blank_strings=True)
        for match in DAEMON_FORBIDDEN_IMPORTS_RE.finditer(code):
            violations.append(
                f"{rel_path(root, path)}:{line_at(code, match.start())}: IODumpd must not import {match.group(1)}"
            )
    return violations


def check_packaging_invariants(root: Path) -> list[str]:
    violations: list[str] = []
    debian_dir = root / "Packaging" / "DEBIAN"

    postinst = debian_dir / "postinst"
    if not postinst.is_file():
        violations.append("Packaging/DEBIAN/postinst is missing")
    else:
        body = strip_shell_comments(postinst.read_text(encoding="utf-8", errors="replace"))
        for lineno, line in enumerate(body.splitlines(), start=1):
            if MKDIR_P_RE.search(line):
                violations.append(f"Packaging/DEBIAN/postinst:{lineno}: must not use 'mkdir -p' as root")
        if "/var/mobile/Documents/wiki.qaq.iodump" not in body:
            violations.append("Packaging/DEBIAN/postinst: must prepare '/var/mobile/Documents/wiki.qaq.iodump'")
        if not re.search(r"\bchown\b", body):
            violations.append("Packaging/DEBIAN/postinst: must hand created directories to mobile with 'chown'")
        if not re.search(r"(?:^|\s)-L(?:\s|$)", body):
            violations.append("Packaging/DEBIAN/postinst: must guard against symlinks with '-L'")

    for hook_name in ("postinst", "prerm", "postrm"):
        hook = debian_dir / hook_name
        if not hook.is_file():
            violations.append(f"Packaging/DEBIAN/{hook_name} is missing")
            continue
        body = strip_shell_comments(hook.read_text(encoding="utf-8", errors="replace"))
        for domain in ("system/", "user/501/", "gui/501/"):
            if not re.search(rf"\bbootout\b[^\n]*{re.escape(domain)}", body):
                violations.append(f"Packaging/DEBIAN/{hook_name}: must boot out '{domain}' domain")

    plist_path = root / "Packaging" / "wiki.qaq.iodumpd.plist"
    if not plist_path.is_file():
        violations.append("Packaging/wiki.qaq.iodumpd.plist is missing")
    else:
        with plist_path.open("rb") as handle:
            plist = plistlib.load(handle)
        if plist.get("UserName") != "root":
            violations.append("Packaging/wiki.qaq.iodumpd.plist: UserName must be 'root'")
        if plist.get("Umask") != 63:
            violations.append(f"Packaging/wiki.qaq.iodumpd.plist: Umask must be 63 (077), got {plist.get('Umask')!r}")
        env = plist.get("EnvironmentVariables")
        if not isinstance(env, dict) or env.get("DISABLE_TWEAKS") != "1":
            violations.append("Packaging/wiki.qaq.iodumpd.plist: EnvironmentVariables.DISABLE_TWEAKS must be '1'")
        mach = plist.get("MachServices")
        if not isinstance(mach, dict) or list(mach.keys()) != ["wiki.qaq.iodump.service"] or mach.get("wiki.qaq.iodump.service") is not True:
            violations.append("Packaging/wiki.qaq.iodumpd.plist: MachServices must be {'wiki.qaq.iodump.service': True}")
        for forbidden_key in ("RunAtLoad", "KeepAlive"):
            if forbidden_key in plist:
                violations.append(f"Packaging/wiki.qaq.iodumpd.plist: must not set '{forbidden_key}'")
    return violations


def check_release_and_pages(root: Path) -> list[str]:
    violations: list[str] = []
    release_yml = root / ".github" / "workflows" / "release.yml"
    if not release_yml.is_file():
        violations.append(".github/workflows/release.yml is missing")
    else:
        text = release_yml.read_text(encoding="utf-8", errors="replace")
        if not re.search(r'^name:\s*(?:"Release"|\'Release\'|Release)\s*(?:#.*)?$', text, re.MULTILINE):
            violations.append(".github/workflows/release.yml: must declare 'name: Release'")

    for rel in ("Documents/Site/index.html", "Documents/Site/icon.png", "Documents/Site/banner.png"):
        target = root / rel
        if not target.is_file() or target.stat().st_size == 0:
            violations.append(f"{rel} must exist and be non-empty")
    return violations


def check_localization_catalog(root: Path) -> list[str]:
    violations: list[str] = []
    catalog_path = root / "IODump" / "Resources" / "Localizable.xcstrings"
    if not catalog_path.is_file():
        return ["IODump/Resources/Localizable.xcstrings is missing"]

    catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
    strings = catalog.get("strings")
    if not isinstance(strings, dict):
        return ["IODump/Resources/Localizable.xcstrings: missing top-level 'strings' object"]

    for key, entry in strings.items():
        if not isinstance(entry, dict) or entry.get("extractionState") != "manual":
            violations.append(f"Localizable.xcstrings: key {key!r} must have extractionState='manual'")

    for path in swift_files(root, ("IODump",)):
        code = strip_swift(path.read_text(encoding="utf-8", errors="replace"), blank_strings=False)
        for match in STRING_LOCALIZED_RE.finditer(code):
            raw_key = match.group(1)
            if "\\(" in raw_key:
                continue
            key = raw_key.replace('\\"', '"').replace("\\n", "\n")
            if key not in strings:
                violations.append(
                    f"{rel_path(root, path)}:{line_at(code, match.start())}: String(localized: {key!r}) missing from Localizable.xcstrings"
                )
    return violations


def main() -> int:
    root = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path(__file__).resolve().parents[1]
    violations: list[str] = []
    for check in (
        check_no_hardcoded_var_jb,
        check_no_appicon_lookup_or_nslocalized,
        check_main_scene_restoration_reset,
        check_target_boundaries,
        check_packaging_invariants,
        check_release_and_pages,
        check_localization_catalog,
    ):
        violations.extend(check(root))

    if violations:
        for item in violations:
            print(f"error: invariant: {item}", file=sys.stderr)
        return 65
    print("OK: repo invariants")
    return 0


if __name__ == "__main__":
    sys.exit(main())
