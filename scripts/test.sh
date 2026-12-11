#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$root/build/module-cache"
work="$(mktemp -d "${TMPDIR:-/tmp}/qingyu-tests.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT

run_checks() {
    local check="$1" engine="$2"
    shift 2
    local folder="$work/$check"
    mkdir -p "$folder/tmp"
    xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -O "$@" \
        -module-cache-path "$root/build/module-cache" \
        "$root/Core/$engine.swift" "$root/Tests/$check.swift" -o "$folder/checks"
    TMPDIR="$folder/tmp/" "$folder/checks"
}

run_checks ScannerChecks DiskScanner -D SCANNER_STANDALONE
run_checks CleaningChecks Cleaning
run_checks StorageCapacityChecks StorageCapacity
