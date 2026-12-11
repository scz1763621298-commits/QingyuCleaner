#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
build="$root/build"
arch="${ARCH:-$(uname -m)}"
case "$arch" in
    arm64|x86_64) ;;
    *) echo "Unsupported Mac architecture: $arch" >&2; exit 1 ;;
esac

sdk_version="$(xcrun --sdk macosx --show-sdk-version)"
if (( ${sdk_version%%.*} < 26 )); then
    echo "Install Xcode or Command Line Tools with macOS SDK 26 or later." >&2
    exit 1
fi

mkdir -p "$build/module-cache"
work="$(mktemp -d "$build/package.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
app="$work/清屿.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
shopt -s nullglob
sources=("$root"/Core/*.swift "$root"/App/*.swift "$root"/UI/*.swift)
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -O \
    -target "$arch-apple-macosx14.0" -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
    -module-name QingyuCleaner -module-cache-path "$build/module-cache" \
    "${sources[@]}" -o "$app/Contents/MacOS/QingyuCleaner"
cp "$root/Resources/Info.plist" "$app/Contents/Info.plist"
cp "$root/Resources/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
cp "$root/Resources/PrivacyInfo.xcprivacy" "$app/Contents/Resources/PrivacyInfo.xcprivacy"
plutil -lint "$app/Contents/Info.plist" "$app/Contents/Resources/PrivacyInfo.xcprivacy" >/dev/null
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"

destination="$build/清屿.app"
if [[ -e "$destination" ]]; then
    mv "$destination" "$work/previous.app"
fi
if ! mv "$app" "$destination"; then
    if [[ -e "$work/previous.app" ]]; then mv "$work/previous.app" "$destination"; fi
    exit 1
fi
printf 'Built %s (%s)\n' "$destination" "$arch"
