#!/usr/bin/env bash
# Verify a packaged IODump .tipa or .ipa archive.

set -Eeuo pipefail

repository_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"

if [[ "$#" -ne 4 ]]; then
    echo "usage: $0 <archive> <kind:tipa|ipa> <version> <floor>" >&2
    exit 64
fi

archive="$1"
kind="$2"
version="$3"
floor="$4"

[[ -f "$archive" ]] || { echo "error: missing archive: $archive" >&2; exit 66; }

unpack="$(mktemp -d "${TMPDIR:-/tmp}/iodump-verify-ipa.XXXXXX")"
entitlements="$(mktemp "${TMPDIR:-/tmp}/iodump-verify-ipa-ent.XXXXXX.plist")"
trap 'rm -rf "$unpack"; rm -f "$entitlements"' EXIT

/usr/bin/unzip -q "$archive" -d "$unpack"
app="$unpack/Payload/IODump.app"
[[ -d "$app" && -f "$app/Info.plist" && -x "$app/IODump" && -f "$app/Licenses.json" ]] || {
    echo "error: archive payload is missing IODump.app, binary, Info.plist, or Licenses.json" >&2
    exit 65
}

actual_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Info.plist")"
[[ "$actual_version" == "$version" ]] || {
    echo "error: archive app version is '$actual_version', expected '$version'" >&2
    exit 65
}

"$repository_root/Scripts/audit-ios-floor.sh" "$floor" "$app"

ldid -e "$app/IODump" >"$entitlements" || true
if [[ "$kind" == tipa ]]; then
    for key in platform-application com.apple.private.security.no-sandbox; do
        [[ "$(/usr/libexec/PlistBuddy -c "Print :$key" "$entitlements" 2>/dev/null || true)" == true ]] || {
            echo "error: tipa is missing entitlement: $key" >&2
            exit 65
        }
    done
elif [[ "$kind" == ipa ]]; then
    if [[ -s "$entitlements" ]] \
        && /usr/libexec/PlistBuddy -c 'Print' "$entitlements" 2>/dev/null | grep -qE 'platform-application|com\.apple\.private|wiki\.qaq\.iodump\.client|mach-lookup'; then
        echo "error: ipa must not retain private entitlements" >&2
        exit 65
    fi
else
    echo "error: kind must be tipa or ipa" >&2
    exit 64
fi

echo "Verified $(basename "$archive") ($kind, iOS >= $floor)"
