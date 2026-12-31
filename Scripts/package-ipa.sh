#!/usr/bin/env bash
# Package IODump.app on its own — no iodumpd, no LaunchDaemon — as the Payload/
# archive expected by TrollStore (.tipa) and standard sideload tools (.ipa).
#
#   tipa  TrollStore. Ad-hoc signed with Packaging/IODump.entitlements
#         (unsandboxed). The app falls back to in-process IODeviceTree capture
#         after the daemon grace period.
#   ipa   Ordinary sideload (AltStore / SideStore / Sideloadly / Xcode).
#         Carries zero private entitlements so any user certificate can sign it.

set -Eeuo pipefail

repository_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"

if [[ "$#" -lt 4 ]]; then
    echo "usage: $0 <app> <kind:tipa|ipa> <output-archive> <version> [app-entitlements]" >&2
    exit 64
fi

app_bundle="$1"
kind="$2"
output_archive="$3"
version="$4"
app_entitlements="${5:-}"

case "$kind" in
    tipa)
        [[ "$output_archive" == *.tipa ]] || { echo "error: tipa output must end in .tipa" >&2; exit 64; }
        [[ -f "$app_entitlements" ]] || { echo "error: tipa needs the app entitlements file" >&2; exit 66; }
        ;;
    ipa)
        [[ "$output_archive" == *.ipa ]] || { echo "error: ipa output must end in .ipa" >&2; exit 64; }
        [[ -z "$app_entitlements" ]] || { echo "error: sideload ipa carries no private entitlements" >&2; exit 64; }
        ;;
    *) echo "error: kind must be tipa or ipa" >&2; exit 64 ;;
esac

[[ -d "$app_bundle" && -f "$app_bundle/Info.plist" ]] || { echo "error: incomplete app bundle" >&2; exit 66; }
[[ -f "$app_bundle/Licenses.json" ]] || { echo "error: app bundle is missing Licenses.json" >&2; exit 66; }
[[ "$version" =~ ^[0-9A-Za-z.+:~_-]+$ ]] || { echo "error: invalid version" >&2; exit 64; }

app_executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app_bundle/Info.plist")"
bundle_identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app_bundle/Info.plist")"
[[ "$bundle_identifier" == wiki.qaq.iodump && -x "$app_bundle/$app_executable" ]] || {
    echo "error: unexpected app identity" >&2
    exit 65
}

app_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app_bundle/Info.plist")"
[[ "$app_version" == "$version" ]] || {
    echo "error: app version '$app_version' does not match archive version '$version'" >&2
    exit 65
}

output_name="$(basename "$output_archive")"
mkdir -p "$(dirname "$output_archive")"
output_directory="$(cd "$(dirname "$output_archive")" && pwd -P)"
output_archive="$output_directory/$output_name"
staging="$(mktemp -d "${TMPDIR:-/tmp}/iodump-$kind.XXXXXX")"
temporary_archive="$output_directory/.$output_name.tmp.$$"
signed_entitlements="$(mktemp "${TMPDIR:-/tmp}/iodump-$kind-entitlements.XXXXXX.plist")"
trap 'rm -rf "$staging"; rm -f "$temporary_archive" "$signed_entitlements"' EXIT
chmod 0755 "$staging"

payload_app="$staging/Payload/IODump.app"
mkdir -p "$(dirname "$payload_app")"
/usr/bin/ditto "$app_bundle" "$payload_app"
rm -rf "$payload_app/_CodeSignature"
rm -f "$payload_app/embedded.mobileprovision"

/usr/bin/strip -xS "$payload_app/$app_executable"
for private_path in "$repository_root" "${GITHUB_WORKSPACE:-}" "${RUNNER_TEMP:-}"; do
    [[ -z "$private_path" || "$private_path" == / ]] && continue
    if LC_ALL=C grep -aF "$private_path" "$payload_app/$app_executable" >/dev/null; then
        echo "error: IODump embeds a private build path" >&2
        exit 65
    fi
done

bash "$repository_root/Scripts/sign-frameworks.sh" "$payload_app"

if [[ "$kind" == tipa ]]; then
    ldid -S"$app_entitlements" -Cadhoc "$payload_app/$app_executable"
else
    ldid -S -Cadhoc "$payload_app/$app_executable"
fi

ldid -e "$payload_app/$app_executable" >"$signed_entitlements" || true

entitlement_is_true() {
    [[ "$(/usr/libexec/PlistBuddy -c "Print :$1" "$signed_entitlements" 2>/dev/null || true)" == true ]]
}

if [[ "$kind" == tipa ]]; then
    for entitlement in platform-application com.apple.private.security.no-sandbox; do
        entitlement_is_true "$entitlement" || {
            echo "error: signed tipa executable is missing entitlement: $entitlement" >&2
            exit 65
        }
    done
else
    if [[ -s "$signed_entitlements" ]] \
        && /usr/libexec/PlistBuddy -c 'Print' "$signed_entitlements" 2>/dev/null | grep -qE 'platform-application|com\.apple\.private|wiki\.qaq\.iodump\.client|mach-lookup'; then
        echo "error: sideload ipa must not carry private or jailbreak entitlements" >&2
        exit 65
    fi
fi

(cd "$staging" && /usr/bin/zip -qry "$temporary_archive" Payload)
mv -f "$temporary_archive" "$output_archive"
echo "Packaged IODump ($kind): $output_archive"
shasum -a 256 "$output_archive"
