#!/bin/bash
# PUSH Admin — Developer: Sebastian Santos — PUSH-DEV-SEBASTIAN-SANTOS
# Build a read-only inventory resource. Never run the helper or any installer.
set -euo pipefail
project="$(cd "$(dirname "$0")/.." && pwd)"
stage="$(mktemp -d "${TMPDIR:-/tmp}/push-hardware-resource.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
flags=()
if [[ "${PUSH_MACRO_SANDBOX_WORKAROUND:-0}" == 1 ]]; then flags=(-Xfrontend -disable-sandbox);fi
for architecture in arm64 x86_64; do
    minimum=11.0
    [[ "$architecture" != x86_64 ]] || minimum=10.15
    xcrun swiftc -O -swift-version 5 -target "$architecture-apple-macos$minimum" \
        -module-cache-path "$stage/modules-$architecture" ${flags[@]+"${flags[@]}"} -framework IOKit \
        "$project/HardwareReporter/PUSHTahoeReadiness.swift" -o "$stage/helper-$architecture"
done
base="$stage/payload/Library/Management/PUSH/Tahoe-Campaign"
mkdir -p "$base"
lipo -create "$stage/helper-arm64" "$stage/helper-x86_64" -output "$base/push-tahoe-readiness"
cp "$project/Resources/AppleHardwareCatalog.json" "$base/AppleHardwareCatalog.json"
chmod 755 "$base/push-tahoe-readiness"
chmod 644 "$base/AppleHardwareCatalog.json"
# Signing mode (see Packaging/build-local-package.sh): Developer ID Application with
# hardened runtime + timestamp, and Developer ID Installer on this nested package.
# Unset keeps the ad-hoc helper and the unsigned package.
if [[ -n "${PUSH_CODESIGN_IDENTITY:-}" ]]; then
    codesign --force --sign "$PUSH_CODESIGN_IDENTITY" --options runtime --timestamp \
        ${PUSH_SIGNING_KEYCHAIN:+--keychain "$PUSH_SIGNING_KEYCHAIN"} "$base/push-tahoe-readiness"
else
    codesign --force --sign - --timestamp=none "$base/push-tahoe-readiness"
fi
codesign --verify --strict "$base/push-tahoe-readiness"
pkg_sign=()
if [[ -n "${PUSH_INSTALLER_IDENTITY:-}" ]]; then
    pkg_sign=(--sign "$PUSH_INSTALLER_IDENTITY" --timestamp)
    if [[ -n "${PUSH_SIGNING_KEYCHAIN:-}" ]]; then pkg_sign+=(--keychain "$PUSH_SIGNING_KEYCHAIN"); fi
fi
pkgbuild --root "$stage/payload" --ownership recommended --identifier com.push.tahoe.readiness \
    --version 1.0.0 --install-location / ${pkg_sign[@]+"${pkg_sign[@]}"} "$project/Resources/PUSH-Tahoe-Readiness.pkg"
