#!/usr/bin/env bash
# Re-sign every embedded dylib or framework inside an app bundle ad-hoc so
# jailbroken devices do not reject Apple-signed Swift compatibility shims.

set -Eeuo pipefail

if [[ "$#" -ne 1 ]]; then
    echo "usage: $0 <app-bundle>" >&2
    exit 64
fi

app_bundle="$1"
frameworks_dir="$app_bundle/Frameworks"
[[ -d "$frameworks_dir" ]] || exit 0

while IFS= read -r -d '' dylib; do
    ldid -S -Cadhoc "$dylib"
done < <(find "$frameworks_dir" -type f -name '*.dylib' -print0)

while IFS= read -r -d '' framework; do
    name="$(basename "$framework" .framework)"
    if [[ -f "$framework/$name" ]]; then
        rm -rf "$framework/_CodeSignature"
        ldid -S -Cadhoc "$framework/$name"
    fi
done < <(find "$frameworks_dir" -type d -name '*.framework' -print0)
