#!/bin/bash
# Developer: Sebastian Santos
# Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
set -euo pipefail
cd "$(dirname "$0")/.."
output_dir="${1:?Pass an absolute output directory}"
bash Packaging/build-reporting-resource.sh
build_dir="$(mktemp -d "${TMPDIR:-/tmp}/push-admin-build.XXXXXX")"
trap 'rm -rf "$build_dir"' EXIT
mkdir -p "$output_dir/PUSH Admin.app/Contents/MacOS" "$output_dir/PUSH Admin.app/Contents/Resources"
compiler_flags=()
if [[ "${PUSH_MACRO_SANDBOX_WORKAROUND:-0}" == 1 ]]; then compiler_flags=(-Xfrontend -disable-sandbox); fi
for architecture in arm64 x86_64; do
    xcrun swiftc -O -swift-version 5 -target "$architecture-apple-macos14.0" \
        -module-cache-path "$build_dir/modules" ${compiler_flags[@]+"${compiler_flags[@]}"} \
        -framework SwiftUI -framework Security -framework AppKit -framework IOKit Sources/*.swift -o "$build_dir/PUSHAdmin-$architecture"
done
lipo -create "$build_dir/PUSHAdmin-arm64" "$build_dir/PUSHAdmin-x86_64" -output "$output_dir/PUSH Admin.app/Contents/MacOS/PUSHAdmin"
cp Packaging/Info.plist "$output_dir/PUSH Admin.app/Contents/Info.plist"
client="${PUSH_CLIENT_PACKAGE:?Set PUSH_CLIENT_PACKAGE to the verified matching client package}"
[[ -f "$client" && ! -L "$client" ]] || exit 1
# Reusing an artifact directory must not ship obsolete embedded client installers.
for old_client in "$output_dir/PUSH Admin.app/Contents/Resources"/PUSH-Client-*.pkg; do
    [[ -f "$old_client" ]] || continue
    if [[ "$(basename "$old_client")" != PUSH-Client-1.16.7.pkg ]]; then /bin/rm "$old_client"; fi
done
cp "$client" "$output_dir/PUSH Admin.app/Contents/Resources/PUSH-Client-1.16.7.pkg"
cp Resources/PUSH-Tahoe-Readiness.pkg "$output_dir/PUSH Admin.app/Contents/Resources/PUSH-Tahoe-Readiness.pkg"
cp Resources/PUSH-Tahoe-Readiness-EA.sh "$output_dir/PUSH Admin.app/Contents/Resources/PUSH-Tahoe-Readiness-EA.sh"
cp Resources/AppleHardwareCatalog.json "$output_dir/PUSH Admin.app/Contents/Resources/AppleHardwareCatalog.json"
# PUSH's app catalog, read by the App Updates page to list approvable apps.
app_catalog="${PUSH_APP_CATALOG:-../Packaging/resources/app-catalog.json}"
if [[ -f "$app_catalog" && ! -L "$app_catalog" ]]; then
    cp "$app_catalog" "$output_dir/PUSH Admin.app/Contents/Resources/app-catalog.json"
else
    echo "Warning: app catalog not found at $app_catalog; PUSH Admin will read an installed client's catalog instead." >&2
fi
[[ "$(/usr/bin/shasum -a 256 Resources/mist-cli.2.3.pkg | /usr/bin/awk '{print $1}')" == ad4200e342535e7744ed6db04226b28403fd44f4d031e255f1de8d532fc89a69 ]] || { echo 'Bundled Mist checksum failed.' >&2; exit 1; }
cp Resources/mist-cli.2.3.pkg "$output_dir/PUSH Admin.app/Contents/Resources/mist-cli.2.3.pkg"
cp Resources/Mist-CLI-LICENSE.txt "$output_dir/PUSH Admin.app/Contents/Resources/Mist-CLI-LICENSE.txt"
cp Resources/Mist-CLI-Provenance.json "$output_dir/PUSH Admin.app/Contents/Resources/Mist-CLI-Provenance.json"
cp LICENSE "$output_dir/PUSH Admin.app/Contents/Resources/LICENSE"
cp Resources/PUSH-NonCompliant.png "$output_dir/PUSH Admin.app/Contents/Resources/PUSH-NonCompliant.png"
cp Resources/PUSH.icns "$output_dir/PUSH Admin.app/Contents/Resources/PUSH.icns"
cp Resources/PUSHAdmin.icns "$output_dir/PUSH Admin.app/Contents/Resources/PUSHAdmin.icns"
# Signing mode (see Packaging/build-local-package.sh). Resources hold only data and
# installer packages, so the bundle's one executable is signed with the bundle.
if [[ -n "${PUSH_CODESIGN_IDENTITY:-}" ]]; then
    codesign --force --sign "$PUSH_CODESIGN_IDENTITY" --options runtime --timestamp \
        ${PUSH_SIGNING_KEYCHAIN:+--keychain "$PUSH_SIGNING_KEYCHAIN"} "$output_dir/PUSH Admin.app"
else
    codesign --force --sign - --timestamp=none "$output_dir/PUSH Admin.app"
fi
codesign --verify --deep --strict "$output_dir/PUSH Admin.app"
mkdir -p "$build_dir/payload/Applications"
ditto "$output_dir/PUSH Admin.app" "$build_dir/payload/Applications/PUSH Admin.app"
pkgbuild --analyze --root "$build_dir/payload" "$build_dir/components.plist"
plutil -replace 0.BundleIsRelocatable -bool NO "$build_dir/components.plist"
pkg_sign=()
if [[ -n "${PUSH_INSTALLER_IDENTITY:-}" ]]; then
    pkg_sign=(--sign "$PUSH_INSTALLER_IDENTITY" --timestamp)
    if [[ -n "${PUSH_SIGNING_KEYCHAIN:-}" ]]; then pkg_sign+=(--keychain "$PUSH_SIGNING_KEYCHAIN"); fi
fi
pkgbuild --root "$build_dir/payload" --component-plist "$build_dir/components.plist" \
    --ownership recommended --identifier com.push.admin.pkg --version 1.16.11 --install-location / \
    ${pkg_sign[@]+"${pkg_sign[@]}"} "$output_dir/PUSH-Admin-1.16.11.pkg"
echo 'Built the companion app and package. Neither was launched or installed.'
