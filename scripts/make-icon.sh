#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$root/build/module-cache"
work="$(mktemp -d "${TMPDIR:-/tmp}/qingyu-icon.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
xcrun --sdk macosx swiftc -module-cache-path "$root/build/module-cache" \
    "$root/scripts/Icon.swift" -o "$work/render-icon"
"$work/render-icon" "$work/AppIcon.icns"
mv "$work/AppIcon.icns" "$root/Resources/AppIcon.icns"
